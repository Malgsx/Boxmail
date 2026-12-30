import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// `MailService` over a real Inbox service: InboxAPI's client, with InboxAuth's session behind
/// its bearer. One per paired Mac; `AppSession` makes it.
///
/// - Every action names the list it was shown in and the revision that list was read at. A
///   `Stale` answer is re-read (the conversation's summary and the directory's revision) and
///   sent once more only when the re-read shows the change still to make; a write is never sent
///   again after a failure that might have reached the Mac.
/// - `changes()` follows the event stream. After any reconnect the stream says
///   `refreshRequired`, which becomes a re-read of the directory, the list and the open
///   conversation. The service has no push, so `catchUp()` does the same on returning to the
///   foreground, with `NewMail`.
/// - A 401 is answered once by the session manager's key sign-in (`RenewingTransport`). One
///   that survives that, or a session the manager can't renew, ends this service: it says
///   `.notPaired` from then on and calls `onAdmissionLost` once, and its stream stops.
public actor LiveMailService: MailService {
    public struct Options: Sendable {
        /// The labels pinned as tabs beside the splits, by box id, in pin order. Upstream keeps pins
        /// in the desktop's own settings, which the service doesn't serve, so the phone has its own.
        public var pinnedLabels: [String]
        /// How many messages' text one opened conversation fetches ahead (one `Hydrate` each).
        public var hydrateAhead: Int
        /// Changes that arrive together are passed on together after this long: just enough to
        /// merge the notices of one change (the screens fold repeats themselves), not enough to be
        /// seen.
        public var coalesce: Duration
        public var reconnect: ReconnectPolicy
        public var now: @Sendable () -> Date
        /// The event stream down this long counts as the Mac not answering (`onUnreachable`).
        public var unreachableAfter: Duration
        /// A draft touched within this long counts as a composer still open (`isIdle`).
        public var draftQuiet: Duration

        public init(pinnedLabels: [String] = [], hydrateAhead: Int = 12, coalesce: Duration = .milliseconds(20),
                    reconnect: ReconnectPolicy = ReconnectPolicy(), now: @escaping @Sendable () -> Date = { Date() },
                    unreachableAfter: Duration = .seconds(5), draftQuiet: Duration = .seconds(120)) {
            self.pinnedLabels = pinnedLabels
            self.hydrateAhead = hydrateAhead
            self.coalesce = coalesce
            self.reconnect = reconnect
            self.now = now
            self.unreachableAfter = unreachableAfter
            self.draftQuiet = draftQuiet
        }
    }

    /// Where a row was last shown: the list's scope, the revision it was read at, and the list's
    /// query (the demo's changes are made against the view: `Act`).
    struct Shown: Sendable, Hashable {
        var key: WireKey
        var scope: BoxID
        var revision: UInt64
        var view: ViewQuery? = nil
    }

    struct DraftMemo: Sendable {
        var revision: Int64
        var account: WireAccountID
        var from: String?
        var attachments: [DraftAttachment]
        /// As the composer shows them: 'body' is the person's words only.
        var fields: DraftFields
        /// The quoted original, apart ("" when there is none).
        var quote: String
        /// What this iPhone has sent to be saved since the Mac last answered (newest last): a
        /// save whose answer never came back (the request was cut off, the connection dropped)
        /// may have been kept all the same, and is this iPhone's own, not a change on the Mac.
        var tried: [Tried] = []
    }

    struct Tried: Sendable, Equatable {
        var fields: DraftFields
        var quote: String
    }

    /// The Mac in use; another after `rebind`.
    public private(set) var baseURL: URL
    /// The client for the Mac in use. Read inside an operation that began before a `rebind`, it
    /// throws instead: nothing that operation does goes on at the other Mac (`sameMac`).
    var client: InboxClient {
        get throws {
            if let started = Self.startedOn, started != era { throw MailError(LiveMap.macChanged) }
            return bound
        }
    }
    private var bound: InboxClient
    private var transport: any HTTPTransport
    private var auth: any LiveAuth
    private let options: Options
    private let commandTimeout: TimeInterval
    private let onAdmissionLost: @Sendable () async -> Void
    private let onUnreachable: @Sendable () async -> Void
    /// Which Mac binding this is: bumped by each `rebind`.
    private var era: UInt64 = 0
    /// The binding an operation started on (`guarded`).
    @TaskLocal static var startedOn: UInt64?
    /// Operations under way, and when a draft was last touched or a message sent (`isIdle`).
    private var inFlight = 0
    private var lastDraftTouch: ContinuousClock.Instant?
    private var lastSend: ContinuousClock.Instant?
    private var downWatch: Task<Void, Never>?

    // What's known
    private var dir: DirectoryPage?
    private var dirGeneration: UInt64 = 0
    private var draftCount: Int?
    private var revision: UInt64 = 0
    private var mac: String?
    /// The Mac's name as this iPhone last knew it, said until the Mac gives its own.
    private var savedName: String?
    /// Why the Mac isn't letting this iPhone in (`setRefusal`), while the stream is down.
    private var refusal: String?
    private var macTries = 0
    private var loadingMacName = false
    private var shown: [UIConversationID: Shown] = [:]
    private var splitCache: [Place: [TabInfo]] = [:]
    private var epoch: UInt64 = 0
    private var newMailAfter: Int64?

    // The open conversation and its text
    private var open: UIConversationID?
    private var openGeneration: UInt64 = 0
    private var bodyFailures: [WireMessageID: String] = [:]
    private var attempted: Set<WireMessageID> = []
    private var hydrating: [UIConversationID: Task<Void, Never>] = [:]
    /// Messages' HTML as the service gave it (nil: it has none). Messages don't change, so
    /// each is asked for once; the cache is dropped whole past `htmlBudget` bytes.
    private var htmlCache: [WireMessageID: HtmlBody?] = [:]
    private var htmlBytes = 0
    private var htmlRefused: Set<WireMessageID> = []
    private var loadingHTML: Set<WireMessageID> = []
    static let htmlBudget = 32 * 1024 * 1024
    /// The most messages one read asks HTML for (the newest first).
    static let htmlPerRead = 16

    // Writing
    private var drafts: [WireDraftID: DraftMemo] = [:]
    private var draftQueues: [WireDraftID: Task<Void, Never>] = [:]
    private var discarded: [WireDraftID: Int64] = [:]
    private var holds: [SubmissionID: WireDraftID] = [:]

    // The stream and who listens
    private var stream: LiveMap.Stream = .connecting
    private var suspended = false
    private var lost = false
    private var pump: Task<Void, Never>?
    private var listeners: [UUID: AsyncStream<MailChange>.Continuation] = [:]
    private var pending: [MailChange] = []
    private var flush: Task<Void, Never>?

    /// - Parameters:
    ///   - baseURL: the endpoint's origin.
    ///   - auth: the bearer and its renewal.
    ///   - transport: the HTTP (`LiveTransport.urlSession(for:)` in the app; a stub in tests).
    ///   - savedName: the Mac's name as last known, for while it doesn't answer.
    ///   - onAdmissionLost: called once when this device is no longer let in.
    ///   - onUnreachable: called when the Mac seems not to answer (the stream down for
    ///     `unreachableAfter`, or a request that found nothing there): the app checks, and may move
    ///     to another of the person's Macs (`rebind`). Never for a refusal (401) or a fault.
    public init(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport, options: Options = Options(),
                commandTimeout: TimeInterval = 60, savedName: String? = nil,
                onAdmissionLost: @escaping @Sendable () async -> Void = {},
                onUnreachable: @escaping @Sendable () async -> Void = {}) {
        self.baseURL = baseURL
        self.auth = auth
        let renewing = RenewingTransport(inner: transport, auth: auth)
        self.transport = renewing
        self.options = options
        self.commandTimeout = commandTimeout
        self.savedName = savedName
        self.onAdmissionLost = onAdmissionLost
        self.onUnreachable = onUnreachable
        bound = InboxClient(baseURL: baseURL, transport: renewing, commandTimeout: commandTimeout) { try await auth.token() }
    }

    // MARK: Another Mac

    /// Goes on at another of the person's Macs: a new client on its address, with its own session.
    /// Nothing read from the Mac before is kept (its revisions, rows, drafts' revisions, held
    /// sends and arrivals are that Mac's own); the screens are told to read everything again,
    /// the open conversation too. An operation under way finishes or fails where it began, and is
    /// never sent again here: the person sees the usual error and tries again.
    public func rebind(baseURL: URL, auth: any LiveAuth, transport: any HTTPTransport, savedName: String? = nil) {
        era &+= 1
        let renewing = RenewingTransport(inner: transport, auth: auth)
        self.baseURL = baseURL
        self.auth = auth
        self.transport = renewing
        bound = InboxClient(baseURL: baseURL, transport: renewing, commandTimeout: commandTimeout) { try await auth.token() }
        pump?.cancel()
        pump = nil
        downWatch?.cancel()
        downWatch = nil
        hydrating.values.forEach { $0.cancel() }
        hydrating.removeAll()
        dir = nil
        dirGeneration &+= 1
        draftCount = nil
        revision = 0
        shown.removeAll()
        splitCache.removeAll()
        newMailAfter = nil
        mac = nil
        self.savedName = savedName
        refusal = nil
        macTries = 0
        bodyFailures.removeAll()
        attempted.removeAll()
        htmlRefused.removeAll()
        loadingHTML.removeAll()
        drafts.removeAll()
        draftQueues.removeAll()
        discarded.removeAll()
        holds.removeAll()
        lost = false
        stream = .connecting
        refreshAll()
        if !suspended { ensurePump() }
    }

    /// Nothing under way that moving to another Mac would cut into: no request out, no draft
    /// touched lately (a composer open), no send still in its undo window.
    public var isIdle: Bool {
        let now = ContinuousClock.now
        if inFlight > 0 { return false }
        if let t = lastDraftTouch, now - t < options.draftQuiet { return false }
        if let t = lastSend, now - t < .seconds(SendHold.seconds + 5) { return false }
        return true
    }

    // MARK: Lifecycle

    /// Opens the event stream if it isn't open. `changes()` does this too.
    public func start() {
        suspended = false
        ensurePump()
    }

    /// Closes the event stream (the app went to the background: iOS would cut it anyway, and a
    /// device has eight streams in all). `catchUp()` opens it again.
    public func suspend() {
        suspended = true
        pump?.cancel()
        pump = nil
        downWatch?.cancel()
        downWatch = nil
        stream = .connecting
        hydrating.values.forEach { $0.cancel() }
        hydrating.removeAll()
    }

    /// Ends the service for good: the stream, the work in flight and the listeners.
    public func close() {
        suspend()
        flush?.cancel()
        flush = nil
        for c in listeners.values { c.finish() }
        listeners.removeAll()
    }

    /// Back in the foreground: the stream again, unread arrivals since the last look (`NewMail`),
    /// and a re-read of what's on screen. Returns how many unread messages arrived meanwhile.
    @discardableResult
    public func catchUp() async -> Int {
        guard !lost else { return 0 }
        suspended = false
        ensurePump()
        // What's on screen is read again at once; the count of what arrived meanwhile follows.
        refreshAll()
        var arrived = 0
        do {
            if let after = newMailAfter {
                let page = try await bound.newMail(after: after)
                arrived = page.items.count
                newMailAfter = page.last
            } else {
                newMailAfter = try await bound.newMail(after: 0, limit: 1).last
            }
        } catch {
            if Admission.lost(error) { await loseAdmission() }
            else if Reach.lost(error) { await unreachable() }
        }
        return arrived
    }

    /// Whether this service can no longer reach the Mac as this device (pair again).
    public var admissionLost: Bool { lost }

    /// The Mac's own name (`GET /api/mesh`'s server for `self`), once known.
    public func macName() async -> String? {
        await loadMacName()
        return mac
    }

    /// What the screens say while the stream is down, in place of "Reconnecting…": why the Mac isn't
    /// letting this iPhone in. Gone by itself once the stream is up.
    func setRefusal(_ why: String?) {
        guard refusal != why, why == nil || stream != .up else { return }
        refusal = why
        enqueue(.connection)
    }

    // MARK: Changes

    public func changes() -> AsyncStream<MailChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: MailChange.self, bufferingPolicy: .bufferingNewest(64))
        let key = UUID()
        listeners[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(key) }
        }
        ensurePump()
        return stream
    }

    private func removeListener(_ key: UUID) { listeners[key] = nil }

    /// Passes changes on, a moment later, each once.
    func enqueue(_ changes: MailChange...) {
        for c in changes where !pending.contains(c) { pending.append(c) }
        guard flush == nil else { return }
        let wait = options.coalesce
        flush = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            await self?.deliver()
        }
    }

    /// Changes an account's display name on the Mac; the drawer and lists then read it again.
    public func renameAccount(_ id: InboxUI.AccountID, to name: String) async throws {
        try await bound.renameAccount(LiveID.account(id), to: name)
        for c in listeners.values { c.yield(.directory); c.yield(.list) }
    }

    private func deliver() {
        flush = nil
        let out = pending
        pending.removeAll()
        for change in out {
            for c in listeners.values { c.yield(change) }
        }
    }

    /// Everything on screen is to be read again (a reconnect, a missed broadcast, the foreground).
    private func refreshAll() {
        // The directory is read again (`.directory`), but the one known still serves the list's
        // query meanwhile: the list doesn't wait on the directory's round trip first.
        htmlRefused.removeAll()
        var changes: [MailChange] = [.directory, .list, .connection]
        if let open { changes.append(.conversation(open)) }
        for c in changes where !pending.contains(c) { pending.append(c) }
        enqueue()
    }

    private func ensurePump() {
        guard pump == nil, !lost, !suspended else { return }
        let client = bound
        let policy = options.reconnect
        pump = Task { [weak self] in
            var delay = policy.initialDelay
            while !Task.isCancelled {
                var readyAt: Date?
                do {
                    for try await event in client.events(policy: policy) {
                        guard let self else { return }
                        if case .ready = event, readyAt == nil { readyAt = Date() }
                        await self.handle(event)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self else { return }
                    if await self.streamFailed(error) { return }
                }
                if let readyAt, Date().timeIntervalSince(readyAt) >= 15 {
                    delay = policy.initialDelay
                }
                if Task.isCancelled { return }
                guard let self else { return }
                await self.streamDown()
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, policy.maxDelay)
            }
        }
    }

    /// The stream ended on what its own retrying can't fix. True when nothing can (pair again).
    private func streamFailed(_ error: any Error) async -> Bool {
        if Admission.lost(error) {
            await loseAdmission()
            return true
        }
        return false
    }

    private func streamDown() {
        if stream != .down {
            stream = .down
            enqueue(.connection)
        }
        // Down for a while: the Mac may be gone, not just a moment's dropped connection.
        guard downWatch == nil, !suspended, !lost else { return }
        let wait = options.unreachableAfter
        let era = self.era
        downWatch = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.stillDown(era)
        }
    }

    private func stillDown(_ era: UInt64) async {
        downWatch = nil
        guard era == self.era, stream != .up, !suspended, !lost else { return }
        await unreachable()
    }

    /// Tells the app the Mac may not be answering (it checks before doing anything).
    private func unreachable() async {
        guard !lost else { return }
        await onUnreachable()
    }

    private func loseAdmission() async {
        guard !lost else { return }
        lost = true
        pump?.cancel()
        pump = nil
        hydrating.values.forEach { $0.cancel() }
        hydrating.removeAll()
        enqueue(.connection)
        await onAdmissionLost()
    }

    func handle(_ event: ServiceEvent) {
        switch event {
        case .ready:
            let was = stream
            stream = .up
            refusal = nil
            downWatch?.cancel()
            downWatch = nil
            // The Mac sends refresh_required after every (re)connect: that reloads; this only
            // tells the screens the stream is up (one reload, not two).
            if was != .up { enqueue(.connection) }
        case .refreshRequired:
            refreshAll()
        case .notice(.changed(let c)):
            revision = max(revision, c.revision)
            if c.directory { enqueue(.directory, .connection) }
            if c.list { enqueue(.list) }
            if let open, let key = LiveID.key(open) {
                // Any notice naming the open conversation may be a receipt that changed (the Mac
                // sends one then, with or without new messages): its receipts are read at once.
                if c.threads.contains(key) || (c.wholeAccount && c.accounts.contains(key.account)) { enqueue(.receipts(open)) }
                if c.touches(key) { enqueue(.conversation(open)) }
            }
        case .notice(.account(let account, let state, _)):
            if var page = dir, let i = page.accounts.firstIndex(where: { $0.id == account }) {
                page.accounts[i].sync = state
                dir = page
            }
            enqueue(.directory, .connection)
        case .outgoing(let change):
            if holds[change.id] != nil, change.state != "held" {
                holds[change.id] = nil
                if change.state != "canceled" { enqueue(.sent(LiveID.outgoing(change.id))) }
            }
            enqueue(.list, .directory)
        case .draft:
            enqueue(.directory)
        case .disconnected, .stopped, .startupFailed:
            streamDown()
        default:
            break
        }
    }

    // MARK: Plumbing

    /// Maps a failure for the screens, noticing on the way when it means pairing again.
    private func fail(_ error: any Error) async -> any Error {
        if error is CancellationError { return error }
        if Admission.lost(error) {
            await loseAdmission()
        } else if Reach.lost(error) {
            // Not waited on: the error is shown now; the app looks into it meanwhile.
            Task { [weak self] in await self?.unreachable() }
        }
        return LiveMap.mailError(error, mac: mac ?? savedName)
    }

    /// Runs one operation for the screens on the Mac bound now: should the app move to another
    /// Mac meanwhile, the rest of it doesn't go on there (`client` throws).
    private func guarded<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        if lost { throw MailError(LiveMap.pairAgain) }
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            return try await Self.$startedOn.withValue(era) { try await work() }
        } catch {
            throw await fail(error)
        }
    }

    private func touchedDraft() { lastDraftTouch = .now }

    private func currentDirectory() async throws -> DirectoryPage {
        if let dir { return dir }
        return try await readDirectory()
    }

    private func readDirectory() async throws -> DirectoryPage {
        dirGeneration &+= 1
        let gen = dirGeneration
        let page = try await client.directory()
        // A newer read is out: it keeps the stored page. This one is still answered with what it
        // read unless the stored one is newer, so a read right after a change (a rename) never
        // gets the page from before it.
        guard gen == dirGeneration else {
            if let dir, dir.revision > page.revision { return dir }
            return page
        }
        let first = dir == nil
        dir = page
        revision = max(revision, page.revision)
        if first { enqueue(.connection) }
        return page
    }

    private func account(_ id: WireAccountID) -> WireAccount? {
        dir?.accounts.first { $0.id == id }
    }

    private var offline: Bool {
        if case .offline? = dir?.network { return true }
        return false
    }

    private func remember(_ rows: [Summary], scope: BoxID, revision: UInt64, view: ViewQuery? = nil) {
        if shown.count > 4_000 { shown.removeAll(keepingCapacity: true) }
        for s in rows { shown[LiveID.conversation(s.key)] = Shown(key: s.key, scope: scope, revision: revision, view: view) }
        self.revision = max(self.revision, revision)
    }

    private func loadMacName() async {
        guard mac == nil, !loadingMacName, macTries < 3, !lost else { return }
        loadingMacName = true
        macTries += 1
        defer { loadingMacName = false }
        struct Mesh: Decodable {
            struct Server: Decodable { let id: String; let name: String? }
            let me: String?
            let servers: [Server]
            enum CodingKeys: String, CodingKey { case me = "self", servers }
        }
        let era = self.era
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent("api/mesh"))
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(try await auth.token())", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 20
            let (data, head) = try await transport.data(for: request)
            guard head.status == 200 else { return }
            let mesh = try JSONDecoder().decode(Mesh.self, from: data)
            guard era == self.era else { return }
            if let name = mesh.servers.first(where: { $0.id == mesh.me })?.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                mac = name
                enqueue(.connection)
            }
        } catch {
            if Admission.lost(error) { await loseAdmission() }
        }
    }

    // MARK: Reading

    public func directory() async throws -> MailDirectory {
        try await guarded {
            let client = try self.client
            async let rows = try? client.draftRows(limit: 100)
            let page = try await readDirectory()
            if let rows = await rows { draftCount = rows.filter { $0.draftID != nil }.count }
            return LiveMap.directory(page, drafts: draftCount, now: options.now())
        }
    }

    public func connection() async -> ConnectionState {
        if lost { return ConnectionState(macName: mac, status: .notPaired) }
        ensurePump()
        // The first ask waits for the name (one local request); a look already out isn't waited on.
        await loadMacName()
        if lost { return ConnectionState(macName: mac, status: .notPaired) }
        if stream == .down, let refusal { return ConnectionState(macName: mac ?? savedName, status: .refused(refusal)) }
        return ConnectionState(macName: mac ?? savedName, status: LiveMap.status(dir, stream: stream, now: options.now()))
    }

    public func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> InboxUI.ListPage {
        try await guarded {
            let page = try await currentDirectory()
            if place == .drafts { return try await draftsPage(cursor: cursor, page: page) }
            return try await viewPage(place: place, tab: tab, cursor: cursor, limit: limit, directory: page)
        }
    }

    private func draftsPage(cursor: PageCursor?, page: DirectoryPage) async throws -> UIListPage {
        guard cursor == nil else { return UIListPage(rows: [], next: nil, tabs: []) }
        let rows = try await client.draftRows(limit: 100)
        let mapped = rows.compactMap { r in LiveMap.draftRow(r, account: page.accounts.first { $0.id == r.account }) }
        draftCount = mapped.count
        return UIListPage(rows: mapped, next: nil, tabs: [])
    }

    private func query(place: Place, tab: ListTab?, after: String?, epoch: UInt64, limit: Int, directory: DirectoryPage) throws -> (ViewQuery, BoxID) {
        if place.hasTabs, case .label(let l)? = tab {
            let box = LiveID.box(l)
            return (ViewQuery(preset: .column, route: Route(scope: .mailbox(box), all: true), epoch: epoch, after: after, limit: limit), box)
        }
        guard let scope = LiveMap.scope(for: place, in: directory), let box = scope.boxID ?? LiveMap.box(for: place, in: directory) else {
            throw MailError(Words.targetGone)
        }
        if place.hasTabs {
            // The inbox's splits (style.md "Tabs": `PresetId::Splits`), one split at a time.
            let route = Route(scope: scope, all: false, tab: LiveMap.tabID(tab))
            return (ViewQuery(preset: .splits, route: route, epoch: epoch, after: after, limit: limit), box)
        }
        // Anywhere else, the one desktop layout's list (layout.rs: Column, with `all`).
        return (ViewQuery(preset: .column, route: Route(scope: scope, all: true), epoch: epoch, after: after, limit: limit), box)
    }

    private func viewPage(place: Place, tab: ListTab?, cursor: PageCursor?, limit: Int, directory: DirectoryPage) async throws -> UIListPage {
        var after: String?
        var queryEpoch: UInt64
        if let cursor, let cut = cursor.rawValue.firstIndex(of: "|"), let e = UInt64(cursor.rawValue[..<cut]) {
            queryEpoch = e
            after = String(cursor.rawValue[cursor.rawValue.index(after: cut)...])
        } else {
            epoch &+= 1
            queryEpoch = epoch
        }
        var (q, box) = try query(place: place, tab: tab, after: after, epoch: queryEpoch, limit: limit, directory: directory)
        let page: WireListPage
        var restarted = false
        do {
            page = try await client.view(q)
        } catch InboxError.fault(.stale) where after != nil {
            // The cursor is from another revision: read from the top as far as this page reached,
            // and ask the screens to read the list again. Rows already shown are dropped there.
            let reached = after.flatMap { $0.split(separator: ":").last.flatMap { Int($0) } } ?? 0
            epoch &+= 1
            queryEpoch = epoch
            (q, box) = try query(place: place, tab: tab, after: nil, epoch: queryEpoch,
                                 limit: min(InboxLimits.viewLimit.upperBound, reached + limit), directory: directory)
            page = try await client.view(q)
            restarted = true
        }
        let conversations = page.conversations
        var shownQuery = q
        shownQuery.after = nil
        remember(conversations, scope: box, revision: page.revision, view: shownQuery)
        let rows = conversations.map { s in LiveMap.row(s, account: directory.accounts.first { $0.id == s.key.account }) }
        var tabs: [TabInfo] = []
        if place.hasTabs {
            var splits: [TabInfo]
            if tab?.isSplit ?? true {
                splits = LiveMap.splitTabs(page)
                splitCache[place] = splits
            } else {
                splits = splitCache[place] ?? [TabInfo(tab: .important, title: "Important", unread: 0, total: 1),
                                               TabInfo(tab: .other, title: "Other", unread: 0, total: 1)]
            }
            let pins = pinnedTabs(place: place, directory: directory)
            if splits.isEmpty && !pins.isEmpty {
                // An inbox with nothing in it, beside pinned labels: its own name (strip.rs).
                splits = [TabInfo(tab: .important, title: LiveMap.directory(directory, drafts: nil, now: options.now()).name(of: place), unread: 0, total: 0)]
            }
            tabs = splits + pins
        }
        if restarted { enqueue(.list) }
        return UIListPage(rows: rows, next: page.next.map { PageCursor("\(queryEpoch)|\($0)") }, tabs: tabs)
    }

    /// The pinned labels of the inbox on screen (every account's in All inboxes), in pin order
    /// (strip.rs `pins`), counted as the drawer counts them.
    private func pinnedTabs(place: Place, directory: DirectoryPage) -> [TabInfo] {
        let account: WireAccountID?
        switch place {
        case .inbox(let a): account = LiveID.account(a)
        default: account = nil
        }
        // The app's own pins, then the ones the person chose on this iPhone (PinnedLabels).
        var ids = options.pinnedLabels
        for id in PinnedLabels.current() where !ids.contains(id) { ids.append(id) }
        return ids.compactMap { id in
            guard let b = directory.boxes.first(where: { $0.id.rawValue == id }), account == nil || b.account == account else { return nil }
            let unsettled = directory.accounts.first { $0.id == b.account }.map(LiveMap.climbing) ?? false
            let name = b.leaf.trimmingCharacters(in: .whitespaces).isEmpty ? b.name : b.leaf
            return TabInfo(tab: .label(LiveID.label(b.id)), title: name, unread: unsettled ? 0 : b.count.unread, total: b.count.total)
        }
    }

    /// A conversation's messages, following 'next' for long ones (at most four pages).
    private func readAll(_ key: WireKey) async throws -> (ReaderPage, [ReaderMessage]) {
        let (first, messages, _) = try await readPages(key)
        return (first, messages)
    }

    /// As 'readAll', with the cursor each message's page was read at (nil for the first).
    private func readPages(_ key: WireKey) async throws -> (ReaderPage, [ReaderMessage], [WireMessageID: String]) {
        var page = try await client.reader(key)
        let first = page
        // The rest of a long conversation is read where the first page says it is now.
        let key = first.key
        var messages = page.messages
        var cursors: [WireMessageID: String] = [:]
        var pages = 1
        while let next = page.next, pages < 4 {
            page = try await client.reader(key, after: next)
            messages += page.messages
            for m in page.messages { cursors[m.id] = next }
            pages += 1
        }
        return (first, messages, cursors)
    }

    /// The HTML of a conversation's messages whose text is here, newest first: from the cache,
    /// else one 'ReaderWithBodies' per page naming the messages wanted (api.md: bodies are
    /// answered for the page's own messages). A refusal leaves those messages as text.
    private func htmlBodies(_ key: WireKey, messages: [ReaderMessage], cursors: [WireMessageID: String]) async -> [WireMessageID: HtmlBody] {
        var out: [WireMessageID: HtmlBody] = [:]
        var wanted: [String: [WireMessageID]] = [:]
        var asked = 0
        for m in messages.reversed() {
            switch m.text {
            case .here, .noText, .unknown: break
            case .notFetched: continue
            }
            if let cached = htmlCache[m.id] {
                if let body = cached { out[m.id] = body }
                continue
            }
            // A message that is only plain text has no HTML to ask for.
            if m.header.mime?.lowercased() == "text/plain" { continue }
            if !m.header.parts.isEmpty, !m.header.parts.contains(where: { $0.mime.lowercased() == "text/html" }),
               m.header.mime?.lowercased().hasPrefix("multipart/") != true { continue }
            guard !htmlRefused.contains(m.id), !loadingHTML.contains(m.id), asked < Self.htmlPerRead else { continue }
            asked += 1
            wanted[cursors[m.id] ?? "", default: []].append(m.id)
        }
        for (cursor, ids) in wanted.sorted(by: { $0.key < $1.key }) {
            let freshIDs = ids.filter { htmlCache[$0] == nil && !loadingHTML.contains($0) }
            guard !freshIDs.isEmpty else { continue }
            loadingHTML.formUnion(freshIDs)
            defer { loadingHTML.subtract(freshIDs) }
            do {
                let answer = try await client.readerWithBodies(key, after: cursor.isEmpty ? nil : cursor, bodies: freshIDs)
                for id in freshIDs {
                    let body = answer.body(for: id)
                    keepHTML(body, for: id)
                    if let body { out[id] = body }
                }
            } catch {
                if Admission.lost(error) { await loseAdmission() }
                htmlRefused.formUnion(freshIDs)
            }
        }
        return out
    }

    /// The conversation an open answered with: the key asked for, or where its mail is now when
    /// the Mac says so (a reply that landed in a short-lived thread and was merged). The one
    /// place to read the Mac's answer for it.
    /// The Mac answers an old key with the page of the conversation the mail is in now (its
    /// `key`, with `moved_from` naming the old one); `key` is authoritative either way.
    static func current(_ page: ReaderPage) -> WireKey { page.key }

    /// Where a message is now, for a conversation id that no longer opens: the newest arrivals
    /// first (they pair messages with conversations), then the newest conversations of its
    /// account, read for the message.
    public func locate(message: InboxUI.MessageID, account: InboxUI.AccountID, notIn dead: InboxUI.ConversationID) async throws -> InboxUI.ConversationID? {
        try await guarded {
            let wanted = LiveID.message(message)
            let deadKey = LiveID.key(dead)
            if let last = try? await client.newMail(after: 0, limit: 1).last,
               let page = try? await client.newMail(after: max(0, last - Self.locateArrivals), limit: Int(Self.locateArrivals)),
               let hit = page.items.last(where: { $0.message == wanted }), hit.key != deadKey {
                return LiveID.conversation(hit.key)
            }
            let directory = try await currentDirectory()
            let rows = (try? await viewPage(place: .allMail, tab: nil, cursor: nil, limit: 20, directory: directory).rows) ?? []
            let candidates = rows.compactMap { LiveID.key($0.id) }
                .filter { $0.account == LiveID.account(account) && $0 != deadKey }
                .prefix(Self.locateReads)
            for key in candidates {
                guard let page = try? await client.reader(key) else { continue }
                if page.messages.contains(where: { $0.id == wanted }) { return LiveID.conversation(Self.current(page)) }
            }
            return nil
        }
    }

    /// How many of the newest arrivals, and how many conversations, `locate` looks through.
    static let locateArrivals: Int64 = 300
    static let locateReads = 8

    /// Whether some message here may have HTML not yet asked for.
    private func missingHTML(_ messages: [ReaderMessage]) -> Bool {
        messages.contains { m in
            if case .notFetched = m.text { return false }
            if htmlCache[m.id] != nil || htmlRefused.contains(m.id) || loadingHTML.contains(m.id) { return false }
            if m.header.mime?.lowercased() == "text/plain" { return false }
            return m.header.parts.isEmpty || m.header.parts.contains { $0.mime.lowercased() == "text/html" }
                || m.header.mime?.lowercased().hasPrefix("multipart/") == true
        }
    }

    /// The HTML already here, without asking.
    private func cachedHTML(_ messages: [ReaderMessage]) -> [WireMessageID: HtmlBody] {
        var out: [WireMessageID: HtmlBody] = [:]
        for m in messages { if case let body?? = htmlCache[m.id] { out[m.id] = body } }
        return out
    }

    /// Asks for the HTML a reload went without, then has the screens read the conversation again
    /// (from the cache this time) if it's still open.
    private func fetchHTMLThenTell(_ id: UIConversationID, key: WireKey, messages: [ReaderMessage], cursors: [WireMessageID: String]) async {
        let before = cachedHTML(messages).count
        let got = await htmlBodies(key, messages: messages, cursors: cursors)
        if open == id, got.count > before { enqueue(.conversation(id)) }
    }

    private static func htmlSize(_ body: HtmlBody?) -> Int {
        (body?.html.utf8.count ?? 0) + (body?.inlineImages.reduce(0) { $0 + $1.bytes.count } ?? 0)
    }

    private func keepHTML(_ body: HtmlBody?, for id: WireMessageID) {
        if let existing = htmlCache[id] {
            htmlBytes = max(0, htmlBytes - Self.htmlSize(existing))
        }
        let size = Self.htmlSize(body)
        if htmlBytes + size > Self.htmlBudget {
            htmlCache.removeAll()
            htmlBytes = 0
        }
        htmlCache[id] = .some(body)
        htmlBytes += size
    }

    public func conversation(_ id: InboxUI.ConversationID) async throws -> Conversation {
        try await guarded {
            guard let key = LiveID.key(id) else { throw MailError(Words.targetGone) }
            // Read again while it's open (a new message came): the messages show at once, and
            // HTML the reader doesn't have yet follows with another `.conversation`.
            let reload = open == id
            if open != id {
                openGeneration &+= 1
                for (other, task) in hydrating where other != id { task.cancel(); hydrating[other] = nil }
                open = id
            }
            let gen = openGeneration
            _ = try await currentDirectory()
            let page: ReaderPage
            let messages: [ReaderMessage]
            let cursors: [WireMessageID: String]
            do {
                (page, messages, cursors) = try await readPages(key)
            } catch InboxError.fault(.invalid) {
                throw MailError(Words.targetGone)
            }
            if var seen = shown[id], page.revision > seen.revision {
                seen.revision = page.revision
                shown[id] = seen
            }
            revision = max(revision, page.revision)
            // The Mac may answer with the conversation where the mail is now: that key is used
            // from here on (the screens adopt the answer's id).
            let liveKey = Self.current(page)
            let liveID = LiveID.conversation(liveKey)
            if liveKey != key {
                if gen == openGeneration { open = liveID }
                // Where it was listed carries over: actions go by the current key from here on.
                if shown[liveID] == nil, let seen = shown[id] {
                    shown[liveID] = Shown(key: liveKey, scope: seen.scope, revision: max(seen.revision, page.revision), view: seen.view)
                }
                if let task = hydrating[id] { hydrating[id] = nil; hydrating[liveID] = hydrating[liveID] ?? task }
            }
            fetchAhead(liveID, key: liveKey, messages: messages)
            let bodies: [WireMessageID: HtmlBody]
            if reload, missingHTML(messages) {
                bodies = cachedHTML(messages)
                Task { [weak self] in await self?.fetchHTMLThenTell(liveID, key: liveKey, messages: messages, cursors: cursors) }
            } else {
                bodies = await htmlBodies(liveKey, messages: messages, cursors: cursors)
            }
            return LiveMap.conversation(page, messages: messages, account: account(liveKey.account),
                                        failures: bodyFailures, offline: offline, bodies: bodies)
        }
    }

    /// Fetches the text of a conversation's messages that aren't here, newest first, one at a
    /// time, each once; the screens hear `.conversation` as each comes.
    private func fetchAhead(_ id: UIConversationID, key: WireKey, messages: [ReaderMessage]) {
        guard hydrating[id] == nil, !offline else { return }
        if attempted.count > 5_000 { attempted.removeAll() }
        let wanted = messages.reversed()
            .filter { $0.text.isNotFetched && $0.header.fetchable && bodyFailures[$0.id] == nil && !attempted.contains($0.id) }
            .prefix(max(0, options.hydrateAhead))
            .map(\.id)
        guard !wanted.isEmpty, let client = try? self.client else { return }
        hydrating[id] = Task { [weak self] in
            for message in wanted {
                if Task.isCancelled { break }
                do {
                    try await client.hydrate(key, message: message)
                    await self?.markAttempted(message)
                } catch is CancellationError {
                    break
                } catch {
                    await self?.markAttempted(message)
                    await self?.bodyFailed(message, error)
                }
                await self?.enqueue(.conversation(id))
            }
            await self?.fetchDone(id)
        }
    }

    private func markAttempted(_ message: WireMessageID) { attempted.insert(message) }

    private func fetchDone(_ id: UIConversationID) { hydrating[id] = nil }

    private func bodyFailed(_ message: WireMessageID, _ error: any Error) async {
        if Admission.lost(error) { await loseAdmission(); return }
        if bodyFailures.count > 2_000 { bodyFailures.removeAll() }
        if case InboxError.fault(let f) = error {
            bodyFailures[message] = f == .invalid ? "This message couldn't be downloaded." : LiveMap.faultSentence(f)
        } else {
            bodyFailures[message] = LiveMap.mailError(error, mac: mac).message
        }
    }

    public func reloadBody(_ message: InboxUI.MessageID, in conversation: InboxUI.ConversationID) async throws -> InboxUI.MessageBody {
        try await guarded {
            guard let key = LiveID.key(conversation) else { throw MailError(Words.targetGone) }
            let wire = LiveID.message(message)
            bodyFailures[wire] = nil
            attempted.insert(wire)
            if let existing = htmlCache.removeValue(forKey: wire) {
                htmlBytes = max(0, htmlBytes - Self.htmlSize(existing))
            }
            htmlRefused.remove(wire)
            do {
                try await client.hydrate(key, message: wire)
            } catch InboxError.fault(let f) {
                let why = f == .invalid ? "This message couldn't be downloaded." : LiveMap.faultSentence(f)
                bodyFailures[wire] = why
                return .failed(reason: why)
            }
            let (_, messages) = try await readAll(key)
            guard let m = messages.first(where: { $0.id == wire }) else { throw MailError(Words.targetGone) }
            let body = LiveMap.body(m, failure: nil, offline: offline)
            if case .loading = body { return .failed(reason: LiveMap.notDownloaded) }
            // Read again for its HTML too, now that its text is here.
            enqueue(.conversation(conversation))
            return body
        }
    }

    public func search(_ query: String, limit: Int) async throws -> [ListRow] {
        try await guarded {
            let text = query.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return [] }
            let page = try await currentDirectory()
            let found = try await client.search(text, scope: .live, limit: min(max(1, limit), 100))
            var seen = Set<WireKey>()
            // The first `top` hits are listed again in date order: each conversation once.
            let rows = found.hits.map(\.row).filter { seen.insert($0.key).inserted }
            remember(rows, scope: .live, revision: found.revision)
            return rows.map { s in LiveMap.row(s, account: page.accounts.first { $0.id == s.key.account }) }
        }
    }

    public func people(matching query: String, account: InboxUI.AccountID?, limit: Int) async throws -> [PersonSuggestion] {
        try await guarded {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, limit > 0 else { return [] }
            let wireAccount = account.map(LiveID.account)
            let hits = try await client.people(account: wireAccount, query: trimmed, limit: min(max(1, limit), 32))
            return hits.map { PersonSuggestion(name: $0.name, address: $0.address) }
        }
    }

    // MARK: Acting

    public func setRead(_ ids: [InboxUI.ConversationID], read: Bool) async throws {
        try await guarded {
            for id in ids { _ = try await submit(id, .read(read)) }
            enqueue(.directory)
        }
    }

    public func setStarred(_ id: InboxUI.ConversationID, starred: Bool) async throws {
        try await guarded {
            _ = try await submit(id, .star(starred))
            enqueue(.directory)
        }
    }

    public func archive(_ id: InboxUI.ConversationID) async throws -> UndoToken {
        try await guarded {
            let done = try await submit(id, .archive)
            enqueue(.directory)
            return done.token
        }
    }

    public func trash(_ id: InboxUI.ConversationID) async throws -> UndoToken {
        try await guarded {
            let done = try await submit(id, .trash)
            enqueue(.directory)
            return done.token
        }
    }

    public func move(_ id: InboxUI.ConversationID, to label: LabelID) async throws -> UndoToken {
        try await guarded {
            let done = try await submit(id, .move(collection: LiveID.box(label).rawValue))
            enqueue(.directory)
            return done.token
        }
    }

    public func setSpam(_ id: InboxUI.ConversationID, spam: Bool) async throws -> UndoToken {
        try await guarded {
            let done = try await submit(id, .spam(spam))
            enqueue(.directory)
            return done.token
        }
    }

    public func setLabel(_ id: InboxUI.ConversationID, label: LabelID, apply: Bool) async throws -> UndoToken {
        try await guarded {
            let done = try await submit(id, .label(collection: LiveID.box(label).rawValue, apply: apply))
            enqueue(.directory)
            return done.token
        }
    }

    // MARK: Folders and labels

    /// The account, writable, with how its labels are spoken of.
    private func labelAccount(_ id: InboxUI.AccountID) async throws -> (WireAccount, AccountKind) {
        let page = try await currentDirectory()
        guard let a = page.accounts.first(where: { $0.id == LiveID.account(id) }) else {
            throw MailError("That account isn't on your Mac anymore.")
        }
        if LiveMap.readOnly(a) { throw MailError(Words.readOnlyLine) }
        return (a, LiveMap.kind(a))
    }

    /// A label command, its failures worded for labels.
    private func labelChange(kind: AccountKind, _ work: () async throws -> (undo: Int64, label: BoxID)) async throws -> (undo: Int64, label: BoxID) {
        do {
            let done = try await work()
            enqueue(.directory, .list)
            return done
        } catch {
            if error is CancellationError || Admission.lost(error) { throw error }
            throw LiveMap.labelError(error, kind: kind, mac: mac)
        }
    }

    private static func cleanName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func signature(for account: InboxUI.AccountID) async throws -> RichSignature? {
        try await guarded {
            let answer = try await client.send(.getSignature(account: account.rawValue))
            guard Self.startedOn == era else { throw MailError(LiveMap.macChanged) }
            guard case .signature(let wire) = answer else {
                throw InboxError.unexpectedAnswer(expected: "Signature", got: answer.name)
            }
            guard let wire else {
                if let legacy = Signature.legacy(for: account) { return legacy }
                Signature.store(nil, for: account)
                return nil
            }
            let image = wire.image.flatMap { value -> SignatureImage? in
                guard let data = Data(base64Encoded: value.data) else { return nil }
                let image = SignatureImage(mime: value.mime, data: data, width: 140, height: 140)
                return image.isValid ? image : nil
            }
            // A different device may have changed only the logo or markup.
            if let cached = Signature.rich(for: account), SignatureBuilder.plainText(for: cached) == wire.text,
               SignatureBuilder.html(for: cached) == wire.html, cached.image?.data == image?.data,
               cached.image?.mime == image?.mime { return cached }
            let signature = SignatureBuilder.parse(text: wire.text, html: wire.html, image: image)
            Signature.store(signature, for: account)
            return signature
        }
    }

    public func saveSignature(_ signature: RichSignature?, for account: InboxUI.AccountID) async throws {
        try await guarded {
            let value = signature?.isEmpty == false ? signature : nil
            if let image = value?.image, !image.isValid { throw MailError("Choose a PNG, JPEG or GIF up to 256 KB.") }
            let image = value?.image.map { SignatureImageWire(mime: $0.mime, data: $0.data.base64EncodedString()) }
            let answer = try await client.send(.setSignature(account: account.rawValue,
                text: value.map(SignatureBuilder.plainText) ?? "", html: value.map(SignatureBuilder.html) ?? "", image: image))
            guard Self.startedOn == era else { throw MailError(LiveMap.macChanged) }
            guard case .configured = answer else {
                throw InboxError.unexpectedAnswer(expected: "Configured", got: answer.name)
            }
            Signature.store(value, for: account)
        }
    }

    public func nestedFolders(enabled: Bool?) async throws -> Bool {
        try await guarded {
            guard case .nestedFolders(let on) = try await client.send(.nestedFolders(enabled: enabled)) else {
                throw MailError(Words.labelsUnsupported)
            }
            return on
        }
    }

    public func createLabel(account: InboxUI.AccountID, name: String) async throws -> MailLabel {
        try await guarded {
            let (a, kind) = try await labelAccount(account)
            let clean = Self.cleanName(name)
            guard !clean.isEmpty else { throw MailError(Words.badLabelName(kind)) }
            if kind == .imap, clean.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) { throw MailError(Words.badLabelName(kind)) }
            let done = try await labelChange(kind: kind) { try await client.createLabel(account: a.id, name: clean) }
            let leaf = clean.split(separator: "/").last.map(String.init)
            return MailLabel(id: LiveID.label(done.label), name: clean, depth: max(0, clean.split(separator: "/").count - 1),
                             leaf: leaf == clean ? nil : leaf)
        }
    }

    @discardableResult
    public func renameLabel(account: InboxUI.AccountID, label: LabelID, to name: String) async throws -> UndoToken {
        try await guarded {
            let (a, kind) = try await labelAccount(account)
            let clean = Self.cleanName(name)
            guard !clean.isEmpty else { throw MailError(Words.badLabelName(kind)) }
            if kind == .imap, clean.contains("/") { throw MailError(Words.slashInFolder) }
            let done = try await labelChange(kind: kind) {
                try await client.renameLabel(account: a.id, label: LiveID.box(label), name: clean)
            }
            // UndoLabel works on Gmail labels only; IMAP folder rename is immediate without undo.
            return kind == .google ? LiveID.labelUndo(done.undo) : .noChange
        }
    }

    @discardableResult
    public func deleteLabel(account: InboxUI.AccountID, label: LabelID) async throws -> UndoToken {
        try await guarded {
            let (a, kind) = try await labelAccount(account)
            let done = try await labelChange(kind: kind) { try await client.deleteLabel(account: a.id, label: LiveID.box(label)) }
            return kind == .google ? LiveID.labelUndo(done.undo) : .noChange
        }
    }

    public func undo(_ token: UndoToken) async throws {
        try await guarded {
            if let undo = LiveID.labelOperation(token) {
                _ = try await client.undoLabel(undo)
            } else if let op = LiveID.operation(token) {
                try await client.undoMail(op)
            } else if let op = LiveID.localOperation(token) {
                let answer = try await client.send(.undo(op))
                guard case .undone = answer else { throw InboxError.unexpectedAnswer(expected: "Undone", got: answer.name) }
            } else {
                return
            }
            enqueue(.list, .directory)
        }
    }

    /// Whether a conversation's summary already shows the action done.
    static func satisfied(_ action: MailAction, by facts: Card) -> Bool {
        switch action {
        case .read(let read): facts.unread == !read
        case .star(let star): facts.starred == star
        default: false
        }
    }

    /// What an action did: the operation to undo, and whether it was the engine's own (the demo's
    /// mail, `Act`/`Undo`) or an account's (`SubmitMail`/`UndoMail`).
    struct Done: Sendable, Equatable {
        var op: OperationID?
        var local: Bool
        var token: UndoToken { local ? LiveID.localUndo(op) : LiveID.undo(op) }
    }

    static func edit(_ action: MailAction) -> Edit? {
        switch action {
        case .read(let b): .read(b)
        case .star(let b): .star(b)
        case .archive: .archive
        case .trash: .trash
        default: nil
        }
    }

    private func sendAction(_ key: WireKey, scope: BoxID, view: ViewQuery?, local: Bool, revision: UInt64, action: MailAction) async throws -> OperationID? {
        let command: Command
        if local, let edit = Self.edit(action) {
            // The demo's mail changes on this Mac alone, against the list it was shown in
            // (mail/mod.rs `mail_action`: synthetic accounts have no SubmitMail).
            let shownIn = view ?? ViewQuery(preset: .column, route: Route(scope: .mailbox(scope), all: true), epoch: epoch, limit: 25)
            command = .act(.thread(key), view: shownIn, revision: revision, edit: edit)
        } else {
            command = .submitMail(key, scope: scope, revision: revision, action: action)
        }
        // A key of its own for this one attempt: a retry after Stale is a new attempt (Stale
        // means nothing was done), and nothing is retried after a failure that may have landed.
        let answer = try await client.send(command, idempotencyKey: UUID().uuidString.lowercased())
        switch answer {
        case .action(let op), .bulk(let op, _): return op
        case .noChange: return nil
        default: throw InboxError.unexpectedAnswer(expected: "Action", got: answer.name)
        }
    }

    /// One action on one conversation, at the revision its row was shown at, in the list it was
    /// shown in. Stale: read the summary again; gone, or already so, ends there; else once more at
    /// the current revision.
    func submit(_ id: InboxUI.ConversationID, _ action: MailAction) async throws -> Done {
        guard let key = LiveID.key(id) else { throw MailError(Words.targetGone) }
        let page = try await currentDirectory()
        let account = page.accounts.first(where: { $0.id == key.account })
        if let account, LiveMap.readOnly(account) {
            throw MailError(Words.readOnlyLine)
        }
        let local = account?.info.kind == "synthetic"
        let seen = shown[id]
        let scope = seen?.scope ?? page.boxes(of: key.account).first { LiveMap.Role($0.role) == .inbox }?.id ?? .live
        let at = seen?.revision ?? revision
        do {
            return Done(op: try await sendAction(key, scope: scope, view: seen?.view, local: local, revision: at, action: action), local: local)
        } catch InboxError.fault(.stale) {
            let answer = try await client.send(.summaries(scope: scope, keys: [key]))
            guard case .summaries(let found) = answer, let now = found.first(where: { $0.key == key }) else {
                throw MailError(Words.targetGone)
            }
            if Self.satisfied(action, by: now.facts) { return Done(op: nil, local: local) }
            let fresh = try await readDirectory()
            shown[id] = Shown(key: key, scope: scope, revision: fresh.revision, view: seen?.view)
            do {
                return Done(op: try await sendAction(key, scope: scope, view: seen?.view, local: local, revision: fresh.revision, action: action), local: local)
            } catch InboxError.fault(.stale) {
                throw MailError(LiveMap.faultSentence(.stale))
            }
        }
    }

    // MARK: Writing

    private func memo(_ d: WireDraft) {
        let (fields, quote) = Self.parts(d)
        drafts[d.id] = DraftMemo(revision: d.revision, account: d.account, from: d.from, attachments: d.attachments, fields: fields, quote: quote)
    }

    /// A draft's fields with the person's words alone, and its quote (DraftText.split).
    static func parts(_ d: WireDraft) -> (DraftFields, String) {
        let split = DraftText.split(body: d.fields.body, quote: d.quote)
        var fields = d.fields
        fields.body = split.body
        return (fields, split.quote ?? "")
    }

    private func mapped(_ d: WireDraft) -> UIDraft {
        LiveMap.draft(d, account: account(d.account))
    }

    /// Runs one draft's commands one after another: a save, its discard and its send never pass
    /// each other with an old revision.
    private func serialized<T: Sendable>(_ id: WireDraftID, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = draftQueues[id]
        let task = Task<T, any Error> {
            await previous?.value
            return try await work()
        }
        draftQueues[id] = Task { _ = try? await task.value }
        // Not cut off when the caller is cancelled (the composer cancels its pending save as Send
        // is tapped): a request stopped mid-way may have reached the Mac, which then holds a
        // revision this iPhone never heard of. It finishes, and what follows waits its turn.
        return try await task.value
    }

    public func newDraft(_ kind: DraftKind) async throws -> InboxUI.Draft {
        touchedDraft()
        return try await guarded {
            let page = try await currentDirectory()
            let d: WireDraft
            switch kind {
            case .new:
                guard let a = LiveMap.defaultSender(page.accounts) else { throw MailError(Words.noSender) }
                d = try await client.beginDraft(account: a.id, mode: .new, id: .make())
            case .newFrom(let chosen):
                // The directory as it is now: the choice was made from what the screens last read.
                let fresh = try await readDirectory()
                guard let a = fresh.accounts.first(where: { $0.id == LiveID.account(chosen) }) else {
                    throw MailError("That account isn't on your Mac anymore.")
                }
                guard LiveMap.canSend(a) else { throw MailError(Words.cantSendFrom(a.info.name)) }
                d = try await client.beginDraft(account: a.id, mode: .new, id: .make())
            case .reply(let cid), .replyAll(let cid), .forward(let cid):
                guard let key = LiveID.key(cid) else { throw MailError(Words.targetGone) }
                let (_, messages) = try await readAll(key)
                let mode: ComposeMode
                switch kind {
                case .forward: mode = .forward
                case .replyAll: mode = .replyAll
                default: mode = .reply
                }
                guard let parent = mode == .forward ? messages.last : (messages.last { !$0.fromMe } ?? messages.last) else {
                    throw MailError(Words.targetGone)
                }
                d = try await client.beginDraft(account: key.account, mode: mode, parent: parent.id, id: .make())
            }
            memo(d)
            var ui = mapped(d)
            switch kind {
            case .reply(let cid), .replyAll(let cid): ui.replyTo = cid
            default: break
            }
            return ui
        }
    }

    public func draft(_ id: InboxUI.DraftID) async throws -> InboxUI.Draft {
        touchedDraft()
        return try await guarded {
            let d = try await client.getDraft(LiveID.draft(id))
            memo(d)
            return mapped(d)
        }
    }

    public func saveDraft(_ draft: InboxUI.Draft) async throws -> InboxUI.Draft {
        touchedDraft()
        return try await guarded {
            let id = LiveID.draft(draft.id)
            let d = try await serialized(id) { [self] in try await self.save(draft) }
            return mapped(d)
        }
    }

    /// Saves the screens' fields over the draft's last revision. Stale: the draft as it is now;
    /// if what it says is still what this phone last saw, the save goes once more at its new
    /// revision; if someone changed it on the Mac, it isn't overwritten.
    private func save(_ draft: UIDraft) async throws -> WireDraft {
        let id = LiveID.draft(draft.id)
        if let at = discarded.removeValue(forKey: id) {
            // Undo of a discard: the draft comes back first.
            let answer = try await client.send(.undoDiscardDraft(id, revision: at))
            if case .draft(let back) = answer { memo(back) }
        }
        if drafts[id] == nil { memo(try await client.getDraft(id)) }
        guard let known = drafts[id] else { throw MailError("This draft isn't here anymore.") }
        var fields = known.fields
        fields.to = draft.to
        fields.cc = draft.cc
        fields.bcc = draft.bcc
        fields.subject = draft.subject
        fields.body = draft.body
        // Only what the phone chose, else what the Mac said: never a field an older Mac refuses.
        fields.askReceipt = draft.askReceipt ?? known.fields.askReceipt
        let quote = draft.quoted ?? ""
        if fields == known.fields, quote == known.quote { return try await client.getDraft(id) }
        // The words and the quote apart, as upstream's desktop saves (SaveDraftParts): the engine
        // makes the message's text the words, a blank line, then the quote, once.
        // Noted before it goes: if its answer is lost, the Mac may have it all the same.
        let trying = Tried(fields: fields, quote: quote)
        drafts[id]?.tried.removeAll { $0 == trying }
        drafts[id]?.tried.append(trying)
        if let n = drafts[id]?.tried.count, n > 8 { drafts[id]?.tried.removeFirst(n - 8) }
        do {
            let saved = try await client.saveDraftParts(id, revision: known.revision, fields: fields, quote: quote, from: known.from)
            memo(saved)
            return saved
        } catch InboxError.fault(.stale) {
            let current = try await client.getDraft(id)
            let now = Self.parts(current)
            if now.0 == fields, now.1 == quote {
                memo(current)
                return current
            }
            // Still what this iPhone last saw, or something it sent itself whose answer was lost:
            // saved over. Anything else was written on the Mac, and isn't overwritten.
            let own = (drafts[id]?.tried ?? known.tried).contains(Tried(fields: now.0, quote: now.1))
            guard (now.0 == known.fields && now.1 == known.quote) || own else {
                throw MailError("This draft was changed on your Mac. Open it again to see what's there.")
            }
            let saved = try await client.saveDraftParts(id, revision: current.revision, fields: fields, quote: quote, from: current.from)
            memo(saved)
            return saved
        }
    }

    public func attach(to draft: InboxUI.Draft, name: String, mime: String, data: Data) async throws -> InboxUI.Draft {
        // Refused here, before anything at all is sent: the command's frame can hold no more.
        guard data.count <= InboxLimits.maxAttachBytes else { throw MailError(AttachLimit.tooBig) }
        touchedDraft()
        return try await guarded {
            let id = LiveID.draft(draft.id)
            let d = try await serialized(id) { [self] in try await self.attachNow(draft, name: name, mime: mime, data: data) }
            return mapped(d)
        }
    }

    /// What's typed goes first, so the draft on the Mac is the one on screen; then the file.
    private func attachNow(_ draft: UIDraft, name: String, mime: String, data: Data) async throws -> WireDraft {
        _ = try await save(draft)
        do {
            let attached = try await client.attachBytes(draft: LiveID.draft(draft.id), name: name, mime: mime, bytes: data, id: UUID().uuidString.lowercased())
            memo(attached.draft)
            return attached.draft
        } catch InboxError.requestTooLarge {
            throw MailError(AttachLimit.tooBig)
        }
    }

    public func removeAttachment(_ fileID: String, from draft: InboxUI.Draft) async throws -> InboxUI.Draft {
        touchedDraft()
        return try await guarded {
            let id = LiveID.draft(draft.id)
            let d = try await serialized(id) { [self] in try await self.detachNow(id, file: fileID) }
            return mapped(d)
        }
    }

    private func detachNow(_ id: WireDraftID, file: String) async throws -> WireDraft {
        let after = try await client.removeAttachment(draft: id, id: file)
        memo(after)
        return after
    }

    public func discardDraft(_ id: InboxUI.DraftID) async throws {
        lastDraftTouch = nil
        try await guarded {
            let wire = LiveID.draft(id)
            try await serialized(wire) { [self] in try await self.discard(wire) }
            enqueue(.directory, .list)
        }
    }

    private func discard(_ id: WireDraftID) async throws {
        let at: Int64
        if let known = drafts[id]?.revision { at = known } else { at = try await client.getDraft(id).revision }
        do {
            _ = try await client.send(.discardDraft(id, revision: at))
            discarded[id] = at
        } catch InboxError.fault(.stale) {
            // The person asked for it gone, and Undo can bring it back: once more as it is now.
            let current = try await client.getDraft(id)
            _ = try await client.send(.discardDraft(id, revision: current.revision))
            discarded[id] = current.revision
        }
        drafts[id] = nil
        if discarded.count > 200 { discarded.removeAll() }
    }

    public func send(_ draft: InboxUI.Draft) async throws -> OutgoingHold {
        lastSend = .now
        lastDraftTouch = nil
        return try await guarded {
            let id = LiveID.draft(draft.id)
            let outgoing = try await serialized(id) { [self] in try await self.sendNow(draft) }
            holds[outgoing.id] = id
            drafts[id] = nil
            draftQueues[id] = nil
            let due = outgoing.dueMs > 0 ? Date(ms: outgoing.dueMs)
                : outgoing.waiting?.nextTryMs.map(Date.init(ms:)) ?? options.now().addingTimeInterval(SendHold.seconds)
            enqueue(.directory)
            let subject = outgoing.draft.fields.subject.isEmpty ? draft.subject : outgoing.draft.fields.subject
            return OutgoingHold(id: LiveID.outgoing(outgoing.id), until: due, subject: LiveMap.subject(subject))
        }
    }

    private func sendNow(_ draft: UIDraft) async throws -> Outgoing {
        let id = LiveID.draft(draft.id)
        let targetID: WireDraftID
        let targetRevision: Int64
        let targetParts: (DraftFields, String)
        let targetFrom: String?
        let targetAttachments: [DraftAttachment]
        // Fast path: when autosave already persisted these exact fields, send in a single round trip
        // instead of fetching or re-saving the draft first.
        if discarded[id] == nil, let known = drafts[id],
           known.fields.to == draft.to,
           known.fields.cc == draft.cc,
           known.fields.bcc == draft.bcc,
           known.fields.subject == draft.subject,
           known.fields.body == draft.body,
           known.fields.askReceipt == (draft.askReceipt ?? known.fields.askReceipt),
           known.quote == (draft.quoted ?? "") {
            targetID = id
            targetRevision = known.revision
            targetParts = (known.fields, known.quote)
            targetFrom = known.from
            targetAttachments = known.attachments
        } else {
            let saved = try await save(draft)
            targetID = saved.id
            targetRevision = saved.revision
            targetParts = Self.parts(saved)
            targetFrom = saved.from
            targetAttachments = saved.attachments
        }
        func attempt(_ revision: Int64) async throws -> Outgoing {
            let answer = try await client.send(.sendDraft(targetID, revision: revision), idempotencyKey: UUID().uuidString.lowercased())
            guard case .submission(let o) = answer else { throw InboxError.unexpectedAnswer(expected: "Submission", got: answer.name) }
            return o
        }
        do {
            return try await attempt(targetRevision)
        } catch InboxError.fault(.stale) {
            // Sent only if the draft still says what the person sent (including From and attachments).
            let current = try await client.getDraft(targetID)
            let now = Self.parts(current)
            guard now.0 == targetParts.0, now.1 == targetParts.1,
                  current.from == targetFrom, current.attachments == targetAttachments else {
                throw MailError("This draft was changed on your Mac. Open it again to see what's there.")
            }
            return try await attempt(current.revision)
        }
    }

    public func undoSend(_ id: OutgoingID) async throws -> InboxUI.Draft {
        try await guarded {
            guard let sid = LiveID.submission(id) else { throw MailError("It was sent already.") }
            let answer: Answer
            do {
                answer = try await client.undoSend(sid)
            } catch InboxError.fault(.stale), InboxError.fault(.invalid) {
                holds[sid] = nil
                throw MailError("It was sent already.")
            }
            let draftID = holds.removeValue(forKey: sid)
            enqueue(.directory)
            if case .draft(let d) = answer {
                memo(d)
                return mapped(d)
            }
            guard let draftID else { throw MailError("It was sent already.") }
            let d = try await client.getDraft(draftID)
            memo(d)
            return mapped(d)
        }
    }

    // MARK: For tests

    func shownState(_ id: UIConversationID) -> Shown? { shown[id] }
    var streamState: LiveMap.Stream { stream }
    var pendingChanges: [MailChange] { pending }
}
