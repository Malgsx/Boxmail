import CryptoKit
import Foundation
import Testing
import InboxAPI
import InboxAuth
import InboxPush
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
    /// What each answers a sign-in by key with, while it answers but lets nobody in.
    var miniRefuses: AuthHTTPResponse?
    var airRefuses: AuthHTTPResponse?
    func refuse(mini: AuthHTTPResponse?, air: AuthHTTPResponse? = nil) {
        miniRefuses = mini
        airRefuses = air
    }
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
        case "air.example", "vpn.example":
            if host == "vpn.example", endpoint?.trust != .key { throw AuthError.networkFailure }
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
            if let no = mac.id == airID.id ? airRefuses : miniRefuses { return no }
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

/// A Mac's `/api/push`, kept apart from its mail: what was asked of it, with which bearer.
private final class PushDesk: HTTPTransport, @unchecked Sendable {
    struct Call: Sendable {
        let method: String
        let bearer: String?
        let body: Data?
    }
    let inner: any HTTPTransport
    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _status = 204
    private var _delay: Duration = .zero
    private var _fails = false
    var calls: [Call] { lock.withLock { _calls } }
    var methods: [String] { calls.map(\.method) }
    /// What it answers (204, or a refusal).
    var status: Int {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    /// How long it takes to answer (a Mac that's gone: long).
    var delay: Duration {
        get { lock.withLock { _delay } }
        set { lock.withLock { _delay = newValue } }
    }
    /// Nothing answers there.
    var fails: Bool {
        get { lock.withLock { _fails } }
        set { lock.withLock { _fails = newValue } }
    }

    init(_ inner: any HTTPTransport) { self.inner = inner }

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        guard request.url?.path == "/api/push" else { return try await inner.data(for: request) }
        let method = request.httpMethod ?? "GET"
        let (status, delay, fails) = lock.withLock { () -> (Int, Duration, Bool) in
            _calls.append(Call(method: method, bearer: RenewingTransport.bearer(of: request), body: request.httpBody))
            return (_status, _delay, _fails)
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        if fails { throw URLError(.cannotConnectToHost) }
        if method == "GET", status == 204 { return (Data(#"{"registration":null}"#.utf8), HTTPResponseHead(status: 200)) }
        return (Data(), HTTPResponseHead(status: status))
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
    /// Each Mac's `/api/push`, when the rig was asked for them.
    var miniDesk: PushDesk? = nil
    var airDesk: PushDesk? = nil
}

private let miniLink = "https://mini.example/auth/connect/ABCDEFGHIJKLMNOPQRSTUA"

@MainActor
private func rig(returnEvery: Duration = .seconds(60), draftQuiet: Duration = .milliseconds(400),
                 mini: FakeMac = FakeMac { name, command, _ in standard(name, command) },
                 miniTransport: (any HTTPTransport)? = nil, desks: Bool = false) async throws -> Rig {
    let air = FakeMac { name, command, _ in standard(name, command) }
    air.macName = "MacBook Air"
    mini.macName = "Mac mini"
    let auth = TwoMacs()
    let stores = AuthStores.inMemory()
    let miniDesk = desks ? PushDesk(miniTransport ?? mini) : nil
    let airDesk = desks ? PushDesk(air) : nil
    let miniWay: any HTTPTransport = miniDesk ?? miniTransport ?? mini
    let airWay: any HTTPTransport = airDesk ?? air
    let session = AppSession(
        stores: stores, deviceName: "Test iPhone", authHTTP: auth,
        transport: { endpoint in endpoint.serverID == airID.id ? airWay : miniWay },
        options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5),
                       unreachableAfter: .milliseconds(60), draftQuiet: draftQuiet),
        askHistory: .inMemory(), drawerOrder: DrawerOrder(defaults: UserDefaults(suiteName: "failover-\(UUID().uuidString)")!),
        failover: FailoverTiming(probe: .milliseconds(200), stagger: .milliseconds(10), reach: .seconds(2),
                                 retryAfter: .milliseconds(50), returnEvery: returnEvery))
    await session.restore()
    #expect(await session.pair(link: miniLink) == nil)
    // The roster, read from the mini as the mail opens.
    #expect(await eventuallyOnMain { session.roster?.servers.count == 2 && session.roster?.keyListed == true })
    return Rig(session: session, auth: auth, mini: mini, air: air, stores: stores, miniDesk: miniDesk, airDesk: airDesk)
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
    // The Air keeps its push registration (ready if the mini goes again while the app is closed);
    // the mini is signed in to by key again.
    #expect(!r.air.other.contains("DELETE /api/push"), "the backup was told to stop notifying this iPhone")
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
// MARK: Picking a Mac in Settings

private func airGoesAway(_ r: Rig) async {
    await r.auth.set(airUp: false)
    r.air.answer { _, _, _ in .fail }
    r.air.streamStatus = { _, _ in 502 }
    r.air.drop()
}

private func airComesBack(_ r: Rig) async {
    await r.auth.set(airUp: true)
    r.air.answer { name, command, _ in standard(name, command) }
    r.air.streamStatus = { _, _ in 200 }
}

@MainActor
@Test func settingsListsTheMacsAndPickingTheAirMovesThereAndStays() async throws {
    let r = try await rig()
    let live = try unwrap(r.session.service as? LiveMailService)
    let macs = r.session.pairedMacs
    #expect(macs.map(\.id) == [miniID.id, airID.id], "desktops first")
    #expect(macs.map(\.name) == ["Mac mini", "MacBook Air"])
    #expect(macs[0].isCurrent && !macs[1].isCurrent && macs.allSatisfy(\.isReachable))
    #expect(!r.session.hasManualMacChoice)
    let generation = r.session.generation

    #expect(await r.session.selectMac(airID.id))
    #expect(r.session.switchingToMac == nil)
    #expect(r.session.servingMac == airID.id)
    #expect(r.session.hasManualMacChoice && r.session.roster?.chosen == airID.id)
    #expect(r.session.standby == nil && r.session.pairedWith == "MacBook Air")
    #expect(r.session.failoverProblem == nil)
    #expect(r.session.generation == generation && (r.session.service as? LiveMailService) === live)
    let air = URL(string: "https://air.example")!
    #expect(await live.baseURL == air)
    #expect(await r.session.push?.baseURL == air)
    #expect(await (r.session.asker as? AskClient)?.baseURL == air)
    #expect(await (r.session.receipts as? ReceiptClient)?.baseURL == air)
    #expect(r.session.pairedMacs.first { $0.isCurrent }?.id == airID.id)
    #expect(r.session.pairedMacs.first { $0.isChosen }?.id == airID.id)
    #expect(try MacRosterStore(r.stores.roster).load()?.chosen == airID.id)
    _ = try await live.directory()
    #expect(r.air.sent.contains { $0.name == "Directory" && $0.bearer == "air.session" })

    // The mini leads the accounts and answers, but the person picked the Air: no bounce back.
    await r.session.considerReturn()
    try await Task.sleep(for: .milliseconds(150))
    await r.session.considerReturn()
    #expect(r.session.servingMac == airID.id)
    #expect(r.session.roster?.chosen == airID.id)
}

@MainActor
@Test func pickingAMacThatDoesntAnswerStaysOnTheMini() async throws {
    let r = try await rig()
    await r.auth.set(airUp: false)
    #expect(await r.session.selectMac(airID.id) == false)
    #expect(r.session.failoverProblem == "Couldn't connect to MacBook Air. Staying on Mac mini.")
    #expect(r.session.servingMac == miniID.id && r.session.phase == .mail)
    #expect(r.session.roster?.chosen == nil && !r.session.hasManualMacChoice)
    #expect(r.session.switchingToMac == nil)
    #expect(r.session.macAddress == URL(string: "https://mini.example"))
}

@MainActor
@Test func pickingAnAirWhoseListIsStaleSaysSo() async throws {
    let r = try await rig()
    await r.auth.set(airStale: true)
    #expect(await r.session.selectMac(airID.id) == false)
    #expect(r.session.failoverProblem == "Your MacBook Air hasn't heard from your other Macs for a day, so it can't let this iPhone in. Open Inbox there to bring it up to date.")
    #expect(r.session.servingMac == miniID.id)
    #expect(r.session.roster?.chosen == nil)
}

@MainActor
@Test func aPickedMacThatGoesAwayFailsOverAndIsReturnedTo() async throws {
    let r = try await rig()
    #expect(await r.session.selectMac(airID.id))
    await airGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == miniID.id })
    #expect(r.session.roster?.chosen == airID.id, "failover dropped the pick")
    #expect(await eventuallyOnMain { r.session.standby == "backup; your MacBook Air isn't answering" })
    #expect(r.session.pairedMacs.first { $0.id == airID.id }?.isReachable == false)
    // Not back to the Air while it's down.
    await r.session.considerReturn()
    #expect(r.session.servingMac == miniID.id)

    await airComesBack(r)
    #expect(await eventuallyOnMain(1_000) {
        await r.session.considerReturn()
        return r.session.servingMac == airID.id
    })
    #expect(r.session.standby == nil && r.session.pairedWith == "MacBook Air")
}

@MainActor
@Test func choosingAutomaticallyGoesBackToTheMini() async throws {
    let r = try await rig()
    #expect(await r.session.selectMac(airID.id))
    await r.session.useAutomaticMac()
    #expect(!r.session.hasManualMacChoice && r.session.roster?.chosen == nil)
    #expect(try MacRosterStore(r.stores.roster).load()?.chosen == nil)
    #expect(await eventuallyOnMain(1_000) {
        if r.session.servingMac != miniID.id { await r.session.considerReturn() }
        return r.session.servingMac == miniID.id
    })
    #expect(r.session.standby == nil && r.session.pairedWith == "Mac mini")
    // Picking the Mac already in use just keeps it as the pick.
    #expect(await r.session.selectMac(miniID.id))
    #expect(r.session.roster?.chosen == miniID.id && r.session.servingMac == miniID.id)
}

// MARK: Push on both Macs

private struct Registration: Decodable {
    var token: String
    var environment: String
    var topic: String
    var prefs: PushPreferences
}

@MainActor
@Test func theAirIsRegisteredForPushWithItsOwnKeySessionAndNoHandoffs() async throws {
    let r = try await rig(desks: true)
    let airDesk = try unwrap(r.airDesk), miniDesk = try unwrap(r.miniDesk)
    let manager = try unwrap(r.session.manager)
    let endpoint = await manager.endpoint
    let miniBearer = try await manager.token()
    let changes = r.session.macChanges
    let handoff = try unwrap(LinkHandoff(url: "https://example.com/checkout", title: "Checkout"))
    let prefs = PushPreferences(previews: false, vip: ["ana@x.example"], handoffs: [handoff])

    await r.session.syncStandbyPush(token: Data([0xab, 0x01]), environment: .production, topic: "com.example.box", prefs: prefs)

    // One PUT, at the Air, with a bearer from a key sign-in there (never the mini's).
    #expect(airDesk.methods == ["PUT"])
    let call = try unwrap(airDesk.calls.first)
    #expect(call.bearer == "air.session" && call.bearer != miniBearer)
    #expect(await r.auth.asked("air.example").contains("POST air.example/auth/key/session"))
    let sent = try JSONDecoder().decode(Registration.self, from: try unwrap(call.body))
    #expect(sent.token == "ab01" && sent.environment == "production" && sent.topic == "com.example.box")
    #expect(!sent.prefs.previews && sent.prefs.vip == ["ana@x.example"])
    #expect(sent.prefs.handoffs.isEmpty, "a link handoff went to the standby Mac")
    // Nothing to the Mac in use, and nothing of it changed.
    #expect(miniDesk.calls.isEmpty)
    #expect(r.session.servingMac == miniID.id && r.session.macChanges == changes)
    #expect(await manager.endpoint == endpoint)
    #expect(try await manager.token() == miniBearer)
    let live = try unwrap(r.session.service as? LiveMailService)
    _ = try await live.directory()
    #expect(r.mini.sent.last { $0.name == "Directory" }?.bearer == miniBearer)
    #expect(!r.air.sent.contains { $0.name != nil }, "mail went to the standby Mac")
}

@MainActor
@Test func anAirThatIsGoneOrRefusesIsPassedOverQuietly() async throws {
    let r = try await rig(desks: true)
    let airDesk = try unwrap(r.airDesk)
    let manager = try unwrap(r.session.manager)
    let endpoint = await manager.endpoint
    let state = await manager.state
    let changes = r.session.macChanges
    let live = try unwrap(r.session.service as? LiveMailService)
    func unchanged() async -> Bool {
        let stillServing = r.session.phase == .mail && r.session.servingMac == miniID.id
        let quiet = r.session.failoverProblem == nil && r.session.macChanges == changes
        let nowEndpoint = await manager.endpoint
        let nowState = await manager.state
        let same = nowEndpoint == endpoint && nowState == state
        return stillServing && quiet && same && r.session.hasSavedSession && (r.session.service as? LiveMailService) === live
    }
    func sync() async {
        await r.session.syncStandbyPush(token: Data([1]), environment: .development, topic: "t", prefs: PushPreferences())
    }

    // Not answering at all: no sign-in there, so nothing is sent.
    await r.auth.set(airUp: false)
    await sync()
    #expect(airDesk.calls.isEmpty)
    #expect(await unchanged())
    // A list a day old (409 stale_list): turned away at sign-in.
    await r.auth.set(airUp: true, airStale: true)
    await sync()
    #expect(airDesk.calls.isEmpty)
    #expect(r.session.failoverProblem == nil)
    #expect(await unchanged())
    await r.auth.set(airStale: false)
    // Signed in, but its push refuses (401, 404, 409) or doesn't answer.
    for status in [401, 404, 409, 500] {
        airDesk.status = status
        await sync()
        #expect(await unchanged(), "a \(status) from the standby disturbed the Mac in use")
    }
    airDesk.status = 204
    airDesk.fails = true
    await sync()
    #expect(await unchanged())
    // A 401 there isn't renewed against the Mac in use.
    #expect(airDesk.calls.filter { $0.method == "PUT" }.count == 5)
    #expect(!airDesk.calls.contains { $0.bearer != "air.session" })
    // No move happened, and the Mac in use still works.
    try await Task.sleep(for: .milliseconds(200))
    #expect(r.session.servingMac == miniID.id && r.session.phase == .mail)
    _ = try await live.directory()
    #expect(await unchanged())
}

@MainActor
@Test func onTheAirTheMiniIsTheStandbyRegisteredForPush() async throws {
    let r = try await rig(desks: true)
    let miniDesk = try unwrap(r.miniDesk), airDesk = try unwrap(r.airDesk)
    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    // The mini can't be reached: passed over.
    await r.session.syncStandbyPush(token: Data([1]), environment: .development, topic: "t", prefs: PushPreferences())
    #expect(!miniDesk.methods.contains("PUT"))
    #expect(r.session.servingMac == airID.id)
    await miniComesBack(r)
    let before = airDesk.calls.count
    await r.session.syncStandbyPush(token: Data([1]), environment: .development, topic: "t", prefs: PushPreferences())
    #expect(miniDesk.calls.last?.method == "PUT" && miniDesk.calls.last?.bearer == "mini.session")
    #expect(airDesk.calls.count == before, "the Mac in use was treated as a standby")
}

@MainActor
@Test func goingBackToTheMiniLeavesTheAirsRegistration() async throws {
    let r = try await rig(returnEvery: .milliseconds(100), desks: true)
    let airDesk = try unwrap(r.airDesk)
    await miniGoesAway(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    await miniComesBack(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == miniID.id })
    try await Task.sleep(for: .milliseconds(150))
    #expect(!airDesk.methods.contains("DELETE"), "the backup was told to stop notifying this iPhone")
}

@MainActor
@Test func leavingTakesTheRegistrationAwayOnEveryMac() async throws {
    let r = try await rig(desks: true)
    let miniDesk = try unwrap(r.miniDesk), airDesk = try unwrap(r.airDesk)
    let miniBearer = try await unwrap(r.session.manager).token()

    await r.session.unregisterStandbyPush()
    #expect(airDesk.methods == ["DELETE"] && airDesk.calls.first?.bearer == "air.session")
    #expect(miniDesk.calls.isEmpty)

    await r.session.unregisterPush()
    #expect(miniDesk.methods == ["DELETE"] && miniDesk.calls.first?.bearer == miniBearer)
    #expect(airDesk.methods == ["DELETE", "DELETE"])

    // A standby that doesn't answer holds leaving up no longer than the timeout.
    r.session.unregisterTimeout = .milliseconds(200)
    airDesk.delay = .seconds(10)
    let started = ContinuousClock.now
    await r.session.unregisterPush()
    #expect(ContinuousClock.now - started < .seconds(2))
    #expect(airDesk.methods.count == 3)

    // Forgetting the Mac: both Macs again.
    airDesk.delay = .zero
    await r.session.forgetThisMac()
    #expect(miniDesk.methods.count == 3 && airDesk.methods.count == 4)
    #expect(r.session.phase == .connect)
}

@MainActor
@Test func aMacThatJoinsIsRegisteredForPush() async throws {
    let r = try await rig()
    // The first roster read found the Air: the notifications were registered again.
    #expect(r.session.macChanges == 1)
    await r.session.refreshRoster()
    #expect(r.session.macChanges == 1, "nothing new, yet registered again")
    // The Air leaves the mesh: nothing to register.
    await r.auth.set(airRemoved: true)
    await r.session.refreshRoster()
    #expect(r.session.standbyMacs().isEmpty && r.session.macChanges == 1)
    // And joins again: registered there.
    await r.auth.set(airRemoved: false)
    await r.session.refreshRoster()
    #expect(r.session.standbyMacs() == [airID.id])
    #expect(r.session.macChanges == 2)
}

@MainActor
@Test func connectingByDirectAddressPinsTheSelectedServerAndRemembersOnlySuccessfulRoutes() async throws {
    let r = try await rig()
    let session = r.session
    let before = session.macAddress
    for address in ["http://air.example", "https://password@air.example", "air.example/path", "air.example?secret=1"] {
        #expect(await !session.selectMac(airID.id, address: address))
    }
    #expect(await r.auth.asked("air.example").isEmpty)
    // Even a responding server cannot substitute its own identity.
    #expect(await !session.selectMac(airID.id, address: "mini.example"))
    #expect(session.macAddress == before)
    #expect(session.roster?.directRoutes == nil)
    #expect(session.roster?.chosen == nil)
    #expect(await session.selectMac(airID.id, address: "  vpn.example:49741  "))
    #expect(await session.refreshRoster())
    let saved = try #require(MacRosterStore(r.stores.roster).load())
    let first = try #require(saved.endpoints(for: airID.id).first)
    #expect(first.baseURL.absoluteString == "https://vpn.example:49741")
    #expect(first.trust == .key)
    #expect(first.serverID == airID.id)
    #expect(saved.machineEndpoint("https://air.example/", for: airID.id)?.trust == .web)
    #expect(await session.selectMac(miniID.id))
    await r.auth.set(airRemoved: true)
    #expect(await session.refreshRoster())
    #expect(session.roster?.directRoutes?[airID.id] == nil)
    #expect(await !session.selectMac(airID.id, address: "vpn.example:49741"))
}

// MARK: A Mac that answers but lets nobody in

private func refusal(_ status: Int, _ word: String) -> AuthHTTPResponse {
    AuthHTTPResponse(status: status, body: Data(#"{"error":"\#(word)"}"#.utf8))
}
private let noMachine = refusal(503, "no_machine")
private let staleList = refusal(409, "stale_list")

/// The mini takes only a session made from here on: the one this iPhone has is over.
private func miniEndsTheSession(_ r: Rig) {
    r.mini.answer { name, command, bearer in bearer == "mini.session" ? standard(name, command) : .status(401) }
    r.mini.streamStatus = { _, bearer in bearer == "mini.session" ? 200 : 401 }
    r.mini.drop()
}

@MainActor
@Test(arguments: [(503, "no_machine"), (409, "stale_list"), (409, "unreadable"), (503, ""), (429, "")])
func aMacThatAnswersButWontSignInIsLeftForOneThatDoes(status: Int, word: String) async throws {
    let r = try await rig()
    await r.auth.refuse(mini: refusal(status, word))
    miniEndsTheSession(r)
    #expect(await eventuallyOnMain(1_000) { r.session.servingMac == airID.id })
    #expect(r.session.phase == .mail && !r.session.refused && r.session.failoverProblem == nil)
    let live = try unwrap(r.session.service as? LiveMailService)
    _ = try await live.directory()
    #expect(r.air.sent.contains { $0.name == "Directory" && $0.bearer == "air.session" })
    #expect(await eventuallyOnMain {
        let c = await live.connection()
        if case .refused = c.status { return false }
        return c.status != .reconnecting && c.macName == "MacBook Air"
    })
}

@MainActor
@Test func whenNoMacLetsThisIPhoneInItSaysWhyKeepsThePairingAndCarriesOnByItself() async throws {
    let r = try await rig()
    let key = try unwrap(r.stores.keys.publicKey())
    let live = try unwrap(r.session.service as? LiveMailService)
    // What happened on December 26: the mini couldn't read its list, and the Air hadn't heard from the
    // mini for a day. Here the Mac in use is the one with the old list.
    await r.auth.refuse(mini: staleList, air: noMachine)
    miniEndsTheSession(r)
    let why = "Your Mac mini hasn't heard from your other Macs for a day, so it can't let this iPhone in. Open Inbox there to bring it up to date."
    #expect(await eventuallyOnMain(1_000) { await live.connection().status == .refused(why) })
    #expect(r.session.failoverProblem == why && r.session.refused)
    #expect(await live.connection().macName == "Mac mini")
    do {
        _ = try await live.directory()
        Issue.record("the mail was read")
    } catch let error as MailError {
        #expect(error.message == why)
    }
    // For as long as it lasts: still paired, with the key and the session record it had.
    try await Task.sleep(for: .milliseconds(400))
    #expect(r.session.phase == .mail && r.session.servingMac == miniID.id && r.session.notice == nil)
    #expect(try r.stores.keys.publicKey() == key && r.session.hasSavedSession)
    #expect(await r.auth.asked("air.example").contains("POST air.example/auth/key/challenge"))

    // The mini hears from the others again: the mail goes on, and nothing is said any more.
    await r.auth.refuse(mini: nil, air: noMachine)
    #expect(await eventuallyOnMain(1_000) {
        if case .refused = await live.connection().status { return false }
        return await live.connection().status != .reconnecting
    })
    await r.session.refreshRoster()
    #expect(r.session.failoverProblem == nil && !r.session.refused)
    #expect(r.session.servingMac == miniID.id)
}

@MainActor
@Test func aLaunchWhileTheMacsDontAnswerStillKnowsTheMacsName() async throws {
    let r = try await rig()
    await miniGoesAway(r)
    await r.auth.set(airUp: false)
    let mini = r.mini
    let relaunch = AppSession(
        stores: r.stores, deviceName: "Test iPhone", authHTTP: r.auth, transport: { _ in mini },
        options: .init(coalesce: .zero, reconnect: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.02, idleTimeout: 5)),
        askHistory: .inMemory(), drawerOrder: DrawerOrder(defaults: UserDefaults(suiteName: "failover-\(UUID().uuidString)")!))
    await relaunch.restore()
    #expect(relaunch.phase == .mail && relaunch.macName == "Mac mini")
    let live = try unwrap(relaunch.service as? LiveMailService)
    #expect(await eventuallyOnMain { await live.connection() == ConnectionState(macName: "Mac mini", status: .reconnecting) })
}
