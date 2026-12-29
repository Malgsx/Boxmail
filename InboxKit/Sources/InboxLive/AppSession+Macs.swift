import Foundation
import InboxAPI
import InboxAuth
import InboxPush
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
///   once more (`GET /api/info`, no credential). Still nothing, or it answers but won't sign this
///   iPhone in (`SessionManager.refusal`: its list is a day old, or it has none for now; never that
///   the iPhone was removed): the other Macs are tried in
///   `MacRoster.failoverOrder`, signing in with this iPhone's key at each one's addresses, raced
///   150 ms apart, the last that worked first. The first to let it in is used: the mail, the event
///   stream, push registration, Ask and receipts all go on there (`bind`).
/// - On a backup, every minute and on coming to the foreground: once the Mac in use says the Mac
///   that leads the accounts answers and is in step, and nothing is under way here (no composer
///   open, no request out, no send in its undo window), the app goes back to it.
/// - Push: this iPhone stays registered on every Mac in the roster, not only the one in use
///   (`syncStandbyPush`), so a backup that takes over while the app is closed can notify it at
///   once. Link handoffs go only to the Mac in use. Going back to the main Mac leaves the backup's
///   registration in place; signing out and forgetting take every one away.
extension AppSession {
    /// The Mac in use seemed not to answer.
    func macNotAnswering() async {
        guard phase == .mail, !switching, let manager, let live = service as? LiveMailService else { return }
        if let last = lastFailedSwitch, ContinuousClock.now - last < failover.retryAfter { return }
        guard let current = await manager.endpoint else { return }
        switching = true
        defer { switching = false }
        let answers = await manager.answers(at: current, within: failover.probe)
        // A Mac that answers is stayed on, unless it won't sign this iPhone in: it may not for a long
        // time, and asking it alone for ever would leave a Mac that would untried.
        let why = answers ? await manager.refusal : nil
        if answers, why == nil { return }
        guard isStill(live) else { return }
        // Said once the others were tried too, and none let this iPhone in.
        func sayWhy() async {
            guard let why, isStill(live), await manager.refusal != nil,
                  let sentence = LiveMap.refusal(why, name: macName) else { return }
            failoverProblem = sentence
            refused = true
            await live.setRefusal(sentence)
        }
        guard let roster, roster.keyListed else {
            await sayWhy()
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
        await sayWhy()
        lastFailedSwitch = .now
    }

    /// On a backup: back to the Mac this iPhone belongs on (`MacRoster.preferred`: the person's
    /// pick, else the one that leads the accounts), once it answers, is in step, and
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
        // The backup's push registration stays: if the main Mac goes again while the app is closed,
        // the backup can notify this iPhone at once. The Mac it goes back to registers it again.
        do {
            let endpoint = try await manager.signIn(racing: candidates, stagger: failover.stagger, within: failover.reach)
            guard isStill(live) else { return }
            await bind(endpoint, live: live, manager: manager, unanswered: nil)
        } catch {
            // Staying here: its notifications again.
            if isStill(live) { macChanges += 1 }
        }
    }

    // MARK: Picking a Mac in Settings

    /// Moves to the Mac the person tapped and keeps it as their pick: the app goes back to it on
    /// its own after a failover, as it would to the automatic choice. Signs in there first; when
    /// that doesn't work, stays on the Mac in use, the pick unchanged, and says why. A follower
    /// Mac may be picked too, as long as it lets this iPhone in.
    @discardableResult
    public func selectMac(_ serverID: String, address: String = "") async -> Bool {
        guard phase == .mail, !switching, let manager, let live = service as? LiveMailService,
              let roster, roster.keyListed, roster.server(serverID) != nil else { return false }
        let automatic = address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let route = automatic ? nil : roster.machineEndpoint(address, for: serverID)
        guard automatic || route != nil else {
            failoverProblem = "Enter a secure host and optional port, without a path or password."
            return false
        }
        if servingMac == serverID && automatic {
            self.roster?.chosen = serverID
            saveRoster()
            failoverProblem = nil
            updateStandby()
            return true
        }
        switching = true
        switchingToMac = serverID
        failoverProblem = nil
        defer {
            switching = false
            switchingToMac = nil
        }
        let targetName = roster.name(of: serverID) ?? "that machine"
        let candidates = route.map { [$0] } ?? roster.endpoints(for: serverID)
        guard !candidates.isEmpty else {
            failoverProblem = "No address is known for \(targetName)."
            return false
        }
        do {
            let endpoint = try await manager.signIn(racing: candidates, stagger: failover.stagger, within: failover.reach)
            guard isStill(live) else { return false }
            if let route, route.trust == .key, !roster.endpoints(for: serverID).contains(route) {
                var routes = self.roster?.directRoutes ?? [:]
                routes[serverID] = route.baseURL.absoluteString
                self.roster?.directRoutes = routes
            }
            self.roster?.chosen = serverID
            await bind(endpoint, live: live, manager: manager, unanswered: nil)
            return true
        } catch AuthError.staleList {
            if isStill(live) { failoverProblem = Self.staleList(roster.name(of: serverID)) }
            return false
        } catch {
            guard isStill(live) else { return false }
            let currentName = servingMac.flatMap { roster.name(of: $0) } ?? macName ?? "this Mac"
            failoverProblem = "Couldn't connect to \(targetName). Staying on \(currentName)."
            return false
        }
    }

    /// Lets the app choose the Mac again: the pick is forgotten, and the app goes to the Mac it
    /// would choose itself once that one answers, is in step and nothing is under way here.
    public func useAutomaticMac() async {
        guard phase == .mail, roster != nil else { return }
        roster?.chosen = nil
        saveRoster()
        failoverProblem = nil
        updateStandby()
        await considerReturn()
    }

    /// Reads what the Mac in use says of the Macs, and keeps it if that Mac is trusted already.
    @discardableResult
    public func refreshRoster() async -> Bool {
        guard phase == .mail, let manager, let live = service as? LiveMailService,
              let endpoint = await manager.endpoint, let device = await manager.deviceIdentifier,
              let view = try? await manager.mesh(),
              isStill(live), await manager.endpoint == endpoint,
              let next = MacRoster.taking(view, toldBy: endpoint.serverID, deviceID: device, over: roster,
                                          paired: roster?.paired ?? endpoint.serverID) else { return false }
        // It let this iPhone in, so what was said of it is over.
        if refused {
            refused = false
            failoverProblem = nil
        }
        let before = Set(standbyMacs())
        if next != roster {
            roster = next
            saveRoster()
        }
        if let name = next.name(of: endpoint.serverID) { macName = name }
        updateStandby()
        // A Mac this iPhone wasn't registered on yet (one that joined, or the first roster read):
        // the notifications are registered again, there too.
        if !Set(standbyMacs()).isSubset(of: before) { macChanges += 1 }
        return true
    }

    // MARK: Push on the standby Macs

    /// The roster's Macs other than the one in use, when they list this iPhone's key (so it can
    /// sign in to them).
    func standbyMacs() -> [String] {
        guard let roster, roster.keyListed else { return [] }
        return roster.servers.map(\.id).filter { $0 != servingMac }
    }

    /// Leaves this iPhone's push registration on every standby Mac too, so whichever takes over can
    /// notify it straight away, even while the app is closed. Never with a link handoff: those go
    /// to the Mac in use alone. Each Mac is signed in to with this iPhone's key, on a session of its
    /// own that isn't kept; a Mac that doesn't answer or refuses is passed over, and nothing of the
    /// Mac in use (its session, failover, the pairing) is touched.
    public func syncStandbyPush(token: Data, environment: PushEnvironment, topic: String, prefs: PushPreferences) async {
        var standbyPrefs = prefs
        standbyPrefs.clearHandoffs()
        let outgoing = standbyPrefs
        await onEachStandby { client in
            try? await client.register(token: token, environment: environment, topic: topic, prefs: outgoing)
        }
    }

    /// Takes this iPhone's push registration away on every standby Mac, all at once, giving up after
    /// `unregisterTimeout`. Errors are passed over.
    public func unregisterStandbyPush() async {
        await unregisterPush(including: nil)
    }

    /// Takes the registration away on the Mac in use (`active`, when given) and on every standby
    /// Mac, together, giving up after `unregisterTimeout`.
    func unregisterPush(including active: PushClient?) async {
        let timeout = unregisterTimeout
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await withTaskGroup(of: Void.self) { both in
                    if let active { both.addTask { try? await active.unregister() } }
                    both.addTask { await self.onEachStandby { try? await $0.unregister() } }
                }
            }
            group.addTask { try? await Task.sleep(for: timeout) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Runs `operation` on each standby Mac at once, through a `PushClient` on a key session of
    /// its own there, raced over that Mac's addresses. Its HTTP session ends with it.
    private func onEachStandby(_ operation: @escaping @Sendable (PushClient) async -> Void) async {
        guard let manager, let roster else { return }
        let targets = standbyMacs().map { roster.endpoints(for: $0) }.filter { !$0.isEmpty }
        guard !targets.isEmpty else { return }
        let transport = self.transport
        let stagger = failover.stagger
        let reach = failover.reach
        await withTaskGroup(of: Void.self) { group in
            for candidates in targets {
                group.addTask {
                    guard let signedIn = try? await manager.temporarySession(racing: candidates, stagger: stagger, within: reach),
                          !Task.isCancelled else { return }
                    let way = transport(signedIn.endpoint)
                    defer { (way as? URLSessionTransport)?.session.invalidateAndCancel() }
                    let client = PushClient(baseURL: signedIn.endpoint.baseURL, auth: StaticAuth(signedIn.token), transport: way)
                    await operation(client)
                }
            }
        }
    }

    /// Everything bound to one Mac goes on at `endpoint` (signed in there already).
    private func bind(_ endpoint: AuthEndpoint, live: LiveMailService, manager: SessionManager, unanswered: String?) async {
        let auth = SessionAuth(manager: manager, endpoint: endpoint)
        let shared = transport(endpoint)
        let previous = activeTransport
        activeTransport = shared
        await live.rebind(baseURL: endpoint.baseURL, auth: auth, transport: shared, savedName: roster?.name(of: endpoint.serverID))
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
        refused = false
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
        LiveMap.refusal(AuthError.staleList, name: name ?? "other Mac") ?? ""
    }
}
/// A standby Mac's bearer for one errand: there is no renewing it (a 401 ends the errand).
private struct StaticAuth: LiveAuth {
    let bearer: String
    init(_ bearer: String) { self.bearer = bearer }
    func token() async throws -> String { bearer }
    func renew(rejected: String) async throws -> String { throw AuthError.notSignedIn }
}
