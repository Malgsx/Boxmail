import Foundation
import Testing
@testable import InboxUI

@MainActor
@Suite struct AskHistoryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ask-history-\(UUID().uuidString.lowercased())")
            .appendingPathComponent("history.json")
    }

    private func answering(_ answer: String = "Done it.") -> ScriptedAsker {
        ScriptedAsker(statuses: [.success(.init(state: .done, answer: answer))])
    }

    @Test func keepsTheLastTwenty() async throws {
        let store = AskHistoryStore.inMemory()
        var n = 0
        let m = AskModel(asker: answering(), history: store, interval: .milliseconds(1), now: { self.start },
                         makeID: { n += 1; return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! })
        for i in 1...23 {
            #expect(await m.submit("request \(i)"))
            await m.follow()
        }
        #expect(m.history.count == AskHistoryStore.limit)
        #expect(m.history.first?.request == "request 4" && m.history.last?.request == "request 23")
        #expect(store.load().count == 20 && store.load().map(\.request) == m.history.map(\.request))
        #expect(m.history.allSatisfy { $0.outcome == .answered("Done it.") })
    }

    @Test func aFileRoundTripsAndSurvivesARelaunch() async throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = AskModel(asker: answering("Moved 14 emails from Linear to Technology."), history: AskHistoryStore(file: file),
                             interval: .milliseconds(1), now: { self.start })
        await first.submit("Move all my Linear emails to Technology")
        await first.follow()
        let failing = AskModel(asker: ScriptedAsker(sendError: AskError.busy, statuses: [.success(.init(state: .working))]),
                               history: AskHistoryStore(file: file), now: { self.start.addingTimeInterval(60) })
        #expect(failing.history.count == 1)
        await failing.submit("And the Figma ones")
        #expect(FileManager.default.fileExists(atPath: file.path))
        // A new launch: a fresh store over the same file.
        let again = AskModel(asker: answering(), history: AskHistoryStore(file: file))
        #expect(again.history.count == 2)
        #expect(again.history[0].request == "Move all my Linear emails to Technology")
        #expect(again.history[0].outcome == .answered("Moved 14 emails from Linear to Technology."))
        #expect(again.history[0].asked == start)
        #expect(again.history[1].outcome == .failed(Words.askBusy))
        #expect(again.phase == .idle && again.card == .hidden, "a relaunch shows no card for old answers")
        #if os(macOS)
        let excluded = try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        #expect(excluded == true)
        #endif
    }

    @Test func clearForgetsItHereAndOnDisk() async throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let m = AskModel(asker: answering(), history: AskHistoryStore(file: file), interval: .milliseconds(1))
        await m.submit("one")
        await m.follow()
        await m.submit("two")
        await m.follow()
        #expect(m.history.count == 2 && m.showsCard)
        m.clear()
        #expect(m.history.isEmpty && m.phase == .idle && !m.showsCard)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(AskModel(asker: answering(), history: AskHistoryStore(file: file)).history.isEmpty)
    }

    @Test func clearKeepsARunningRequest() async throws {
        let m = AskModel(asker: ScriptedAsker(statuses: [.success(.init(state: .working))]), interval: .milliseconds(1))
        await m.submit("still going")
        m.clear()
        #expect(m.history.map(\.request) == ["still going"] && m.isRunning)
    }

    @Test func theRunningExchangeIsUpdatedInPlace() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working)), .success(.init(state: .done, answer: "Moved 3."))])
        let m = AskModel(asker: answering("First."), interval: .milliseconds(1))
        await m.submit("first")
        await m.follow()
        let second = AskModel(asker: asker, history: .inMemory(), interval: .milliseconds(1))
        await second.submit("move these")
        let pending = try #require(second.history.last)
        #expect(pending.outcome == nil && second.pendingStatus(of: pending) == Words.askWaiting)
        let task = Task { await second.follow() }
        #expect(await asker.waitForLooks(1))
        await task.value
        #expect(second.history.count == 1)
        let done = try #require(second.history.last)
        #expect(done.id == pending.id, "the answer replaced the pending reply rather than adding a row")
        #expect(done.outcome == .answered("Moved 3.") && done.finished != nil)
        #expect(second.pendingStatus(of: done) == nil)
        #expect(m.history.count == 1)
    }

    @Test func aRequestOpenAtRelaunchIsFollowedAgainOrGivenUp() async throws {
        let store = AskHistoryStore.inMemory()
        let young = AskExchange(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000b1")!, request: "young", asked: start)
        store.save([young])
        let asker = ScriptedAsker(statuses: [.success(.init(state: .done, answer: "Picked up."))])
        let resumed = AskModel(asker: asker, history: store, interval: .milliseconds(1), now: { self.start.addingTimeInterval(90) })
        #expect(resumed.isRunning && resumed.followKey == young.id && resumed.card == .minimized)
        await resumed.follow()
        #expect(resumed.history.last?.outcome == .answered("Picked up."))
        #expect(resumed.unseen)

        let old = AskExchange(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000b2")!, request: "old", asked: start)
        let stale = AskHistoryStore.inMemory()
        stale.save([old])
        let gaveUp = AskModel(asker: asker, history: stale, now: { self.start.addingTimeInterval(400) })
        #expect(!gaveUp.isRunning && gaveUp.phase == .idle)
        #expect(gaveUp.history.last?.outcome == .failed(Words.askNoAnswer))
        #expect(stale.load().last?.outcome == .failed(Words.askNoAnswer))
    }

    @Test func minimizedAndTheWindow() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working)), .success(.init(state: .done, answer: "Done."))])
        let m = AskModel(asker: asker, interval: .milliseconds(1))
        m.minimize()
        #expect(m.card == .hidden, "nothing to minimize yet")
        await m.submit("go")
        m.minimize()
        #expect(m.showsMinimized)
        m.openThread()
        #expect(m.showingThread)
        await m.follow()
        #expect(!m.unseen, "the answer was seen in the open window")
        m.closeThread()
        #expect(!m.showingThread && m.showsMinimized)
    }

    @Test func requestsGoWithTheScreenAndTheWindowKeepsWhatWasUnderIt() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .done, answer: "ok"))])
        let m = AskModel(asker: asker, interval: .milliseconds(1))
        var shown = "Receipts"
        m.context = { AskContext(screen: .list, title: shown, account: nil, tab: nil, selected: false, items: []) }
        await m.submit("one")
        await m.follow()
        m.openThread()
        shown = "Travel"
        await m.submit("two", fromThread: true)
        await m.follow()
        await m.submit("three")
        let titles = await asker.contexts.map { $0?.title }
        #expect(titles == ["Receipts", "Receipts", "Travel"])
    }
}

@MainActor
@Suite struct AskContextTests {
    private func loaded(_ scenario: DemoMailService.Scenario = .ask) async -> InboxModel {
        let m = InboxModel(service: demo(scenario), pageSize: 40, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        return m
    }

    @Test func theRowsOnScreenInListOrder() async throws {
        let m = await loaded()
        #expect(m.rows.count > 12)
        // As the list reports them, out of order.
        for row in m.rows[2..<6].reversed() { m.rowAppeared(row.id) }
        m.rowAppeared(m.rows[0].id)
        m.rowDisappeared(m.rows[0].id)
        let c = try #require(m.askContext())
        #expect(c.screen == .list && c.title == "All inboxes" && c.account == nil && c.tab == "Important" && !c.selected)
        #expect(c.items.map(\.conversation) == m.rows[2..<6].map(\.id))
        let first = c.items[0]
        #expect(first.account == m.rows[2].accountID && first.from == m.rows[2].senders
                && first.subject == m.rows[2].subject && first.unread == m.rows[2].unread)
    }

    @Test func beforeTheListReportsAnythingTheTopRows() async throws {
        let m = await loaded()
        let c = try #require(m.askContext())
        #expect(c.items.map(\.conversation) == m.rows.prefix(12).map(\.id))
    }

    @Test func whileSelectingTheSelection() async throws {
        let m = await loaded()
        for row in m.rows { m.rowAppeared(row.id) }
        let picks = m.rows.filter { m.canSelect($0) }.prefix(2)
        m.beginSelection(with: picks.first!)
        m.toggleSelection(of: picks.last!)
        let c = try #require(m.askContext())
        #expect(c.selected)
        #expect(Set(c.items.map(\.conversation)) == Set(picks.map(\.id)))
    }

    @Test func aFolderNamesItsAccountAndHasNoTab() async throws {
        let m = await loaded()
        await m.select(place: .label(DemoData.work, DemoData.clients))
        let c = try #require(m.askContext())
        #expect(c.account == DemoData.work && c.tab == nil && c.title == "Clients")
    }

    @Test func atMostTwentyFiveAndShortWords() {
        let rows = (0..<40).map { i in
            ListRow(id: ConversationID("c\(i)"), accountID: AccountID("work"), accountLetter: "W",
                    senders: String(repeating: "s", count: 70), messageCount: 1,
                    subject: String(repeating: "é", count: 85), preview: "", date: fixedNow, unread: i % 2 == 0)
        }
        let c = AskContext(screen: .list, title: "Work", account: AccountID("work"), tab: nil, selected: false, items: rows.map(AskContext.Item.init))
        #expect(c.items.count == 25)
        #expect(c.items[0].from.count == 60 && c.items[0].subject.count == 80)
        // Cut at whole characters, counted as the Mac counts (Unicode scalars): a flag is two.
        #expect(AskContext.clip(String(repeating: "🇬🇧", count: 40), to: 61).unicodeScalars.count == 60)
        #expect(AskContext.clip("e\u{301}e\u{301}", to: 3) == "e\u{301}")
    }

    @Test func itemsAreDroppedFromTheEndUntilItFits() throws {
        let items = (0..<25).map { AskContext.Item(account: AccountID("a"), conversation: ConversationID("c\($0)"), from: "f", subject: "s", unread: false) }
        let c = AskContext(screen: .list, title: "t", account: nil, tab: nil, selected: false, items: items)
        // Pretend each item costs 100 bytes, the shape 50.
        let fitted = try #require(c.fitted(limit: 1_000) { Data(count: 50 + $0.items.count * 100) })
        #expect(fitted.0.items.count == 9 && fitted.1.count == 950)
        #expect(fitted.0.items.map(\.conversation) == items.prefix(9).map(\.conversation))
        #expect(c.fitted(limit: 10) { Data(count: 50 + $0.items.count * 100) } == nil)
    }
}