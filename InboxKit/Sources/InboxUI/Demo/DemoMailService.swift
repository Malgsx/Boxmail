import Foundation

/// A `MailService` over the mockups' synthetic mail. It mutates for real (read, star, archive,
/// delete, undo, drafts, send with its hold), so the screens are live in previews and in an app
/// built without a Mac.
public actor DemoMailService: MailService {
    private var signatures: [AccountID: RichSignature] = [:]

    public func signature(for account: AccountID) async throws -> RichSignature? { signatures[account] }

    public func saveSignature(_ signature: RichSignature?, for account: AccountID) async throws {
        signatures[account] = signature?.isEmpty == false ? signature : nil
    }

    /// The states the screens need to show.
    public enum Scenario: Sendable, Hashable {
        case standard
        /// No mail anywhere.
        case empty
        /// Work's first sync is under way and nothing has arrived.
        case firstSync
        /// The Mac has no network.
        case offline
        /// Work needs to be signed in again.
        case signInNeeded
        /// Every account needs to be signed in again: nothing syncs ("Not syncing").
        case allSignInNeeded
        /// Every list fails to load.
        case listFails
        /// No Mac paired yet.
        case notPaired
        /// Work and Family as the person's own accounts, both able to send: New message asks
        /// which to write from.
        case twoSenders
        /// The standard mail with two more on top: one with a link to a page (a card under
        /// it) above a signature, one that is a signature alone.
        case links
        /// The standard mail with three Linear threads on top and a Technology folder in Work,
        /// for the ask box ("move my Linear emails to Technology").
        case ask
        /// The standard mail with sent messages on top: one for each thing read receipts can say.
        case receipts
    }

    public struct Options: Sendable {
        public var scenario: Scenario
        /// How long each call takes, as if over the network.
        public var latency: Duration
        /// How long a body "fetched ahead" takes to arrive.
        public var bodyDelay: Duration
        public var holdSeconds: TimeInterval
        public var now: @Sendable () -> Date

        public init(scenario: Scenario = .standard, latency: Duration = .milliseconds(150), bodyDelay: Duration = .milliseconds(1400),
                    holdSeconds: TimeInterval = SendHold.seconds, now: @escaping @Sendable () -> Date = { Date() }) {
            self.scenario = scenario
            self.latency = latency
            self.bodyDelay = bodyDelay
            self.holdSeconds = holdSeconds
            self.now = now
        }

        /// No waiting at all: for tests.
        public static func instant(scenario: Scenario = .standard, now: @escaping @Sendable () -> Date = { Date() }) -> Options {
            Options(scenario: scenario, latency: .zero, bodyDelay: .zero, holdSeconds: SendHold.seconds, now: now)
        }
    }

    private enum UndoRecord: Sendable {
        case archive(ConversationID, wasInInbox: Bool)
        case trash(ConversationID, wasInInbox: Bool)
        case move(ConversationID, wasInInbox: Bool, labels: Set<LabelID>)
        case spam(ConversationID, wasSpam: Bool, wasInInbox: Bool)
        case label(ConversationID, LabelID, had: Bool)
        case renameLabel(AccountID, LabelID, name: String)
        case deleteLabel(AccountID, MailLabel, at: Int, members: Set<ConversationID>)
    }

    private struct Hold: Sendable {
        var draft: Draft
        var until: Date
    }

    private let options: Options
    private var accounts: [Account]
    private var convs: [DemoConversation]
    private var undos: [UndoToken: UndoRecord] = [:]
    private var drafts: [DraftID: Draft] = [:]
    private var holds: [OutgoingID: Hold] = [:]
    private var listeners: [UUID: AsyncStream<MailChange>.Continuation] = [:]
    private var fetching: Set<ConversationID> = []
    private var counter = 0
    private let macName = "Mac Studio"
    private let syncedAt: Date

    public init(options: Options = Options()) {
        self.options = options
        let now = options.now()
        syncedAt = now
        var accounts = DemoData.accounts()
        var convs = DemoData.conversations(now: now)
        switch options.scenario {
        case .empty:
            convs = []
        case .firstSync:
            convs = []
            accounts[0].firstSync = true
            accounts[0].sync = .syncing
        case .signInNeeded:
            accounts[0].trouble = AccountTrouble(.signIn)
            accounts[0].sync = .signInNeeded
        case .allSignInNeeded:
            for i in accounts.indices {
                accounts[i].trouble = AccountTrouble(.signIn)
                accounts[i].sync = .signInNeeded
            }
        case .offline:
            let since = now.addingTimeInterval(-25 * 60)
            for i in accounts.indices { accounts[i].trouble = AccountTrouble(.offline, since: since) }
        case .twoSenders:
            for i in accounts.indices { accounts[i].synthetic = false }
        case .links:
            convs.insert(contentsOf: DemoData.linkSamples(now: now), at: 0)
        case .receipts:
            convs.insert(contentsOf: DemoData.receiptSamples(now: now), at: 0)
        case .ask:
            convs.insert(contentsOf: DemoData.linearSamples(now: now), at: 0)
            accounts[0].labels.append(MailLabel(id: DemoData.technology, name: "Technology"))
        case .standard, .listFails, .notPaired:
            break
        }
        self.accounts = accounts
        self.convs = convs
        // One draft, as the mockup's drawer counts: a reply to "Saturday?", begun and put away.
        // Its text is the shape an IMAP account's saved reply has on the Mac: the words, a blank
        // line, then the attribution and quoted lines, with no quote recorded apart.
        if let saturday = convs.first(where: { $0.subject == "Saturday?" }), let ana = saturday.messages.last,
           case .text(let said) = ana.body {
            let wire = "10:30 is fine. I'll\n\n"
                + DraftText.replyQuote(from: "\(ana.fromName) <\(ana.fromAddress)>", date: ana.date, text: said)
            let parts = DraftText.split(body: wire, quote: "")
            let d = Draft(id: DraftID("d-saturday"), replyTo: saturday.id, accountID: saturday.account,
                          fromName: "Personal", fromAddress: "jordan@postbox.example", to: ["Ana Duarte"],
                          subject: "Re: Saturday?", body: parts.body, quoted: parts.quote)
            drafts[d.id] = d
        }
    }

    // MARK: Helpers

    private func pause() async {
        if options.latency > .zero { try? await Task.sleep(for: options.latency) }
    }

    private func emit(_ change: MailChange) {
        for c in listeners.values { c.yield(change) }
    }

    private func nextID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)\(counter)"
    }

    private func index(_ id: ConversationID) throws -> Int {
        guard let i = convs.firstIndex(where: { $0.id == id }) else { throw MailError(Words.targetGone) }
        return i
    }

    private func account(_ id: AccountID) -> Account? { accounts.first { $0.id == id } }

    private func requireWritable(_ c: DemoConversation) throws {
        if account(c.account)?.readOnly == true { throw MailError(Words.readOnlyLine) }
    }

    private func row(_ c: DemoConversation) -> ListRow {
        let a = account(c.account)
        return ListRow(id: c.id, accountID: c.account, accountLetter: a?.letter ?? "?", senders: c.senders,
                       messageCount: c.messages.count, subject: c.subject.isEmpty ? Words.noSubject : c.subject,
                       preview: c.preview, date: c.date, unread: c.unread, starred: c.starred,
                       hasAttachment: c.hasAttachment, hasDraft: c.hasDraft, readOnly: a?.readOnly ?? false,
                       labelIDs: c.labels)
    }

    private func draftRow(_ d: Draft) -> ListRow {
        let a = account(d.accountID)
        let who = d.to.first.map { "To \($0.split(separator: " ").first.map(String.init) ?? $0)" } ?? "To no one yet"
        return ListRow(id: ConversationID("draft:\(d.id.rawValue)"), accountID: d.accountID, accountLetter: a?.letter ?? "?",
                       senders: who, messageCount: 1, subject: d.subject.isEmpty ? Words.noSubject : d.subject,
                       preview: d.body, date: options.now(), unread: false, draftID: d.id, readOnly: false)
    }

    private func members(_ place: Place) -> [DemoConversation] {
        let live = convs.filter { !$0.trashed && !$0.spam }
        switch place {
        case .allInboxes: return live.filter(\.inInbox)
        case .inbox(let a): return live.filter { $0.inInbox && $0.account == a }
        case .starred: return live.filter(\.starred)
        case .drafts: return []
        case .sent: return live.filter { $0.messages.contains(where: \.isMe) }
        case .allMail: return live
        case .spam: return convs.filter(\.spam)
        case .trash: return convs.filter(\.trashed)
        case .label(let a, let l): return live.filter { $0.account == a && $0.labels.contains(l) }
        }
    }

    private func inTab(_ list: [DemoConversation], _ tab: ListTab?) -> [DemoConversation] {
        switch tab {
        case nil: return list
        case .important: return list.filter { $0.split == .important }
        case .other: return list.filter { $0.split == .other }
        case .label(let l):
            let inScope = Set(list.map(\.account))
            return convs.filter { c in !c.trashed && !c.spam && c.labels.contains(l) && inScope.contains(c.account) }
        }
    }

    private func tabs(for place: Place) -> [TabInfo] {
        guard place.hasTabs else { return [] }
        let list = members(place)
        func info(_ tab: ListTab, _ title: String) -> TabInfo {
            let m = inTab(list, tab)
            return TabInfo(tab: tab, title: title, unread: m.filter(\.unread).count, total: m.count)
        }
        var out = [info(.important, "Important"), info(.other, "Other")]
        if case .inbox(let a) = place, a != DemoData.work { return out }
        // The Ask demo files mail under Technology: pinned, so moves can be seen going into it.
        if options.scenario == .ask { out.append(info(.label(DemoData.technology), "Technology")) }
        out.append(info(.label(DemoData.receipts), "Receipts"))
        out.append(info(.label(DemoData.travel), "Travel"))
        return out
    }

    // MARK: MailService

    public func directory() async throws -> MailDirectory {
        await pause()
        let inbox = members(.allInboxes)
        let places: [PlaceEntry] = [
            PlaceEntry(place: .allInboxes, name: "All inboxes", count: inbox.filter { $0.split == .important && $0.unread }.count),
            PlaceEntry(place: .starred, name: "Starred"),
            PlaceEntry(place: .drafts, name: "Drafts", count: drafts.count),
            PlaceEntry(place: .sent, name: "Sent"),
            PlaceEntry(place: .allMail, name: "All mail"),
            PlaceEntry(place: .spam, name: "Spam"),
            PlaceEntry(place: .trash, name: "Trash"),
        ]
        var accts = accounts
        for i in accts.indices {
            for j in accts[i].labels.indices {
                let l = accts[i].labels[j].id
                accts[i].labels[j].unread = convs.filter { !$0.trashed && $0.labels.contains(l) && $0.unread }.count
            }
        }
        return MailDirectory(places: places, accounts: accts)
    }

    public func connection() async -> ConnectionState {
        switch options.scenario {
        case .notPaired: return ConnectionState(macName: nil, status: .notPaired)
        case .offline: return ConnectionState(macName: macName, status: .offline(since: syncedAt.addingTimeInterval(-25 * 60)))
        case .firstSync: return ConnectionState(macName: macName, status: .syncing)
        // As LiveMap.status: an account waiting for the person doesn't hold the time back; all of them: not syncing.
        case .allSignInNeeded: return ConnectionState(macName: macName, status: .notSyncing)
        default: return ConnectionState(macName: macName, status: .upToDate(at: syncedAt))
        }
    }

    public func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> ListPage {
        await pause()
        if options.scenario == .listFails { throw MailError("\(macName) didn't answer.") }
        let start = cursor.flatMap { Int($0.rawValue) } ?? 0
        let all: [ListRow]
        if place == .drafts {
            all = drafts.values.sorted { $0.id.rawValue < $1.id.rawValue }.map(draftRow)
        } else {
            let effectiveTab = place.hasTabs ? (tab ?? .important) : nil
            all = inTab(members(place), effectiveTab).sorted { $0.date > $1.date }.map(row)
        }
        let end = min(all.count, start + max(1, limit))
        let rows = start < end ? Array(all[start..<end]) : []
        return ListPage(rows: rows, next: end < all.count ? PageCursor(String(end)) : nil, tabs: tabs(for: place))
    }

    public func conversation(_ id: ConversationID) async throws -> Conversation {
        await pause()
        let i = try index(id)
        let c = convs[i]
        if !c.pending.isEmpty && !fetching.contains(id) {
            fetching.insert(id)
            let delay = options.bodyDelay
            Task {
                if delay > .zero { try? await Task.sleep(for: delay) }
                self.arrive(id)
            }
        }
        let a = account(c.account)
        return Conversation(id: c.id, subject: c.subject.isEmpty ? Words.noSubject : c.subject, accountID: c.account,
                            accountName: a?.name ?? "", accountLetter: a?.letter ?? "?", readOnly: a?.readOnly ?? false,
                            starred: c.starred, messages: c.messages, labelIDs: c.labels)
    }

    private func arrive(_ id: ConversationID) {
        fetching.remove(id)
        guard let i = convs.firstIndex(where: { $0.id == id }) else { return }
        for (mid, body) in convs[i].pending {
            if let j = convs[i].messages.firstIndex(where: { $0.id == mid }) { convs[i].messages[j].body = body }
        }
        convs[i].pending = [:]
        emit(.conversation(id))
    }

    public func reloadBody(_ message: MessageID, in conversation: ConversationID) async throws -> MessageBody {
        await pause()
        let i = try index(conversation)
        guard let j = convs[i].messages.firstIndex(where: { $0.id == message }) else { throw MailError(Words.targetGone) }
        if let body = convs[i].failsOnce.removeValue(forKey: message) {
            convs[i].messages[j].body = body
        }
        return convs[i].messages[j].body
    }

    public func setRead(_ ids: [ConversationID], read: Bool) async throws {
        await pause()
        for id in ids {
            let i = try index(id)
            try requireWritable(convs[i])
            if read {
                for j in convs[i].messages.indices { convs[i].messages[j].unread = false }
            } else if let last = convs[i].messages.indices.last {
                convs[i].messages[last].unread = true
            }
            emit(.conversation(id))
        }
        emit(.list)
        emit(.directory)
    }

    public func setStarred(_ id: ConversationID, starred: Bool) async throws {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        convs[i].starred = starred
        emit(.conversation(id))
        emit(.list)
    }

    public func archive(_ id: ConversationID) async throws -> UndoToken {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        let token = UndoToken(nextID("u"))
        undos[token] = .archive(id, wasInInbox: convs[i].inInbox)
        convs[i].inInbox = false
        emit(.list)
        emit(.directory)
        return token
    }

    public func trash(_ id: ConversationID) async throws -> UndoToken {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        let token = UndoToken(nextID("u"))
        undos[token] = .trash(id, wasInInbox: convs[i].inInbox)
        convs[i].trashed = true
        convs[i].inInbox = false
        emit(.list)
        emit(.directory)
        return token
    }

    public func move(_ id: ConversationID, to label: LabelID) async throws -> UndoToken {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        guard account(convs[i].account)?.labels.contains(where: { $0.id == label }) == true else { throw MailError(Words.targetGone) }
        let token = UndoToken(nextID("u"))
        undos[token] = .move(id, wasInInbox: convs[i].inInbox, labels: convs[i].labels)
        convs[i].labels = [label]
        convs[i].inInbox = false
        emit(.list)
        emit(.directory)
        return token
    }

    public func setSpam(_ id: ConversationID, spam: Bool) async throws -> UndoToken {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        guard convs[i].spam != spam else { return .noChange }
        let token = UndoToken(nextID("u"))
        undos[token] = .spam(id, wasSpam: convs[i].spam, wasInInbox: convs[i].inInbox)
        convs[i].spam = spam
        // Not spam: back to the Inbox, as Gmail and the engine do.
        convs[i].inInbox = !spam
        emit(.list)
        emit(.directory)
        return token
    }

    public func setLabel(_ id: ConversationID, label: LabelID, apply: Bool) async throws -> UndoToken {
        await pause()
        let i = try index(id)
        try requireWritable(convs[i])
        guard account(convs[i].account)?.labels.contains(where: { $0.id == label }) == true else { throw MailError(Words.targetGone) }
        let had = convs[i].labels.contains(label)
        guard had != apply else { return .noChange }
        let token = UndoToken(nextID("u"))
        undos[token] = .label(id, label, had: had)
        if apply { convs[i].labels.insert(label) } else { convs[i].labels.remove(label) }
        emit(.conversation(id))
        emit(.list)
        emit(.directory)
        return token
    }

    // MARK: Folders and labels

    private func writableAccount(_ id: AccountID) throws -> Int {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { throw MailError(Words.targetGone) }
        if accounts[i].readOnly { throw MailError(Words.readOnlyLine) }
        return i
    }

    private var nestingEnabled = true
    public func nestedFolders(enabled: Bool?) async throws -> Bool {
        if let enabled { nestingEnabled = enabled }
        return nestingEnabled
    }

    private func validName(_ name: String, in a: Account, except: LabelID? = nil) throws -> String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw MailError(Words.badLabelName(a.kind)) }
        if a.kind == .imap, clean.contains("/") {
            if except != nil { throw MailError(Words.slashInFolder) }
            if !nestingEnabled { throw MailError(Words.nestingDisabled) }
            if clean.components(separatedBy: "/").contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                throw MailError(Words.badLabelName(a.kind))
            }
        }
        if a.labels.contains(where: { $0.id != except && $0.name.lowercased() == clean.lowercased() }) {
            throw MailError(Words.labelExists(a.kind))
        }
        return clean
    }

    public func createLabel(account id: AccountID, name: String) async throws -> MailLabel {
        await pause()
        let i = try writableAccount(id)
        let clean = try validName(name, in: accounts[i])
        let parts = clean.components(separatedBy: "/")
        func make(_ depth: Int) -> MailLabel {
            MailLabel(id: LabelID("\(id.rawValue)/\(nextID("l"))"), name: parts.prefix(depth + 1).joined(separator: "/"),
                      depth: depth, leaf: depth == 0 ? nil : parts[depth])
        }
        if accounts[i].kind == .imap {
            for depth in parts.indices.dropLast() {
                let parent = make(depth)
                if !accounts[i].labels.contains(where: { $0.name.lowercased() == parent.name.lowercased() }) {
                    accounts[i].labels.append(parent)
                }
            }
        }
        let label = make(parts.count - 1)
        accounts[i].labels.append(label)
        if parts.count > 1 { accounts[i].labels.sort { $0.name < $1.name } }
        emit(.directory)
        return label
    }

    @discardableResult
    public func renameLabel(account id: AccountID, label: LabelID, to name: String) async throws -> UndoToken {
        await pause()
        let i = try writableAccount(id)
        guard accounts[i].canEditLabels else { throw MailError(Words.labelsUnsupported) }
        guard let j = accounts[i].labels.firstIndex(where: { $0.id == label }) else { throw MailError(Words.labelGone(accounts[i].kind)) }
        let clean = try validName(name, in: accounts[i], except: label)
        let old = accounts[i].labels[j].name
        accounts[i].labels[j].name = clean
        emit(.directory)
        emit(.list)
        guard accounts[i].kind == .google else { return .noChange }
        let token = UndoToken(nextID("u"))
        undos[token] = .renameLabel(id, label, name: old)
        return token
    }

    @discardableResult
    public func deleteLabel(account id: AccountID, label: LabelID) async throws -> UndoToken {
        await pause()
        let i = try writableAccount(id)
        guard accounts[i].canEditLabels else { throw MailError(Words.labelsUnsupported) }
        guard let j = accounts[i].labels.firstIndex(where: { $0.id == label }) else { throw MailError(Words.labelGone(accounts[i].kind)) }
        let members = Set(convs.filter { $0.labels.contains(label) }.map(\.id))
        if accounts[i].kind == .imap, !members.isEmpty { throw MailError(Words.folderNotEmpty) }
        let removed = accounts[i].labels.remove(at: j)
        for k in convs.indices { convs[k].labels.remove(label) }
        emit(.directory)
        emit(.list)
        guard accounts[i].kind == .google else { return .noChange }
        let token = UndoToken(nextID("u"))
        undos[token] = .deleteLabel(id, removed, at: j, members: members)
        return token
    }

    /// What the demo's "Mac" does with an Ask request. It knows two things: filing the
    /// conversations on screen (the request's context) under a folder the request names ("move
    /// the emails on this screen to Technology"), and filing the Linear mail in the inboxes under
    /// Work's Technology folder. The answer says what it did.
    public func carryOut(_ request: String, context: AskContext? = nil, earlier: [AskAttachment.Earlier] = []) -> String {
        let words = request.lowercased()
        // A follow-up: "yes" (or "do it") confirms what the last answer proposed.
        let bare = words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if ["yes", "yes please", "do it", "ok", "sure", "go ahead"].contains(bare) {
            guard let proposed = earlier.last?.answer, proposed.contains("Want me to move") else {
                return "Yes to what? Say what you'd like done."
            }
            return carryOut("move all my linear emails to technology")
        }
        // A question about the Linear mail: the demo's Mac proposes the move and waits for a yes.
        if words.contains("linear"), !words.contains("move") {
            let count = convs.filter { $0.inInbox && !$0.trashed && $0.senders == "Linear" }.reduce(0) { $0 + $1.messages.count }
            guard count > 0 else { return "There's no Linear mail in your inboxes." }
            return "You have \(count) emails from Linear in your inboxes. Want me to move them to Technology?"
        }
        let onScreen = ["screen", "these", "this", "selected", "shown"].contains { words.contains($0) }
        if onScreen, let context, !context.items.isEmpty {
            return moveShown(context.items.map(\.conversation), request: words)
        }
        guard words.contains("linear") else {
            return "The demo's Mac only knows how to move Linear mail."
        }
        guard let work = accounts.firstIndex(where: { $0.id == DemoData.work }),
              let technology = accounts[work].labels.first(where: { $0.id == DemoData.technology }) else {
            return "There's no Technology folder to move it to."
        }
        var moved = 0
        for i in convs.indices where convs[i].inInbox && !convs[i].trashed && convs[i].senders == "Linear" {
            moved += convs[i].messages.count
            convs[i].labels = [technology.id]
            convs[i].inInbox = false
        }
        guard moved > 0 else { return "There's no Linear mail in your inboxes." }
        emit(.list)
        emit(.directory)
        return "Moved \(moved) emails from Linear to Technology."
    }

    /// Files the listed conversations under the folder the request names, where their account has
    /// one by that name.
    private func moveShown(_ ids: [ConversationID], request: String) -> String {
        let names = Set(accounts.flatMap(\.labels).map(\.name))
        guard let name = names.sorted().first(where: { request.contains($0.lowercased()) }) else {
            return "Which folder should they go to?"
        }
        var moved = 0
        var stayed = 0
        for id in ids {
            guard let i = convs.firstIndex(where: { $0.id == id }), convs[i].inInbox, !convs[i].trashed else { continue }
            guard let label = account(convs[i].account)?.labels.first(where: { $0.name == name }),
                  account(convs[i].account)?.readOnly != true else {
                stayed += 1
                continue
            }
            convs[i].labels = [label.id]
            convs[i].inInbox = false
            moved += 1
        }
        if moved > 0 {
            emit(.list)
            emit(.directory)
        }
        let what = moved == 1 ? "1 conversation" : "\(moved) conversations"
        var answer = "Moved \(what) on this screen to \(name)."
        if stayed > 0 { answer += " \(stayed) \(stayed == 1 ? "is" : "are") in accounts without a \(name) folder, so \(stayed == 1 ? "it" : "they") stayed." }
        return answer
    }

    /// Where a message is now (the demo looks through every conversation).
    public func locate(message: MessageID, account: AccountID, notIn dead: ConversationID) async throws -> ConversationID? {
        await pause()
        return convs.first { $0.id != dead && $0.account == account && $0.messages.contains { $0.id == message } }?.id
    }

    /// Merges one conversation's messages into another, as a provider's threading does when a
    /// reply first lands in a thread of its own (tests): the first id no longer opens.
    public func merge(_ from: ConversationID, into: ConversationID) {
        guard let i = convs.firstIndex(where: { $0.id == from }), let j = convs.firstIndex(where: { $0.id == into }) else { return }
        convs[j].messages += convs[i].messages
        convs[j].messages.sort { $0.date < $1.date }
        convs.remove(at: i)
        emit(.list)
        emit(.conversation(from))
        emit(.conversation(into))
    }

    /// A reply arriving in a thread of its own (tests): a new conversation with one message.
    @discardableResult
    public func arriveAlone(account: AccountID, subject: String, from: String, text: String) -> (ConversationID, MessageID) {
        let cid = ConversationID(nextID("c-solo"))
        let mid = MessageID(cid.rawValue + ".1")
        let m = Message(id: mid, fromName: from, fromAddress: "\(from.lowercased().split(separator: " ").first ?? "x")@cloudbox.example",
                        toLine: "to me", date: options.now(), unread: true, preview: text, body: .text(text))
        convs.insert(DemoConversation(id: cid, account: account, subject: subject, senders: from, messages: [m], split: .important), at: 0)
        emit(.list)
        return (cid, mid)
    }

    public func undo(_ token: UndoToken) async throws {
        await pause()
        guard let record = undos.removeValue(forKey: token) else { throw MailError("There's nothing to undo.") }
        switch record {
        case .archive(let id, let was):
            convs[try index(id)].inInbox = was
        case .move(let id, let was, let labels):
            let i = try index(id)
            convs[i].labels = labels
            convs[i].inInbox = was
        case .trash(let id, let was):
            let i = try index(id)
            convs[i].trashed = false
            convs[i].inInbox = was
        case .spam(let id, let wasSpam, let wasInInbox):
            let i = try index(id)
            convs[i].spam = wasSpam
            convs[i].inInbox = wasInInbox
        case .label(let id, let label, let had):
            let i = try index(id)
            if had { convs[i].labels.insert(label) } else { convs[i].labels.remove(label) }
            emit(.conversation(id))
        case .renameLabel(let a, let label, let name):
            if let i = accounts.firstIndex(where: { $0.id == a }), let j = accounts[i].labels.firstIndex(where: { $0.id == label }) {
                accounts[i].labels[j].name = name
            }
        case .deleteLabel(let a, let label, let at, let members):
            if let i = accounts.firstIndex(where: { $0.id == a }) {
                accounts[i].labels.insert(label, at: min(at, accounts[i].labels.count))
            }
            for k in convs.indices where members.contains(convs[k].id) { convs[k].labels.insert(label.id) }
        }
        emit(.list)
        emit(.directory)
    }

    public func search(_ query: String, limit: Int) async throws -> [ListRow] {
        await pause()
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return convs
            .filter { c in
                !c.trashed && !c.spam && (c.subject.lowercased().contains(q) || c.senders.lowercased().contains(q)
                    || c.messages.contains { m in
                        if case .text(let t) = m.body, t.lowercased().contains(q) { return true }
                        return m.fromName.lowercased().contains(q)
                    })
            }
            .sorted { $0.date > $1.date }
            .prefix(limit)
            .map(row)
    }

    private static let fixedPeople: [(name: String, address: String)] = [
        ("Malik Osei", "malik@example.com"),
        ("Maya Lin", "maya@example.com"),
        ("Alex Rivera", "alex@example.com"),
        ("Samira Patel", "samira@example.com"),
    ]

    public func people(matching query: String, account: AccountID?, limit: Int) async throws -> [PersonSuggestion] {
        await pause()
        let q = Self.foldQuery(query)
        guard !q.isEmpty, limit > 0 else { return [] }

        struct Candidate {
            var name: String
            var address: String
            var writtenTo: Bool
            var lastSeen: Date
        }

        let own = Set(accounts.map { $0.address.lowercased() })
        var byAddress: [String: Candidate] = [:]

        func consider(name: String, address: String, writtenTo: Bool, seen: Date) {
            let addr = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = addr.lowercased()
            guard !key.isEmpty, !own.contains(key) else { return }
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if var existing = byAddress[key] {
                if writtenTo { existing.writtenTo = true }
                if seen > existing.lastSeen {
                    existing.lastSeen = seen
                    if !cleanName.isEmpty && cleanName.caseInsensitiveCompare(addr) != .orderedSame {
                        existing.name = cleanName
                    }
                } else if existing.name.isEmpty || existing.name.caseInsensitiveCompare(addr) == .orderedSame {
                    if !cleanName.isEmpty { existing.name = cleanName }
                }
                byAddress[key] = existing
            } else {
                byAddress[key] = Candidate(name: cleanName, address: addr, writtenTo: writtenTo, lastSeen: seen)
            }
        }

        for conv in convs where !conv.trashed && !conv.spam {
            if let account, conv.account != account { continue }
            let repliedInThread = conv.messages.contains(where: \.isMe)
            for m in conv.messages {
                if !m.isMe {
                    consider(name: m.fromName, address: m.fromAddress, writtenTo: repliedInThread, seen: m.date)
                }
                for r in m.recipients {
                    consider(name: r.name, address: r.address, writtenTo: m.isMe, seen: m.date)
                }
            }
        }

        for p in Self.fixedPeople {
            consider(name: p.name, address: p.address, writtenTo: false, seen: .distantPast)
        }

        return byAddress.values
            .filter { Self.matchesPerson(name: $0.name, address: $0.address, query: q) }
            .sorted { a, b in
                if a.writtenTo != b.writtenTo { return a.writtenTo }
                if a.lastSeen != b.lastSeen { return a.lastSeen > b.lastSeen }
                return a.address.lowercased() < b.address.lowercased()
            }
            .prefix(limit)
            .map { PersonSuggestion(name: $0.name, address: $0.address) }
    }

    private static func foldQuery(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func matchesPerson(name: String, address: String, query q: String) -> Bool {
        let foldedName = foldQuery(name)
        let foldedAddr = foldQuery(address)
        if foldedName.hasPrefix(q) || foldedAddr.hasPrefix(q) { return true }
        let words = (foldedName + " " + foldedAddr).split { !$0.isLetter && !$0.isNumber }
        return words.contains { $0.hasPrefix(q) }
    }

    public func newDraft(_ kind: DraftKind) async throws -> Draft {
        await pause()
        let id = DraftID(nextID("d"))
        let cid: ConversationID
        let forward: Bool
        switch kind {
        case .new:
            let a = accounts.first(where: { !$0.readOnly }) ?? accounts[0]
            return Draft(id: id, accountID: a.id, fromName: a.name, fromAddress: a.address)
        case .newFrom(let chosen):
            guard let a = account(chosen) else { throw MailError(Words.targetGone) }
            guard a.canSend else { throw MailError(Words.cantSendFrom(a.name)) }
            return Draft(id: id, accountID: a.id, fromName: a.name, fromAddress: a.address)
        case .reply(let c), .replyAll(let c): cid = c; forward = false
        case .forward(let c): cid = c; forward = true
        }
        let everyone: Bool
        if case .replyAll = kind { everyone = true } else { everyone = false }
        let c = convs[try index(cid)]
        let a = account(c.account)
        let target = forward ? c.messages.last : (c.messages.last { !$0.isMe } ?? c.messages.last)
        let prefix = forward ? "Fwd: " : "Re: "
        let subject = c.subject.lowercased().hasPrefix(prefix.lowercased()) ? c.subject : prefix + c.subject
        // The engine's draft text (inbox_mail make_draft), mapped as the live service maps it. A
        // reply comes as an IMAP account's does: the attribution and quoted lines in the text,
        // none recorded apart; a forward with its quote recorded too.
        var parts: (body: String, quote: String?) = ("", nil)
        if let t = target, case .text(let text) = t.body {
            let who = t.isMe ? "Jordan Lee <\(t.fromAddress)>" : "\(t.fromName) <\(t.fromAddress)>"
            if forward {
                let quote = DraftText.forwardQuote(from: who, date: t.date, subject: c.subject, to: [t.toLine], text: text)
                parts = DraftText.split(body: "\n\n" + quote, quote: quote)
            } else {
                parts = DraftText.split(body: DraftText.replyQuote(from: who, date: t.date, text: text), quote: "")
            }
        }
        return Draft(id: id, replyTo: forward ? nil : cid, accountID: c.account, fromName: a?.name ?? "", fromAddress: a?.address ?? "",
                     to: forward ? [] : Self.recipients(of: c.messages, target: target, everyone: everyone), subject: subject,
                     body: parts.body, quoted: parts.quote)
    }

    /// Who a reply goes to: the sender, and with "everyone" the other people in the conversation.
    static func recipients(of messages: [Message], target: Message?, everyone: Bool) -> [String] {
        guard let target else { return [] }
        var out = [target.fromName]
        if everyone {
            for m in messages where !m.isMe && !out.contains(m.fromName) { out.append(m.fromName) }
        }
        return out
    }

    public func draft(_ id: DraftID) async throws -> Draft {
        await pause()
        guard let d = drafts[id] else { throw MailError("This draft isn't here anymore.") }
        return d
    }

    public func saveDraft(_ draft: Draft) async throws -> Draft {
        await pause()
        drafts[draft.id] = draft
        if let c = draft.replyTo, let i = convs.firstIndex(where: { $0.id == c }) { convs[i].hasDraft = true }
        emit(.directory)
        return draft
    }

    public func attach(to draft: Draft, name: String, mime: String, data: Data) async throws -> Draft {
        await pause()
        var d = drafts[draft.id] ?? draft
        d.to = draft.to; d.cc = draft.cc; d.bcc = draft.bcc; d.subject = draft.subject; d.body = draft.body; d.quoted = draft.quoted
        d.attachments.append(DraftFile(id: UUID().uuidString, name: name, byteCount: data.count))
        drafts[d.id] = d
        return d
    }

    public func removeAttachment(_ id: String, from draft: Draft) async throws -> Draft {
        await pause()
        var d = drafts[draft.id] ?? draft
        d.attachments.removeAll { $0.id == id }
        drafts[d.id] = d
        return d
    }

    public func discardDraft(_ id: DraftID) async throws {
        await pause()
        if let d = drafts.removeValue(forKey: id), let c = d.replyTo, let i = convs.firstIndex(where: { $0.id == c }) {
            convs[i].hasDraft = drafts.values.contains { $0.replyTo == c }
        }
        emit(.directory)
        emit(.list)
    }

    public func send(_ draft: Draft) async throws -> OutgoingHold {
        await pause()
        if draft.to.isEmpty { throw MailError("Add someone to send it to.") }
        drafts.removeValue(forKey: draft.id)
        let id = OutgoingID(nextID("o"))
        let until = options.now().addingTimeInterval(options.holdSeconds)
        holds[id] = Hold(draft: draft, until: until)
        let seconds = options.holdSeconds
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            self.deliver(id)
        }
        emit(.directory)
        return OutgoingHold(id: id, until: until, subject: draft.subject)
    }

    /// Ends a hold now (tests; the hold's own timer calls it too).
    public func deliver(_ id: OutgoingID) {
        guard let hold = holds.removeValue(forKey: id) else { return }
        let d = hold.draft
        let now = options.now()
        let preview = d.body.split(separator: "\n").first.map(String.init) ?? d.body
        if let cid = d.replyTo, let i = convs.firstIndex(where: { $0.id == cid }) {
            let n = convs[i].messages.count + 1
            convs[i].messages.append(Message(id: MessageID("\(cid.rawValue).\(n)"), fromName: "Jordan Lee", fromAddress: d.fromAddress,
                                             isMe: true, toLine: "to \(d.to.joined(separator: ", "))", date: now, preview: preview, body: .text(d.messageText)))
            if !convs[i].senders.contains("me") { convs[i].senders += ", me" }
            convs[i].hasDraft = drafts.values.contains { $0.replyTo == cid }
            emit(.conversation(cid))
        } else {
            let cid = ConversationID(nextID("c-sent"))
            convs.append(DemoConversation(id: cid, account: d.accountID, subject: d.subject, senders: "me",
                                          messages: [Message(id: MessageID("\(cid.rawValue).1"), fromName: "Jordan Lee", fromAddress: d.fromAddress,
                                                             isMe: true, toLine: "to \(d.to.joined(separator: ", "))", date: now, preview: preview, body: .text(d.messageText))],
                                          split: .important, inInbox: false))
        }
        emit(.sent(id))
        emit(.list)
    }

    public func undoSend(_ id: OutgoingID) async throws -> Draft {
        await pause()
        guard let hold = holds.removeValue(forKey: id) else { throw MailError("It was sent already.") }
        drafts[hold.draft.id] = hold.draft
        emit(.directory)
        return hold.draft
    }

    public func changes() -> AsyncStream<MailChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: MailChange.self, bufferingPolicy: .bufferingNewest(32))
        let key = UUID()
        listeners[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(key) }
        }
        return stream
    }

    private func removeListener(_ key: UUID) { listeners[key] = nil }

    /// Whether a message is still in its hold (tests).
    public func isHeld(_ id: OutgoingID) -> Bool { holds[id] != nil }
}
