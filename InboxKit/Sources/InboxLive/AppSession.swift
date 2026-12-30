import Foundation
import Observation
import InboxAPI
import InboxAuth
import InboxUI

/// Where the device key and the session record live.
public struct AuthStores: Sendable {
    public var keys: any DeviceKeyStore
    public var sessions: any SessionStore
    /// The person's Macs as last heard of (`MacRoster`), beside the session.
    public var roster: any SessionStore

    public init(keys: any DeviceKeyStore, sessions: any SessionStore, roster: any SessionStore = InMemorySessionStore()) {
        self.keys = keys
        self.sessions = sessions
        self.roster = roster
    }

    /// The app's: the Keychain, this device only.
    public static func keychain(service: String) -> AuthStores {
        AuthStores(keys: KeychainDeviceKeyStore(service: service), sessions: KeychainSessionStore(service: service),
                   roster: KeychainSessionStore(service: service, account: "mesh-roster"))
    }

    /// Nothing kept past the process (tests, UI tests).
    public static func inMemory() -> AuthStores {
        AuthStores(keys: InMemoryDeviceKeyStore(), sessions: InMemorySessionStore())
    }

    /// Forgets the pairing here without asking any Mac.
    func wipe() {
        try? roster.write(nil)
        try? sessions.write(nil)
        try? keys.deleteKey()
    }
}

/// One of the person's Macs as Settings lists it.
public struct PairedMac: Identifiable, Equatable, Sendable {
    public var id: String
    /// The Mac's name ("Server" when it gives none).
    public var name: String
    /// `"desktop"` or `"portable"`, when the Mac says.
    public var kind: String?
    /// How the Mac in use last said this one stands: `"here"`, `"connected"`, `"unreachable"`…
    public var state: String
    /// The Mac in use.
    public var isCurrent: Bool
    /// The Mac the person picked.
    public var isChosen: Bool
    /// The Mac the person picked to go to first when the preferred one stops answering.
    public var isFallback: Bool
    public var isReachable: Bool { state != "unreachable" }

    public init(id: String, name: String, kind: String?, state: String, isCurrent: Bool, isChosen: Bool,
                isFallback: Bool = false) {
        self.id = id
        self.name = name.isEmpty ? "Server" : name
        self.kind = kind
        self.state = state
        self.isCurrent = isCurrent
        self.isChosen = isChosen
        self.isFallback = isFallback
    }
}

/// The app's one session: which Mac it's paired with, the mail service for it, and the way
/// between Connect and the mailbox. Show `InboxRootView(service: session.service, …)` with
/// `.id(session.generation)`, so the screens start over whenever the service is replaced.
@MainActor @Observable
public final class AppSession {
    public enum Phase: Sendable, Equatable {
        /// Reading the saved session.
        case starting
        /// No Mac: Connect.
        case connect
        /// Paired: the mailbox.
        case mail
        /// The demo mail (a DEBUG launch option).
        case demo
    }

    public private(set) var phase: Phase = .starting
    /// What the screens read. Replaced on pairing, sign-out and forgetting.
    public private(set) var service: any MailService = UnpairedMailService()
    /// Changes with `service`.
    public private(set) var generation = 0
    /// The paired Mac's name, once known.
    public internal(set) var macName: String?
    /// The paired Mac's address.
    public internal(set) var macAddress: URL?
    /// One sentence about the last sign-in event worth saying (shown in Settings and on Connect).
    public private(set) var notice: String?
    /// The name this iPhone gives itself when pairing (Inbox's device list shows it).
    public let deviceName: String
    /// This iPhone's push registration on the paired Mac; nil while not paired (and in the demo).
    public private(set) var push: PushClient?
    /// The ask box's way to the paired Mac's agent (the demo's own in the demo); nil on Connect.
    public private(set) var asker: (any MacAsker)?
    /// Read receipts on the paired Mac (the demo's own in the demo); nil on Connect.
    public private(set) var receipts: (any ReceiptSource)?
    /// Where the Ask window's exchanges are kept: on this iPhone while paired, in memory (empty
    /// at each start) in the demo. Signing out and forgetting the Mac clear it.
    public private(set) var askHistory: AskHistoryStore
    /// Which of the person's Macs is in use (its server id); nil while not paired.
    public internal(set) var servingMac: String?
    /// Why the Mac in use isn't the one this iPhone belongs on, as Settings says it after the
    /// Mac's name ("backup; your Mac mini isn't answering"); nil on that Mac.
    public internal(set) var standby: String?
    /// A sentence when moving to another Mac didn't work for a reason worth saying.
    public internal(set) var failoverProblem: String?
    /// The Mac in use answers but won't let this iPhone in, and no other does (`failoverProblem` says
    /// why); false again once it does.
    public internal(set) var refused = false
    /// Goes up each time another Mac is in use (or the same one again after a try elsewhere):
    /// this iPhone's notifications are registered there again.
    public internal(set) var macChanges = 0
    /// What Settings shows as the Mac paired with: its name, and why when it's a backup.
    public var pairedWith: String? {
        guard let macName else { return nil }
        return standby.map { "\(macName) (\($0))" } ?? macName
    }
    /// The server id of the Mac being switched to from Settings (`selectMac`); nil when idle.
    public internal(set) var switchingToMac: String?
    /// Whether the person picked a Mac in Settings, rather than letting the app choose.
    public var hasManualMacChoice: Bool { roster?.chosen != nil }
    /// The person's Macs, for Settings: desktops, then portables, then by name. Empty unless the
    /// mail is open and the Macs have been heard from.
    public var pairedMacs: [PairedMac] {
        guard phase == .mail, let roster else { return [] }
        func rank(_ kind: String?) -> Int { kind == "portable" ? 1 : 0 }
        return roster.servers.map { s in
            PairedMac(id: s.id, name: s.name.isEmpty ? "Server" : s.name, kind: s.kind, state: s.state,
                      isCurrent: s.id == servingMac, isChosen: s.id == roster.chosen,
                      isFallback: s.id == roster.activeFallback)
        }.sorted { a, b in
            if rank(a.kind) != rank(b.kind) { return rank(a.kind) < rank(b.kind) }
            let byName = a.name.localizedCaseInsensitiveCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id < b.id
        }
    }

    @ObservationIgnored let stores: AuthStores
    @ObservationIgnored private let authHTTP: any AuthHTTPClient
    @ObservationIgnored let transport: @Sendable (AuthEndpoint) -> any HTTPTransport
    @ObservationIgnored private let options: LiveMailService.Options
    @ObservationIgnored var manager: SessionManager?
    @ObservationIgnored var activeTransport: (any HTTPTransport)?
    /// Moving between the person's Macs (AppSession+Macs.swift).
    @ObservationIgnored let failover: FailoverTiming
    /// Observed: Settings lists the Macs from it.
    var roster: MacRoster?
    @ObservationIgnored var switching = false
    @ObservationIgnored var lastFailedSwitch: ContinuousClock.Instant?
    @ObservationIgnored var unansweredMac: String?
    @ObservationIgnored var watching: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let savedAskHistory: AskHistoryStore
    /// The drawer's dragged order, reset with the pairing.
    @ObservationIgnored private let drawerOrder: DrawerOrder

    /// - Parameters:
    ///   - stores: `.keychain(service:)` in the app.
    ///   - deviceName: what the Mac lists this iPhone as.
    ///   - authHTTP, transport: the network for sign-in and for mail (stubs in tests).
    public init(stores: AuthStores, deviceName: String,
                authHTTP: any AuthHTTPClient = URLSessionAuthHTTPClient(),
                transport: @escaping @Sendable (AuthEndpoint) -> any HTTPTransport = { URLSessionTransport(session: LiveTransport.urlSession(for: $0)) },
                options: LiveMailService.Options = LiveMailService.Options(),
                askHistory: AskHistoryStore = .standard,
                drawerOrder: DrawerOrder = .standard,
                failover: FailoverTiming = FailoverTiming()) {
        self.failover = failover
        self.drawerOrder = drawerOrder
        self.savedAskHistory = askHistory
        self.askHistory = askHistory
        self.stores = stores
        self.deviceName = deviceName
        self.authHTTP = authHTTP
        self.transport = transport
        self.options = options
    }

    /// The demo mail, with no Mac (a DEBUG launch option).
    public func showDemo(_ scenario: DemoMailService.Scenario = .standard) {
        let demo = DemoMailService(options: .init(scenario: scenario))
        replace(with: demo, phase: .demo)
        asker = DemoAsker(service: demo)
        receipts = DemoReceipts(service: demo)
        askHistory = .inMemory()
        macName = "Mac Studio"
    }

    // MARK: Launch

    /// Reads the saved session: the mailbox if this iPhone is paired, else Connect.
    public func restore() async {
        let manager = makeManager()
        guard let manager else {
            replace(with: UnpairedMailService(), phase: .connect)
            return
        }
        let state = await manager.state
        guard let endpoint = await manager.endpoint else {
            replace(with: UnpairedMailService(), phase: .connect)
            return
        }
        // The Mac said, last time, that it no longer knows this iPhone: straight to Connect.
        if state == .failed(.unknownOrRemovedDevice) {
            notice = LiveMap.pairAgain
            replace(with: UnpairedMailService(), phase: .connect)
            return
        }
        open(endpoint, manager: manager)
    }

    /// The session manager over the stores. A saved record that can't be read (a key that's gone)
    /// is forgotten: this iPhone pairs again; transient Keychain unavailability leaves it intact.
    private func makeManager() -> SessionManager? {
        if let manager { return manager }
        do {
            manager = try SessionManager(http: authHTTP, keyStore: stores.keys, sessionStore: stores.sessions)
        } catch AuthError.secureStorageTemporarilyUnavailable {
            notice = "\(AppIdentity.displayName) couldn't read this iPhone's Keychain right now. Try again."
            return nil
        } catch {
            stores.wipe()
            notice = "This iPhone's saved connection couldn't be read. Connect it again."
            manager = try? SessionManager(http: authHTTP, keyStore: stores.keys, sessionStore: stores.sessions)
        }
        return manager
    }

    private func open(_ endpoint: AuthEndpoint, manager: SessionManager) {
        let auth = SessionAuth(manager: manager, endpoint: endpoint)
        let shared = transport(endpoint)
        // Named as it was last known until it says so itself: it may not answer for a while.
        let known = MacRosterStore(stores.roster).load()
        let name = known?.name(of: endpoint.serverID)
        let live = LiveMailService(baseURL: endpoint.baseURL, auth: auth, transport: shared, options: options,
                                   savedName: name,
                                   onAdmissionLost: { [weak self] in await self?.admissionLost() },
                                   onUnreachable: { [weak self] in await self?.macNotAnswering() })
        macAddress = endpoint.baseURL
        macName = name
        refused = false
        failoverProblem = nil
        replace(with: live, phase: .mail, transport: shared)
        roster = known
        servingMac = endpoint.serverID
        unansweredMac = nil
        updateStandby()
        watchMacs()
        push = PushClient(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        asker = AskClient(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        receipts = ReceiptClient(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        askHistory = savedAskHistory
        let generation = self.generation
        Task { [weak self] in
            await live.start()
            let name = await live.macName()
            guard let self, self.generation == generation else { return }
            if let name, self.servingMac == endpoint.serverID { self.macName = name }
            // Then what the Mac says of the others, kept for when it stops answering.
            await self.considerReturn()
        }
    }

    private func replace(with service: any MailService, phase: Phase, transport: (any HTTPTransport)? = nil) {
        if let old = self.service as? LiveMailService {
            Task { await old.close() }
        }
        if let previous = activeTransport as? URLSessionTransport {
            previous.session.invalidateAndCancel()
        }
        activeTransport = transport
        self.service = service
        self.phase = phase
        generation += 1
        watching?.cancel()
        watching = nil
        if phase != .mail {
            push = nil
            servingMac = nil
            standby = nil
            failoverProblem = nil
            refused = false
            roster = nil
        }
        asker = nil
        receipts = nil
    }

    /// The Mac stopped letting this iPhone in (signed out there, or the key removed): Connect,
    /// with why. The saved pairing is wiped only when the Mac said for certain that it no longer
    /// knows this iPhone; anything less (a 401 that may pass) keeps it, so the next launch can
    /// carry on without a new scan.
    private func admissionLost() async {
        guard phase == .mail else { return }
        let removed = await manager?.state == .failed(.unknownOrRemovedDevice)
        guard phase == .mail else { return }
        savedAskHistory.clear()
        drawerOrder.reset()
        if removed { await forgetLocally() }
        notice = LiveMap.pairAgain
        macName = nil
        macAddress = nil
        replace(with: UnpairedMailService(), phase: .connect)
    }

    // MARK: Pairing

    /// A scanned or pasted link: pairs, then opens the mail. Returns a sentence when it didn't work
    /// (InboxRootView's `onPairingLink`).
    public func pair(link text: String) async -> String? {
        guard !busy else { return "Already connecting. Wait a moment." }
        busy = true
        defer { busy = false }
        let link: PairingLink
        do {
            link = try PairingLink(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return Self.sentence(for: error)
        }
        if phase == .demo { return "This build is showing the demo mail." }
        if let manager, await manager.endpoint != nil {
            // Paired before, and that pairing no longer works here: start clean.
            await forgetLocally()
        }
        guard let manager = makeManager() else { return Self.sentence(for: AuthError.secureStorageFailure) }
        do {
            try await manager.pair(with: link, deviceName: deviceName)
        } catch {
            return Self.sentence(for: error)
        }
        guard let endpoint = await manager.endpoint else { return Self.sentence(for: AuthError.invalidResponse) }
        notice = nil
        open(endpoint, manager: manager)
        return nil
    }

    static func sentence(for error: any Error) -> String {
        switch error as? AuthError {
        case .invalidPairingLink?: return "That isn't a pairing link from Inbox on your Mac."
        case .pairingCodeUnavailable?: return "That code was used or has expired. Make a new one on your Mac."
        case .networkFailure?: return "Your Mac couldn't be reached. Check that remote access is on there, then try again."
        case .rateLimited?: return "Your Mac is limiting sign-ins for now. Try again in a few minutes."
        case .unsupportedProtocol?: return "Inbox on this Mac is a version \(AppIdentity.displayName) can't talk to."
        case .operationInProgress?: return "Already connecting. Wait a moment."
        case .secureStorageFailure?: return "\(AppIdentity.displayName) couldn't use this iPhone's Keychain."
        case .unknownOrRemovedDevice?, .signedOutEverywhere?: return "Your Mac turned this iPhone away. Make a new code there and try again."
        case let auth?: return auth.errorDescription ?? "Connecting didn't work. Try again."
        case nil: return "Connecting didn't work. Try again."
        }
    }

    // MARK: Leaving

    /// The accounts on the paired Mac, for Settings.
    public func accounts() async -> [InboxUI.Account] {
        (try? await service.directory())?.accounts ?? []
    }

    /// Renames an account on the Mac. Answers a sentence when it couldn't.
    public func rename(account: InboxUI.AccountID, to name: String) async -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60 else { return "A name needs 1 to 60 characters." }
        guard let live = service as? LiveMailService else { return "Names can be changed once this iPhone is connected to your Mac." }
        do {
            try await live.renameAccount(account, to: name)
            return nil
        } catch InboxError.fault(.invalid) {
            return "Your Mac didn't accept that name. It may already be used by another account."
        } catch InboxError.fault(.full) {
            return "That name is already used on your Mac. Pick another."
        } catch {
            return "The name couldn't be changed. Check the connection to your Mac and try again."
        }
    }

    /// Signs this iPhone out on every Mac, then shows Connect. Returns a sentence when the Macs
    /// couldn't confirm it (this iPhone is signed out either way).
    @discardableResult
    public func signOut() async -> String? {
        guard phase == .mail || phase == .connect, let manager = makeManager() else { return nil }
        await unregisterPush()
        if let live = service as? LiveMailService { await live.close() }
        savedAskHistory.clear()
        drawerOrder.reset()
        var said: String?
        try? stores.roster.write(nil)
        do {
            try await manager.signOut()
        } catch AuthError.remoteSignOutUnconfirmed {
            said = "Signed out on this iPhone. Your Mac couldn't confirm it, so remove this iPhone in Inbox's Settings there."
        } catch {
            await forgetLocally()
            said = "Signed out on this iPhone. Your Mac couldn't be reached, so remove this iPhone in Inbox's Settings there."
        }
        notice = said
        switchingToMac = nil
        macName = nil
        macAddress = nil
        replace(with: UnpairedMailService(), phase: .connect)
        return said
    }

    /// Forgets the Mac on this iPhone alone, asking no Mac (for a Mac that's gone). The Mac still
    /// lists this iPhone until it's removed there.
    public func forgetThisMac() async {
        // The Mac would go on notifying a phone that forgot it: take the registration away while
        // the session still works, waiting a moment at most (a Mac that's gone doesn't answer).
        await unregisterPush()
        if let live = service as? LiveMailService { await live.close() }
        savedAskHistory.clear()
        drawerOrder.reset()
        await forgetLocally()
        notice = nil
        switchingToMac = nil
        macName = nil
        macAddress = nil
        replace(with: UnpairedMailService(), phase: .connect)
    }

    /// How long leaving waits for the Mac to drop this iPhone's push registration.
    @ObservationIgnored var unregisterTimeout: Duration = .seconds(3)

    /// Takes this iPhone's push registration away on the Mac in use and on every standby Mac in the
    /// roster, all at once, before the keys and the session go; gives up after `unregisterTimeout`.
    func unregisterPush() async {
        await unregisterPush(including: push)
    }

    private func forgetLocally() async {
        manager = nil
        stores.wipe()
    }

    // MARK: Foreground and background

    /// The scene became active or went to the background. Active: catch up (the service has no
    /// push). Background: close the stream.
    public func sceneActive(_ active: Bool) async {
        guard let live = service as? LiveMailService else { return }
        if active {
            await live.catchUp()
            await considerReturn()
        } else {
            await live.suspend()
        }
    }

    /// Whether a sign-in record is saved (tests).
    var hasSavedSession: Bool { (try? stores.sessions.read()) != nil }
}
