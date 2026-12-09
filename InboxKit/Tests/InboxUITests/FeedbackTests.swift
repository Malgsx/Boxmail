import Foundation
import Testing
@testable import InboxUI

/// A Mac's agent with an answer per request: a request held "working" until released, feedback
/// confirmed at once (as the helper does once OpenCode has started).
actor TwoLaneAsker: MacAsker {
    private(set) var sent: [(UUID, String, AskAttachment)] = []
    var held: Set<UUID> = []
    var feedbackAnswer: AskStatus = .init(state: .done, answer: "Sent to OpenCode on your Mac as “Box Mail feedback: The list jumps”. Open that session to review the plan and approve it.")
    var failSend = false

    func send(id: UUID, text: String, context: AskContext?) async throws {
        try await send(id: id, text: text, attachment: AskAttachment(screen: context))
    }

    func send(id: UUID, text: String, attachment: AskAttachment) async throws {
        if failSend { throw AskError.busy }
        sent.append((id, text, attachment))
        if attachment.kind == .ask { held.insert(id) }
    }

    func status(id: UUID) async throws -> AskStatus {
        guard let entry = sent.first(where: { $0.0 == id }) else { throw AskError.expired }
        if entry.2.kind == .feedback { return feedbackAnswer }
        return held.contains(id) ? .init(state: .working) : .init(state: .done, answer: "Done.")
    }

    func release(_ id: UUID) { held.remove(id) }
    func setFailSend(_ v: Bool) { failSend = v }
    func setFeedbackAnswer(_ s: AskStatus) { feedbackAnswer = s }
}

@MainActor
final class IDs {
    var n = 0
    func next() -> UUID {
        n += 1
        return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
    }
}

@MainActor
@Suite struct AskFollowUpTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func history(_ items: [AskExchange]) -> AskHistoryStore {
        let store = AskHistoryStore.inMemory()
        store.save(items)
        return store
    }

    private func exchange(_ n: Int, _ q: String, _ a: String?, minutesAgo: Double, kind: AskExchange.Kind = .ask) -> AskExchange {
        AskExchange(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 900 + n))!, request: q,
                    asked: base.addingTimeInterval(-minutesAgo * 60),
                    outcome: a.map { .answered($0) }, finished: a == nil ? nil : base.addingTimeInterval(-minutesAgo * 60 + 5), kind: kind)
    }

    @Test func aFollowUpGoesWithTheRecentExchanges() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .done, answer: "Moved 2 emails to Receipts."))])
        let store = history([
            exchange(1, "an hour ago", "old", minutesAgo: 60),
            exchange(2, "what's in Receipts?", "Nothing yet.", minutesAgo: 25),
            exchange(3, "send feedback", "Sent", minutesAgo: 20, kind: .feedback),
            exchange(4, "a", "b", minutesAgo: 15),
            exchange(5, "c", "d", minutesAgo: 10),
            exchange(6, "create a folder Receipts", "Created Receipts in jchlabs. Want me to move the 2 receipts into it?", minutesAgo: 2),
        ])
        let ids = IDs()
        let m = AskModel(asker: asker, history: store, interval: .milliseconds(1), now: { base }, makeID: { ids.next() })
        #expect(await m.submit("Yes."))
        let sent = try #require(await asker.attachments.first)
        #expect(sent.kind == .ask)
        #expect(sent.earlier.map(\.question) == ["what's in Receipts?", "a", "c", "create a folder Receipts"],
                "the last four requests of the half hour, oldest first, no feedback")
        #expect(sent.earlier.last?.answer.hasSuffix("Want me to move the 2 receipts into it?") == true)
    }

    @Test func eachIsCutToSixHundredCharacters() async throws {
        let long = String(repeating: "é", count: 900)
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = AskModel(asker: asker, history: history([exchange(1, long, long, minutesAgo: 1)]), now: { base })
        #expect(await m.submit("do it"))
        let earlier = try #require(await asker.attachments.first?.earlier.first)
        #expect(earlier.question.unicodeScalars.count == 600 && earlier.answer.unicodeScalars.count == 600)
    }

    @Test func nothingRecentNothingSent() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = AskModel(asker: asker, history: history([exchange(1, "old", "x", minutesAgo: 45)]), now: { base })
        #expect(await m.submit("hello"))
        #expect(await asker.attachments.first?.earlier.isEmpty == true)
    }
}

@MainActor
@Suite struct FeedbackTests {
    @Test func feedbackGoesBesideARunningRequestAndShowsAsItsOwnKind() async throws {
        let asker = TwoLaneAsker()
        let ids = IDs()
        let m = AskModel(asker: asker, interval: .milliseconds(1), makeID: { ids.next() })
        m.feedbackEnabled = true
        m.app = { AskAttachment.App(build: "28", ios: "26.1.0", device: "iPhone17,1") }
        m.context = { AskContext(screen: .list, title: "All inboxes", account: nil, tab: "Important", selected: false, items: []) }
        #expect(await m.submit("move my receipts"))
        let running = try #require(m.request)
        #expect(m.isRunning)
        let why = await m.sendFeedback("The list jumps when an answer comes.", includeContext: true)
        #expect(why == nil)
        // The bar's request is untouched: still the one running, its card unchanged.
        #expect(m.request == running && m.isRunning && m.phase == .waiting(running))
        await m.feedbackSettled()
        let fb = try #require(m.history.last { $0.kind == .feedback })
        #expect(fb.request == "The list jumps when an answer comes.")
        guard case .answered(let line)? = fb.outcome else { Issue.record("not confirmed"); return }
        #expect(line.hasPrefix("Sent to OpenCode on your Mac"))
        let sent = try #require(await asker.sent.last)
        #expect(sent.2.kind == .feedback)
        #expect(sent.2.app == AskAttachment.App(build: "28", ios: "26.1.0", device: "iPhone17,1"))
        #expect(sent.2.screen?.title == "All inboxes")
        // The running request ends as usual.
        await asker.release(running.id)
        await m.follow()
        #expect(m.phase == .answered(running, "Done."))
        // A later request's follow-ups leave the feedback out.
        #expect(m.followUps().map(\.question) == ["move my receipts"])
    }

    @Test func withoutTheSwitchOnlyTheAppGoes() async throws {
        let asker = TwoLaneAsker()
        let m = AskModel(asker: asker)
        m.feedbackEnabled = true
        m.context = { AskContext(screen: .list, title: "All inboxes", account: nil, tab: nil, selected: false, items: []) }
        #expect(await m.sendFeedback("Bigger text please", includeContext: false) == nil)
        let sent = try #require(await asker.sent.first)
        #expect(sent.2.screen == nil && sent.2.earlier.isEmpty && sent.2.app != nil)
    }

    @Test func aFeedbackTheMacWontTakeSaysWhyAndKeepsTheWords() async throws {
        let asker = TwoLaneAsker()
        await asker.setFailSend(true)
        let m = AskModel(asker: asker)
        m.feedbackEnabled = true
        let why = await m.sendFeedback("Something broke", includeContext: true)
        #expect(why == Words.askBusy)
        #expect(m.history.isEmpty, "a feedback the Mac didn't take left an entry in the window")
        #expect(m.phase == .idle, "the bar's card isn't used for feedback")
    }

    @Test func notWhenItIsOff() async {
        let m = AskModel(asker: TwoLaneAsker())
        #expect(await m.sendFeedback("x", includeContext: true) != nil)
        m.composeFeedback("x")
        #expect(m.feedbackComposer == nil)
        m.feedbackEnabled = true
        m.composeFeedback("x")
        #expect(m.feedbackComposer?.text == "x")
    }

    @Test func sendAsFeedbackStartsWithTheExchange() {
        let e = AskExchange(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a7")!, request: "Yes.", asked: Date(),
                            outcome: .answered("I don't have the earlier message."), finished: Date())
        let words = AskModel.feedbackDraft(for: e)
        #expect(words == "About this ask:\nI asked: Yes.\nIt answered: I don't have the earlier message.\n\n")
    }

    @Test func historyKeptBeforeFeedbackStillReads() throws {
        let json = #"[{"id":"00000000-0000-0000-0000-0000000000b1","request":"move","asked":1800000000000,"outcome":{"answered":{"_0":"Moved."}},"finished":1800000001000}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let items = try decoder.decode([AskExchange].self, from: Data(json.utf8))
        #expect(items.first?.kind == .ask && items.first?.outcome == .answered("Moved."))
    }

    @Test func unfinishedFeedbackAtLaunchIsFollowedNotTakenForTheBarsRequest() async throws {
        let asker = TwoLaneAsker()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = AskHistoryStore.inMemory()
        let fbID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c1")!
        store.save([AskExchange(id: fbID, request: "fb", asked: now.addingTimeInterval(-10), kind: .feedback)])
        try await asker.send(id: fbID, text: "fb", attachment: AskAttachment(kind: .feedback))
        let m = AskModel(asker: asker, history: store, interval: .milliseconds(1), now: { now })
        #expect(m.phase == .idle && !m.isRunning)
        await m.feedbackSettled()
        if case .answered? = m.history.first?.outcome {} else { Issue.record("feedback not followed: \(String(describing: m.history.first?.outcome))") }
    }
}

@Suite struct TaggedNoticeTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aTaggedNoticeIsOneAtATimeAndWithdrawn() {
        var q = NoticeQueue()
        q.post(Notice("Studio Mac didn't answer.", origin: .external, tag: "list-reload"), now: t0)
        let first = q.current?.id
        q.post(Notice("Studio Mac didn't answer.", origin: .external, tag: "list-reload"), now: t0.addingTimeInterval(1))
        #expect(q.current?.id == first, "the same state posted again stacked another notice")
        q.withdraw(tag: "list-reload", now: t0.addingTimeInterval(2))
        #expect(q.current == nil)
    }

    @Test func aWaitingOneIsWithdrawnBeforeItShowsLate() {
        var q = NoticeQueue()
        q.setSheet(open: true, now: t0)
        q.post(Notice("Studio Mac didn't answer.", origin: .external, tag: "list-reload"), now: t0)
        q.withdraw(tag: "list-reload", now: t0.addingTimeInterval(1))
        q.setSheet(open: false, now: t0.addingTimeInterval(2))
        #expect(q.current == nil, "a failure that was over showed once the sheet closed")
    }
}
/// An asker that only knows the screen (an older one): feedback can't go through it.
actor ScreenOnlyAsker: MacAsker {
    private(set) var sent = 0
    func send(id: UUID, text: String, context: AskContext?) async throws { sent += 1 }
    func status(id: UUID) async throws -> AskStatus { .init(state: .done, answer: "Done.") }
}

@MainActor
@Suite struct FeedbackRoundTwoTests {
    let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func exchange(_ n: Int, _ q: String, _ outcome: AskExchange.Outcome?, minutesAgo: Double) -> AskExchange {
        AskExchange(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 500 + n))!, request: q,
                    asked: base.addingTimeInterval(-minutesAgo * 60), outcome: outcome,
                    finished: outcome == nil ? nil : base.addingTimeInterval(-minutesAgo * 60 + 5))
    }

    private func store(_ items: [AskExchange]) -> AskHistoryStore {
        let s = AskHistoryStore.inMemory()
        s.save(items)
        return s
    }

    @Test func feedbackNeverGoesAsAnOrdinaryRequest() async throws {
        let asker = ScreenOnlyAsker()
        await #expect(throws: AskError.unsupported) {
            try await asker.send(id: UUID(), text: "x", attachment: AskAttachment(kind: .feedback))
        }
        #expect(await asker.sent == 0)
        let m = AskModel(asker: asker)
        m.feedbackEnabled = true
        #expect(await m.sendFeedback("x", includeContext: false) == "Update Box Mail on your Mac to send feedback.")
        #expect(m.history.isEmpty)
    }

    @Test func anOldMacSaysToUpdateBoxMail() async {
        let m = AskModel(asker: ScriptedAsker(sendError: AskError.unsupported, statuses: [.success(.init(state: .waiting))]))
        m.feedbackEnabled = true
        #expect(await m.sendFeedback("x", includeContext: true) == "Update Box Mail on your Mac to send feedback.")
    }

    @Test func takenThenFailedOnTheMacSaysSoWithTryAgain() async throws {
        let asker = TwoLaneAsker()
        await asker.setFeedbackAnswer(.init(state: .failed, answer: "Two feedback sessions are already running on the Mac."))
        let m = AskModel(asker: asker, interval: .milliseconds(1))
        m.feedbackEnabled = true
        var outcomes: [AskModel.FeedbackOutcome] = []
        m.onFeedbackOutcome = { outcomes.append($0) }
        #expect(await m.sendFeedback("The pill overlaps", includeContext: false) == nil)
        #expect(m.pendingStatus(of: try #require(m.history.last)) == "Sending to your Mac…")
        await m.feedbackSettled()
        guard case .failed(let id, let why)? = outcomes.first else { Issue.record("no failure told: \(outcomes)"); return }
        #expect(why == "Two feedback sessions are already running on the Mac.")
        #expect(m.history.last?.outcome == .failed(why))
        m.retryFeedback(id)
        #expect(m.feedbackComposer?.text == "The pill overlaps", "Try again lost the words")
    }

    @Test func takenThenNoAnswerCountsAsFailed() async throws {
        let asker = TwoLaneAsker()
        await asker.setFeedbackAnswer(.init(state: .working))
        let m = AskModel(asker: asker, interval: .milliseconds(1))
        m.feedbackEnabled = true
        m.feedbackTimeout = .milliseconds(30)
        var outcomes: [AskModel.FeedbackOutcome] = []
        m.onFeedbackOutcome = { outcomes.append($0) }
        #expect(await m.sendFeedback("x", includeContext: false) == nil)
        await m.feedbackSettled()
        guard case .failed(_, let why)? = outcomes.first else { Issue.record("no failure told"); return }
        #expect(why == Words.askNoAnswer)
    }

    @Test func confirmedItSaysSentWithTheMacsLine() async throws {
        let asker = TwoLaneAsker()
        let m = AskModel(asker: asker, interval: .milliseconds(1))
        m.feedbackEnabled = true
        var outcomes: [AskModel.FeedbackOutcome] = []
        m.onFeedbackOutcome = { outcomes.append($0) }
        _ = await m.sendFeedback("x", includeContext: false)
        await m.feedbackSettled()
        guard case .sent(let line)? = outcomes.first else { Issue.record("not confirmed"); return }
        #expect(line.hasPrefix("Sent to OpenCode on your Mac"))
    }

    @Test func feedbackTakesTheHalfHoursAsksButNotTheOneItQuotes() async throws {
        let asker = TwoLaneAsker()
        let quoted = exchange(3, "Yes.", .answered("I don't have the earlier message."), minutesAgo: 2)
        let m = AskModel(asker: asker, history: store([
            exchange(1, "an hour ago", .answered("x"), minutesAgo: 60),
            exchange(2, "move my receipts", .failed("Your Mac didn't answer."), minutesAgo: 10),
            quoted,
        ]), now: { base })
        m.feedbackEnabled = true
        _ = await m.sendFeedback(AskModel.feedbackDraft(for: quoted), includeContext: true, about: quoted.id)
        let sent = try #require(await asker.sent.first)
        #expect(sent.2.earlier.map(\.question) == ["move my receipts"], "the quoted exchange went twice, or an old one went")
        #expect(sent.2.earlier.first?.failed == true, "a failure went as if it were the Mac's answer")
    }

    @Test func followUpsLeaveFailuresOut() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = AskModel(asker: asker, history: store([
            exchange(1, "move my receipts", .failed("Your Mac didn't answer."), minutesAgo: 3),
            exchange(2, "create a folder Receipts", .answered("Created it. Want me to move the 2 receipts into it?"), minutesAgo: 1),
        ]), now: { base })
        #expect(await m.submit("Yes."))
        #expect(await asker.attachments.first?.earlier.map(\.question) == ["create a folder Receipts"])
    }

    @Test func aCancelledDraftComesBack() {
        let m = AskModel(asker: TwoLaneAsker())
        m.feedbackEnabled = true
        m.feedbackDraft = "Half written"
        m.composeFeedback()
        #expect(m.feedbackComposer?.text == "Half written")
        m.composeFeedback("About this ask:\nI asked: x\n\n", about: UUID())
        #expect(m.feedbackComposer?.text.hasPrefix("About this ask") == true)
    }

    @Test func aSentDraftIsCleared() async {
        let m = AskModel(asker: TwoLaneAsker())
        m.feedbackEnabled = true
        m.feedbackDraft = "x"
        _ = await m.sendFeedback("x", includeContext: false)
        #expect(m.feedbackDraft.isEmpty)
    }
}

@MainActor
@Suite struct ListFailureNoticeTests {
    @Test func whenTheListShowsTheFailureItselfTheNoticeGoes() async throws {
        let s = DemoMailService(options: .init(scenario: .listFails, latency: .zero, bodyDelay: .zero))
        let m = InboxModel(service: s)
        m.notices.post(Notice("Studio Mac didn't answer.", origin: .external, tag: InboxModel.listFailureTag))
        await m.reloadList()
        if case .failed = m.listState {} else { Issue.record("the demo list didn't fail") }
        #expect(m.notices.current == nil, "the failure showed twice")
    }
}