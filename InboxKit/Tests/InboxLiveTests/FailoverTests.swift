import CryptoKit
import Foundation
import Testing
import InboxAPI
import InboxAuth
import InboxUI
@testable import InboxLive

// Moving between the person's Macs: a Mac mini (the main one) and a MacBook Air (its backup),
// each a FakeMac for the mail and one TwoMacs for signing in. Nothing touches a network.

private struct MacID {
    let key: String
    let id: String
    init() {
        let point = P256.Signing.PrivateKey().publicKey.x963Representation
        key = Base64URL.encode(point)
        id = "s_" + (try! DeviceIdentity.id(for: point))
    }
}

private let miniID = MacID()
private let airID = MacID()

/// Sign-in on both Macs, and what each says of the two (\`GET /api/mesh\`).
private actor TwoMacs: AuthHTTPClient {
    var miniUp = true
    var airUp = true
    /// The Air hasn't compared lists for a day (\`409 stale_list\`).
    var airStale = false
    /// The mini's list says the Air was removed.
    var airRemoved = false
    private(set) var device = ""
    private(set) var log: [String] = []

    func set(miniUp: Bool? = nil, airUp: Bool? = nil, airStale: Bool? = nil, airRemoved: Bool? = nil) {
        if let miniUp { self.miniUp = miniUp }
        if let airUp { self.airUp = airUp }
        if let airStale { self.airStale = airStale }
        if let airRemoved { self.airRemoved = airRemoved }
    }

    func asked(_ host: String) -> [String] { log.filter { $0.contains(" \(host)/") } }

    private func session(_ id: String, token: String) -> AuthHTTPResponse {
        let expires = UInt64(Date().timeIntervalSince1970) + 3_600
        return AuthHTTPResponse(status: 200, body: Data(#"{"token":"\#(token)","expires":\#(expires),"device":{"id":"\#(id)","kind":"token"}}"#.utf8))
    }

    private func mesh(toldBy teller: MacID) -> String {
        let miniState = teller.id == miniID.id ? "here" : (miniUp ? "connected" : "unreachable")
        let airState = airRemoved ? "removed" : teller.id == airID.id ? "here" : (airUp ? "connected" : "unreachable")
        return """
        {"mesh":"m_1","revision":3,"self":"\(teller.id)",
         "servers":[{"id":"\(miniID.id)","name":"Mac mini","kind":"desktop","key":"\(miniID.key)","protocol":1,"state":"\(miniState)",
                     "addresses":[{"via":"tunnel","url":"wss://mini.example","trust":"web"}]},
                    {"id":"\(airID.id)","name":"MacBook Air","kind":"portable","key":"\(airID.key)","protocol":1,"state":"\(airState)",
                     "addresses":[{"via":"tailnet","url":"wss://100.90.7.2:49741","trust":"key"},
                                  {"via":"tunnel","url":"wss://air.example","trust":"web"}]}],
         "accounts":[{"id":"work","lead":"\(miniID.id)","servers":[
            {"server":"\(miniID.id)","role":"lead","behind_ms":0,"copying":null},
            {"server":"\(airID.id)","role":"follow","behind_ms":0,"copying":null}]}],
         "devices":[{"id":"\(device)","key":"KEY","removed_ms":null}]}
        """
    }

    func send(_ request: URLRequest, endpoint: AuthEndpoint?, maxResponseBytes: Int) async throws -> AuthHTTPResponse {
        let host = request.url?.host ?? ""
        let path = request.url?.path ?? ""
        let method = request.httpMethod ?? "GET"
        log.append("\(method) \(host)\(path.hasPrefix("/auth/connect/") ? "/auth/connect/…" : path)")
        let mac: MacID
        switch host {
        case "mini.example":
            guard miniUp else { throw AuthError.networkFailure }
            mac = miniID
        case "air.example":
            guard airUp else { throw AuthError.networkFailure }
            mac = airID
        default:
            // The Air's tailnet address: this phone isn't on the tailnet.
            throw AuthError.networkFailure
        }
        let fields = (try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())) ?? [:]
        switch (method, path) {
        case ("POST", let p) where p.hasPrefix("/auth/connect/"):
            return session("d22997ff8f241b8c", token: "bootstrap")
        case ("GET", "/api/info"):
            return AuthHTTPResponse(status: request.value(forHTTPHeaderField: "Authorization") == nil ? 401 : 200,
                                    body: Data(#"{"protocol":1}"#.utf8))
        case ("GET", "/api/mesh"):
            return AuthHTTPResponse(status: 200, body: Data(mesh(toldBy: mac).utf8))
        case ("POST", "/api/devices/key"):
            let point = try unwrap(Base64URL.decode(fields["key"] ?? ""))
            device = try DeviceIdentity.id(for: point)
            return session(device, token: "claimed")
        case ("POST", "/auth/key/challenge"):
            if mac.id == airID.id, airStale {
                return AuthHTTPResponse(status: 409, body: Data(#"{"error":"stale_list"}"#.utf8))
            }
            let nonce = Base64URL.encode(Data(repeating: 7, count: 32))
            return AuthHTTPResponse(status: 200, body: Data(#"{"server":"\#(mac.id)","expires_in":30,"nonce":"\#(nonce)"}"#.utf8))
        case ("POST", "/auth/key/session"):
            return session(fields["device"] ?? "", token: mac.id == airID.id ? "air.session" : "mini.session")
        case ("DELETE", _):
            return AuthHTTPResponse(status: 204)
        default:
            return AuthHTTPResponse(status: 404)
        }
    }
}

/// A Mac that takes its time over some commands (a send that's still out when the app moves).
private final class Slow: HTTPTransport, @unchecked Sendable {
    let inner: FakeMac
    let delays: [String: Duration]
    init(_ inner: FakeMac, _ delays: [String: Duration]) {
        self.inner = inner
        self.delays = delays
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        if let body = request.httpBody, let parsed = try? JSONValue.parse(body),
           let (name, _) = FakeMac.name(of: parsed), let wait = delays[name] {
            try await Task.sleep(for: wait)
        }
        return try await inner.data(for: request)
    }
    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) { try await inner.download(for: request) }
    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> { inner.stream(for: request) }
}

private struct Rig {
    let session: AppSession
    let auth: TwoMacs
    let mini: FakeMac
    let air: FakeMac
    let stores: AuthStores
}

private let miniLink = "https://mini.example/auth/connect/ABCDEFGHIJKLMNOPQRSTUA"

@MainActor
private func rig(returnEvery: Duration = .seconds(60), draftQuiet: Duration = .milliseconds(400),
                 mini: FakeMac = FakeMac { name, command, _ in standard(name, command) },
                 miniTransport: (any HTTPTransport)? = nil) async throws -> Rig {
    let air = FakeMac { name, command, _ in standard(name, command) }
    air.macName = "MacBook Air"
    mini.macName = "Mac mini"
    let auth = TwoMacs()
    let stores = AuthStores.inMemory()
    let miniWay = miniTransport ?? mini
    let session = AppSession(
        stores: stores, deviceName: "Test iPhone", authHTTP: auth,
        transport: { endpoint in endpoint.baseURL.host == "air.example" ? air : miniWay },
        options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5),
                       unreachableAfter: .milliseconds(60), draftQuiet: draftQuiet),
        askHistory: .inMemory(), drawerOrder: DrawerOrder(defaults: UserDefaults(suiteName: "failover-\(UUID().uuidString)")!),
        failover: FailoverTiming(probe: .milliseconds(200), stagger: .milliseconds(10), reach: .seconds(2),
                                 retryAfter: .milliseconds(50), returnEvery: returnEvery))
    await session.restore()
    #expect(await session.pair(link: miniLink) == nil)
    // The roster, read from the mini as the mail opens.
    #expect(await eventuallyOnMain { session.roster?.servers.count == 2 && session.roster?.keyListed == true })
    return Rig(session: session, auth: auth, mini: mini, air: air, stores: stores)
}

/// The mini stops answering: no tunnel, no stream, no commands.
private func miniGoesAway(_ r: Rig) async {
    await r.auth.set(miniUp: false)
    r.mini.answer { _, _, _ in .fail }
    r.mini.streamStatus = { _, _ in 502 }
    r.mini.drop()
}

private func miniComesBack(_ r: Rig) async {
    await r.auth.set(miniUp: true)
    r.mini.answer { name, command, _ in standard(name, command) }
    r.mini.streamStatus = { _, _ in 200 }
}

@MainActor
@Test func whenTheMiniStopsAnsweringTheAirTakesOverAndEverythingGoesThere() async throws {
    let r = try await rig()
    let live = try unwrap(r.session.service as? LiveMailService)
    #expect(r.session.servingMac == miniID.id)
    #expect(r.session.pairedWith == "Mac mini")
    #expect(try MacRosterStore(r.stores.roster).load() == r.session.roster, "the roster isn't kept")
    let generation = r.session.generation

    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    // The screens aren't started over: the same service, told to read everything again.
    #expect(r.session.generation == generation && (r.session.service as? LiveMailService) === live)
    #expect(r.session.macAddress == URL(string: "https://air.example"))
    #expect(r.session.pairedWith == "MacBook Air (backup; your Mac mini isn't answering)")
    // Signed in with the key at the Air's tunnel (the tailnet's address isn't reachable from here).
    #expect(await r.auth.asked("air.example").contains("POST air.example/auth/key/session"))
    // Every client bound to a Mac is bound to the Air now.
    let air = URL(string: "https://air.example")!
    #expect(await live.baseURL == air)
    #expect(await r.session.push?.baseURL == air)
    #expect(await (r.session.asker as? AskClient)?.baseURL == air)
    #expect(await (r.session.receipts as? ReceiptClient)?.baseURL == air)
    // The mail is read from the Air with the Air's own session, and its stream is open there.
    _ = try await live.directory()
    #expect(r.air.sent.contains { $0.name == "Directory" && $0.bearer == "air.session" })
    #expect(!r.air.sent.contains { $0.bearer == "claimed" }, "the mini's token went to the Air")
    #expect(await eventuallyOnMain { r.air.streamRequests > 0 })
    // Push registration goes there (the app registers again on macChanges).
    #expect(r.session.macChanges > 0)
    // And the next launch carries on at the Air.
    #expect(try MacRosterStore(r.stores.roster).load()?.good[airID.id] == "https://air.example")
}

@MainActor
@Test func aRefusalOrAFaultIsNoReasonToMove() async throws {
    let r = try await rig()
    let live = try unwrap(r.session.service as? LiveMailService)
    let probes = await r.auth.asked("mini.example").filter { $0 == "GET mini.example/api/info" }.count
    // A fault: shown as it is, the Mac isn't even checked.
    r.mini.answer { _, _, _ in .json(J.fault("Invalid")) }
    await #expect(throws: (any Error).self) { try await live.directory() }
    try await Task.sleep(for: .milliseconds(300))
    #expect(await r.auth.asked("mini.example").filter { $0 == "GET mini.example/api/info" }.count == probes)
    #expect(await r.auth.asked("air.example").isEmpty)
    // A request that timed out from a Mac that still answers: checked, and stayed on.
    r.mini.answer { _, _, _ in .fail }
    await #expect(throws: (any Error).self) { try await live.directory() }
    #expect(await eventuallyOnMain { await r.auth.asked("mini.example").filter { $0 == "GET mini.example/api/info" }.count > probes })
    try await Task.sleep(for: .milliseconds(300))
    #expect(r.session.servingMac == miniID.id)
    #expect(await r.auth.asked("air.example").isEmpty)
    // A 401 that renewing can't get past: Connect, as before, and no other Mac tried.
    r.mini.answer { _, _, _ in .status(401) }
    _ = try? await live.directory()
    #expect(await eventuallyOnMain { r.session.phase == .connect })
    #expect(await r.auth.asked("air.example").isEmpty)
}

@MainActor
@Test func aSendThatWasOutWhenTheMiniWentAwayIsNotSentAgainOnTheAir() async throws {
    let mini = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts": return .json(J.draft("d1", revision: 2, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        default: return standard(name, command)
        }
    }
    let r = try await rig(mini: mini)
    let live = try unwrap(r.session.service as? LiveMailService)
    var draft = try await live.newDraft(.new)
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"
    // The send's answer never comes back: it may have reached the mini.
    await miniGoesAway(r)
    await #expect(throws: (any Error).self) { _ = try await live.send(draft) }
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    try await Task.sleep(for: .milliseconds(200))
    #expect(r.air.commands("SendDraft").isEmpty, "a send was replayed on the Air")
    #expect(r.air.commands("SaveDraftParts").isEmpty)
}

@Test func anOperationUnderWayWhenTheMacChangesDoesntGoOnAtTheOtherOne() async throws {
    // The mini answers Stale to the send, which would read the draft again and send once more:
    // by then the app has moved to the Air, so nothing of it goes there.
    let mini = FakeMac { name, command, _ in
        switch name {
        case "BeginDraft": return .json(J.draft("d1", revision: 1))
        case "SaveDraftParts": return .json(J.draft("d1", revision: 2, to: ["ana@x.example"], subject: "Plans", body: "Hi"))
        case "SendDraft": return .json(J.fault("Stale"))
        default: return standard(name, command)
        }
    }
    let air = FakeMac { name, command, _ in standard(name, command) }
    let live = LiveMailService(baseURL: URL(string: "https://mini.example")!, auth: StaticTokenAuth("mini"),
                               transport: Slow(mini, ["SendDraft": .milliseconds(300)]),
                               options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5)))
    var draft = try await live.newDraft(.new)
    draft.to = ["ana@x.example"]
    draft.subject = "Plans"
    draft.body = "Hi"
    let sending = Task { try await live.send(draft) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(await !live.isIdle)
    await live.rebind(baseURL: URL(string: "https://air.example")!, auth: StaticTokenAuth("air"), transport: air)
    do {
        _ = try await sending.value
        Issue.record("the send went on at the other Mac")
    } catch let error as MailError {
        #expect(error.message == LiveMap.macChanged)
    }
    #expect(air.commands("GetDraft").isEmpty && air.commands("SendDraft").isEmpty)
    // What comes after is the Air's: read again there.
    _ = try await live.directory()
    #expect(air.commands("Directory").count == 1)
    await live.close()
}

@MainActor
@Test func backToTheMiniOnceItAnswersAndNothingIsUnderWay() async throws {
    let mini = FakeMac { name, command, _ in standard(name, command) }
    let r = try await rig(returnEvery: .milliseconds(100), draftQuiet: .milliseconds(700), mini: mini)
    r.air.answer { name, command, _ in
        name == "BeginDraft" ? .json(J.draft("d9", revision: 1)) : standard(name, command)
    }
    let live = try unwrap(r.session.service as? LiveMailService)
    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    // A composer opened on the Air.
    _ = try await live.newDraft(.new)
    await miniComesBack(r)
    // While the draft is fresh, it stays on the Air, though the mini answers and is in step.
    try await Task.sleep(for: .milliseconds(400))
    #expect(r.session.servingMac == airID.id)
    // Idle: back to the mini, which leads the accounts.
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == miniID.id })
    #expect(r.session.pairedWith == "Mac mini" && r.session.standby == nil)
    #expect(r.session.macAddress == URL(string: "https://mini.example"))
    #expect(await r.session.push?.baseURL == URL(string: "https://mini.example"))
    // The Air stopped being told to notify this iPhone; the mini is signed in to by key again.
    #expect(r.air.other.contains("DELETE /api/push"))
    #expect(await r.auth.asked("mini.example").contains("POST mini.example/auth/key/session"))
    _ = try await live.directory()
    #expect(r.mini.sent.contains { $0.name == "Directory" && $0.bearer == "mini.session" })
}

@MainActor
@Test func anAirWhoseListIsADayOldIsSaidPlainly() async throws {
    let r = try await rig()
    await r.auth.set(airStale: true)
    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.failoverProblem != nil })
    #expect(r.session.failoverProblem == "Your MacBook Air hasn't heard from your other Macs for a day, so it can't let this iPhone in. Open Inbox there to bring it up to date.")
    #expect(r.session.servingMac == miniID.id)
    #expect(r.session.phase == .mail)
}

@MainActor
@Test func whatTheAirLacksIsSaidAsBefore() async throws {
    let r = try await rig()
    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    // No Ask helper and no push relay there: the answers the app already words.
    let asker = try unwrap(r.session.asker as? AskClient)
    await #expect(throws: AskError.unsupported) { try await asker.send(id: UUID(), text: "hello", context: nil) }
    let push = try unwrap(r.session.push)
    await #expect(throws: PushClientError.unsupported) { _ = try await push.preferences() }
}

@MainActor
@Test func aMacRemovedFromTheListIsNoLongerGoneTo() async throws {
    let r = try await rig()
    await r.auth.set(airRemoved: true)
    await r.session.refreshRoster()
    #expect(r.session.roster?.servers.map(\.id) == [miniID.id])
    #expect(try MacRosterStore(r.stores.roster).load()?.servers.count == 1)
    await miniGoesAway(r)
    try await Task.sleep(for: .milliseconds(500))
    #expect(r.session.servingMac == miniID.id)
    #expect(await r.auth.asked("air.example").isEmpty)
}

@MainActor
@Test func signingOutOrForgettingTheMacForgetsTheRoster() async throws {
    let r = try await rig()
    #expect(try r.stores.roster.read() != nil)
    await r.session.forgetThisMac()
    #expect(try r.stores.roster.read() == nil && r.session.roster == nil && r.session.servingMac == nil)
    #expect(await r.session.pair(link: miniLink) == nil)
    #expect(await eventuallyOnMain { (try? r.stores.roster.read()) != nil })
    _ = await r.session.signOut()
    #expect(try r.stores.roster.read() == nil)
}