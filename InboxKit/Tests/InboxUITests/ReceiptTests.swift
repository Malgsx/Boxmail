import Foundation
import Testing
@testable import InboxUI

/// The Mac's receipts, scripted: answers in turn (the last repeats), counted.
actor ScriptedReceipts: ReceiptSource {
    var answers: [Result<[MessageReceipt], any Error>]
    var enabled: Result<ReceiptSettings, any Error> = .success(ReceiptSettings(enabled: false))
    var setResult: Result<Void, any Error> = .success(())
    private(set) var asked = 0
    private(set) var sets: [Bool] = []

    init(_ answers: [Result<[MessageReceipt], any Error>]) { self.answers = answers }

    func receipts(for conversation: ConversationID) async throws -> [MessageReceipt] {
        asked += 1
        let next = answers.count > 1 ? answers.removeFirst() : answers[0]
        return try next.get()
    }

    func settings() async throws -> ReceiptSettings { try enabled.get() }

    func setEnabled(_ enabled: Bool) async throws {
        sets.append(enabled)
        try setResult.get()
    }

    func configure(enabled: Result<ReceiptSettings, any Error>? = nil, set: Result<Void, any Error>? = nil) {
        if let enabled { self.enabled = enabled }
        if let set { self.setResult = set }
    }

    func waitForAsks(_ n: Int) async -> Bool {
        for _ in 0..<400 where asked < n { try? await Task.sleep(for: .milliseconds(5)) }
        return asked >= n
    }
}

@Suite struct ReceiptWordsTests {
    let clock = gbClock()
    let sent = fixedNow.addingTimeInterval(-3_600)

    @Test func neverOpened() {
        #expect(ReceiptWords.status(MessageReceipt(message: "m", sentAt: sent, count: 0), clock: clock) == "Not opened yet")
    }

    @Test func openedOnce() {
        let at = date(2026, 11, 25, 10, 42)
        let r = MessageReceipt(message: "m", sentAt: sent, count: 1, first: at, last: at, opens: [.init(at: at, via: .direct)])
        #expect(ReceiptWords.status(r, clock: clock) == "Opened 10:42")
        // A day this week: its weekday, as the list says it.
        let monday = date(2026, 11, 23, 9, 0)
        #expect(ReceiptWords.status(MessageReceipt(message: "m", sentAt: sent, count: 1, first: monday, last: monday), clock: clock) == "Opened Mon")
    }

    @Test func openedSeveralTimes() {
        let opens = [MessageReceipt.Open(at: date(2026, 11, 25, 9, 0), via: .apple),
                     .init(at: date(2026, 11, 25, 11, 10), via: .google),
                     .init(at: date(2026, 11, 25, 10, 0), via: .direct)]
        let r = MessageReceipt(message: "m", sentAt: sent, count: 3, first: opens[0].at, last: opens[1].at, opens: opens)
        #expect(ReceiptWords.status(r, clock: clock) == "Opened 3 times · last 11:10")
        #expect(ReceiptWords.opens(r).map(\.at) == [opens[1].at, opens[2].at, opens[0].at], "newest first")
        #expect(ReceiptWords.open(opens[0], clock: clock).hasSuffix("· Apple Mail (may be automatic)"))
        #expect(ReceiptWords.open(opens[1], clock: clock).hasSuffix("· through Gmail"))
        #expect(!ReceiptWords.open(opens[2], clock: clock).contains("·"))
    }

    @Test func appleAloneMayBeAutomatic() {
        let at = date(2026, 11, 25, 10, 0)
        let once = MessageReceipt(message: "m", sentAt: sent, count: 1, first: at, last: at, opens: [.init(at: at, via: .apple)])
        #expect(ReceiptWords.status(once, clock: clock) == "Opened (may be automatic)")
        let twice = MessageReceipt(message: "m", sentAt: sent, count: 2, first: at, last: at,
                                   opens: [.init(at: at, via: .apple), .init(at: at.addingTimeInterval(60), via: .apple)])
        #expect(ReceiptWords.status(twice, clock: clock) == "Opened (may be automatic)")
        // With any other open beside it, it's an open.
        let mixed = MessageReceipt(message: "m", sentAt: sent, count: 2, first: at, last: at.addingTimeInterval(60),
                                   opens: [.init(at: at, via: .apple), .init(at: at.addingTimeInterval(60), via: .direct)])
        #expect(ReceiptWords.status(mixed, clock: clock) == "Opened 2 times · last 10:01")
    }

    @Test func aCountWithoutTheListStillReads() {
        let at = date(2026, 11, 25, 8, 5)
        #expect(ReceiptWords.status(MessageReceipt(message: "m", sentAt: sent, count: 4, first: at, last: at), clock: clock) == "Opened 4 times · last 08:05")
    }
}

/// Waits (briefly) until a check on the main actor holds.
@MainActor
func settled(_ check: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<400 where !check() { try? await Task.sleep(for: .milliseconds(5)) }
    return check()
}

@MainActor
@Suite struct ReceiptFollowingTests {
    private func opened(_ id: String, count: Int) -> MessageReceipt {
        MessageReceipt(message: MessageID(id), sentAt: fixedNow, count: count)
    }

    /// A conversation with one of the person's own messages, through the demo.
    private func open(_ source: ScriptedReceipts, interval: Duration = .milliseconds(10)) async -> (InboxModel, ConversationModel) {
        let inbox = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        inbox.receiptSource = source
        inbox.receiptInterval = interval
        await inbox.start()
        let row = inbox.rows.first { $0.subject == "Saturday?" }!
        await inbox.open(row)
        return (inbox, inbox.conversation!)
    }

    @Test func loadedOnOpenForTheSentMessage() async throws {
        // The demo's "Saturday?" has one message from the person: its id, as the receipt names it.
        let probe = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        await probe.start()
        await probe.open(probe.rows.first { $0.subject == "Saturday?" }!)
        let id = try #require(probe.conversation?.conversation?.messages.first(where: \.isMe)?.id)
        let source = ScriptedReceipts([.success([MessageReceipt(message: id, sentAt: fixedNow, count: 2)])])
        let (_, c) = await open(source, interval: .seconds(60))
        let ok = await settled { c.receipts[id]?.count == 2 }
        #expect(ok)
        #expect(await source.asked == 1)
    }

    @Test func refreshedWhenItReloads() async throws {
        let source = ScriptedReceipts([.success([opened("x", count: 0)]), .success([opened("x", count: 1)])])
        let (_, c) = await open(source, interval: .seconds(60))
        #expect(await source.waitForAsks(1))
        await c.load()
        #expect(await source.waitForAsks(2))
        let ok5 = await settled { c.receipts[MessageID("x")]?.count == 1 }
        #expect(ok5)
    }

    @Test func followsWhileOpenAndStopsWhenClosed() async throws {
        let source = ScriptedReceipts([.success([opened("x", count: 0)])])
        let (_, c) = await open(source)
        let follow = Task { await c.followReceipts() }
        #expect(await source.waitForAsks(4), "it didn't keep asking")
        follow.cancel()
        await follow.value
        let after = await source.asked
        try await Task.sleep(for: .milliseconds(60))
        #expect(await source.asked == after, "still asking after the conversation closed")
    }

    @Test func aStatusChangeIsSeenAndFailuresAreQuiet() async throws {
        let source = ScriptedReceipts([.success([opened("x", count: 0)]), .failure(URLError(.timedOut)),
                                       .success([opened("x", count: 3)])])
        let (inbox, c) = await open(source)
        #expect(await source.waitForAsks(1))
        let follow = Task { await c.followReceipts() }
        let ok7 = await settled { c.receipts[MessageID("x")]?.count == 3 }
        #expect(ok7)
        follow.cancel()
        #expect(inbox.notices.current == nil, "a failure put up a notice")
    }

    @Test func noOwnMessagesNothingAsked() async throws {
        let inbox = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        let source = ScriptedReceipts([.success([])])
        inbox.receiptSource = source
        await inbox.start()
        await inbox.open(inbox.rows.first { $0.subject == "Lunch?" }!)
        try await Task.sleep(for: .milliseconds(40))
        #expect(await source.asked == 0)
    }

    @Test func withoutASourceNothingHappens() async {
        let inbox = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        await inbox.start()
        await inbox.open(inbox.rows.first { $0.subject == "Saturday?" }!)
        let c = inbox.conversation!
        await c.followReceipts()
        #expect(c.receipts.isEmpty)
    }
}

@MainActor
@Suite struct ReceiptSettingTests {
    @Test func readsAndChanges() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: false)))
        let m = ReceiptSettingModel(source: source)
        #expect(m.state == .loading)
        await m.load()
        #expect(m.state == .ready && !m.enabled)
        await m.set(true)
        #expect(m.enabled && m.problem == nil)
        #expect(await source.sets == [true])
    }

    @Test func aRefusedChangeGoesBackAndSaysSo() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: true)), set: .failure(ReceiptError.refused(500)))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        await m.set(false)
        #expect(m.enabled, "the switch didn't go back")
        #expect(m.problem == ReceiptWords.couldntChange)
    }

    @Test func anOlderMacSaysToUpdate() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .failure(ReceiptError.unsupported))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        #expect(m.state == .unsupported && !m.enabled)
        await m.set(true)
        #expect(await source.sets.isEmpty, "a change went to a Mac that can't take it")
        #expect(ReceiptWords.unsupported.contains("Update Box Mail on your Mac"))
    }

    @Test func onButNotReadySaysTheMacNeedsRemoteAccess() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: true, ready: false)))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        #expect(m.enabled && !m.ready)
        #expect(m.notReadyLine == "Read receipts need remote access on your Mac.")
        // Off, there's nothing to warn about.
        await source.configure(enabled: .success(ReceiptSettings(enabled: false, ready: false)))
        await m.set(false)
        #expect(m.notReadyLine == nil)
    }

    @Test func turningItOnLearnsWhetherItsReady() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: false, ready: true)))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        #expect(m.notReadyLine == nil)
        await source.configure(enabled: .success(ReceiptSettings(enabled: true, ready: false)))
        await m.set(true)
        #expect(m.enabled && m.notReadyLine == ReceiptWords.notReady)
    }

    @Test func aMacThatCantBeReachedLeavesItOff() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .failure(URLError(.notConnectedToInternet)))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        #expect(m.state == .unavailable && !m.enabled)
    }
}

@Suite struct DemoReceiptsTests {
    @Test func oneOpenedOneNotOneAutomatic() async throws {
        let s = demo()
        let receipts = DemoReceipts(service: s, now: { fixedNow })
        let rows = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows
        func id(_ subject: String) -> ConversationID { rows.first { $0.subject == subject }!.id }
        let clock = gbClock()
        let saturday = try await receipts.receipts(for: id("Saturday?"))
        #expect(saturday.count == 1 && ReceiptWords.status(saturday[0], clock: clock) == "Opened 2 times · last 11:35")
        let party = try await receipts.receipts(for: id("Pip's party on Saturday"))
        #expect(party.count == 1 && ReceiptWords.status(party[0], clock: clock) == "Not opened yet")
        let notebook = try await receipts.receipts(for: id("New empty states for the notebook view"))
        #expect(ReceiptWords.status(notebook[0], clock: clock) == "Opened (may be automatic)")
        #expect(try await receipts.receipts(for: id("Lunch?")).isEmpty)
        #expect(try await receipts.settings() == ReceiptSettings(enabled: true, ready: true))
        try await receipts.setEnabled(false)
        #expect(try await receipts.settings().enabled == false)
    }
}