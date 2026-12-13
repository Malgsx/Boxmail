import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// How quickly the app looks for another of the person's Macs, and comes back.
public struct FailoverTiming: Sendable {
    /// How long the Mac in use has to answer a check before it counts as gone.
    public var probe: Duration
    /// Between starting one address of a Mac and the next (upstream's desktop: 150 ms).
    public var stagger: Duration
    /// How long signing in to one Mac may take, all its addresses together.
    public var reach: Duration
    /// After no other Mac could be used, how long before trying again.
    public var retryAfter: Duration
    /// How often a backup Mac in use checks whether the Mac this iPhone belongs on is back.
    public var returnEvery: Duration

    public init(probe: Duration = .seconds(4), stagger: Duration = .milliseconds(150), reach: Duration = .seconds(6),
                retryAfter: Duration = .seconds(20), returnEvery: Duration = .seconds(60)) {
        self.probe = probe
        self.stagger = stagger
        self.reach = reach
        self.retryAfter = retryAfter
        self.returnEvery = returnEvery
    }
}

/// Moving between the person's Macs (a Mac mini and a MacBook Air joined in a mesh, say).
///
/// - The roster (`MacRoster`) is read from the Mac in use (`GET /api/mesh`, over its signed-in
///   session) whenever the mail opens, comes to the foreground or moves, and kept in the Keychain.
/// - When the Mac in use seems not to answer (`LiveMailService.onUnreachable`: its stream down for
///   a few seconds, or a request that found no Mac there; never a 401 or a fault), it is checked
///   once more (`GET /api/info`, no credential). Still nothing: the other Macs are tried in
///   `MacRoster.failoverOrder`, signing in with this iPhone's key at each one's addresses, raced
///   150 ms apart, the last that worked first. The first to let it in is used: the mail, the event
///   stream, push registration, Ask and receipts all go on there (`bind`).
/// - On a backup, every minute and on coming to the foreground: once the Mac in use says the Mac
///   that leads the accounts answers and is in step, and nothing is under way here (no composer
///   open, no request out, no send in its undo window), the app goes back to it.
extension AppSession {
    /// The Mac in use seemed not to answer.
    func macNotAnswering() async {
        guard phase == .mail, !switching, let manager, let live = service as? LiveMailService else { return }
        if let last = lastFailedSwitch, ContinuousClock.now - last < failover.retryAfter { return }
        guard let current = await manager.endpoint else { return }
        switching = true
        defer { switching = false }
        if await manager.answers(at: current, within: failover.probe) { return }
        guard isStill(live), let roster, roster.keyListed else {
            lastFailedSwitch = .now
            return
        }
        for id in roster.failoverOrder(from: current.serverID) {
            let candidates = roster.endpoints(for: id)
            guard !candidates.isEmpty else { continue }
            do {
                let endpoint = try await manager.signIn(racing: candidates, stagger: failover.stagger, within: failover.reach)
                guard isStill(live) else { return }
                await bind(endpoint, live: live, manager: manager, unanswered: current.serverID)
                return
            } catch AuthError.staleList {
                failoverProblem = Self.staleList(roster.name(of: id))
            } catch {
                guard isStill(live) else { return }
            }
        }
        lastFailedSwitch = .now
    }

    /// On a backup: back to the Mac that leads the accounts, once it answers, is in step, and
    /// nothing is under way here. Also reads the roster again on any Mac.
    func considerReturn() async {
        guard phase == .mail, !switching, let manager, let live = service as? LiveMailService else { return }
        await refreshRoster()
        guard isStill(live), !switching, let roster, roster.keyListed,
              let current = await manager.endpoint,
              let target = roster.returnTarget(from: current.serverID),
              await live.isIdle else { return }
        let candidates = roster.endpoints(for: target)
        switching = true
        defer { switching = false }
        guard await anyAnswers(candidates, manager: manager), isStill(live), await live.isIdle else { return }
        // The backup stops notifying this iPhone; the Mac it goes back to registers it again.
        await unregisterPush()
        do {
            let endpoint = try await manager.signIn(racing: candidates, stagger: failover.stagger, within: failover.reach)
            guard isStill(live) else { return }
            await bind(endpoint, live: live, manager: manager, unanswered: nil)
        } catch {
            // Staying here: its notifications again.
            if isStill(live) { macChanges += 1 }
        }
    }

    /// Reads what the Mac in use says of the Macs, and keeps it if that Mac is trusted already.
    func refreshRoster() async {
        guard phase == .mail, let manager, let live = service as? LiveMailService,
              let endpoint = await manager.endpoint, let device = await manager.deviceIdentifier,
              let view = try? await manager.mesh(),
              isStill(live), await manager.endpoint == endpoint,
              let next = MacRoster.taking(view, toldBy: endpoint.serverID, deviceID: device, over: roster,
                                          paired: roster?.paired ?? endpoint.serverID) else { return }
        if next != roster {
            roster = next
            saveRoster()
        }
        if let name = next.name(of: endpoint.serverID) { macName = name }
        updateStandby()
    }

    /// Everything bound to one Mac goes on at `endpoint` (signed in there already).
    private func bind(_ endpoint: AuthEndpoint, live: LiveMailService, manager: SessionManager, unanswered: String?) async {
        let auth = SessionAuth(manager: manager, endpoint: endpoint)
        let shared = transport(endpoint)
        let previous = activeTransport
        activeTransport = shared
        await live.rebind(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        await push?.rebind(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        await (asker as? AskClient)?.rebind(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        await (receipts as? ReceiptClient)?.rebind(baseURL: endpoint.baseURL, auth: auth, transport: shared)
        // What was still out to the Mac left behind ends here, and is not sent again.
        if let previous = previous as? URLSessionTransport { previous.session.invalidateAndCancel() }
        macAddress = endpoint.baseURL
        servingMac = endpoint.serverID
        unansweredMac = unanswered
        macName = roster?.name(of: endpoint.serverID)
        roster?.worked(endpoint)
        saveRoster()
        failoverProblem = nil
        lastFailedSwitch = nil
        updateStandby()
        macChanges += 1
        let generation = self.generation
        Task { [weak self] in
            await self?.refreshRoster()
            guard let self, self.generation == generation, self.macName == nil else { return }
            self.macName = await live.macName()
        }
    }

    func updateStandby() {
        guard let roster, let serving = servingMac, let home = roster.preferred, home != serving else {
            standby = nil
            return
        }
        let name = roster.name(of: home).map { "your \($0)" } ?? "your other Mac"
        let state = roster.server(home)?.state
        if state == "unreachable" || (unansweredMac == home && state != "connected") {
            standby = "backup; \(name) isn't answering"
        } else {
            standby = "backup"
        }
    }

    func watchMacs() {
        watching?.cancel()
        let every = failover.returnEvery
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: every)
                if Task.isCancelled { return }
                await self?.considerReturn()
            }
        }
    }

    private func anyAnswers(_ candidates: [AuthEndpoint], manager: SessionManager) async -> Bool {
        let probe = failover.probe
        return await withTaskGroup(of: Bool.self) { group in
            for candidate in candidates { group.addTask { await manager.answers(at: candidate, within: probe) } }
            for await answered in group where answered {
                group.cancelAll()
                return true
            }
            return false
        }
    }

    private func isStill(_ live: LiveMailService) -> Bool {
        phase == .mail && (service as? LiveMailService) === live
    }

    private func saveRoster() {
        try? MacRosterStore(stores.roster).save(roster)
    }

    static func staleList(_ name: String?) -> String {
        "\(name.map { "Your \($0)" } ?? "Your other Mac") hasn't heard from your other Macs for a day, so it can't let this iPhone in. Open Inbox there to bring it up to date."
    }
}