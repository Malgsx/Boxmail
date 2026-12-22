#if canImport(Testing)
import Testing
#endif
import CryptoKit
import Foundation
@testable import InboxAuth

private let code = "ABCDEFGHIJKLMNOPQRSTUA"
private let serverID = "s_0011223344556677"
private let oldDeviceID = "d22997ff8f241b8c"
private let nonceText = "WlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlo"
private let generatorText = "BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU"
private let epoch: UInt64 = 1_800_000_000
private let pairingToken = "pairing.token"
private let signedToken = "key.session"

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: Bool, _ message: String = "", line: UInt = #line) throws {
    guard condition else { throw TestFailure(description: "line \(line): \(message)") }
}

private func require<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw TestFailure(description: "Missing value at line \(line)") }
    return value
}

private func expectError<T: Sendable>(
    _ expected: AuthError, _ operation: () async throws -> T, line: UInt = #line
) async throws {
    do {
        _ = try await operation()
    } catch let error as AuthError {
        try check(error == expected, "Expected \(expected), got \(error)", line: line)
        return
    }
    throw TestFailure(description: "line \(line): Expected \(expected)")
}

private func response(_ body: String, status: Int = 200) -> AuthHTTPResponse {
    AuthHTTPResponse(status: status, body: Data(body.utf8))
}

private func session(_ id: String, token: String = pairingToken, expires: UInt64 = epoch + 3_600) -> AuthHTTPResponse {
    response("""
        {"token":"\(token)","expires":\(expires),"device":{"id":"\(id)","kind":"token"}}
        """)
}

private func challenge(nonce: String = nonceText, server: String = serverID) -> AuthHTTPResponse {
    response("""
        {"nonce":"\(nonce)","server":"\(server)","expires_in":60}
        """)
}

private func meshJSON(
    server: String = serverID, device: String = oldDeviceID, removed: String = "null", servers: String = "[]"
) -> String {
    """
    {"self":"\(server)","devices":[{"id":"\(device)","removed_ms":\(removed)}],"servers":\(servers)}
    """
}

private func fields(_ request: URLRequest) throws -> [String: String] {
    try JSONDecoder().decode([String: String].self, from: require(request.httpBody))
}

private func verify(_ fields: [String: String], point: Data, expectedMessage: String) throws {
    let signatureText = try require(fields["signature"])
    let signatureBytes = try require(Base64URL.decode(signatureText))
    let key = try P256.Signing.PublicKey(x963Representation: point)
    let signature = try P256.Signing.ECDSASignature(derRepresentation: signatureBytes)
    try check(!signatureText.contains("="))
    try check(key.isValidSignature(signature, for: Data(expectedMessage.utf8)))
    try check(!key.isValidSignature(signature, for: Data((expectedMessage + "\n").utf8)))
}

private actor StubHTTP: AuthHTTPClient {
    typealias Reply = @Sendable (URLRequest, AuthEndpoint?) throws -> AuthHTTPResponse

    private var steps: [Step] = []
    private struct Step {
        let method: String
        let path: String
        let reply: Reply
    }

    func enqueue(_ method: String, _ path: String, reply: @escaping Reply) {
        steps.append(Step(method: method, path: path, reply: reply))
    }

    func enqueue(_ method: String, _ path: String, _ answer: AuthHTTPResponse) {
        enqueue(method, path) { _, _ in answer }
    }

    func send(
        _ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int
    ) async throws -> AuthHTTPResponse {
        guard !steps.isEmpty else { throw TestFailure(description: "Unexpected HTTP request") }
        let step = steps.removeFirst()
        try check(request.httpMethod == step.method && request.url?.path == step.path, "Wrong HTTP route")
        try check(maxResponseBytes == (step.path == "/api/mesh" ? 512 * 1_024 : 8 * 1_024))
        try check(!request.httpShouldHandleCookies)
        return try step.reply(request, endpoint)
    }

    func checkFinished() throws { try check(steps.isEmpty, "Unused stub replies") }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = epoch
    var date: Date { lock.withLock { Date(timeIntervalSince1970: TimeInterval(seconds)) } }

    func advance(_ by: UInt64) { lock.withLock { seconds += by } }
}

private struct Fixture {
    let http = StubHTTP()
    let keys = InMemoryDeviceKeyStore()
    let sessions = InMemorySessionStore()
    let clock = Clock()
    let manager: SessionManager

    init() throws {
        manager = try SessionManager(http: http, keyStore: keys, sessionStore: sessions, now: { [clock] in clock.date })
    }

    var deviceID: String {
        get throws { try DeviceIdentity.id(for: require(keys.publicKey())) }
    }

    func enqueuePairing(expires: UInt64 = epoch + 3_600, onPort: UInt16? = nil) async {
        let authority = onPort.map { "mail.example:\($0)" } ?? "mail.example"
        await http.enqueue("POST", "/auth/connect/\(code)") { [keys] request, endpoint in
            let fields = try fields(request)
            let point = try require(keys.publicKey())
            try check(endpoint == nil)
            try check(Set(fields.keys) == ["device", "key", "signature"])
            try check(fields["device"] == "Inbox phone")
            try check(fields["key"] == Base64URL.encode(point))
            try check(request.value(forHTTPHeaderField: "Host") == authority)
            // upstream/crates/inbox-mesh/src/identity.rs: pairing_proof
            try verify(fields, point: point, expectedMessage: "inbox-device-pair-v1\n\(serverID)\n\(code)\n\(authority)")
            return try session(DeviceIdentity.id(for: point), expires: expires)
        }
        await http.enqueue("GET", "/api/info", response(#"{"protocol":1}"#))
        await http.enqueue("GET", "/api/mesh") { [keys] request, _ in
            try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(pairingToken)")
            return try response(meshJSON(device: DeviceIdentity.id(for: require(keys.publicKey()))))
        }
    }

    func pair(expires: UInt64 = epoch + 3_600) async throws {
        await enqueuePairing(expires: expires)
        let link = try PairingLink("https://mail.example/auth/connect/\(code)", serverID: serverID)
        try await manager.pair(with: link, deviceName: "Inbox phone")
    }

    func enqueueKeySession(
        nonce: String = nonceText, server: String = serverID, authority: String = "mail.example",
        token: String = signedToken, expires: UInt64 = epoch + 7_200, error: AuthHTTPResponse? = nil
    ) async {
        await http.enqueue("POST", "/auth/key/challenge") { [keys] request, endpoint in
            let id = try DeviceIdentity.id(for: require(keys.publicKey()))
            try check(endpoint?.serverID == server)
            try check(request.value(forHTTPHeaderField: "Authorization") == nil)
            try check(try fields(request) == ["device": id])
            return challenge(nonce: nonce, server: server)
        }
        await http.enqueue("POST", "/auth/key/session") { [keys] request, _ in
            let point = try require(keys.publicKey())
            let fields = try fields(request)
            let id = try DeviceIdentity.id(for: point)
            try check(Set(fields.keys) == ["device", "nonce", "signature"])
            try check(fields["device"] == id && fields["nonce"] == nonceText)
            try check(request.value(forHTTPHeaderField: "Host") == authority)
            // upstream/crates/inbox-mesh/src/identity.rs: device_proof
            try verify(fields, point: point, expectedMessage: "inbox-device-session-v1\n\(server)\n\(nonceText)\n\(authority)")
            return error ?? session(id, token: token, expires: expires)
        }
    }
}

#if canImport(Testing)
@Test
#endif
func pairingLinkValidation() async throws {
    let link = try PairingLink("https://MAIL.Example:443/auth/connect/\(code)")
    try check(link.baseURL.absoluteString == "https://mail.example")
    try check(!String(reflecting: link).contains(code))
    let invalid = [
        "http://mail.example/auth/connect/\(code)",
        "https://localhost/auth/connect/\(code)",
        "https://sub.localhost/auth/connect/\(code)",
        "https://[::1]/auth/connect/\(code)",
        "https://mail.example:65536/auth/connect/\(code)",
        "https://mail.example:18446744073709551616/auth/connect/\(code)",
        "https://mail.example:/auth/connect/\(code)",
        "https://mail.example:0/auth/connect/\(code)",
        "https://alice@evil.example/auth/connect/\(code)",
        "https://mail.example\\@evil.example/auth/connect/\(code)",
        "https://%6dail.example/auth/connect/\(code)",
        "https://mail.example/auth/connect/\(code)?x=1",
        "https://mail.example/auth/connect/\(code)?%ff",
        "https://mail.example/auth/connect/\(code)#x",
        "https://mail.example/auth/connect/\(code)/",
        "https://mail.example/auth/connect/\(code)=",
        "https://mail.example/auth/connect/%41BCDEFGHIJKLMNOPQRSTUA",
        "https://mail.example/auth/connect/too-short",
        "https://mail.example/foo/../auth/connect/\(code)",
        "https://mail.example/auth/connect/\(code)\n"
    ]
    for text in invalid {
        do {
            _ = try PairingLink(text)
            throw TestFailure(description: "Accepted invalid pairing link")
        } catch AuthError.invalidPairingLink {
        }
    }
    let loopback = "http://127.0.0.1:49732/auth/connect/\(code)"
    #if DEBUG
    try check(try PairingLink(loopback).baseURL.absoluteString == "http://127.0.0.1:49732")
    #else
    try await expectError(.invalidPairingLink) { try PairingLink(loopback) }
    #endif
}

#if canImport(Testing)
@Test
#endif
func base64URLAndDeviceID() throws {
    try check(Base64URL.encode(Data([0xfb, 0xff])) == "-_8")
    try check(Base64URL.decode("-_8") == Data([0xfb, 0xff]))
    try check(Base64URL.decode("-_8=") == Data([0xfb, 0xff]))
    try check(Base64URL.decode("Zg==") == Data([102]))
    for invalid in ["-_8==", "+/8=", "-_9", "Zg=", "Zg==\n", "Z", "===="] {
        try check(Base64URL.decode(invalid) == nil)
    }
    let point = try require(Base64URL.decode(generatorText))
    // upstream/crates/inbox-mesh/src/list.rs: device_id hashes the uncompressed point, including 04.
    try check(try DeviceIdentity.id(for: point) == "698bea63dc44a344")
}

#if canImport(Testing)
@Test
#endif
func signedMessageBytes() throws {
    // upstream/crates/inbox-mesh/src/identity.rs: pairing_proof, device_proof, key_claim_proof
    try check(Proof.pairing(serverID: serverID, code: code, host: "100.90.7.1:49741") ==
              Data("inbox-device-pair-v1\ns_0011223344556677\nABCDEFGHIJKLMNOPQRSTUA\n100.90.7.1:49741".utf8))
    try check(Proof.session(serverID: serverID, nonce: Data(repeating: 0x5a, count: 32), host: "100.90.7.1:49741") ==
              Data("inbox-device-session-v1\ns_0011223344556677\nWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlpaWlo\n100.90.7.1:49741".utf8))
    try check(Proof.claim(serverID: serverID, deviceID: oldDeviceID, host: "mail.example") ==
              Data("inbox-device-key-v1\ns_0011223344556677\nd22997ff8f241b8c\nmail.example".utf8))
}

#if canImport(Testing)
@Test
#endif
func signedPairingAndState() async throws {
    let f = try Fixture()
    var states = await f.manager.states().makeAsyncIterator()
    try check(await states.next() == .signedOut)
    await f.enqueuePairing(onPort: 4443)
    let link = try PairingLink("https://MAIL.Example:4443/auth/connect/\(code)", serverID: serverID)
    try await f.manager.pair(with: link, deviceName: "Inbox phone")
    try await expectError(.pairingCodeUnavailable) { try link.consumeCode { _ in true } }
    try check(try await f.manager.token() == pairingToken)
    try check(await states.next() == .signedIn(
        baseURL: link.baseURL, expiresAt: Date(timeIntervalSince1970: TimeInterval(epoch + 3_600))
    ))
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func bootstrapClaimsKeyWithoutServerID() async throws {
    let f = try Fixture()
    await f.http.enqueue("POST", "/auth/connect/\(code)") { request, _ in
        try check(try fields(request) == ["device": "Inbox phone"])
        return session(oldDeviceID)
    }
    await f.http.enqueue("GET", "/api/info", response(#"{"protocol":1}"#))
    await f.http.enqueue("GET", "/api/mesh", response(meshJSON()))
    await f.http.enqueue("POST", "/api/devices/key") { request, endpoint in
        let sent = try fields(request)
        let point = try require(Base64URL.decode(require(sent["key"])))
        try check(try Set(fields(request).keys) == ["key", "signature"])
        try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(pairingToken)")
        try check(endpoint == nil)
        try verify(sent, point: point, expectedMessage: "inbox-device-key-v1\n\(serverID)\n\(oldDeviceID)\nmail.example")
        return try session(DeviceIdentity.id(for: point), token: "claimed")
    }
    let link = try PairingLink("https://mail.example/auth/connect/\(code)")
    try await f.manager.pair(with: link, deviceName: "Inbox phone")
    try check(try await f.manager.token() == "claimed")
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func restoresSessionAndRenewsNearExpiry() async throws {
    let f = try Fixture()
    try await f.pair(expires: epoch + 120)
    let restored = try SessionManager(http: f.http, keyStore: f.keys, sessionStore: f.sessions, now: { f.clock.date })
    try check(try await restored.token() == pairingToken)
    f.clock.advance(65)
    await f.enqueueKeySession(nonce: nonceText + "=")
    async let first = restored.token()
    async let second = restored.token()
    let tokens = try await [first, second]
    try check(tokens == [signedToken, signedToken])
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func unauthorizedRenewsOnce() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.enqueueKeySession()
    try check(try await f.manager.token(afterUnauthorized: pairingToken) == signedToken)
    try check(try await f.manager.token(afterUnauthorized: pairingToken) == signedToken)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func meshRetriesAfterUnauthorized() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.http.enqueue("GET", "/api/mesh", AuthHTTPResponse(status: 401))
    await f.enqueueKeySession()
    await f.http.enqueue("GET", "/api/mesh") { request, _ in
        try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(signedToken)")
        return response(meshJSON())
    }
    try check(try await f.manager.mesh().answeringServerID == serverID)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func spentPairingCodeIsTerminal() async throws {
    let f = try Fixture()
    let link = try PairingLink("https://mail.example/auth/connect/\(code)")
    await f.http.enqueue("POST", "/auth/connect/\(code)", AuthHTTPResponse(status: 410))
    try await expectError(.pairingCodeUnavailable) { try await f.manager.pair(with: link, deviceName: "phone") }
    try await expectError(.pairingCodeUnavailable) { try await f.manager.pair(with: link, deviceName: "phone") }
    try check(f.keys.publicKey() == nil)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func unknownOrRemovedDeviceRequiresPairing() async throws {
    let f = try Fixture()
    try await f.pair()
    let firstID = try f.deviceID
    await f.http.enqueue("POST", "/auth/key/challenge", response(#"{"error":"unauthorized"}"#, status: 401))
    try await expectError(.unknownOrRemovedDevice) { try await f.manager.token(afterUnauthorized: pairingToken) }
    try check(await f.manager.state == .failed(.unknownOrRemovedDevice))
    try await f.pair()
    try check(try f.deviceID != firstID)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func staleListIsTyped() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.enqueueKeySession(error: response(#"{"error":"stale_list"}"#, status: 409))
    try await expectError(.staleList) { try await f.manager.token(afterUnauthorized: pairingToken) }
    try check(await f.manager.state == .failed(.staleList))
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func repeatedNonceRejectionIsTyped() async throws {
    let f = try Fixture()
    try await f.pair()
    let unauthorized = response(#"{"error":"unauthorized"}"#, status: 401)
    await f.enqueueKeySession(error: unauthorized)
    await f.enqueueKeySession(error: unauthorized)
    try await expectError(.keySessionRejected) { try await f.manager.token(afterUnauthorized: pairingToken) }
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func freshChallengeRecoversFromNonceRejection() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.enqueueKeySession(error: AuthHTTPResponse(status: 401))
    let fresh = Data(repeating: 0x6b, count: 32)
    let freshText = Base64URL.encode(fresh)
    await f.http.enqueue("POST", "/auth/key/challenge", challenge(nonce: freshText))
    await f.http.enqueue("POST", "/auth/key/session") { request, _ in
        let fields = try fields(request)
        try check(fields["nonce"] == freshText)
        return try session(require(fields["device"]), token: signedToken)
    }
    try check(try await f.manager.token(afterUnauthorized: pairingToken) == signedToken)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func rateLimitIsTyped() async throws {
    let f = try Fixture()
    await f.http.enqueue("POST", "/auth/connect/\(code)", session(oldDeviceID))
    await f.http.enqueue("GET", "/api/info", response(#"{"protocol":1}"#))
    await f.http.enqueue("GET", "/api/mesh", response(meshJSON()))
    await f.http.enqueue("POST", "/api/devices/key", response(#"{"error":"many"}"#, status: 429))
    await f.http.enqueue("DELETE", "/api/devices/\(oldDeviceID)", AuthHTTPResponse(status: 204))
    let link = try PairingLink("https://mail.example/auth/connect/\(code)")
    try await expectError(.rateLimited) { try await f.manager.pair(with: link, deviceName: "phone") }
    try check(await f.manager.state == .failed(.rateLimited))
    try check(f.sessions.read() == nil && f.keys.publicKey() == nil)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func signOutRevokesEverywhereAndClearsStorage() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.http.enqueue("DELETE", "/api/devices/\(try f.deviceID)") { request, _ in
        try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(pairingToken)")
        return AuthHTTPResponse(status: 204)
    }
    try await f.manager.signOut()
    try check(await f.manager.state == .signedOutEverywhere)
    try check(await f.manager.baseURL == nil && f.sessions.read() == nil && f.keys.publicKey() == nil)
    try await expectError(.signedOutEverywhere) { try await f.manager.token() }
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func unconfirmedSignOutStillClearsLocalSession() async throws {
    let f = try Fixture()
    try await f.pair()
    await f.http.enqueue("DELETE", "/api/devices/\(try f.deviceID)", AuthHTTPResponse(status: 503))
    try await expectError(.remoteSignOutUnconfirmed) { try await f.manager.signOut() }
    try check(await f.manager.baseURL == nil && f.sessions.read() == nil && f.keys.publicKey() == nil)
    try await f.http.checkFinished()
}

private struct FailingSessionStore: SessionStore {
    let backing: InMemorySessionStore

    func read() -> Data? { backing.read() }
    func write(_ data: Data?) throws { throw AuthError.secureStorageFailure }
}

#if canImport(Testing)
@Test
#endif
func signOutDiscardsInMemoryTokenEvenIfStorageFails() async throws {
    let f = try Fixture()
    try await f.pair()
    let manager = try SessionManager(
        http: f.http, keyStore: f.keys, sessionStore: FailingSessionStore(backing: f.sessions),
        now: { f.clock.date }
    )
    await f.http.enqueue("DELETE", "/api/devices/\(try f.deviceID)", AuthHTTPResponse(status: 503))
    try await expectError(.secureStorageFailure) { try await manager.signOut() }
    try check(await manager.state == .failed(.secureStorageFailure))
    try await expectError(.notSignedIn) { try await manager.token() }
    try check(f.keys.publicKey() == nil)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func oversizedAndMalformedResponsesAreRejected() async throws {
    let f = try Fixture()
    try await f.pair()
    let oversized = Data(repeating: 0, count: 8_193)
    await f.http.enqueue("POST", "/auth/key/challenge", AuthHTTPResponse(status: 200, body: oversized))
    try await expectError(.responseTooLarge) { try await f.manager.token(afterUnauthorized: pairingToken) }
    await f.http.enqueue("POST", "/auth/key/challenge", challenge(server: "s_deadbeefdeadbeef"))
    try await expectError(.invalidResponse) { try await f.manager.token() }
    try await f.http.checkFinished()
}

private func orderedMesh() throws -> AuthMesh {
    let servers = """
        [
          {"id":"\(serverID)","key":"","state":"here","protocol":1,
           "addresses":[{"url":"wss://mail.example","trust":"web"}]},
          {"id":"s_698bea63dc44a344","key":"\(generatorText)","state":"unreachable","protocol":1,
           "addresses":[{"url":"wss://100.90.7.1:49741","trust":"key"},
                        {"url":"wss://next.example","trust":"web"},
                        {"url":"ws://public.example","trust":"local"},
                        {"url":"ws://public.example","trust":"web"},
                        {"url":"wss://bad.example","trust":"future"}]},
          {"id":"s_0000000000000000","key":"\(generatorText)","state":"connected","protocol":1,
           "addresses":[{"url":"wss://wrong.example","trust":"key"}]},
          {"id":"s_aaaaaaaaaaaaaaaa","key":"","state":"removed","protocol":1,
           "addresses":[{"url":"wss://removed.example","trust":"web"}]},
          {"id":"s_bbbbbbbbbbbbbbbb","key":"","state":"connected","protocol":2,
           "addresses":[{"url":"wss://upgrade.example","trust":"web"}]}
        ]
        """
    return try JSONDecoder().decode(AuthMesh.self, from: Data(meshJSON(servers: servers).utf8))
}

#if canImport(Testing)
@Test
#endif
func endpointOrderingAndPinning() throws {
    let mesh = try orderedMesh()
    let endpoints = EndpointSelector.candidates(in: mesh, preferredServerID: "s_698bea63dc44a344")
    try check(endpoints.map { $0.baseURL.absoluteString } ==
              ["https://100.90.7.1:49741", "https://next.example", "https://mail.example"])
    try check(EndpointSelector.candidates(in: mesh).first?.serverID == serverID)
    try check(endpoints.map(\.trust) == [.key, .web, .web])
    let pin = try require(endpoints[0].pin)
    var different = pin
    different[64] ^= 1
    try check(TLSPinDecision.evaluate(trust: .key, expectedKey: pin, leafKey: pin) == .acceptPinnedKey)
    try check(TLSPinDecision.evaluate(trust: .key, expectedKey: pin, leafKey: different) == .reject)
    try check(TLSPinDecision.evaluate(trust: .key, expectedKey: pin, leafKey: Data()) == .reject)
    try check(TLSPinDecision.evaluate(trust: .key, expectedKey: pin, leafKey: nil) == .reject)
    try check(TLSPinDecision.evaluate(trust: .web, expectedKey: pin, leafKey: pin) == .useSystemTrust)
    try check(TLSPinDecision.evaluate(trust: .web, expectedKey: pin, leafKey: different) == .useSystemTrust)
}

#if canImport(Testing)
@Test
#endif
func endpointSelectionFallsThroughWithoutSendingOldToken() async throws {
    let f = try Fixture()
    try await f.pair()
    let oldEndpoint = try require(await f.manager.endpoint)
    await f.http.enqueue("POST", "/auth/key/challenge") { request, endpoint in
        try check(endpoint?.trust == .key)
        try check(request.value(forHTTPHeaderField: "Authorization") == nil)
        throw AuthError.networkFailure
    }
    await f.enqueueKeySession(server: "s_698bea63dc44a344", authority: "next.example")
    let next = try await f.manager.selectEndpoint(from: orderedMesh(), preferredServerID: "s_698bea63dc44a344")
    try check(next.baseURL.absoluteString == "https://next.example")
    try check(try await f.manager.token(for: next) == signedToken)
    try await expectError(.noUsableEndpoint) { try await f.manager.token(for: oldEndpoint) }
    try await f.http.checkFinished()
}

// A short key session on a standby Mac (its push registration), leaving the session in use alone.

private let standbyID = "s_698bea63dc44a344"

#if canImport(Testing)
@Test
#endif
func temporarySessionSignsInElsewhereWithoutTouchingTheSessionInUse() async throws {
    let f = try Fixture()
    try await f.pair()
    let endpoint = try require(await f.manager.endpoint)
    let state = await f.manager.state
    let saved = try f.sessions.read()
    let standby = try require(AuthEndpoint(url: "wss://next.example", trust: .web, serverID: standbyID, pin: nil))
    await f.enqueueKeySession(server: standbyID, authority: "next.example", token: "standby.session")

    let signedIn = try await f.manager.temporarySession(racing: [standby], stagger: .milliseconds(10), within: .seconds(2))
    try check(signedIn.endpoint == standby && signedIn.token == "standby.session")
    // Nothing of the Mac in use changed: endpoint, state, what's saved, the bearer it hands out.
    try check(await f.manager.endpoint == endpoint)
    try check(await f.manager.state == state)
    try check(try f.sessions.read() == saved)
    try check(try await f.manager.token(for: endpoint) == pairingToken)
    // The standby's bearer is never handed to a client for it through the manager.
    try await expectError(.noUsableEndpoint) { try await f.manager.token(for: standby) }
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func temporarySessionFailsCleanlyWhenNoAddressAnswers() async throws {
    let f = try Fixture()
    try await f.pair()
    let endpoint = try require(await f.manager.endpoint)
    let state = await f.manager.state
    let saved = try f.sessions.read()
    let standby = try require(AuthEndpoint(url: "wss://next.example", trust: .web, serverID: standbyID, pin: nil))
    await f.http.enqueue("POST", "/auth/key/challenge") { request, endpoint in
        try check(request.value(forHTTPHeaderField: "Authorization") == nil, "the bearer in use went to the standby")
        try check(endpoint?.serverID == standbyID)
        throw AuthError.networkFailure
    }
    try await expectError(.networkFailure) {
        try await f.manager.temporarySession(racing: [standby], stagger: .milliseconds(10), within: .seconds(2))
    }
    // Refused there (a removed key): also just an error, and the session in use is still fine.
    await f.enqueueKeySession(server: standbyID, authority: "next.example", error: response("", status: 401))
    await f.enqueueKeySession(server: standbyID, authority: "next.example", error: response("", status: 401))
    try await expectError(.keySessionRejected) {
        try await f.manager.temporarySession(racing: [standby], stagger: .milliseconds(10), within: .seconds(2))
    }
    try await expectError(.noUsableEndpoint) { try await f.manager.temporarySession(racing: []) }
    try check(await f.manager.endpoint == endpoint)
    try check(await f.manager.state == state)
    try check(try f.sessions.read() == saved)
    try check(try await f.manager.token() == pairingToken)
    try await f.http.checkFinished()
}

#if canImport(Testing)
@Test
#endif
func temporarySessionNeedsAPairing() async throws {
    let f = try Fixture()
    let standby = try require(AuthEndpoint(url: "wss://next.example", trust: .web, serverID: standbyID, pin: nil))
    try await expectError(.notSignedIn) { try await f.manager.temporarySession(racing: [standby]) }
    try check(await f.manager.state == .signedOut)
    try await f.http.checkFinished()
}
