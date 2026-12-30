import Foundation
import Observation

public enum LoadState: Sendable, Hashable {
    case loading, loaded
    case failed(String)
}

/// The mailbox: the place and tab on screen, its rows and paging, the drawer, the open
/// conversation, the composer, search and the notice. One per app.
@MainActor @Observable
public final class InboxModel {
    public let service: any MailService
    public let notices: NoticeCenter
    /// The order the person dragged the drawer's rows into.
    public let drawerOrder: DrawerOrder
    /// Read receipts for sent mail (nil: none shown).
    @ObservationIgnored public var receiptSource: (any ReceiptSource)?
    @ObservationIgnored var receiptInterval: Duration = .seconds(5)
    @ObservationIgnored var receiptBackoff: Duration = .seconds(15)
    public private(set) var clock: MailClock {
        didSet { sectionsCache = nil }
    }
    @ObservationIgnored private let clockSource: @MainActor () -> MailClock
    @ObservationIgnored private let preferredSender: @MainActor () -> AccountID?
    @ObservationIgnored private let signature: @MainActor (AccountID) -> String

    public private(set) var directory: MailDirectory?
    public private(set) var connection = ConnectionState(macName: nil, status: .connecting)
    public private(set) var place: Place = .allInboxes
    public private(set) var tab: ListTab? = .important
    public private(set) var tabInfos: [TabInfo] = []
    public private(set) var rows: [ListRow] = [] {
        didSet { sectionsCache = nil }
    }
    /// The list's day sections, built when first read after the rows or the clock change (not on
    /// every change: a bulk update touches the rows many times).
    public var sections: [ListSection] {
        let rows = self.rows, clock = self.clock   // read here, so views follow both
        if let cached = sectionsCache { return cached }
        let built = ListRules.sections(rows, clock: clock)
        sectionsCache = built
        return built
    }
    @ObservationIgnored private var sectionsCache: [ListSection]?
    public private(set) var nextCursor: PageCursor?
    public private(set) var listState: LoadState = .loading
    public private(set) var loadingMore = false
    private(set) var selection: Set<ConversationID>?
    private(set) var applyingSelection = false

    public var drawerOpen = false
    /// The drawer's folded folders and sections, kept between launches.
    public private(set) var folded = FoldedFolders(defaults: .standard)
    public func toggleFolded(_ id: String) {
        folded.toggle(id)
        folded.save(to: .standard)
    }
    public private(set) var conversation: ConversationModel?
    public private(set) var compose: ComposeModel?

    public var searching = false
    public var searchQuery = ""
    public private(set) var searchResults: [ListRow]?

    @ObservationIgnored let pageSize: Int
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var minuteTicker: Task<Void, Never>?
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var settledGeneration = 0
    @ObservationIgnored private var discarded: [DraftID: Draft] = [:]
    /// Drafts put away whose save failed, kept as they were for the notice's Undo.
    @ObservationIgnored private var unsaved: [DraftID: ComposeModel] = [:]
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(service: any MailService, pageSize: Int = 25,
                clock: @escaping @MainActor () -> MailClock = { .current },
                now: @escaping @MainActor () -> Date = { Date() },
                preferredSender: @escaping @MainActor () -> AccountID? = { DefaultSender.current() },
                signature: @escaping @MainActor (AccountID) -> String = { Signature.text(for: $0) },
                drawerOrder: DrawerOrder = .standard) {
        self.drawerOrder = drawerOrder
        self.preferredSender = preferredSender
        self.signature = signature
        self.service = service
        self.pageSize = pageSize
        self.clockSource = clock
        self.clock = clock()
        self.notices = NoticeCenter(now: now)
        notices.perform = { [weak self] undo in await self?.perform(undo) }
    }

    deinit {
        listening?.cancel()
        minuteTicker?.cancel()
        searchTask?.cancel()
    }

    // MARK: Start

    /// Load everything and follow the Mac's changes. Call once (InboxRootView does).
    public func start() async {
        if listening == nil { listen() }
        if minuteTicker == nil { tickMinutes() }
        async let dir: Void = reloadDirectory()
        async let conn: Void = reloadConnection()
        _ = await (dir, conn)
        await reloadList()
    }

    private func listen() {
        listening = Task { [weak self] in
            guard let service = self?.service else { return }
            let stream = await service.changes()
            for await change in stream {
                guard let self else { return }
                self.dispatch(change)
            }
        }
    }

    /// Changes being acted on, and those asked for again meanwhile.
    @ObservationIgnored private var running: Set<MailChange> = []
    @ObservationIgnored private var again: Set<MailChange> = []

    /// Acts on a change at once, beside any other: a slow read of one thing (the folders, the
    /// receipts) never holds up another (the list). The same change asked for while it's being
    /// acted on is done once more after, not twice at the same time.
    func dispatch(_ change: MailChange) {
        if running.contains(change) {
            again.insert(change)
            return
        }
        running.insert(change)
        Task { [weak self] in
            guard let self else { return }
            repeat {
                self.again.remove(change)
                await self.handle(change)
            } while self.again.contains(change)
            self.running.remove(change)
        }
    }

    /// Waits until no change is being acted on (tests).
    func changesSettled() async {
        while !running.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// At each minute the day, the zone and the 12/24-hour setting are read again, so "Today",
    /// weekday names and times follow midnight and the person's settings.
    private func tickMinutes() {
        minuteTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                self.clock = self.clockSource()
            }
        }
    }

    func handle(_ change: MailChange) async {
        switch change {
        case .directory: await reloadDirectory()
        case .connection: await reloadConnection()
        case .list: await reloadList(keepingCount: true)
        case .conversation(let id):
            if conversation?.id == id { await conversation?.load() }
        case .receipts(let id):
            if conversation?.id == id { await conversation?.refreshReceipts() }
        case .sent(let id):
            // The hold is over and it went: flip bubble to Sent and clear the hold toast at once.
            conversation?.outgoingSent(id)
            notices.withdraw(tag: Self.sendNoticeTag(id))
        }
    }

    public func reloadDirectory() async {
        if let d = try? await service.directory() {
            directory = d
            drawerOrder.prune(d)
        }
    }

    public func reloadConnection() async {
        connection = await service.connection()
    }

    // MARK: The list

    /// The first page again; `keepingCount` asks for as many rows as are loaded so the list
    /// doesn't shrink under the person's thumb.
    public func reloadList(keepingCount: Bool = false) async {
        listGeneration += 1
        let generation = listGeneration
        if !keepingCount { listState = .loading }
        let limit = keepingCount ? max(pageSize, rows.count) : pageSize
        do {
            let page = try await service.listPage(place: place, tab: place.hasTabs ? tab : nil, after: nil, limit: limit)
            guard generation == listGeneration else { await newerReloadSettled(generation); return }
            // In the same moment the rows leave, those that were filed into a folder set off.
            launchExpectedMove(old: rows, new: page.rows, oldTabs: tabInfos, newTabs: page.tabs)
            rows = page.rows
            if !searching { reconcileSelection(with: rows) }
            nextCursor = page.next
            tabInfos = page.tabs
            listState = .loaded
            // A read that failed before (while the Mac was busy) is over: its notice goes.
            notices.withdraw(tag: Self.listFailureTag)
        } catch {
            guard generation == listGeneration else { await newerReloadSettled(generation); return }
            if keepingCount && !rows.isEmpty {
                listState = .loaded
                notices.post(Notice(Self.sentence(error), origin: .external, tag: Self.listFailureTag))
            } else {
                if !keepingCount { rows = [] }
                listState = .failed(Self.sentence(error))
                // The list says it itself now: an earlier notice of the same goes.
                notices.withdraw(tag: Self.listFailureTag)
            }
        }
        settledGeneration = generation
    }

    /// Feedback: the Settings row asked for the sheet; a notice's "Try again" (the Ask model's).
    @ObservationIgnored public var onFeedbackRequested: (@MainActor () -> Void)?
    @ObservationIgnored public var onRetryFeedback: (@MainActor (UUID) -> Void)?

    /// The notice of a list read that failed while rows were showing.
    static let listFailureTag = "list-reload"

    /// A reload that a newer one overtook returns once that newer one has landed, so whoever
    /// awaited it (an Undo, a bulk action) sees the list as it now is, not as it was.
    private func newerReloadSettled(_ generation: Int) async {
        while settledGeneration < generation, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The next page, when the list's end comes into view.
    public func loadMore() async {
        guard let cursor = nextCursor, !loadingMore, listState == .loaded else { return }
        loadingMore = true
        let generation = listGeneration
        defer { loadingMore = false }
        do {
            let page = try await service.listPage(place: place, tab: place.hasTabs ? tab : nil, after: cursor, limit: pageSize)
            guard generation == listGeneration else { return }
            let known = Set(rows.map(\.id))
            rows += page.rows.filter { !known.contains($0.id) }
            nextCursor = page.next
            tabInfos = page.tabs
        } catch {
            // The rows here stay; the end tries again when it next comes into view.
        }
    }

    public func select(place: Place) async {
        cancelSelection()
        drawerOpen = false
        conversation = nil
        searching = false
        guard place != self.place || listState != .loaded else { return }
        self.place = place
        tab = place.hasTabs ? .important : nil
        rows = []
        nextCursor = nil
        await reloadList()
    }

    public func select(tab: ListTab) async {
        guard place.hasTabs, tab != self.tab else { return }
        cancelSelection()
        self.tab = tab
        rows = []
        nextCursor = nil
        await reloadList()
    }

    public var placeName: String { directory?.name(of: place) ?? "All inboxes" }

    // MARK: Moves, seen going into their folder

    /// The move under way (MoveFlightLayer draws it), nil when none.
    public private(set) var flight: MoveFlight?
    /// Rows of the flight still on their way, by tab; the tab counts each in as it lands.
    public private(set) var arriving: [ListTab: Int] = [:]
    /// Bumped as each row lands in a tab (the tab pulses).
    public private(set) var landings: [ListTab: Int] = [:]
    /// Where each row was last on screen, and the tabs, the tab strip and the folders button.
    @ObservationIgnored var rowFrames: [ConversationID: CGRect] = [:]
    @ObservationIgnored var tabFrames: [ListTab: CGRect] = [:]
    @ObservationIgnored var tabStripFrame: CGRect = .zero
    @ObservationIgnored var foldersFrame: CGRect = .zero
    /// Reduce Motion: rows leave with a plain fade.
    @ObservationIgnored var reduceMotion = false
    /// The next reload's leaving rows were filed into a folder (by an Ask or a bulk move); it
    /// lapses if no reload comes soon.
    @ObservationIgnored private var expectedMove: (destination: ListTab?, hints: [String], until: Date)?
    /// While an Ask is with the Mac (and briefly after), its words: rows leaving then were most
    /// likely filed by the Mac, whose changes come as ordinary list updates while it works.
    @ObservationIgnored public var askHints: @MainActor () -> [String]? = { nil }
    /// Fly rows that leave an inbox tab when a pinned folder tab's count rises (e.g. Jev
    /// auto-classification on the Mac). Enabled by `InboxRootView`; off by default in bare model tests.
    @ObservationIgnored public var animateExternalMoves = false

    /// The next reload follows a move: `destination` when it's known, else worked out from the
    /// counts or the words (`MoveInference`).
    func expectMove(to destination: ListTab?, hints: [String] = []) {
        expectedMove = (destination, hints, Date().addingTimeInterval(8))
    }

    /// An external notification (e.g. Jev filing an email) named the folder it moved mail into.
    public func expectExternalMove(hints: [String]) {
        expectMove(to: nil, hints: hints)
    }

    private func launchExpectedMove(old: [ListRow], new: [ListRow], oldTabs: [TabInfo], newTabs: [TabInfo]) {
        if let expected = expectedMove, expected.until <= Date() { expectedMove = nil }
        let fromAsk = expectedMove == nil ? askHints() : nil
        let external = expectedMove == nil && fromAsk == nil && animateExternalMoves
            && place.hasTabs && (tab == .important || tab == .other)
        guard expectedMove != nil || fromAsk != nil || external else { return }
        let kept = Set(new.map(\.id))
        let gone = old.filter { !kept.contains($0.id) }
        guard !gone.isEmpty else { return }
        let known = expectedMove?.destination
        let hints = expectedMove?.hints ?? fromAsk ?? []
        // A known folder (a bulk move) holds for the whole operation, whose rows may leave over
        // several reloads; a guess is made afresh each time.
        if known == nil { expectedMove = nil }
        let destination = known
            ?? MoveInference.destination(goneCount: gone.count, before: oldTabs, after: newTabs, current: tab, hints: hints)
        guard let destination else { return }
        launch(gone, to: destination, countsIncludeThem: true)
    }

    /// Sends the rows that are on screen into the tab. They leave the list now; the flight is drawn
    /// over it and never holds anything up.
    func launch(_ leaving: [ListRow], to destination: ListTab, countsIncludeThem: Bool) {
        var shown = leaving.filter { visibleRows.contains($0.id) && rowFrames[$0.id] != nil }
        let counts = countsIncludeThem && !reduceMotion
        let f: MoveFlight
        if let current = flight, current.destination == destination, current.countsIncludeThem == counts {
            // More rows for the same folder while the first are in the air: they join (those
            // already flying carry on rather than start over).
            shown = shown.filter { row in !current.rows.contains { $0.id == row.id } }
            guard !shown.isEmpty else { return }
            f = MoveFlight(id: current.id, rows: current.rows + shown, frames: current.frames.merging(rowFrames) { $1 },
                           destination: destination, countsIncludeThem: counts)
            arriving[destination, default: 0] += counts ? shown.filter(\.unread).count : 0
        } else {
            guard !shown.isEmpty else { return }
            arriving.removeAll()
            f = MoveFlight(id: UUID(), rows: shown, frames: rowFrames, destination: destination,
                           countsIncludeThem: counts)
            arriving[destination] = counts ? shown.filter(\.unread).count : 0
        }
        flight = f
        let total = reduceMotion ? 0.3 : MoveStagger.total(count: shown.count, flight: MoveAnimation.flight, gap: MoveAnimation.gap)
        flightEnds = max(flightEnds, Date().addingTimeInterval(total + 0.15))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(total + 0.2))
            guard let self, self.flight?.id == f.id, Date() >= self.flightEnds else { return }
            self.flight = nil
            self.arriving[destination] = nil
        }
    }
    @ObservationIgnored private var flightEnds = Date.distantPast

    /// A row of the flight reached its tab.
    func landed(_ row: ListRow, flight id: UUID) {
        guard let f = flight, f.id == id else { return }
        if f.countsIncludeThem, row.unread, let n = arriving[f.destination], n > 0 { arriving[f.destination] = n - 1 }
        landings[f.destination, default: 0] += 1
    }

    // MARK: What's on screen (for the Ask bar)

    /// The rows the list has on screen now (as the list shows and hides them while scrolling).
    @ObservationIgnored private(set) var visibleRows: Set<ConversationID> = []
    func rowAppeared(_ id: ConversationID) { visibleRows.insert(id) }
    func rowDisappeared(_ id: ConversationID) { visibleRows.remove(id) }

    /// What the Ask bar sends along: the selection while selecting, else the rows on screen, in
    /// the list's order. Nil with nothing listed.
    public func askContext() -> AskContext? {
        let account: AccountID? = switch place {
        case .inbox(let a), .label(let a, _): a
        default: nil
        }
        let tabName = place.hasTabs ? displayTabs.first(where: \.isCurrent)?.title : nil
        let chosen: [ListRow]
        if let selection {
            chosen = rows.filter { selection.contains($0.id) }
        } else {
            var shown = rows.filter { visibleRows.contains($0.id) }
            // Before the list has reported anything: the top rows.
            if shown.isEmpty { shown = Array(rows.prefix(12)) }
            chosen = shown
        }
        guard !rows.isEmpty else { return nil }
        return AskContext(screen: .list, title: placeName, account: account, tab: tabName,
                          selected: selection != nil, items: chosen.filter { $0.draftID == nil }.map(AskContext.Item.init))
    }

    public var displayTabs: [TabDisplay] {
        ListRules.tabs(tabInfos, current: tab ?? .important, firstDownload: directory?.firstDownload ?? false)
    }

    public var showsAccountLetters: Bool {
        if case .inbox = place { return false }
        if case .label = place { return false }
        return (directory?.accounts.count ?? 0) > 1
    }

    /// The accounts whose mail this place lists.
    var placeAccounts: [Account] {
        let all = directory?.accounts ?? []
        switch place {
        case .inbox(let a), .label(let a, _): return all.filter { $0.id == a }
        default: return all
        }
    }

    /// The empty list's one line.
    public var emptyLine: String {
        let name = place.hasTabs ? (tabInfos.first { $0.tab == tab }?.title ?? placeName) : placeName
        return ListRules.emptyLine(placeName: name, accounts: placeAccounts, connection: connection.status)
    }

    /// The line under the band: the Mac offline, the phone reconnecting, or why it isn't let in.
    public var bandLine: String? {
        switch connection.status {
        case .offline: Words.offlineLine
        case .reconnecting: Words.reconnecting
        case .refused(let why): why
        default: nil
        }
    }

    /// Accounts in trouble: one line each under the band ("Work · Needs to be signed in again").
    public var troubleLines: [(account: Account, text: String, needsPerson: Bool)] {
        ListRules.troubled(directory?.accounts ?? []).compactMap { a in
            guard let t = a.trouble else { return nil }
            return (a, Words.trouble(t, server: a.kind.serverName, clock: clock), t.needsPerson)
        }
    }

    /// The drawer's foot: the Mac's name and where its mail stands.
    public var macLine: (name: String, state: String) {
        (connection.macName ?? "Your Mac", Words.connectionLine(connection.status, clock: clock))
    }

    // MARK: Acting on rows

    public func open(_ row: ListRow, message: MessageID? = nil) async {
        cancelSelection()
        if let d = row.draftID {
            await openDraft(d)
            return
        }
        searching = false
        let model = ConversationModel(id: row.id, service: service, parent: self,
                                      receipts: receiptSource, receiptInterval: receiptInterval, receiptBackoff: receiptBackoff,
                                      message: message, account: row.accountID)
        model.followRetry = followRetry
        conversation = model
        await model.load()
        // Marked read where it is now (its id may have been followed to another thread).
        if row.unread && !row.readOnly && model.state == .loaded { await setRead(model.id, read: true) }
    }

    /// How long before the last look for a conversation that moved (tests shorten it).
    @ObservationIgnored var followRetry: Duration = .seconds(1)

    public func closeConversation() {
        conversation = nil
    }

    enum SelectionAction: Equatable {
        case archive, delete
        case move(MailLabel)
        /// true: to Spam; false: out of Spam, back to the Inbox.
        case spam(Bool)
    }

    /// Which spam action a conversation is offered: "Not spam" (false) in Spam, "Mark as spam"
    /// (true) anywhere else; nil where its account is read-only or it's a draft.
    func spamAction(for row: ListRow) -> Bool? {
        guard row.draftID == nil, !row.readOnly else { return nil }
        return place != .spam
    }

    /// The spam action the selection is offered (the place decides; nothing while empty).
    var selectionSpamAction: Bool? {
        guard let selected = selection, !selected.isEmpty else { return nil }
        return place != .spam
    }

    /// The labels a conversation of this account can carry beside the Inbox (Gmail's, where the
    /// account's mail can be changed): the Labels menu.
    func labelTargets(for account: AccountID) -> [MailLabel] {
        guard let a = directory?.account(account), a.canApplyLabels else { return [] }
        return a.labels
    }

    /// The labels (folders) a conversation of this account can be filed under.
    func moveTargets(for account: AccountID) -> [MailLabel] {
        directory?.account(account)?.labels ?? []
    }

    /// Where the selection can be moved: its account's labels when every selected row is of one
    /// account; none across accounts (a folder belongs to one).
    var selectionMoveTargets: [MailLabel] {
        guard let selected = selection, !selected.isEmpty else { return [] }
        let visible = searching ? searchResults ?? [] : rows
        let accounts = Set(visible.filter { selected.contains($0.id) }.map(\.accountID))
        guard accounts.count == 1, let only = accounts.first else { return [] }
        return moveTargets(for: only)
    }

    /// File one conversation under a label: the row leaves, the notice offers Undo.
    func move(_ id: ConversationID, to label: MailLabel, subject: String) async {
        // Seen going into its folder's tab (its count catches up when the Mac's change comes).
        if let leaving = row(id) { launch([leaving], to: .label(label.id), countsIncludeThem: false) }
        await remove(id, subject: subject, text: Words.movedTo(label.name)) { try await self.service.move(id, to: label.id) }
    }

    /// To Spam, or out of it ("Not spam"): the row leaves the list on screen, the notice offers
    /// Undo.
    public func setSpam(_ id: ConversationID, spam: Bool, subject: String) async {
        await remove(id, subject: subject, text: spam ? Words.markedSpam : Words.movedToInbox) {
            try await self.service.setSpam(id, spam: spam)
        }
    }

    /// A label on or off (Gmail): the conversation stays where it is (in the Inbox), shows the
    /// change at once, and the notice offers Undo.
    public func toggleLabel(_ id: ConversationID, label: MailLabel, currentlyApplied: Bool) async {
        guard !isReadOnly(id) else { refuseReadOnly(); return }
        let apply = !currentlyApplied
        func show(_ on: Bool) {
            updateRow(id) { if on { $0.labelIDs.insert(label.id) } else { $0.labelIDs.remove(label.id) } }
            if conversation?.id == id { conversation?.showLabel(label.id, applied: on) }
        }
        show(apply)
        do {
            let token = try await service.setLabel(id, label: label.id, apply: apply)
            if token != .noChange {
                notices.post(Notice(apply ? Words.added(label.name) : Words.removed(label.name), undo: .action(token)))
            }
            await reloadList(keepingCount: true)
            if conversation?.id == id { await conversation?.load() }
        } catch {
            show(currentlyApplied)
            notices.post(Notice(Self.sentence(error), origin: .own))
        }
    }

    // MARK: Folders and labels themselves

    private func labelAccount(_ id: AccountID) -> Account? { directory?.account(id) }

    /// A new folder (IMAP) or label (Gmail). True when it was made.
    @discardableResult
    public func createLabel(account: AccountID, name: String) async -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        let kind = labelAccount(account)?.kind ?? .imap
        guard labelAccount(account)?.readOnly != true else { refuseReadOnly(); return false }
        do {
            let made = try await service.createLabel(account: account, name: clean)
            await reloadDirectory()
            notices.post(Notice(Words.created(made.name, kind)))
            return true
        } catch {
            notices.post(Notice(Self.sentence(error), origin: .own))
            return false
        }
    }

    /// A new name for a folder or label, with Undo. True when it was renamed.
    @discardableResult
    public func renameLabel(account: AccountID, label: MailLabel, to name: String) async -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != label.name else { return false }
        guard labelAccount(account)?.readOnly != true else { refuseReadOnly(); return false }
        do {
            let token = try await service.renameLabel(account: account, label: label.id, to: clean)
            await reloadDirectory()
            notices.post(Notice(Words.renamedTo(clean), undo: token == .noChange ? nil : .action(token)))
            return true
        } catch {
            notices.post(Notice(Self.sentence(error), origin: .own))
            return false
        }
    }

    /// A folder or label gone, with Undo. Its list, if on screen, gives way to the account's
    /// Inbox. True when it was deleted.
    @discardableResult
    public func deleteLabel(account: AccountID, label: MailLabel) async -> Bool {
        let kind = labelAccount(account)?.kind ?? .imap
        guard labelAccount(account)?.readOnly != true else { refuseReadOnly(); return false }
        do {
            let token = try await service.deleteLabel(account: account, label: label.id)
            if PinnedLabels.contains(label.id) { PinnedLabels.toggle(label.id) }
            await reloadDirectory()
            if place == .label(account, label.id) {
                await select(place: .inbox(account))
            } else if tab == .label(label.id) {
                await select(tab: .important)
            }
            notices.post(Notice(Words.deletedLabel(label.name, kind), undo: token == .noChange ? nil : .action(token)))
            return true
        } catch {
            notices.post(Notice(Self.sentence(error), origin: .own))
            return false
        }
    }

    func canSelect(_ row: ListRow) -> Bool {
        row.draftID == nil && !row.readOnly
    }

    func beginSelection(with row: ListRow) {
        guard !applyingSelection, canSelect(row) else { return }
        selection = [row.id]
    }

    func toggleSelection(of row: ListRow) {
        guard !applyingSelection, canSelect(row), var selected = selection else { return }
        if selected.remove(row.id) == nil { selected.insert(row.id) }
        selection = selected
    }

    func cancelSelection() {
        selection = nil
    }

    private func reconcileSelection(with visibleRows: [ListRow]) {
        selection?.formIntersection(visibleRows.filter { canSelect($0) }.map(\.id))
    }

    func applySelection(_ action: SelectionAction) async {
        guard !applyingSelection, let selected = selection, !selected.isEmpty else { return }
        let visibleRows = searching ? searchResults ?? [] : rows
        let targets = visibleRows.filter { selected.contains($0.id) && canSelect($0) }
        guard !targets.isEmpty else { return }
        applyingSelection = true
        defer { applyingSelection = false }
        // Filed rows travel into the folder's tab, in whichever reload they leave.
        if case .move(let label) = action { expectMove(to: .label(label.id)) }

        var tokens: [UndoToken] = []
        var unchanged = 0
        var failed = Set<ConversationID>()
        var failure: String?
        for row in targets {
            do {
                let token = switch action {
                case .archive: try await service.archive(row.id)
                case .delete: try await service.trash(row.id)
                case .move(let label): try await service.move(row.id, to: label.id)
                case .spam(let spam): try await service.setSpam(row.id, spam: spam)
                }
                if token == .noChange { unchanged += 1 }
                else { tokens.append(token) }
            } catch {
                failed.insert(row.id)
                failure = failure ?? Self.sentence(error)
            }
        }

        if selection != nil { selection = failed.isEmpty ? nil : failed }
        await refreshAfterSelectionChange()
        expectedMove = nil
        if tokens.isEmpty && unchanged == 0 {
            if let failure { notices.post(Notice(failure)) }
        } else {
            let verb: String = switch action {
            case .archive: Words.archived
            case .delete: Words.deleted
            case .move(let label): "\(Words.moved) to \(label.name):"
            case .spam(let spam): "\(spam ? Words.markedSpam : Words.movedToInbox):"
            }
            notices.post(Notice(Words.bulkResult(verb, count: tokens.count, unchanged: unchanged, failed: failed.count),
                                undo: tokens.isEmpty ? nil : .batch(tokens)))
        }
    }

    private func refreshAfterSelectionChange() async {
        await reloadList(keepingCount: true)
        if searching {
            refreshSearch(debounce: .zero)
            await searchSettled()
        }
    }

    private func updateRow(_ id: ConversationID, _ change: (inout ListRow) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == id }) { change(&rows[i]) }
        if var results = searchResults, let i = results.firstIndex(where: { $0.id == id }) {
            change(&results[i])
            searchResults = results
        }
    }

    private func row(_ id: ConversationID) -> ListRow? {
        rows.first { $0.id == id } ?? searchResults?.first { $0.id == id }
    }

    public func setRead(_ id: ConversationID, read: Bool) async {
        guard let before = row(id) ?? conversation.flatMap({ $0.id == id ? $0.asRow : nil }) else { return }
        guard !before.readOnly else { refuseReadOnly(); return }
        updateRow(id) { $0.unread = !read }
        do {
            try await service.setRead([id], read: read)
        } catch {
            updateRow(id) { $0.unread = before.unread }
            notices.post(Notice(Self.sentence(error), origin: .external))
        }
    }

    @discardableResult
    public func setStarred(_ id: ConversationID, starred: Bool) async -> Bool {
        guard !isReadOnly(id) else { refuseReadOnly(); return false }
        updateRow(id) { $0.starred = starred }
        do {
            try await service.setStarred(id, starred: starred)
            return true
        } catch {
            updateRow(id) { $0.starred = !starred }
            notices.post(Notice(Self.sentence(error), origin: .external))
            return false
        }
    }

    /// Mark done (swipe, the long press, the conversation's band): the row leaves at once, the
    /// notice offers Undo.
    public func archive(_ id: ConversationID, subject: String) async {
        await remove(id, subject: subject, text: Words.markedDone) { try await self.service.archive(id) }
    }

    /// Delete (to Trash), as Mark done.
    public func trash(_ id: ConversationID, subject: String) async {
        await remove(id, subject: subject, text: Words.deleted) { try await self.service.trash(id) }
    }

    /// Whether the conversation's account is read-only. A conversation that isn't in the list
    /// is taken as changeable: the Mac has the last word.
    private func isReadOnly(_ id: ConversationID) -> Bool {
        if let r = row(id) { return r.readOnly }
        if let c = conversation, c.id == id { return c.conversation?.readOnly ?? false }
        return false
    }

    /// Whether the account this conversation belongs to can send, so Reply is offered for its
    /// mail. That's the account's own `canSend`, not whether its mail may be changed here: an
    /// account may send while being read-only (dir.rs `Rights::of`'s `reply`).
    public func canSend(from account: AccountID) -> Bool {
        directory?.account(account).map(\.canSend) ?? true
    }

    /// A change the account won't allow. The row stays and one notice says why; nothing was
    /// attempted, so there is nothing to undo.
    private func refuseReadOnly() {
        notices.post(Notice(Words.readOnlyLine, origin: .own))
    }

    private func remove(_ id: ConversationID, subject: String, text: String,
                        _ act: @MainActor () async throws -> UndoToken) async {
        guard !isReadOnly(id) else { refuseReadOnly(); return }
        let index = rows.firstIndex { $0.id == id }
        let removed = index.map { rows[$0] }
        if let index { rows.remove(at: index) }
        let searchIndex = searchResults?.firstIndex { $0.id == id }
        let removedSearch = searchIndex.flatMap { searchResults?[$0] }
        if let searchIndex { searchResults?.remove(at: searchIndex) }
        if conversation?.id == id { conversation = nil }
        do {
            let token = try await act()
            if token != .noChange {
                notices.post(Notice(text, subject: subject, undo: .action(token)))
            }
        } catch {
            if let removed, let index, !rows.contains(where: { $0.id == removed.id }) {
                rows.insert(removed, at: min(index, rows.count))
            }
            if let removedSearch, let searchIndex, var results = searchResults,
               !results.contains(where: { $0.id == removedSearch.id }) {
                results.insert(removedSearch, at: min(searchIndex, results.count))
                searchResults = results
            }
            notices.post(Notice(Self.sentence(error), origin: .own))
        }
    }

    func perform(_ undo: NoticeUndo) async {
        switch undo {
        case .action(let token):
            do {
                try await service.undo(token)
                await reloadList(keepingCount: true)
                if conversation != nil { await conversation?.load() }
            } catch {
                notices.post(Notice(Self.sentence(error), origin: .external))
            }
        case .batch(let tokens):
            var failure: String?
            for token in tokens.reversed() {
                do {
                    try await service.undo(token)
                } catch {
                    failure = failure ?? Self.sentence(error)
                }
            }
            await refreshAfterSelectionChange()
            if let failure { notices.post(Notice(failure, origin: .external)) }
        case .send(let id):
            do {
                let draft = try await service.undoSend(id)
                // Taken back: its bubble goes.
                conversation?.removeOutgoing(hold: id)
                presentCompose(ComposeModel(draft: draft, service: service, parent: self))
            } catch {
                notices.post(Notice(Self.sentence(error), origin: .external))
            }
        case .discardedDraft(let id):
            guard let draft = discarded.removeValue(forKey: id) else { return }
            _ = try? await service.saveDraft(draft)
        case .retryFeedback(let id):
            onRetryFeedback?(id)
        case .unsavedDraft(let id):
            guard let model = unsaved.removeValue(forKey: id), compose == nil else { return }
            presentCompose(model)
        }
    }

    // MARK: Writing

    /// The person's own accounts a new message can go from, in the drawer's order. The demo's
    /// made-up accounts aren't among them.
    public var senders: [Account] {
        directory?.accounts.filter { $0.canSend && !$0.synthetic } ?? []
    }

    /// "Send from": asked before a new message when more than one account can send.
    public var choosingSender = false {
        didSet {
            if !choosingSender && oldValue && !startingFromSender { mailtoFill = nil }
        }
    }
    @ObservationIgnored private var startingFromSender = false

    /// A new message. With two or more accounts that can send, it starts from the default the
    /// person set (`DefaultSender`), else they say which first (`choosingSender`, then
    /// `newMessage(from:)`); with one, or none known, the Mac's pick.
    public func newMessage() async {
        if senders.count > 1 {
            // The person's own default (Settings), while that account can still send.
            if let preferred = preferredSender(), senders.contains(where: { $0.id == preferred }) {
                await newMessage(from: preferred)
                return
            }
            choosingSender = true
            return
        }
        await startDraft(.new)
    }

    /// A new message from the account the person chose.
    public func newMessage(from account: AccountID) async {
        startingFromSender = true
        choosingSender = false
        startingFromSender = false
        await startDraft(.newFrom(account))
    }

    /// What a mail link (mailto:) fills in, applied to the next new draft.
    @ObservationIgnored private var mailtoFill: MailtoFields?

    /// A mail link tapped in a message: a new message to its address, with its subject and
    /// words. Nothing is sent until the person sends it.
    public func newMessage(mailto url: URL) async {
        guard let fields = MailtoFields(url) else { return }
        mailtoFill = fields
        await newMessage()
    }

    public func reply(to id: ConversationID) async { await startDraft(.reply(id)) }
    public func replyAll(to id: ConversationID) async { await startDraft(.replyAll(id)) }
    public func forward(_ id: ConversationID) async { await startDraft(.forward(id)) }

    /// The message being written moves to another of the person's accounts: a new draft there
    /// with what was typed, and the old one put away. Files stay with their draft, so a draft
    /// with files isn't moved.
    func changeSender(of model: ComposeModel, to account: AccountID) async {
        guard compose === model, model.draft.accountID != account else { return }
        model.commitTyped()
        guard model.draft.attachments.isEmpty else { model.failed(Words.changeSenderWithFiles); return }
        do {
            var fresh = try await service.newDraft(.newFrom(account))
            let old = model.draft
            fresh.to = old.to
            fresh.cc = old.cc
            fresh.bcc = old.bcc
            fresh.subject = old.subject
            fresh.body = Signature.replacing(old.body, old: signature(old.accountID), new: signature(account))
            fresh.quoted = old.quoted
            fresh.askReceipt = old.askReceipt
            model.replaceDraft(with: fresh)
            try? await service.discardDraft(old.id)
        } catch {
            model.failed(Self.sentence(error))
        }
    }

    private func startDraft(_ kind: DraftKind) async {
        let fill: MailtoFields?
        switch kind {
        case .new, .newFrom: fill = mailtoFill
        default: fill = nil
        }
        mailtoFill = nil
        do {
            var draft = try await service.newDraft(kind)
            if let fill {
                draft.to = fill.to
                if !fill.subject.isEmpty { draft.subject = fill.subject }
                if !fill.body.isEmpty { draft.body = fill.body }
            }
            draft.body = Signature.starting(draft.body, signature: signature(draft.accountID))
            presentCompose(ComposeModel(draft: draft, service: service, parent: self))
        } catch {
            notices.post(Notice(Self.sentence(error)))
        }
    }

    public func openDraft(_ id: DraftID) async {
        do {
            let draft = try await service.draft(id)
            presentCompose(ComposeModel(draft: draft, service: service, parent: self, saved: true))
        } catch {
            notices.post(Notice(Self.sentence(error)))
        }
    }

    private func presentCompose(_ model: ComposeModel) {
        compose = model
        notices.setSheet(open: true)
    }

    private func dismissCompose() {
        compose = nil
        notices.setSheet(open: false)
    }

    private static func sendNoticeTag(_ id: OutgoingID) -> String { "send-\(id.rawValue)" }

    /// Send: the sheet closes immediately so sending feels instant; if the Mac refuses, the sheet
    /// comes back with the draft and error intact.
    func send(_ model: ComposeModel) async {
        // A reply in the conversation on screen shows in it at once, marked as going.
        let pending = model.draft.replyTo.flatMap { id in
            conversation?.id == id ? conversation?.addOutgoing(model.draft.body, from: model.draft.fromName) : nil
        }
        dismissCompose()
        do {
            let hold = try await service.send(model.draft)
            if let pending { conversation?.outgoingHeld(pending, hold: hold.id) }
            notices.post(Notice(Words.sending, subject: hold.subject, undo: .send(hold.id), duration: .hold, tag: Self.sendNoticeTag(hold.id)))
        } catch {
            if let pending { conversation?.removeOutgoing(pending) }
            compose = model
            notices.setSheet(open: true)
            model.failed(Self.sentence(error))
        }
    }

    /// A reply written in the conversation itself (the thread's reply line): a reply draft with
    /// these words and the account's signature, sent at once with the usual hold and Undo. True
    /// when it went; false leaves the words where they were and says why.
    public func quickReply(to id: ConversationID, text: String) async -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return false }
        // On screen at once, marked as going; the round trips that make and send the draft follow.
        let pending = conversation?.id == id ? conversation?.addOutgoing(words, from: nil) : nil
        var createdDraftID: DraftID?
        do {
            var draft = try await service.newDraft(.reply(id))
            createdDraftID = draft.id
            guard !draft.to.isEmpty else {
                if let pending { conversation?.removeOutgoing(pending) }
                try? await service.discardDraft(draft.id)
                notices.post(Notice("There's no one to reply to here."))
                return false
            }
            draft.body = Signature.starting(words, signature: signature(draft.accountID))
            let hold = try await service.send(draft)
            if let pending { conversation?.outgoingHeld(pending, hold: hold.id) }
            notices.post(Notice(Words.sending, subject: hold.subject, undo: .send(hold.id), duration: .hold, tag: Self.sendNoticeTag(hold.id)))
            return true
        } catch {
            if let createdDraftID { try? await service.discardDraft(createdDraftID) }
            if let pending { conversation?.removeOutgoing(pending) }
            notices.post(Notice(Self.sentence(error)))
            return false
        }
    }

    /// The sheet put away: what was written is kept as a draft ("Draft saved"); an empty one goes.
    public func putAway(_ model: ComposeModel) async {
        guard compose === model else { return }
        model.commitTyped()
        let untouched = model.draft.to.isEmpty && model.draft.cc.isEmpty && model.draft.bcc.isEmpty
            && model.draft.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.draft.attachments.isEmpty
            && Signature.isOnly(model.draft.body, signature: signature(model.draft.accountID))
        // The sheet goes at once (a swipe down must never spring back); the save follows.
        dismissCompose()
        if model.draft.isEmpty || untouched {
            try? await service.discardDraft(model.draft.id)
            return
        }
        do {
            _ = try await service.saveDraft(model.draft)
            notices.post(Notice(Words.draftSaved, duration: .draftSaved))
        } catch {
            // Not lost: Undo opens it again as it was, the reason shown in it.
            model.failed(Self.sentence(error))
            if unsaved.count >= 10 { unsaved.removeAll() }
            unsaved[model.draft.id] = model
            notices.post(Notice(Self.sentence(error), undo: .unsavedDraft(model.draft.id)))
        }
    }

    /// Discard draft: gone, with Undo while its notice lasts.
    public func discard(_ model: ComposeModel) async {
        guard compose === model else { return }
        model.commitTyped()
        dismissCompose()
        if discarded.count >= 10 { discarded.removeAll() }
        discarded[model.draft.id] = model.draft
        try? await service.discardDraft(model.draft.id)
        notices.post(Notice("Discarded draft", undo: .discardedDraft(model.draft.id)))
    }

    // MARK: Search

    public func openSearch() {
        cancelSelection()
        searching = true
        drawerOpen = false
    }

    public func closeSearch() {
        cancelSelection()
        searching = false
        searchQuery = ""
        searchResults = nil
        searchTask?.cancel()
    }

    /// Search as the person types, a moment after they pause.
    public func searchChanged(debounce: Duration = .milliseconds(250)) {
        cancelSelection()
        refreshSearch(debounce: debounce)
    }

    private func refreshSearch(debounce: Duration) {
        searchTask?.cancel()
        let query = searchQuery
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = nil
            return
        }
        searchTask = Task { [weak self] in
            if debounce > .zero { try? await Task.sleep(for: debounce) }
            guard !Task.isCancelled, let self else { return }
            do {
                let found = try await self.service.search(query, limit: 50)
                guard !Task.isCancelled, self.searchQuery == query else { return }
                self.searchResults = found
                self.reconcileSelection(with: found)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.searchQuery == query else { return }
                self.notices.post(Notice(Self.sentence(error), origin: .external))
            }
        }
    }

    /// Wait for the search in flight (tests).
    public func searchSettled() async { await searchTask?.value }

    static func sentence(_ error: any Error) -> String {
        (error as? MailError)?.message ?? Words.couldntLoadList
    }
}
