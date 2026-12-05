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
    /// How long each answer takes, and the most asked at once.
    var delay: Duration = .zero
    private(set) var inFlight = 0
    private(set) var mostAtOnce = 0
    private(set) var askSets: [Bool] = []

    init(_ answers: [Result<[MessageReceipt], any Error>]) { self.answers = answers }

    func receipts(for conversation: ConversationID) async throws -> [MessageReceipt] {
        asked += 1
        inFlight += 1
        mostAtOnce = max(mostAtOnce, inFlight)
        defer { inFlight -= 1 }
        // Which answer is decided when asked, not when answered.
        let next = answers.count > 1 ? answers.removeFirst() : answers[0]
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try next.get()
    }

    func setDelay(_ d: Duration) { delay = d }
    func replaceAnswers(_ a: [Result<[MessageReceipt], any Error>]) { answers = a }

    func settings() async throws -> ReceiptSettings { try enabled.get() }

    func setEnabled(_ enabled: Bool) async throws {
        sets.append(enabled)
        try setResult.get()
    }

    func setAskByDefault(_ ask: Bool) async throws {
        askSets.append(ask)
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
        #expect(try await receipts.settings() == ReceiptSettings(enabled: true, ready: true, signals: ["reply", "mdn", "bounce"]))
        try await receipts.setEnabled(false)
        #expect(try await receipts.settings().enabled == false)
    }
}
@Suite struct ReceiptStatusTests {
    let clock = gbClock()
    let at = date(2026, 11, 25, 10, 42)

    private func r(_ status: MessageReceipt.Status?, tracked: Bool = true, asked: Bool = false, recipients: Int? = nil,
                   by: String? = nil, count: Int = 0, opens: [MessageReceipt.Open] = [], events: [MessageReceipt.Event] = []) -> MessageReceipt {
        MessageReceipt(message: "m", sentAt: at.addingTimeInterval(-3_600), count: count, opens: opens, tracked: tracked, asked: asked,
                       recipients: recipients, status: status, statusAt: at, statusBy: by, events: events)
    }

    private func line(_ x: MessageReceipt, _ people: [MessageRecipient] = []) -> ReceiptLineInfo? {
        ReceiptWords.line(x, clock: clock, recipients: people)
    }

    @Test func eachStatusInWords() {
        #expect(line(r(.replied)) == ReceiptLineInfo(text: "Replied 10:42", symbol: "arrowshape.turn.up.left", isProblem: false))
        #expect(line(r(.read)) == ReceiptLineInfo(text: "Read 10:42", symbol: "envelope.open", isProblem: false))
        #expect(line(r(.opened, count: 1, opens: [.init(at: at, via: .direct)]))?.text == "Opened 10:42")
        #expect(line(r(.opened, count: 3, opens: [.init(at: at, via: .direct), .init(at: at.addingTimeInterval(-60), via: .apple),
                                                    .init(at: at.addingTimeInterval(-120), via: .google)]))?.text == "Opened 3 times · last 10:42")
        #expect(line(r(.openedMaybe, count: 1, opens: [.init(at: at, via: .apple)])) == ReceiptLineInfo(text: "Opened (may be automatic)", symbol: "eye", isProblem: false))
        #expect(line(r(.delivered)) == ReceiptLineInfo(text: "Delivered", symbol: "checkmark", isProblem: false))
        #expect(line(r(.notDelivered)) == ReceiptLineInfo(text: "Not delivered", symbol: "exclamationmark.triangle", isProblem: true))
    }

    @Test func sentSaysWhatThereIsOrNothing() {
        #expect(line(r(.sent, tracked: true))?.text == "Not opened yet")
        #expect(line(r(.sent, tracked: true))?.symbol == "eye.slash")
        #expect(line(r(.sent, tracked: false, asked: true))?.text == "Read receipt requested")
        #expect(line(r(.sent, tracked: false, asked: false)) == nil, "nothing to say, no line")
    }

    @Test func severalRecipientsNameWhoAndAPartialBounceIsCounted() {
        let people = [MessageRecipient(name: "Ana Duarte", address: "ana@cloudbox.example"),
                      MessageRecipient(name: "", address: "bob@fastpost.example")]
        #expect(line(r(.replied, recipients: 3, by: "ANA@cloudbox.example"), people)?.text == "Replied 10:42 · Ana")
        #expect(line(r(.read, recipients: 2, by: "bob@fastpost.example"), people)?.text == "Read 10:42 · bob@fastpost.example", "no name: the address")
        #expect(line(r(.read, recipients: 1, by: "ana@cloudbox.example"), people)?.text == "Read 10:42", "one recipient: no name")
        let bounce = MessageReceipt.Event(kind: .bounce, at: at, who: "cleo@nowhere.example")
        #expect(line(r(.replied, recipients: 3, by: "ana@cloudbox.example", events: [bounce]), people)?.text == "Replied 10:42 · Ana · not delivered to 1")
        // Not delivered at all: no extra count.
        #expect(line(r(.notDelivered, events: [bounce]))?.text == "Not delivered")
    }

    @Test func anOlderMacOrAnUnknownStatusFallsBackToTheOpens() {
        #expect(line(r(nil, count: 0))?.text == "Not opened yet")
        #expect(line(r(nil, count: 1, opens: [.init(at: at, via: .apple)]))?.text == "Opened (may be automatic)")
        #expect(line(r(nil, count: 2, opens: [.init(at: at, via: .direct), .init(at: at.addingTimeInterval(-60), via: .direct)]))?.text == "Opened 2 times · last 10:42")
        // A newer Mac's untracked message with something heard back: from the newest event.
        let reply = MessageReceipt.Event(kind: .reply, at: at, who: "a@example.com")
        #expect(line(r(nil, tracked: false, events: [reply]))?.text == "Replied 10:42")
        #expect(line(r(nil, tracked: false)) == nil)
    }

    @Test func theDetailsListEverythingNewestFirst() {
        let people = [MessageRecipient(name: "Ana Duarte", address: "ana@cloudbox.example"),
                      MessageRecipient(name: "Bob Reyes", address: "bob@fastpost.example")]
        let events = [MessageReceipt.Event(kind: .reply, at: at, who: "ana@cloudbox.example"),
                      .init(kind: .read, at: at.addingTimeInterval(-60), who: "ana@cloudbox.example"),
                      .init(kind: .autoReply, at: at.addingTimeInterval(-120), who: "bob@fastpost.example"),
                      .init(kind: .deleted, at: at.addingTimeInterval(-180), who: "bob@fastpost.example"),
                      .init(kind: .bounce, at: at.addingTimeInterval(-240), who: "bob@x.example"),
                      .init(kind: .delivered, at: at.addingTimeInterval(-300), who: "bob@fastpost.example")]
        let x = r(.replied, recipients: 2, count: 1, opens: [.init(at: at.addingTimeInterval(-30), via: .google)], events: events)
        let lines = ReceiptWords.details(x, clock: clock, recipients: people)
        #expect(lines.count == 7)
        #expect(lines[0].hasPrefix("Replied · Ana · "))
        #expect(lines[1].hasPrefix("Opened · ") && lines[1].hasSuffix("through Gmail"))
        #expect(lines[2].hasPrefix("Read receipt from Ana · "))
        #expect(lines[3].hasPrefix("Automatic reply from Bob (delivered, not read) · "))
        #expect(lines[4].hasPrefix("Deleted without reading · Bob · "))
        #expect(lines[5].hasPrefix("Not delivered to bob@x.example · "))
        #expect(lines[6].hasPrefix("Delivered to Bob · "))
        #expect(x.hasDetails && !r(.sent).hasDetails)
        #expect(r(.read, tracked: false, events: [events[1]]).hasDetails, "an untracked message with events can be tapped")
    }
}

@MainActor
@Suite struct ReceiptAskTests {
    /// Kept alive while a test runs: the composer holds its mailbox weakly.
    @MainActor private final class Held { var inboxes: [InboxModel] = [] }
    private let held = Held()

    private func compose(_ source: ScriptedReceipts?) async -> ComposeModel {
        let inbox = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        held.inboxes.append(inbox)
        inbox.receiptSource = source
        await inbox.start()
        await inbox.newMessage()
        return inbox.compose!
    }

    @Test func aMacThatCanAskOffersItStartingFromTheDefault() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: true, signals: ["reply", "mdn"], askByDefault: true)))
        let c = await compose(source)
        await c.loadReceiptOptions()
        #expect(c.canAskReceipt && c.askReceipt && c.draft.askReceipt == true)
        c.askReceipt = false
        #expect(c.draft.askReceipt == false)
    }

    @Test func anOlderMacHidesItAndTheDraftCarriesNothing() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: true)))
        let c = await compose(source)
        await c.loadReceiptOptions()
        #expect(!c.canAskReceipt && c.draft.askReceipt == nil)
        let none = await compose(nil)
        await none.loadReceiptOptions()
        #expect(!none.canAskReceipt && none.draft.askReceipt == nil)
    }

    @Test func askByDefaultOnlyOnAMacThatCanAsk() async {
        let source = ScriptedReceipts([.success([])])
        await source.configure(enabled: .success(ReceiptSettings(enabled: true, signals: ["reply"])))
        let m = ReceiptSettingModel(source: source)
        await m.load()
        #expect(!m.canAsk)
        await m.setAskByDefault(true)
        #expect(await source.askSets.isEmpty, "asked an older Mac to ask by default")

        let able = ScriptedReceipts([.success([])])
        await able.configure(enabled: .success(ReceiptSettings(enabled: true, signals: ["mdn"])))
        let m2 = ReceiptSettingModel(source: able)
        await m2.load()
        await m2.setAskByDefault(true)
        let asked = await able.askSets
        #expect(m2.askByDefault && asked == [true])
        await able.configure(set: .failure(ReceiptError.refused(500)))
        await m2.setAskByDefault(false)
        #expect(m2.askByDefault && m2.problem == ReceiptWords.couldntChange, "a refused change didn't go back")
    }

    @Test func theReceiptsDemoHasEachStatus() async throws {
        let s = demo(.receipts)
        let receipts = DemoReceipts(service: s, now: { fixedNow })
        let rows = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 80).rows
        var seen: [String] = []
        for subject in ["Venue for the offsite", "Signed contract", "Holiday cover", "Old address", "Agenda for Monday",
                        "Saturday?", "Pip's party on Saturday", "New empty states for the notebook view"] {
            let row = try #require(rows.first { $0.subject == subject }, "no \(subject)")
            let c = try await s.conversation(row.id)
            let own = c.messages.last { $0.isMe }
            let mine = try #require(own)
            let list = try await receipts.receipts(for: row.id)
            let r = try #require(list.first)
            seen.append(ReceiptWords.line(r, clock: gbClock(), recipients: mine.recipients)?.text ?? "-")
        }
        #expect(seen == ["Replied 11:21 · Ana · not delivered to 1", "Read 11:01", "Delivered", "Not delivered",
                         "Read receipt requested", "Opened 2 times · last 11:35", "Not opened yet", "Opened (may be automatic)"])
    }
}

/// Polling every 5 seconds (here, milliseconds), and the refetch after a reload.
@MainActor
@Suite struct ReceiptPollingTests {
    private func sent(_ id: String, tracked: Bool = true, asked: Bool = false, status: MessageReceipt.Status? = .sent) -> MessageReceipt {
        MessageReceipt(message: MessageID(id), sentAt: fixedNow, count: 0, tracked: tracked, asked: asked, status: status)
    }

    /// The demo's "Saturday?" (one message from the person) open, with this source.
    private func open(_ source: ScriptedReceipts, interval: Duration = .milliseconds(10), backoff: Duration = .milliseconds(200)) async -> (InboxModel, ConversationModel) {
        let inbox = InboxModel(service: demo(), clock: { gbClock() }, now: { fixedNow })
        inbox.receiptSource = source
        inbox.receiptInterval = interval
        inbox.receiptBackoff = backoff
        await inbox.start()
        await inbox.open(inbox.rows.first { $0.subject == "Saturday?" }!)
        return (inbox, inbox.conversation!)
    }

    private func mine(_ c: ConversationModel) -> MessageID { c.conversation!.messages.last { $0.isMe }!.id }

    /// Until opening has settled (marking it read makes the demo announce a change, which reads
    /// the receipts once more): nothing out, and no new request for a while.
    private func quiet(_ c: ConversationModel, _ source: ScriptedReceipts) async {
        var last = -1
        for _ in 0..<100 {
            let now = await source.asked
            if now == last && !c.receiptsInFlight { return }
            last = now
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    @Test func theDefaultsAreFiveAndFifteenSeconds() {
        let inbox = InboxModel(service: demo())
        #expect(inbox.receiptInterval == .seconds(5) && inbox.receiptBackoff == .seconds(15))
    }

    @Test func neverTwoRequestsAtOnce() async throws {
        let source = ScriptedReceipts([.success([sent("x")])])
        await source.setDelay(.milliseconds(40))
        let (_, c) = await open(source, interval: .milliseconds(5))
        let follow = Task { await c.followReceipts() }
        // Reloads and change notices while a slow request is out don't add requests.
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(15))
            Task { await c.refreshReceipts() }
        }
        try await Task.sleep(for: .milliseconds(200))
        follow.cancel()
        await follow.value
        #expect(await source.mostAtOnce == 1, "two requests were out at once")
        #expect(await source.asked >= 3)
    }

    @Test func threeFailuresSlowItDownAndASuccessSpeedsItUp() async throws {
        let source = ScriptedReceipts([.success([sent("x")])])
        let (_, c) = await open(source)
        let ok = await settled { !c.receipts.isEmpty }
        #expect(ok)
        #expect(c.nextReceiptWait == .milliseconds(10))
        await source.replaceAnswers([.failure(URLError(.timedOut))])
        for _ in 0..<2 { await c.refreshReceipts() }
        #expect(c.nextReceiptWait == .milliseconds(10), "slowed down before three failures")
        await c.refreshReceipts()
        #expect(c.nextReceiptWait == .milliseconds(200))
        // And while it's slow, it really asks less.
        let before = await source.asked
        let follow = Task { await c.followReceipts() }
        try await Task.sleep(for: .milliseconds(120))
        #expect(await source.asked - before <= 2, "kept asking every few milliseconds after failing")
        follow.cancel()
        await follow.value
        await source.replaceAnswers([.success([sent("x")])])
        await c.refreshReceipts()
        #expect(c.nextReceiptWait == .milliseconds(10), "a success didn't bring it back")
    }

    @Test func nothingTrackedOrAskedNothingPolled() async throws {
        // A sent message the Mac knows of, with no picture and no read receipt asked for.
        let source = ScriptedReceipts([.success([sent("x", tracked: false, asked: false, status: .delivered)])])
        let (_, c) = await open(source)
        #expect(await source.waitForAsks(1))
        let ok = await settled { !c.receipts.isEmpty }
        #expect(ok && !c.receiptsWorthPolling)
        let follow = Task { await c.followReceipts() }
        try await Task.sleep(for: .milliseconds(80))
        follow.cancel()
        await follow.value
        #expect(await source.asked == 1, "polled a conversation with nothing to learn")
        // A reload still reads them, and if a tracked one turns up, polling picks up.
        await source.replaceAnswers([.success([sent("x", asked: true)])])
        await c.load()
        #expect(await source.waitForAsks(2))
        let worth = await settled { c.receiptsWorthPolling }
        #expect(worth)
        let again = Task { await c.followReceipts() }
        #expect(await source.waitForAsks(4), "didn't poll once there was something to learn")
        again.cancel()
        await again.value
    }

    @Test func comingBackLooksAtOnce() async throws {
        let source = ScriptedReceipts([.success([sent("x")])])
        let (_, c) = await open(source, interval: .seconds(60))
        #expect(await source.waitForAsks(1))
        // Away for a while (the task was cancelled), then back.
        try await Task.sleep(for: .milliseconds(2_100))
        let follow = Task { await c.followReceipts() }
        #expect(await source.waitForAsks(2), "no look when the conversation came back")
        follow.cancel()
        await follow.value
    }

    @Test func aChangeNoticeReadsTheReceiptsEvenWhenTheMessagesDidntChange() async throws {
        let source = ScriptedReceipts([.success([sent("x")])])
        let (inbox, c) = await open(source, interval: .seconds(60))
        #expect(await source.waitForAsks(1))
        await quiet(c, source)
        let base = await source.asked
        let id = mine(c)
        await source.replaceAnswers([.success([MessageReceipt(message: id, sentAt: fixedNow, count: 0, status: .read, statusAt: fixedNow)])])
        let messages = c.conversation?.messages
        await inbox.handle(.receipts(c.id))
        #expect(await source.asked == base + 1)
        #expect(c.receipts[id]?.status == .read)
        #expect(c.conversation?.messages == messages, "the messages were reloaded for a receipt")
        // Another conversation's notice reads nothing here.
        await inbox.handle(.receipts(ConversationID("elsewhere")))
        #expect(await source.asked == base + 1)
    }

    @Test func aReplyArrivingTurnsNotOpenedIntoReplied() async throws {
        let s = demo()
        let inbox = InboxModel(service: s, clock: { gbClock() }, now: { fixedNow })
        let source = ScriptedReceipts([.success([])])
        inbox.receiptSource = source
        inbox.receiptInterval = .seconds(60)
        await inbox.start()
        await inbox.open(inbox.rows.first { $0.subject == "Pip's party on Saturday" }!)
        let c = inbox.conversation!
        let id = mine(c)
        await quiet(c, source)
        await source.replaceAnswers([.success([MessageReceipt(message: id, sentAt: fixedNow, count: 0, status: .sent)])])
        await c.refreshReceipts()
        #expect(ReceiptWords.line(c.receipts[id]!, clock: gbClock())?.text == "Not opened yet")
        // The reply comes in: the Mac says so with the conversation's notice, the thread reloads,
        // and the receipts are read after it (no poll in sight: it's a minute away here).
        let replied = MessageReceipt(message: id, sentAt: fixedNow, count: 0, status: .replied, statusAt: fixedNow.addingTimeInterval(-60))
        await source.replaceAnswers([.success([replied])])
        await inbox.handle(.conversation(c.id))
        let ok = await settled { c.receipts[id]?.status == .replied }
        #expect(ok)
        #expect(ReceiptWords.line(c.receipts[id]!, clock: gbClock())?.text == "Replied 11:40")
    }

    @Test func anAnswerStartedBeforeTheReplyIsntTheLastWord() async throws {
        let s = demo()
        let inbox = InboxModel(service: s, clock: { gbClock() }, now: { fixedNow })
        let source = ScriptedReceipts([.success([])])
        inbox.receiptSource = source
        inbox.receiptInterval = .seconds(60)
        await inbox.start()
        await inbox.open(inbox.rows.first { $0.subject == "Pip's party on Saturday" }!)
        let c = inbox.conversation!
        let id = mine(c)
        #expect(await source.waitForAsks(1))
        await quiet(c, source)
        // A slow poll goes out while it's still "sent"; the reply lands and the thread reloads
        // while it's out. The Mac's next answer says "replied".
        await source.setDelay(.milliseconds(60))
        await source.replaceAnswers([.success([MessageReceipt(message: id, sentAt: fixedNow, count: 0, status: .sent)]),
                                     .success([MessageReceipt(message: id, sentAt: fixedNow, count: 0, status: .replied, statusAt: fixedNow)])])
        let slow = Task { await c.refreshReceipts() }
        try await Task.sleep(for: .milliseconds(10))
        await inbox.handle(.conversation(c.id))
        await slow.value
        let ok = await settled { c.receipts[id]?.status == .replied }
        let asked = await source.asked
        #expect(ok, "the answer from before the reply was left standing: asked \(asked), status \(String(describing: c.receipts[id]?.status)), in flight \(c.receiptsInFlight)")
        #expect(await source.mostAtOnce == 1)
    }
}
