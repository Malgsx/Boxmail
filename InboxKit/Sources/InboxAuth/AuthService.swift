import Foundation

struct AuthService: Sendable {
    let http: any AuthHTTPClient
    let keys: any DeviceKeyStore
    let now: @Sendable () -> Date

    private static let jsonLimit = 8 * 1024
    private static let meshLimit = 512 * 1024

    struct Credential: Codable, Sendable {
        let token: String
        let expires: UInt64

        var expiration: Date { Date(timeIntervalSince1970: TimeInterval(expires)) }

        var isBearerSafe: Bool {
            (1...512).contains(token.utf8.count) &&
            token.utf8.allSatisfy { $0 == 46 || Base64URL.isAlphabet($0) }
        }
    }

    struct IssuedSession: Decodable {
        struct Device: Decodable {
            let id: String
            let kind: String
        }

        let token: String
        let expires: UInt64
        let device: Device

        var credential: Credential { Credential(token: token, expires: expires) }
    }

    private struct Challenge: Decodable {
        let nonce: String
        let server: String
        let expires_in: UInt64
    }

    private struct Info: Decodable { let `protocol`: Int }
    private struct ErrorBody: Decodable { let error: String }

    func pairingRequest(
        link: PairingLink, deviceName: String, publicKey: Data
    ) throws -> URLRequest {
        try link.consumeCode { code in
            var fields = ["device": deviceName]
            if let serverID = link.serverID {
                fields["key"] = Base64URL.encode(publicKey)
                fields["signature"] = try signature(
                    Proof.pairing(serverID: serverID, code: code, host: link.origin.authority)
                )
            }
            return try request("/auth/connect/\(code)", origin: link.origin, method: "POST", fields: fields)
        }
    }

    func spend(_ request: URLRequest) async throws -> IssuedSession {
        let response = try await send(request)
        switch response.status {
        case 410: throw AuthError.pairingCodeUnavailable
        case 401: throw AuthError.invalidSignature
        default: return try issued(response)
        }
    }

    func checkProtocol(origin: ServiceOrigin, credential: Credential) async throws {
        let response = try await send(request("/api/info", origin: origin, token: credential.token))
        let info = try decode(Info.self, response)
        guard info.protocol == 1 else { throw AuthError.unsupportedProtocol }
    }

    func mesh(origin: ServiceOrigin, endpoint: AuthEndpoint? = nil, credential: Credential) async throws -> AuthMesh {
        let request = try request("/api/mesh", origin: origin, token: credential.token)
        let response = try await send(request, endpoint: endpoint, limit: Self.meshLimit)
        if response.status == 401 { throw AuthError.notSignedIn }
        let view = try decode(AuthMesh.self, response)
        guard DeviceIdentity.isServerID(view.answeringServerID),
              endpoint.map({ $0.serverID == view.answeringServerID }) ?? true else {
            throw AuthError.invalidResponse
        }
        return view
    }

    /// Whether anything answers at the endpoint: `GET /api/info` with no credential (a 401 is an
    /// answer). A 5xx is a tunnel or proxy with no Mac behind it.
    func answers(endpoint: AuthEndpoint) async -> Bool {
        guard let request = try? request("/api/info", origin: endpoint.origin),
              let response = try? await send(request, endpoint: endpoint) else { return false }
        return response.status < 500
    }

    func claim(
        origin: ServiceOrigin, serverID: String, bootstrap: IssuedSession, publicKey: Data
    ) async throws -> IssuedSession {
        let signature = try signature(
            Proof.claim(serverID: serverID, deviceID: bootstrap.device.id, host: origin.authority)
        )
        let request = try request(
            "/api/devices/key", origin: origin, method: "POST",
            token: bootstrap.credential.token,
            fields: ["key": Base64URL.encode(publicKey), "signature": signature]
        )
        let response = try await send(request)
        if response.status == 401 { throw AuthError.invalidSignature }
        return try issued(response, expectedID: DeviceIdentity.id(for: publicKey))
    }

    func keySession(endpoint: AuthEndpoint, deviceID: String) async throws -> Credential {
        do {
            return try await signIn(endpoint: endpoint, deviceID: deviceID)
        } catch AuthError.keySessionRejected {
            // The 401 is identical for a spent/expired nonce, a wrong proof, and removal after the
            // challenge. Use one new challenge; it can separately show the device is no longer known.
            return try await signIn(endpoint: endpoint, deviceID: deviceID)
        }
    }

    private func signIn(endpoint: AuthEndpoint, deviceID: String) async throws -> Credential {
        let challengeRequest = try request(
            "/auth/key/challenge", origin: endpoint.origin, method: "POST", fields: ["device": deviceID]
        )
        let response = try await send(challengeRequest, endpoint: endpoint)
        if response.status == 401 { throw AuthError.unknownOrRemovedDevice }
        let challenge = try decode(Challenge.self, response)
        guard challenge.server == endpoint.serverID, (1...60).contains(challenge.expires_in),
              (43...44).contains(challenge.nonce.utf8.count),
              let nonce = Base64URL.decode(challenge.nonce), nonce.count == 32 else {
            throw AuthError.invalidResponse
        }

        // Rust decodes the nonce then re-encodes with URL_SAFE_NO_PAD for its proof and input.
        let signature = try signature(
            Proof.session(serverID: challenge.server, nonce: nonce, host: endpoint.origin.authority)
        )
        let sessionRequest = try request(
            "/auth/key/session", origin: endpoint.origin, method: "POST",
            fields: ["device": deviceID, "nonce": Base64URL.encode(nonce), "signature": signature]
        )
        let answer = try await send(sessionRequest, endpoint: endpoint)
        if answer.status == 401 { throw AuthError.keySessionRejected }
        return try issued(answer, expectedID: deviceID, maxLifetime: 86_400).credential
    }

    /// Self-revocation works on both the main and mesh listeners; /auth/logout is main-only.
    func revoke(
        origin: ServiceOrigin, endpoint: AuthEndpoint? = nil, deviceID: String, credential: Credential
    ) async throws -> Bool {
        let request = try request(
            "/api/devices/\(deviceID)", origin: origin, method: "DELETE", token: credential.token
        )
        let response = try await send(request, endpoint: endpoint)
        if response.status == 401 { return false }
        guard response.status == 204 else { throw fault(response) }
        return true
    }

    private func signature(_ message: Data) throws -> String {
        let signature = try storageOperation { try keys.sign(message) }
        guard (8...72).contains(signature.count) else { throw AuthError.secureStorageFailure }
        return Base64URL.encode(signature)
    }

    private func request(
        _ path: String, origin: ServiceOrigin, method: String = "GET", token: String? = nil,
        fields: [String: String]? = nil
    ) throws -> URLRequest {
        var request = URLRequest(url: origin.url.appending(path: path))
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        // Host is a reserved header in Foundation. Use the canonical URL authority it generates.
        request.setValue(origin.authority, forHTTPHeaderField: "Host")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let fields {
            request.httpBody = try JSONEncoder().encode(fields)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(
        _ request: URLRequest, endpoint: AuthEndpoint? = nil, limit: Int = Self.jsonLimit
    ) async throws -> AuthHTTPResponse {
        do {
            let response = try await http.send(request, endpoint: endpoint, maxResponseBytes: limit)
            guard response.body.count <= limit else { throw AuthError.responseTooLarge }
            return response
        } catch let error as AuthError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AuthError.networkFailure
        }
    }

    private func issued(
        _ response: AuthHTTPResponse, expectedID: String? = nil, maxLifetime: TimeInterval = 30 * 86_400
    ) throws -> IssuedSession {
        let session = try decode(IssuedSession.self, response)
        let lifetime = session.credential.expiration.timeIntervalSince(now())
        guard DeviceIdentity.isDeviceID(session.device.id), session.device.kind == "token",
              expectedID.map({ $0 == session.device.id }) ?? true, session.credential.isBearerSafe,
              lifetime > 0, lifetime <= maxLifetime + 300 else {
            throw AuthError.invalidResponse
        }
        return session
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ response: AuthHTTPResponse) throws -> Value {
        guard response.status == 200 else { throw fault(response) }
        guard let value = try? JSONDecoder().decode(type, from: response.body) else {
            throw AuthError.invalidResponse
        }
        return value
    }

    private func fault(_ response: AuthHTTPResponse) -> AuthError {
        if response.status == 429 { return .rateLimited }
        let word = try? JSONDecoder().decode(ErrorBody.self, from: response.body).error
        if response.status == 409, word == "stale_list" { return .staleList }
        // Upstream's words for a Mac without its list (inbox-server mesh/mod.rs, Off::word).
        if [409, 503].contains(response.status), let word,
           ["no_machine", "unreadable", "other_computer", "copied", "unsupported"].contains(word) {
            return .listUnavailable
        }
        return .serverRejected
    }
}
