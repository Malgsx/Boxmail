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
    public private(set) var clock: MailClock
    @ObservationIgnored private let clockSource: @MainActor () -> MailClock
    @ObservationIgnored private let preferredSender: @MainActor () -> AccountID?
    @ObservationIgnored private let signature: @MainActor (AccountID) -> String

    public private(set) var directory: MailDirectory?
    public private(set) var connection = ConnectionState(macName: nil, status: .connecting)
    public private(set) var place: Place = .allInboxes
    public private(set) var tab: ListTab? = .important
    public private(set) var tabInfos: [TabInfo] = []
    public private(set) var rows: [ListRow] = []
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
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    public init(service: any MailService, pageSize: Int = 25,
                clock: @escaping @MainActor () -> MailClock = { .current },
                now: @escaping @MainActor () -> Date = { Date() },
                preferredSender: @escaping @MainActor () -> AccountID? = { DefaultSender.current() },
                signature: @escaping @MainActor (AccountID) -> String = { Signature.text(for: $0) }) {
        self.preferredSender = preferredSender
        self.signature = signature
        self.service = service
        self.pageSize = pageSize
        self.clockSource = clock
        self.clock = clock()
        self.notices = NoticeCenter(now: now)
        notices.perform = { [weak self] undo in await self?.perform(undo) }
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
                await self.handle(change)
            }
        }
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
        case .sent: break
        }
    }

    public func reloadDirectory() async {
        if let d = try? await service.directory() { directory = d }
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
            rows = page.rows
            if !searching { reconcileSelection(with: rows) }
            nextCursor = page.next
            tabInfos = page.tabs
            listState = .loaded
        } catch {
            guard generation == listGeneration else { await newerReloadSettled(generation); return }
            if !keepingCount { rows = [] }
            listState = .failed(Self.sentence(error))
        }
        settledGeneration = generation
    }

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

    public var sections: [ListSection] { ListRules.sections(rows, clock: clock) }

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

    /// The line under the band: the Mac offline, or the phone reconnecting.
    public var bandLine: String? {
        switch connection.status {
        case .offline: Words.offlineLine
        case .reconnecting: Words.reconnecting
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

    public func open(_ row: ListRow) async {
        cancelSelection()
        if let d = row.draftID {
            await openDraft(d)
            return
        }
        searching = false
        let model = ConversationModel(id: row.id, service: service, parent: self)
        conversation = model
        await model.load()
        if row.unread && !row.readOnly { await setRead(row.id, read: true) }
    }

    public func closeConversation() {
        conversation = nil
    }

    enum SelectionAction: Equatable {
        case archive, delete
        case move(MailLabel)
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
        await remove(id, subject: subject, text: Words.movedTo(label.name)) { try await self.service.move(id, to: label.id) }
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
        if tokens.isEmpty && unchanged == 0 {
            if let failure { notices.post(Notice(failure)) }
        } else {
            let verb: String = switch action {
            case .archive: Words.archived
            case .delete: Words.deleted
            case .move(let label): "\(Words.moved) to \(label.name):"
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

    public func setStarred(_ id: ConversationID, starred: Bool) async {
        guard !isReadOnly(id) else { refuseReadOnly(); return }
        updateRow(id) { $0.starred = starred }
        do {
            try await service.setStarred(id, starred: starred)
        } catch {
            updateRow(id) { $0.starred = !starred }
            notices.post(Notice(Self.sentence(error), origin: .external))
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
        if conversation?.id == id { conversation = nil }
        do {
            let token = try await act()
            notices.post(Notice(text, subject: subject, undo: .action(token)))
        } catch {
            if let removed, let index { rows.insert(removed, at: min(index, rows.count)) }
            notices.post(Notice(Self.sentence(error), origin: .own))
        }
    }

    func perform(_ undo: NoticeUndo) async {
        switch undo {
        case .action(let token):
            do {
                try await service.undo(token)
                await reloadList(keepingCount: true)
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
                presentCompose(ComposeModel(draft: draft, service: service, parent: self))
            } catch {
                notices.post(Notice(Self.sentence(error), origin: .external))
            }
        case .discardedDraft(let id):
            guard let draft = discarded.removeValue(forKey: id) else { return }
            _ = try? await service.saveDraft(draft)
        }
    }

    // MARK: Writing

    /// The person's own accounts a new message can go from, in the drawer's order. The demo's
    /// made-up accounts aren't among them.
    public var senders: [Account] {
        directory?.accounts.filter { $0.canSend && !$0.synthetic } ?? []
    }

    /// "Send from": asked before a new message when more than one account can send.
    public var choosingSender = false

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
        choosingSender = false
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
            let hadSaved = model.hasSaved
            model.replaceDraft(with: fresh)
            if hadSaved { try? await service.discardDraft(old.id) }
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

    /// Send: the sheet closes and the notice holds the message for ten seconds with Undo.
    func send(_ model: ComposeModel) async {
        do {
            let hold = try await service.send(model.draft)
            dismissCompose()
            notices.post(Notice(Words.sending, subject: hold.subject, undo: .send(hold.id), duration: .hold))
        } catch {
            model.failed(Self.sentence(error))
        }
    }

    /// A reply written in the conversation itself (the thread's reply line): a reply draft with
    /// these words and the account's signature, sent at once with the usual hold and Undo. True
    /// when it went; false leaves the words where they were and says why.
    public func quickReply(to id: ConversationID, text: String) async -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return false }
        do {
            var draft = try await service.newDraft(.reply(id))
            guard !draft.to.isEmpty else {
                notices.post(Notice("There's no one to reply to here."))
                return false
            }
            draft.body = Signature.starting(words, signature: signature(draft.accountID))
            let hold = try await service.send(draft)
            notices.post(Notice(Words.sending, subject: hold.subject, undo: .send(hold.id), duration: .hold))
            if conversation?.id == id { await conversation?.load() }
            return true
        } catch {
            notices.post(Notice(Self.sentence(error)))
            return false
        }
    }

    /// The sheet put away: what was written is kept as a draft ("Draft saved"); an empty one goes.
    public func putAway(_ model: ComposeModel) async {
        guard compose === model else { return }
        model.commitTyped()
        dismissCompose()
        let untouched = model.draft.to.isEmpty && model.draft.attachments.isEmpty
            && Signature.isOnly(model.draft.body, signature: signature(model.draft.accountID))
        if model.draft.isEmpty || untouched {
            if model.hasSaved { try? await service.discardDraft(model.draft.id) }
            return
        }
        do {
            _ = try await service.saveDraft(model.draft)
            notices.post(Notice(Words.draftSaved, duration: .draftSaved))
        } catch {
            notices.post(Notice(Self.sentence(error)))
        }
    }

    /// Discard draft: gone, with Undo while its notice lasts.
    public func discard(_ model: ComposeModel) async {
        guard compose === model else { return }
        model.commitTyped()
        dismissCompose()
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
            let found = (try? await self.service.search(query, limit: 50)) ?? []
            guard !Task.isCancelled, self.searchQuery == query else { return }
            self.searchResults = found
            self.reconcileSelection(with: found)
        }
    }

    /// Wait for the search in flight (tests).
    public func searchSettled() async { await searchTask?.value }

    static func sentence(_ error: any Error) -> String {
        (error as? MailError)?.message ?? Words.couldntLoadList
    }
}
