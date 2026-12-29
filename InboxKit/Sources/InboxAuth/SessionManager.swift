import Foundation

public enum SignInState: Equatable, Sendable {
    case signedOut
    case signedOutEverywhere
    case pairing
    /// A saved pairing is available for a new key session.
    case paired(baseURL: URL)
    case signedIn(baseURL: URL, expiresAt: Date)
    case signingIn
    case signingOut
    case failed(AuthError)
}

public actor SessionManager {
    public var baseURL: URL? { endpoint?.baseURL }
    /// Use the endpoint's pinning delegate when the API or WebSocket is opened on another Mac.
    public private(set) var endpoint: AuthEndpoint?
    public private(set) var state: SignInState
    /// Why the Mac in use last answered but wouldn't sign this device in; nil once it does, or when
    /// it last failed for another reason. Never a removal (`unknownOrRemovedDevice`).
    public private(set) var refusal: AuthError?

    private struct StoredSession: Codable {
        let url: String
        let trust: EndpointTrust
        let serverID: String
        let pin: Data?
        let deviceID: String
        let credential: AuthService.Credential?

        init(endpoint: AuthEndpoint, deviceID: String, credential: AuthService.Credential?) {
            url = endpoint.baseURL.absoluteString
            trust = endpoint.trust
            serverID = endpoint.serverID
            pin = endpoint.pin
            self.deviceID = deviceID
            self.credential = credential
        }
    }

    private let service: AuthService
    private let store: any SessionStore
    private let expirationMargin: TimeInterval
    private var deviceID: String?
    private var credential: AuthService.Credential?
    private var busy = false
    private var refresh: Task<String, Error>?
    private var observers: [UUID: AsyncStream<SignInState>.Continuation] = [:]

    public init(
        http: any AuthHTTPClient = URLSessionAuthHTTPClient(),
        keyStore: any DeviceKeyStore,
        sessionStore: any SessionStore,
        expirationMargin: TimeInterval = 60,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        service = AuthService(http: http, keys: keyStore, now: now)
        store = sessionStore
        self.expirationMargin = expirationMargin.isFinite ? max(0, expirationMargin) : 60
        state = .signedOut
        if let bytes = try storageOperation({ try sessionStore.read() }) {
            guard bytes.count <= 4_096,
                  let stored = try? JSONDecoder().decode(StoredSession.self, from: bytes),
                  let endpoint = AuthEndpoint(url: stored.url, trust: stored.trust, serverID: stored.serverID, pin: stored.pin),
                  let point = try storageOperation({ try keyStore.publicKey() }),
                  (try? DeviceIdentity.id(for: point)) == stored.deviceID,
                  stored.credential?.isBearerSafe ?? true else {
                throw AuthError.secureStorageFailure
            }
            self.endpoint = endpoint
            deviceID = stored.deviceID
            credential = stored.credential
            if let credential = stored.credential, credential.expiration > now() {
                state = .signedIn(baseURL: endpoint.baseURL, expiresAt: credential.expiration)
            } else {
                state = .paired(baseURL: endpoint.baseURL)
            }
        }
    }

    /// Yields the current state and subsequent changes; never includes a token or pairing URL.
    public func states() -> AsyncStream<SignInState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SignInState.self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    public func pair(with link: PairingLink, deviceName: String) async throws {
        guard !busy, refresh == nil else { throw AuthError.operationInProgress }
        guard deviceName.utf8.count <= 1_024 else { throw AuthError.invalidDeviceName }
        if endpoint != nil {
            guard state == .failed(.unknownOrRemovedDevice) else { throw AuthError.alreadyPaired }
            try clearLocal(state: .signedOut)
        }
        busy = true
        setState(.pairing)
        defer { busy = false }

        var issued: AuthService.IssuedSession?
        do {
            // A previously abandoned or revoked key must not be presented during a new enrollment.
            try storageOperation { try service.keys.deleteKey() }
            let key = try storageOperation { try service.keys.createKeyIfNeeded() }
            let id = try DeviceIdentity.id(for: key)
            let bootstrap = try await service.spend(service.pairingRequest(link: link, deviceName: deviceName, publicKey: key))
            issued = bootstrap
            try await service.checkProtocol(origin: link.origin, credential: bootstrap.credential)

            let serverID: String
            let final: AuthService.IssuedSession
            if let knownID = link.serverID {
                serverID = knownID
                let mesh = try await service.mesh(origin: link.origin, credential: bootstrap.credential)
                guard mesh.answeringServerID == knownID,
                      mesh.devices.contains(where: { $0.id == id && $0.removedMilliseconds == nil }) else {
                    throw AuthError.unknownOrRemovedDevice
                }
                final = bootstrap
            } else {
                // Upstream links contain no server id, and there is no unauthenticated discovery
                // of it. Exchange the pairing token for a keyed token on the same origin.
                let mesh = try await service.mesh(origin: link.origin, credential: bootstrap.credential)
                serverID = mesh.answeringServerID
                final = try await service.claim(origin: link.origin, serverID: serverID, bootstrap: bootstrap, publicKey: key)
                issued = final
            }
            guard final.device.id == id,
                  let endpoint = AuthEndpoint(
                    url: link.baseURL.absoluteString, trust: link.origin.isTLS ? .web : .local,
                    serverID: serverID, pin: nil
                  ) else { throw AuthError.invalidResponse }
            try persist(endpoint: endpoint, deviceID: id, credential: final.credential)
        } catch {
            if let issued {
                _ = try? await service.revoke(origin: link.origin, deviceID: issued.device.id, credential: issued.credential)
            }
            try? service.keys.deleteKey()
            setState(.failed(error as? AuthError ?? .networkFailure))
            throw error
        }
    }

    /// Suitable for a Sendable token-provider closure. Simultaneous callers share one key sign-in.
    /// Use token(for:afterUnauthorized:) for a client bound to a particular endpoint.
    public func token() async throws -> String {
        try await validToken(rejectedToken: nil)
    }

    /// Call on an authenticated HTTP 401 with the exact bearer that was rejected, then retry once.
    /// A late 401 for an older token does not invalidate its replacement.
    public func token(afterUnauthorized rejectedToken: String) async throws -> String {
        try await validToken(rejectedToken: rejectedToken)
    }

    /// Prevents an API or socket client for a previous endpoint from receiving another Mac’s token.
    public func token(for endpoint: AuthEndpoint, afterUnauthorized rejectedToken: String? = nil) async throws -> String {
        guard self.endpoint == endpoint else { throw AuthError.noUsableEndpoint }
        return try await validToken(rejectedToken: rejectedToken)
    }

    private func validToken(rejectedToken: String?) async throws -> String {
        guard !busy else { throw AuthError.operationInProgress }
        if let refresh { return try await refresh.value }
        guard let endpoint, let deviceID else {
            if state == .signedOutEverywhere { throw AuthError.signedOutEverywhere }
            if state == .failed(.unknownOrRemovedDevice) { throw AuthError.unknownOrRemovedDevice }
            throw AuthError.notSignedIn
        }
        if let credential, credential.token != rejectedToken,
           credential.expiration.timeIntervalSince(service.now()) > expirationMargin {
            return credential.token
        }
        if let rejectedToken, credential?.token == rejectedToken {
            try discardCredential(endpoint: endpoint, deviceID: deviceID)
        }

        setState(.signingIn)
        let task = Task { try await self.refreshToken(endpoint: endpoint, deviceID: deviceID) }
        refresh = task
        return try await task.value
    }

    /// Reads the mesh using the current endpoint. Retries once if its bearer was rejected.
    public func mesh() async throws -> AuthMesh {
        guard let endpoint else { throw AuthError.notSignedIn }
        let bearer = try await token(for: endpoint)
        guard !busy, self.endpoint == endpoint, let credential, credential.token == bearer else {
            throw AuthError.operationInProgress
        }
        do {
            return try await service.mesh(origin: endpoint.origin, endpoint: endpoint, credential: credential)
        } catch AuthError.notSignedIn {
            let replacement = try await token(for: endpoint, afterUnauthorized: bearer)
            guard !busy, self.endpoint == endpoint, let credential = self.credential, credential.token == replacement else {
                throw AuthError.operationInProgress
            }
            return try await service.mesh(origin: endpoint.origin, endpoint: endpoint, credential: credential)
        }
    }

    /// Tries usable addresses in order and commits only after a key sign-in succeeds.
    /// Pass a view from a trusted Inbox connection, such as the one returned by mesh().
    @discardableResult
    public func selectEndpoint(
        from mesh: AuthMesh, preferredServerID: String? = nil
    ) async throws -> AuthEndpoint {
        guard !busy, refresh == nil else { throw AuthError.operationInProgress }
        guard endpoint != nil, let deviceID else { throw AuthError.notSignedIn }
        busy = true
        let previousState = state
        setState(.signingIn)
        defer { busy = false }

        var lastError = AuthError.noUsableEndpoint
        for candidate in EndpointSelector.candidates(in: mesh, preferredServerID: preferredServerID) {
            do {
                let credential = try await service.keySession(endpoint: candidate, deviceID: deviceID)
                try persist(endpoint: candidate, deviceID: deviceID, credential: credential)
                return candidate
            } catch let error as AuthError {
                if error == .rateLimited || error == .secureStorageFailure {
                    setState(previousState)
                    throw error
                }
                lastError = error
            } catch {
                setState(previousState)
                throw error
            }
        }
        setState(previousState)
        throw lastError
    }

    /// This device's id (its key's), while paired.
    public var deviceIdentifier: String? { deviceID }

    /// Whether anything answers at `endpoint` (the current one by default) within `timeout`. Sends
    /// no credential, so it can't be turned away or use up a sign-in.
    public func answers(at endpoint: AuthEndpoint? = nil, within timeout: Duration = .seconds(4)) async -> Bool {
        guard let target = endpoint ?? self.endpoint else { return false }
        let service = self.service
        return await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await service.answers(endpoint: target) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? false
        }
    }

    /// Signs in with this device's key at the first of `candidates` (one Mac's addresses) to answer,
    /// as upstream's desktop does: each is started `stagger` after the one before, and all of it
    /// gives up after `within`. Commits the new endpoint and session only once one has signed in;
    /// otherwise the current one stays as it was. Never sends the current token anywhere, and never
    /// signs this device out of the Mac it leaves.
    @discardableResult
    public func signIn(
        racing candidates: [AuthEndpoint], stagger: Duration = .milliseconds(150), within: Duration = .seconds(6)
    ) async throws -> AuthEndpoint {
        // The Mac in use is asked for a session again and again while it won't give one: a request to it
        // that is out ends first, or this move would be lost to it.
        let limit = ContinuousClock.now + within
        while refresh != nil, !busy, ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !busy, refresh == nil else { throw AuthError.operationInProgress }
        guard endpoint != nil, let deviceID else { throw AuthError.notSignedIn }
        guard !candidates.isEmpty else { throw AuthError.noUsableEndpoint }
        busy = true
        let previousState = state
        setState(.signingIn)
        defer { busy = false }

        let outcome = await raceKeySession(candidates: candidates, deviceID: deviceID, stagger: stagger, within: within)
        switch outcome {
        case .success(let (chosen, credential)):
            do {
                try persist(endpoint: chosen, deviceID: deviceID, credential: credential)
            } catch {
                setState(previousState)
                throw error
            }
            return chosen
        case .failure(let error):
            setState(previousState)
            throw error
        }
    }

    /// Signs in with this device's key to another of the person's Macs (a standby one), for a
    /// short errand there such as leaving this iPhone's push registration, at the first of
    /// `candidates` (that Mac's addresses) to answer, raced as `signIn(racing:)` does. Returns that
    /// endpoint and its bearer. Changes nothing here: not the endpoint in use, its session, the
    /// state or what's saved, and it neither waits for nor is turned away by a refresh under way.
    /// The bearer is for that endpoint alone and is not kept.
    public func temporarySession(
        racing candidates: [AuthEndpoint], stagger: Duration = .milliseconds(150), within: Duration = .seconds(6)
    ) async throws -> (endpoint: AuthEndpoint, token: String) {
        guard endpoint != nil, let deviceID else { throw AuthError.notSignedIn }
        guard !candidates.isEmpty else { throw AuthError.noUsableEndpoint }
        switch await raceKeySession(candidates: candidates, deviceID: deviceID, stagger: stagger, within: within) {
        case .success(let (chosen, credential)):
            return (chosen, credential.token)
        case .failure(let error):
            throw error
        }
    }

    /// Races a key sign-in at up to nine of `candidates`, each started `stagger` after the one
    /// before, giving up after `within`. Touches no state of this actor.
    private func raceKeySession(
        candidates: [AuthEndpoint], deviceID: String, stagger: Duration, within: Duration
    ) async -> Result<(AuthEndpoint, AuthService.Credential), AuthError> {
        enum Outcome: Sendable {
            case signedIn(AuthEndpoint, AuthService.Credential)
            case failed(AuthError)
            case outOfTime
        }
        let service = self.service
        return await withTaskGroup(of: Outcome.self) { group in
            for (n, candidate) in candidates.prefix(9).enumerated() {
                group.addTask {
                    if n > 0 { try? await Task.sleep(for: stagger * n) }
                    if Task.isCancelled { return .failed(.networkFailure) }
                    do {
                        return .signedIn(candidate, try await service.keySession(endpoint: candidate, deviceID: deviceID))
                    } catch {
                        return .failed(error as? AuthError ?? .networkFailure)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: within)
                return .outOfTime
            }
            var worst = AuthError.noUsableEndpoint
            var failures = 0
            while let next = await group.next() {
                switch next {
                case .signedIn(let endpoint, let credential):
                    group.cancelAll()
                    return .success((endpoint, credential))
                case .failed(let error):
                    failures += 1
                    if Self.rank(error) > Self.rank(worst) { worst = error }
                    if failures == min(candidates.count, 9) {
                        group.cancelAll()
                        return .failure(worst)
                    }
                case .outOfTime:
                    group.cancelAll()
                    return .failure(failures == 0 ? .networkFailure : worst)
                }
            }
            return .failure(worst)
        }
    }

    /// Which of several failures says the most about why a Mac can't be used.
    private static func rank(_ error: AuthError) -> Int {
        switch error {
        case .staleList: 5
        case .listUnavailable: 5
        case .rateLimited: 4
        case .unknownOrRemovedDevice, .keySessionRejected: 3
        case .secureStorageFailure, .secureStorageTemporarilyUnavailable: 2
        case .noUsableEndpoint: 0
        default: 1
        }
    }

    /// Revokes this key across the mesh, then clears local state. If the server could not confirm
    /// revocation, the device still signs out locally and the caller receives a typed error.
    public func signOut() async throws {
        guard !busy else { throw AuthError.operationInProgress }
        if let refresh { _ = try? await refresh.value }
        guard !busy else { throw AuthError.operationInProgress }
        guard let endpoint, let deviceID else {
            try clearLocal(state: .signedOut)
            return
        }
        busy = true
        setState(.signingOut)
        defer { busy = false }

        let confirmed = (try? await revoke(endpoint: endpoint, deviceID: deviceID)) ?? false
        try clearLocal(state: confirmed ? .signedOutEverywhere : .failed(.remoteSignOutUnconfirmed))
        if !confirmed { throw AuthError.remoteSignOutUnconfirmed }
    }

    private func refreshToken(endpoint: AuthEndpoint, deviceID: String) async throws -> String {
        defer { refresh = nil }
        do {
            let credential = try await service.keySession(endpoint: endpoint, deviceID: deviceID)
            try persist(endpoint: endpoint, deviceID: deviceID, credential: credential)
            return credential.token
        } catch AuthError.unknownOrRemovedDevice {
            // A single Mac's 401 cannot prove a global revocation; preserve the key for failover
            // via a mesh view the caller already has. Discard the now-unusable bearer.
            try discardCredential(endpoint: endpoint, deviceID: deviceID)
            refusal = nil
            setState(.failed(.unknownOrRemovedDevice))
            throw AuthError.unknownOrRemovedDevice
        } catch {
            let why = error as? AuthError ?? .networkFailure
            refusal = why.isRefusal ? why : nil
            setState(.failed(why))
            throw error
        }
    }

    private func revoke(endpoint: AuthEndpoint, deviceID: String) async throws -> Bool {
        if let credential, credential.expiration > service.now(),
           try await service.revoke(origin: endpoint.origin, endpoint: endpoint, deviceID: deviceID, credential: credential) {
            return true
        }
        let replacement = try await service.keySession(endpoint: endpoint, deviceID: deviceID)
        return try await service.revoke(origin: endpoint.origin, endpoint: endpoint, deviceID: deviceID, credential: replacement)
    }

    private func persist(endpoint: AuthEndpoint, deviceID: String, credential: AuthService.Credential?) throws {
        let record = StoredSession(endpoint: endpoint, deviceID: deviceID, credential: credential)
        try storageOperation { try store.write(JSONEncoder().encode(record)) }
        self.endpoint = endpoint
        self.deviceID = deviceID
        self.credential = credential
        if let credential {
            refusal = nil
            setState(.signedIn(baseURL: endpoint.baseURL, expiresAt: credential.expiration))
        }
    }

    private func discardCredential(endpoint: AuthEndpoint, deviceID: String) throws {
        credential = nil
        do {
            try persist(endpoint: endpoint, deviceID: deviceID, credential: nil)
        } catch {
            setState(.failed(.secureStorageFailure))
            throw error
        }
    }

    private func clearLocal(state: SignInState) throws {
        endpoint = nil
        deviceID = nil
        credential = nil
        refusal = nil
        setState(state)
        do {
            try storageOperation { try store.write(nil) }
        } catch {
            // A saved session cannot be loaded without its matching device key.
            try? service.keys.deleteKey()
            setState(.failed(.secureStorageFailure))
            throw error
        }
        do {
            try storageOperation { try service.keys.deleteKey() }
        } catch {
            setState(.failed(.secureStorageFailure))
            throw error
        }
    }

    private func setState(_ newState: SignInState) {
        guard state != newState else { return }
        state = newState
        for observer in observers.values { observer.yield(newState) }
    }

    private func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }
}
