import CryptoKit
import Foundation
import Testing
@testable import InboxAuth

// The roster of the person's Macs, and signing in to another of them with this device's key.

private struct Failure: Error, CustomStringConvertible { let description: String }

private func need<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw Failure(description: "missing value at line \(line)") }
    return value
}

/// A Mac's key and the id made from it.
private struct MacKey {
    let text: String
    let id: String

    init() {
        let point = P256.Signing.PrivateKey().publicKey.x963Representation
        text = Base64URL.encode(point)
        id = "s_" + (try! DeviceIdentity.id(for: point))
    }
}

private let mini = MacKey()
private let air = MacKey()
private let nonce = Base64URL.encode(Data(repeating: 9, count: 32))

private func reply(_ body: String, _ status: Int = 200) -> AuthHTTPResponse {
    AuthHTTPResponse(status: status, body: Data(body.utf8))
}

private func session(_ device: String, token: String) -> AuthHTTPResponse {
    let expires = UInt64(Date().timeIntervalSince1970) + 3_600
    return reply(#"{"token":"\#(token)","expires":\#(expires),"device":{"id":"\#(device)","kind":"token"}}"#)
}

/// Answers by host and route; records what was asked.
private actor Macs: AuthHTTPClient {
    typealias Route = @Sendable (_ host: String, _ method: String, _ path: String, _ request: URLRequest) async throws -> AuthHTTPResponse
    private var route: Route
    private(set) var log: [String] = []
    private(set) var requests: [URLRequest] = []

    init(_ route: @escaping Route) { self.route = route }
    func answer(_ route: @escaping Route) { self.route = route }

    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse {
        let host = request.url?.host ?? ""
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        log.append("\(method) \(host)\(path.hasPrefix("/auth/connect/") ? "/auth/connect/…" : path)")
        requests.append(request)
        return try await route(host, method, path, request)
    }
}

private func body(_ request: URLRequest) throws -> [String: String] {
    try JSONDecoder().decode([String: String].self, from: need(request.httpBody))
}

/// Pairs (an upstream link, so the key is claimed with \`POST /api/devices/key\`) with the Mac mini at
/// https://mini.example, then answers key sign-ins on any Mac by \`signIns\`.
private func paired(keys: InMemoryDeviceKeyStore = InMemoryDeviceKeyStore(), sessions: InMemorySessionStore = InMemorySessionStore(),
                    signIns: @escaping Macs.Route) async throws -> (SessionManager, Macs) {
    let macs = Macs { host, method, path, request in
        guard host == "mini.example" else { return try await signIns(host, method, path, request) }
        switch (method, path) {
        case ("POST", let p) where p.hasPrefix("/auth/connect/"): return session("d22997ff8f241b8c", token: "bootstrap")
        case ("GET", "/api/info"): return reply(#"{"protocol":1}"#)
        case ("GET", "/api/mesh"): return reply(#"{"self":"\#(mini.id)","devices":[],"servers":[]}"#)
        case ("POST", "/api/devices/key"):
            let point = try need(Base64URL.decode(try body(request)["key"] ?? ""))
            return session(try DeviceIdentity.id(for: point), token: "claimed")
        default: return try await signIns(host, method, path, request)
        }
    }
    let manager = try SessionManager(http: macs, keyStore: keys, sessionStore: sessions)
    try await manager.pair(with: PairingLink("https://mini.example/auth/connect/ABCDEFGHIJKLMNOPQRSTUA"), deviceName: "iPhone")
    return (manager, macs)
}

private func meshView(_ json: String) throws -> AuthMesh {
    try JSONDecoder().decode(AuthMesh.self, from: Data(json.utf8))
}

/// The mini and the Air, as a Mac says them.
private func twoMacs(teller: String = mini.id, device: String, deviceKey: String? = "KEY", removed: String = "null",
                     airState: String = "connected", miniState: String = "here", airBehind: Int = 0, airCopying: String = "null",
                     extra: String = "") -> String {
    let key = deviceKey.map { "\"\($0)\"" } ?? "null"
    return """
    {"mesh":"m_9f2c41d07a6b3e55","revision":14,"self":"\(teller)",
     "servers":[
      {"id":"\(mini.id)","name":"Mac mini","kind":"desktop","key":"\(mini.text)","protocol":1,"state":"\(miniState)",
       "addresses":[{"via":"loopback","url":"ws://127.0.0.1:49731","trust":"local"},
                    {"via":"tailnet","url":"wss://100.90.7.1:49741","trust":"key"},
                    {"via":"tunnel","url":"wss://mini.example","trust":"web"}]},
      {"id":"\(air.id)","name":"MacBook Air","kind":"portable","key":"\(air.text)","protocol":1,"state":"\(airState)",
       "addresses":[{"via":"tailnet","url":"wss://100.90.7.2:49741","trust":"key"},
                    {"via":"tunnel","url":"wss://air.example","trust":"web"}]}\(extra)],
     "accounts":[{"id":"work","kind":"imap","address":"me@example.com","lead":"\(mini.id)","term":7,
                  "servers":[{"server":"\(mini.id)","role":"lead","signed_in":true,"seq":88213,"behind_ms":0,"copying":null},
                             {"server":"\(air.id)","role":"follow","signed_in":true,"seq":88210,"behind_ms":\(airBehind),"copying":\(airCopying)}]}],
     "devices":[{"id":"\(device)","name":"iPhone","key":\(key),"added_by":"\(mini.id)","added_ms":1,"removed_ms":\(removed)}]}
    """
}

private let device = "026c10fd93a074cd"

// MARK: The roster

@Test func aRosterIsTakenOnlyFromAMacAlreadyTrusted() throws {
    // A Mac this iPhone never paired with, and that no trusted Mac named, adds nothing.
    let stranger = MacKey()
    #expect(MacRoster.taking(try meshView(twoMacs(teller: stranger.id, device: device)), toldBy: stranger.id,
                             deviceID: device, over: nil, paired: mini.id) == nil)
    // A view that claims to be from another Mac than the one asked.
    #expect(MacRoster.taking(try meshView(twoMacs(teller: air.id, device: device)), toldBy: mini.id,
                             deviceID: device, over: nil, paired: mini.id) == nil)

    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    #expect(roster.servers.map(\.id) == [mini.id, air.id])
    #expect(roster.name(of: air.id) == "MacBook Air")
    #expect(roster.keyListed)
    // Loopback is no use to a phone.
    #expect(roster.server(mini.id)?.addresses.map(\.url) == ["wss://100.90.7.1:49741", "wss://mini.example"])
    #expect(roster.paired == mini.id && roster.mesh == "m_9f2c41d07a6b3e55")

    // Once the Air is in the roster, what it says is taken too; a stranger still isn't.
    #expect(MacRoster.taking(try meshView(twoMacs(teller: air.id, device: device)), toldBy: air.id,
                             deviceID: device, over: roster, paired: mini.id) != nil)
    #expect(MacRoster.taking(try meshView(twoMacs(teller: stranger.id, device: device)), toldBy: stranger.id,
                             deviceID: device, over: roster, paired: mini.id) == nil)
}

@Test func aMacWhoseIDIsntItsKeyOrThatWasRemovedIsDropped() throws {
    let forged = #",{"id":"s_0000000000000000","name":"Forged","key":"\#(air.text)","protocol":1,"state":"connected","addresses":[{"url":"wss://evil.example","trust":"web"}]}"#
    let removed = MacKey()
    let gone = #",{"id":"\#(removed.id)","name":"Old","key":"\#(removed.text)","protocol":1,"state":"removed","addresses":[{"url":"wss://old.example","trust":"web"}]}"#
    let newer = MacKey()
    let future = #",{"id":"\#(newer.id)","name":"New","key":"\#(newer.text)","protocol":2,"state":"connected","addresses":[{"url":"wss://new.example","trust":"web"}]}"#
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: device, extra: forged + gone + future)),
                                           toldBy: mini.id, deviceID: device, over: nil, paired: mini.id))
    #expect(roster.servers.map(\.id) == [mini.id, air.id])

    // The Air removed later: the next list drops it, and what was learned of it.
    var kept = roster
    kept.worked(try need(kept.endpoints(for: air.id).last))
    #expect(kept.good[air.id] == "https://air.example")
    let airGone = #"{"self":"\#(mini.id)","servers":[{"id":"\#(mini.id)","name":"Mac mini","key":"\#(mini.text)","protocol":1,"state":"here","addresses":[]},{"id":"\#(air.id)","name":"MacBook Air","key":"\#(air.text)","protocol":1,"state":"removed","addresses":[]}],"devices":[{"id":"\#(device)","key":"K","removed_ms":null}]}"#
    let after = try need(MacRoster.taking(try meshView(airGone), toldBy: mini.id, deviceID: device, over: kept, paired: mini.id))
    #expect(after.servers.map(\.id) == [mini.id])
    #expect(after.good[air.id] == nil)
    #expect(after.failoverOrder(from: mini.id).isEmpty)
}

@Test func theKeyCountsAsListedOnlyWhenTheMacsHaveItAndHaventRemovedIt() throws {
    func listed(_ json: String) throws -> Bool {
        try need(MacRoster.taking(try meshView(json), toldBy: mini.id, deviceID: device, over: nil, paired: mini.id)).keyListed
    }
    #expect(try listed(twoMacs(device: device)))
    #expect(try !listed(twoMacs(device: device, deviceKey: nil)))
    #expect(try !listed(twoMacs(device: device, removed: "1795000000000")))
    #expect(try !listed(twoMacs(device: "ffffffffffffffff")))
}

@Test func theRosterIsKeptAndForgotten() throws {
    let store = InMemorySessionStore()
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    try MacRosterStore(store).save(roster)
    #expect(MacRosterStore(store).load() == roster)
    try MacRosterStore(store).save(nil)
    #expect(store.read() == nil)
    #expect(MacRosterStore(store).load() == nil)
}

@Test func whichMacAndInWhatOrder() throws {
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    // The mini leads the account: it's where this iPhone belongs.
    #expect(roster.preferred == mini.id)
    #expect(roster.failoverOrder(from: mini.id) == [air.id])
    #expect(roster.returnTarget(from: mini.id) == nil)

    // On the Air, the Air says the mini answers and leads: back to it.
    let fromAir = try need(MacRoster.taking(try meshView(twoMacs(teller: air.id, device: device, airState: "here", miniState: "connected")),
                                            toldBy: air.id, deviceID: device, over: roster, paired: mini.id))
    #expect(fromAir.returnTarget(from: air.id) == mini.id)
    // Not while the Air says it doesn't answer.
    let miniDown = try need(MacRoster.taking(try meshView(twoMacs(teller: air.id, device: device, airState: "here", miniState: "unreachable")),
                                             toldBy: air.id, deviceID: device, over: roster, paired: mini.id))
    #expect(miniDown.returnTarget(from: air.id) == nil)

    // A follower behind or still copying isn't in step: tried last on failover, never gone to by choice.
    let behind = try need(MacRoster.taking(try meshView(twoMacs(device: device, airBehind: 60_000)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    #expect(!behind.whole(air.id) && behind.whole(mini.id))
    let copying = try need(MacRoster.taking(try meshView(twoMacs(device: device, airCopying: #"{"done":1,"of":9}"#)), toldBy: mini.id,
                                            deviceID: device, over: nil, paired: mini.id))
    #expect(!copying.whole(air.id))
    #expect(copying.failoverOrder(from: mini.id) == [air.id])
}

@Test func aRosterKeptBeforeMacsCouldBePickedReadsAsAutomatic() throws {
    let legacy = #"{"mesh":"m_1","paired":"\#(mini.id)","servers":[],"accounts":[],"good":{},"keyListed":true}"#
    let roster = try JSONDecoder().decode(MacRoster.self, from: Data(legacy.utf8))
    #expect(roster.chosen == nil && roster.paired == mini.id && roster.keyListed)
    // And one saved with a pick keeps it.
    var picked = roster
    picked.chosen = air.id
    let store = InMemorySessionStore()
    try MacRosterStore(store).save(picked)
    #expect(MacRosterStore(store).load()?.chosen == air.id)
}

@Test func aPickedMacIsPreferredWhileItStaysInTheMesh() throws {
    var roster = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    #expect(roster.chosen == nil && roster.preferred == mini.id && roster.automaticPreferred == mini.id)
    roster.chosen = air.id
    #expect(roster.preferred == air.id && roster.automaticPreferred == mini.id)
    // On the mini, the Air (answering, in step) is where to go back to.
    #expect(roster.returnTarget(from: mini.id) == air.id)
    #expect(roster.returnTarget(from: air.id) == nil)

    // A newer list keeps the pick.
    let again = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                          deviceID: device, over: roster, paired: mini.id))
    #expect(again.chosen == air.id && again.preferred == air.id)

    // The Air removed from the mesh: the pick goes with it.
    let airGone = #"{"self":"\#(mini.id)","servers":[{"id":"\#(mini.id)","name":"Mac mini","key":"\#(mini.text)","protocol":1,"state":"here","addresses":[]},{"id":"\#(air.id)","name":"MacBook Air","key":"\#(air.text)","protocol":1,"state":"removed","addresses":[]}],"devices":[{"id":"\#(device)","key":"K","removed_ms":null}]}"#
    let after = try need(MacRoster.taking(try meshView(airGone), toldBy: mini.id, deviceID: device, over: again, paired: mini.id))
    #expect(after.chosen == nil && after.preferred == mini.id)

    // A pick of a Mac not in the roster is passed over.
    var stray = roster
    stray.chosen = "s_0000000000000000"
    #expect(stray.preferred == mini.id)
}

@Test func theWaysToAMacPutTheLastThatWorkedFirstAndPinItsKey() throws {
    var roster = try need(MacRoster.taking(try meshView(twoMacs(device: device)), toldBy: mini.id,
                                           deviceID: device, over: nil, paired: mini.id))
    let ways = roster.endpoints(for: air.id)
    #expect(ways.map(\.baseURL.absoluteString) == ["https://100.90.7.2:49741", "https://air.example"])
    #expect(ways.map(\.trust) == [.key, .web])
    #expect(ways[0].pin == Base64URL.decode(air.text) && ways[1].pin == nil)
    roster.worked(ways[1])
    #expect(roster.endpoints(for: air.id).map(\.baseURL.absoluteString) == ["https://air.example", "https://100.90.7.2:49741"])
}

// MARK: Signing in elsewhere

@Test func signingInToTheOtherMacSignsTheExactWordsAndCommitsOnlyThen() async throws {
    let keys = InMemoryDeviceKeyStore()
    let sessions = InMemorySessionStore()
    let (manager, macs) = try await paired(keys: keys, sessions: sessions) { host, method, path, request in
        if host == "100.90.7.2" {
            // Off the tailnet: the direct address never answers.
            try await Task.sleep(for: .seconds(30))
            throw AuthError.networkFailure
        }
        switch (method, path) {
        case ("POST", "/auth/key/challenge"):
            return reply(#"{"nonce":"\#(nonce)","server":"\#(air.id)","expires_in":60}"#)
        case ("POST", "/auth/key/session"):
            return session(try body(request)["device"] ?? "", token: "air.session")
        default: return reply("", 404)
        }
    }
    let old = try need(await manager.endpoint)
    let deviceID = try need(await manager.deviceIdentifier)
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: deviceID)), toldBy: mini.id,
                                           deviceID: deviceID, over: nil, paired: mini.id))
    let clock = ContinuousClock()
    let started = clock.now
    let chosen = try await manager.signIn(racing: roster.endpoints(for: air.id), stagger: .milliseconds(20), within: .seconds(5))
    #expect(clock.now - started < .seconds(3), "the tunnel's address waited on the tailnet's")
    #expect(chosen.baseURL.absoluteString == "https://air.example" && chosen.serverID == air.id)
    #expect(try await manager.token(for: chosen) == "air.session")
    // The mini's token isn't handed to anything bound to the mini anymore, and wasn't sent to the Air.
    await #expect(throws: AuthError.noUsableEndpoint) { try await manager.token(for: old) }
    let sent = await macs.requests.filter { $0.url?.host == "air.example" }
    #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })

    // The words, exactly as api.md says: challenge, then the session's proof.
    let challenge = try need(sent.first { $0.url?.path == "/auth/key/challenge" })
    #expect(try body(challenge) == ["device": deviceID])
    let proof = try need(sent.first { $0.url?.path == "/auth/key/session" })
    let fields = try body(proof)
    #expect(fields["device"] == deviceID && fields["nonce"] == nonce)
    #expect(proof.value(forHTTPHeaderField: "Host") == "air.example")
    let signature = try P256.Signing.ECDSASignature(derRepresentation: need(Base64URL.decode(need(fields["signature"]))))
    let key = try P256.Signing.PublicKey(x963Representation: need(keys.publicKey()))
    #expect(key.isValidSignature(signature, for: Data("inbox-device-session-v1\n\(air.id)\n\(nonce)\nair.example".utf8)))

    // Kept: the next launch is on the Air.
    let relaunched = try SessionManager(http: macs, keyStore: keys, sessionStore: sessions)
    #expect(await relaunched.endpoint == chosen)
}

@Test func aSignInThatFailsEverywhereKeepsTheSessionItHad() async throws {
    let (manager, _) = try await paired { _, _, _, _ in throw AuthError.networkFailure }
    let before = try need(await manager.endpoint)
    let token = try await manager.token()
    let deviceID = try need(await manager.deviceIdentifier)
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: deviceID)), toldBy: mini.id,
                                           deviceID: deviceID, over: nil, paired: mini.id))
    await #expect(throws: AuthError.networkFailure) {
        try await manager.signIn(racing: roster.endpoints(for: air.id), stagger: .milliseconds(5), within: .seconds(2))
    }
    #expect(await manager.endpoint == before)
    #expect(try await manager.token(for: before) == token)
    guard case .signedIn(let url, _) = await manager.state else { throw Failure(description: "not signed in after a failed move") }
    #expect(url == before.baseURL)
}

@Test func aMacWhoseListIsStaleSaysSo() async throws {
    let (manager, _) = try await paired { _, method, path, _ in
        if method == "POST", path == "/auth/key/challenge" { return reply(#"{"error":"stale_list"}"#, 409) }
        throw AuthError.networkFailure
    }
    let before = try need(await manager.endpoint)
    let deviceID = try need(await manager.deviceIdentifier)
    let roster = try need(MacRoster.taking(try meshView(twoMacs(device: deviceID)), toldBy: mini.id,
                                           deviceID: deviceID, over: nil, paired: mini.id))
    await #expect(throws: AuthError.staleList) {
        try await manager.signIn(racing: roster.endpoints(for: air.id), stagger: .milliseconds(5), within: .seconds(2))
    }
    #expect(await manager.endpoint == before)
}

@Test func aMacAnswersWhenAnythingButATunnelErrorComesBack() async throws {
    let (manager, _) = try await paired { host, _, _, _ in
        switch host {
        case "up.example": return reply("", 401)
        case "tunnel.example": return reply("<html>no origin</html>", 502)
        case "slow.example":
            try await Task.sleep(for: .seconds(30))
            return reply("", 200)
        default: throw AuthError.networkFailure
        }
    }
    func way(_ host: String) throws -> AuthEndpoint {
        try need(AuthEndpoint(url: "https://\(host)", trust: .web, serverID: air.id, pin: nil))
    }
    #expect(await manager.answers(at: try way("up.example")))
    #expect(await !manager.answers(at: try way("tunnel.example")))
    #expect(await !manager.answers(at: try way("gone.example")))
    #expect(await !manager.answers(at: try way("slow.example"), within: .milliseconds(100)))
}

@Test func linuxAndWindowsServersAreAcceptedAndRankedAheadOfPortables() throws {
    let linux = MacKey()
    let windows = MacKey()
    let json = """
    {"self":"\(mini.id)","mesh":"m_multi","servers":[
      {"id":"\(mini.id)","key":"\(mini.text)","name":"Mac Mini","kind":"desktop","state":"here","protocol":1,
       "addresses":[{"url":"wss://mini.example","trust":"web","via":"tunnel"}]},
      {"id":"\(air.id)","key":"\(air.text)","name":"MacBook Air","kind":"portable","state":"connected","protocol":1,
       "addresses":[{"url":"wss://air.example","trust":"web","via":"tunnel"}]},
      {"id":"\(linux.id)","key":"\(linux.text)","name":"Ubuntu Linux","kind":"server","state":"connected","protocol":1,
       "addresses":[{"url":"wss://100.64.0.10:49741","trust":"key","via":"tailnet"},
                    {"url":"wss://linux.example","trust":"web","via":"tunnel"}]},
      {"id":"\(windows.id)","key":"\(windows.text)","name":"Windows Box","kind":"windows","state":"connected","protocol":1,
       "addresses":[{"url":"wss://win.example","trust":"web","via":"tunnel"}]}
    ],"accounts":[],"devices":[{"id":"d1","key":"k"}]}
    """
    let roster = try need(MacRoster.taking(try meshView(json), toldBy: mini.id, deviceID: "d1", over: nil, paired: mini.id))
    #expect(roster.servers.count == 4)
    #expect(roster.endpoints(for: linux.id).count == 2)
    #expect(roster.endpoints(for: windows.id).count == 1)
    let order = roster.failoverOrder(from: mini.id)
    // Both Linux ("server") and Windows ("windows") always-on servers rank ahead of portable MacBook Air.
    #expect(order.last == air.id)
    #expect(Set(order.prefix(2)) == Set([linux.id, windows.id]))
}