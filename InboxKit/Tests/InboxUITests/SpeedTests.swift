import Foundation
import Testing
@testable import InboxUI

/// The demo, with a slow directory, a slow list, a slow send or a failing send when asked for:
/// what the screens wait on (and don't).
actor TimedService: MailService {
    let inner: DemoMailService
    var directoryDelay: Duration = .zero
    var listDelay: Duration = .zero
    var sendDelay: Duration = .zero
    var sendFails = false
    var saveDelay: Duration = .zero
    var saveFails = false
    private(set) var saveCalls = 0
    /// What `locate` answers, in turn (nil entries: not found); none: the demo's own answer.
    var locateScript: [ConversationID?]?
    private(set) var locateCalls = 0
    /// Conversations the "Mac" answers for with another (where their mail is now).
    var redirect: [ConversationID: ConversationID] = [:]
    private(set) var listCalls = 0
    private(set) var listsAtOnce = 0
    private var listsOut = 0

    init(_ inner: DemoMailService) { self.inner = inner }

    func script(locate: [ConversationID?]) { locateScript = locate }
    func redirect(_ from: ConversationID, to: ConversationID) { redirect[from] = to }

    func locate(message: MessageID, account: AccountID, notIn dead: ConversationID) async throws -> ConversationID? {
        locateCalls += 1
        if var script = locateScript, !script.isEmpty {
            let next = script.removeFirst()
            locateScript = script
            return next
        }
        if locateScript != nil { return nil }
        return try await inner.locate(message: message, account: account, notIn: dead)
    }

    func set(directory: Duration? = nil, list: Duration? = nil, send: Duration? = nil, sendFails: Bool? = nil) {
        if let directory { directoryDelay = directory }
        if let list { listDelay = list }
        if let send { sendDelay = send }
        if let sendFails { self.sendFails = sendFails }
    }

    func directory() async throws -> MailDirectory {
        if directoryDelay > .zero { try? await Task.sleep(for: directoryDelay) }
        return try await inner.directory()
    }
    func connection() async -> ConnectionState { await inner.connection() }
    func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> ListPage {
        listCalls += 1
        listsOut += 1
        listsAtOnce = max(listsAtOnce, listsOut)
        defer { listsOut -= 1 }
        if listDelay > .zero { try? await Task.sleep(for: listDelay) }
        return try await inner.listPage(place: place, tab: tab, after: cursor, limit: limit)
    }
    func conversation(_ id: ConversationID) async throws -> Conversation { try await inner.conversation(redirect[id] ?? id) }
    func reloadBody(_ message: MessageID, in conversation: ConversationID) async throws -> MessageBody { try await inner.reloadBody(message, in: conversation) }
    func setRead(_ ids: [ConversationID], read: Bool) async throws { try await inner.setRead(ids, read: read) }
    func setStarred(_ id: ConversationID, starred: Bool) async throws { try await inner.setStarred(id, starred: starred) }
    func archive(_ id: ConversationID) async throws -> UndoToken { try await inner.archive(id) }
    func trash(_ id: ConversationID) async throws -> UndoToken { try await inner.trash(id) }
    func move(_ id: ConversationID, to label: LabelID) async throws -> UndoToken { try await inner.move(id, to: label) }
    func undo(_ token: UndoToken) async throws { try await inner.undo(token) }
    func search(_ query: String, limit: Int) async throws -> [ListRow] { try await inner.search(query, limit: limit) }
    func newDraft(_ kind: DraftKind) async throws -> Draft { try await inner.newDraft(kind) }
    func draft(_ id: DraftID) async throws -> Draft { try await inner.draft(id) }
    func saveDraft(_ draft: Draft) async throws -> Draft {
        saveCalls += 1
        if saveDelay > .zero { try? await Task.sleep(for: saveDelay) }
        if saveFails { throw MailError("Your Mac couldn't save it.") }
        return try await inner.saveDraft(draft)
    }
    func setSave(delay: Duration? = nil, fails: Bool? = nil) {
        if let delay { saveDelay = delay }
        if let fails { saveFails = fails }
    }
    func discardDraft(_ id: DraftID) async throws { try await inner.discardDraft(id) }
    func send(_ draft: Draft) async throws -> OutgoingHold {
        if sendDelay > .zero { try? await Task.sleep(for: sendDelay) }
        if sendFails { throw MailError("Your Mac couldn't send it.") }
        return try await inner.send(draft)
    }
    func undoSend(_ id: OutgoingID) async throws -> Draft { try await inner.undoSend(id) }
    func changes() async -> AsyncStream<MailChange> { await inner.changes() }
}

@MainActor
@Suite struct ChangeDispatchTests {
    private func model(_ service: TimedService) async -> InboxModel {
        let m = InboxModel(service: service, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        await m.changesSettled()
        return m
    }

    @Test func aSlowDirectoryDoesntHoldUpTheList() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        await service.set(directory: .milliseconds(500))
        let before = await service.listCalls
        let clock = ContinuousClock()
        let start = clock.now
        // As one notice brings them: the directory first, then the list.
        m.dispatch(.directory)
        m.dispatch(.list)
        for _ in 0..<200 where await service.listCalls == before { try await Task.sleep(for: .milliseconds(2)) }
        let listStarted = clock.now - start
        #expect(await service.listCalls == before + 1)
        #expect(listStarted < .milliseconds(150), "the list waited \(listStarted) behind the directory")
        await m.changesSettled()
    }

    @Test func repeatsWhileLoadingFoldIntoOneMore() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        await service.set(list: .milliseconds(400))
        let before = await service.listCalls
        m.dispatch(.list)
        // The first load is out; five more arrive while it is (well inside its 400 ms).
        for _ in 0..<200 where await service.listCalls == before { try await Task.sleep(for: .milliseconds(1)) }
        for _ in 0..<5 {
            m.dispatch(.list)
            try await Task.sleep(for: .milliseconds(5))
        }
        await m.changesSettled()
        let calls = await service.listCalls - before
        #expect(calls == 2, "six list changes while one load was out made \(calls) loads")
        #expect(await service.listsAtOnce == 1)
    }

    @Test func aNewRowIsInTheListAsSoonAsTheListReloads() async throws {
        let s = demo()
        let m = await model(TimedService(s))
        let lunch = try #require(m.rows.first { $0.subject == "Lunch?" })
        try await s.archive(lunch.id)
        m.dispatch(.list)
        await m.changesSettled()
        #expect(!m.rows.contains { $0.id == lunch.id })
    }
}

@MainActor
@Suite struct OptimisticSendTests {
    private func open(_ service: TimedService, subject: String = "Lunch?") async -> (InboxModel, ConversationModel) {
        let m = InboxModel(service: service, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        await m.open(m.rows.first { $0.subject == subject }!)
        return (m, m.conversation!)
    }

    private func fastHolds() -> DemoMailService {
        DemoMailService(options: .init(scenario: .standard, latency: .zero, bodyDelay: .zero, holdSeconds: 60))
    }

    @Test func theBubbleIsThereBeforeAnyRoundTrip() async throws {
        let service = TimedService(fastHolds())
        let (m, c) = await open(service)
        await service.set(send: .milliseconds(300))
        let sending = Task { await m.quickReply(to: c.id, text: "  Thai works for me.  ") }
        try await Task.sleep(for: .milliseconds(10))
        #expect(c.outgoing.count == 1, "no bubble until the send came back")
        #expect(c.outgoing.first?.text == "Thai works for me." && c.outgoing.first?.state == .sending)
        #expect(c.outgoing.first?.message.isMe == true)
        #expect(await sending.value)
        #expect(c.outgoing.first?.hold != nil)
    }

    @Test func sentAsSoonAsTheMacSaysThenTheRealOneTakesItsPlace() async throws {
        let inner = fastHolds()
        let service = TimedService(inner)
        let (m, c) = await open(service)
        let mineBefore = c.conversation!.messages.filter(\.isMe).count
        #expect(await m.quickReply(to: c.id, text: "Noon?"))
        let hold = try #require(c.outgoing.first?.hold)
        // The hold ends: "Sent" at once, before any reload.
        await m.handle(.sent(hold))
        #expect(c.outgoing.first?.state == .sent)
        // The Mac has it in the thread now; the reload brings it and the stand-in goes.
        await inner.deliver(hold)
        await c.load()
        #expect(c.conversation!.messages.filter(\.isMe).count == mineBefore + 1)
        #expect(c.outgoing.isEmpty, "the stand-in stayed beside the real message")
    }

    @Test func aSendThatFailsTakesTheBubbleAway() async throws {
        let service = TimedService(fastHolds())
        let (m, c) = await open(service)
        await service.set(sendFails: true)
        #expect(await m.quickReply(to: c.id, text: "Noon?") == false)
        #expect(c.outgoing.isEmpty)
        #expect(m.notices.current?.notice.text == "Your Mac couldn't send it.")
    }

    @Test func undoTakesTheBubbleAway() async throws {
        let service = TimedService(fastHolds())
        let (m, c) = await open(service)
        #expect(await m.quickReply(to: c.id, text: "Noon?"))
        let hold = try #require(c.outgoing.first?.hold)
        await m.perform(.send(hold))
        #expect(c.outgoing.isEmpty)
    }

    @Test func aReplyFromTheComposerShowsInTheThreadToo() async throws {
        let service = TimedService(fastHolds())
        let (m, c) = await open(service)
        await m.reply(to: c.id)
        let compose = try #require(m.compose)
        compose.body = "From the sheet."
        await service.set(send: .milliseconds(200))
        let sending = Task { await compose.send() }
        try await Task.sleep(for: .milliseconds(10))
        #expect(c.outgoing.first?.text.hasPrefix("From the sheet.") == true)
        await sending.value
        #expect(c.outgoing.first?.hold != nil)
    }
}