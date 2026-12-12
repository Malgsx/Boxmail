import Foundation
import Testing
@testable import InboxUI

/// A Mac's agent, scripted: each send's outcome, then the statuses in turn (the last repeats).
actor ScriptedAsker: MacAsker {
    var sendError: (any Error)?
    var statuses: [Result<AskStatus, any Error>]
    private(set) var sent: [(UUID, String)] = []
    private(set) var contexts: [AskContext?] = []
    private(set) var attachments: [AskAttachment] = []
    private(set) var looks = 0

    init(sendError: (any Error)? = nil, statuses: [Result<AskStatus, any Error>]) {
        self.sendError = sendError
        self.statuses = statuses
    }

    func send(id: UUID, text: String, context: AskContext?) async throws {
        try await send(id: id, text: text, attachment: AskAttachment(screen: context))
    }

    func send(id: UUID, text: String, attachment: AskAttachment) async throws {
        sent.append((id, text))
        contexts.append(attachment.screen)
        attachments.append(attachment)
        if let sendError { throw sendError }
    }

    /// Waits (briefly) for this many looks.
    func waitForLooks(_ n: Int) async -> Bool {
        for _ in 0..<400 where looks < n { try? await Task.sleep(for: .milliseconds(5)) }
        return looks >= n
    }

    func status(id: UUID) async throws -> AskStatus {
        looks += 1
        let next = statuses.count > 1 ? statuses.removeFirst() : statuses[0]
        return try next.get()
    }
}

@MainActor
final class Reloads {
    var count = 0
}

@MainActor
@Suite struct AskModelTests {
    let id = UUID(uuidString: "00000000-0000-0000-0000-0000000000a5")!

    private func model(_ asker: ScriptedAsker, reloads: Reloads = Reloads(), timeout: Duration = .seconds(5)) -> AskModel {
        AskModel(asker: asker, interval: .milliseconds(1), timeout: timeout, makeID: { id }, onFinished: { reloads.count += 1 })
    }

    @Test func waitingThenWorkingThenTheAnswerAndTheListReloads() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .waiting)), .success(.init(state: .working)),
                                             .success(.init(state: .working)),
                                             .success(.init(state: .done, answer: " Moved 14 emails from Linear to Technology.\n"))])
        let reloads = Reloads()
        let m = model(asker, reloads: reloads)
        #expect(m.phase == .idle && !m.isRunning && m.followKey == nil)
        #expect(await m.submit("  Move all my Linear emails to the Technology folder "))
        let r = try #require(m.request)
        #expect(r.id == id && r.text == "Move all my Linear emails to the Technology folder")
        #expect(m.phase == .waiting(r) && m.isRunning && m.followKey == id)
        let sent = await asker.sent
        #expect(sent.count == 1 && sent[0].0 == id && sent[0].1 == r.text)

        // Watch the phases go by as the model follows.
        var seen: [String] = []
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                let name: String = switch m.phase {
                case .idle: "idle"
                case .sending: "sending"
                case .waiting: "waiting"
                case .working: "working"
                case .answered: "answered"
                case .failed: "failed"
                }
                if seen.last != name { seen.append(name) }
                await Task.yield()
            }
        }
        await m.follow()
        watcher.cancel()
        #expect(m.phase == .answered(r, "Moved 14 emails from Linear to Technology."))
        #expect(!m.isRunning && m.followKey == nil)
        #expect(seen.contains("working"))
        #expect(await asker.looks == 4)
        #expect(reloads.count == 1)
        m.dismiss()
        #expect(m.phase == .idle)
    }

    @Test func queuedAsksRunInOrderWithOriginalScreenAndNoBlindApproval() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .done, answer: "Move two messages?")),
                                             .success(.init(state: .failed)), .success(.init(state: .done))])
        let m = AskModel(asker: asker)
        await m.submit("first")
        m.context = { AskContext(screen: .list, title: "Inbox", account: nil, tab: nil, selected: false, items: []) }
        m.openThread()
        m.context = { nil }
        #expect(await m.submit("yes", fromThread: true))
        await m.submit("cancel me")
        await m.submit("last")
        m.cancelQueued(m.queue[1].id)
        #expect(await asker.sent.count == 1)
        #expect(await m.submit("   ") == false)
        await m.follow()
        #expect(await asker.sent.map(\.1) == ["first", "yes"])
        #expect(await asker.contexts[1]?.title == "Inbox")
        #expect(await asker.attachments[1].earlier.isEmpty)
        await m.follow()
        #expect(await asker.sent.map(\.1) == ["first", "yes", "last"])
        await m.follow()
        #expect(!m.isRunning && m.queue.isEmpty)
        #expect(m.history.count == 3 && m.history.allSatisfy { $0.outcome != nil })
    }

    @Test func noOverlapWhenTheMacStopsAnswering() async {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = AskModel(asker: asker, timeout: .zero)
        await m.submit("first")
        await m.submit("second")
        await m.follow()
        #expect(await asker.sent.count == 1)
        #expect(m.queue.isEmpty)
        #expect(m.history.last?.request == "second" && m.history.last?.outcome != nil)
    }
    @Test func emptyOrTooLongIsNotSent() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = model(asker)
        #expect(await m.submit(" \n ") == false)
        #expect(await m.submit(String(repeating: "x", count: 2001)) == false)
        #expect(await asker.sent.isEmpty)
        #expect(m.phase == .idle)
        #expect(AskLimit.over(String(repeating: "x", count: 2003)) == 3)
    }

    @Test func theAgentFailingSaysWhy() async throws {
        let reloads = Reloads()
        let m = model(ScriptedAsker(statuses: [.success(.init(state: .failed, answer: "There's no Technology folder."))]), reloads: reloads)
        await m.submit("move it")
        await m.follow()
        #expect(m.phase == .failed(try #require(m.request), "There's no Technology folder."))
        #expect(reloads.count == 1)
        let quiet = model(ScriptedAsker(statuses: [.success(.init(state: .failed))]))
        await quiet.submit("move it")
        await quiet.follow()
        #expect(quiet.phase == .failed(try #require(quiet.request), Words.askFailed))
        let silentDone = model(ScriptedAsker(statuses: [.success(.init(state: .done, answer: "  "))]))
        await silentDone.submit("move it")
        await silentDone.follow()
        #expect(silentDone.phase == .answered(try #require(silentDone.request), Words.askDoneQuietly))
    }

    @Test(arguments: [(AskError.unsupported, Words.askUnsupported), (.busy, Words.askBusy), (.unauthorized, Words.askUnauthorized),
                      (.refused(500), Words.askUnreachable)])
    func aSendTheMacRefusesSaysWhyAndGivesTheWordsBack(error: AskError, sentence: String) async throws {
        let m = model(ScriptedAsker(sendError: error, statuses: [.success(.init(state: .working))]))
        #expect(await m.submit("Move all my Linear emails"))
        #expect(m.phase == .failed(try #require(m.request), sentence))
        #expect(!m.isRunning && m.followKey == nil)
        #expect(m.takeReturned() == "Move all my Linear emails")
        #expect(m.takeReturned() == nil)
    }

    @Test func anOlderMacSaysToUpdateBoxMail() {
        #expect(Words.askUnsupported.contains("Update Box Mail on your Mac"))
    }

    @Test func anUnreachableMacOnSendSaysSo() async throws {
        let m = model(ScriptedAsker(sendError: URLError(.notConnectedToInternet), statuses: [.success(.init(state: .working))]))
        await m.submit("hello")
        #expect(m.phase == .failed(try #require(m.request), Words.askUnreachable))
    }

    @Test func anExpiredRequestEndsTheFollowing() async throws {
        let reloads = Reloads()
        let m = model(ScriptedAsker(statuses: [.success(.init(state: .working)), .failure(AskError.expired)]), reloads: reloads)
        await m.submit("hello")
        await m.follow()
        #expect(m.phase == .failed(try #require(m.request), Words.askExpired))
        #expect(reloads.count == 1)
    }

    @Test func aDroppedConnectionWhileFollowingIsTriedAgain() async throws {
        let asker = ScriptedAsker(statuses: [.failure(URLError(.networkConnectionLost)), .failure(AskError.busy),
                                             .success(.init(state: .done, answer: "Done it."))])
        let m = model(asker)
        await m.submit("hello")
        await m.follow()
        #expect(m.phase == .answered(try #require(m.request), "Done it."))
        #expect(await asker.looks == 3)
    }

    @Test func noAnswerInTimeSaysTheMacDidntAnswer() async throws {
        let reloads = Reloads()
        let m = model(ScriptedAsker(statuses: [.success(.init(state: .working))]), reloads: reloads, timeout: .milliseconds(30))
        await m.submit("hello")
        await m.follow()
        #expect(m.phase == .failed(try #require(m.request), Words.askNoAnswer))
        #expect(Words.askNoAnswer == "Your Mac didn't answer.")
        #expect(reloads.count == 1)
    }

    @Test func followingStopsWhenTheScreenGoesAway() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working))])
        let m = model(asker, timeout: .seconds(60))
        await m.submit("hello")
        let task = Task { await m.follow() }
        #expect(await asker.waitForLooks(3))
        task.cancel()
        await task.value
        let after = await asker.looks
        try await Task.sleep(for: .milliseconds(30))
        #expect(await asker.looks == after, "still looking after the screen went away")
        #expect(m.phase == .working(try #require(m.request)), "the request is still open, to follow when the screen is back")
    }

    @Test func dismissingARunningRequestMinimizesItAndKeepsFollowing() async throws {
        let asker = ScriptedAsker(statuses: [.success(.init(state: .working)), .success(.init(state: .working)),
                                             .success(.init(state: .done, answer: "Done it."))])
        let m = model(asker, timeout: .seconds(60))
        await m.submit("hello")
        #expect(m.showsCard)
        m.dismiss()
        #expect(m.card == .minimized && m.isRunning && m.showsMinimized && !m.showsCard)
        await m.follow()
        #expect(m.phase == .answered(try #require(m.request), "Done it."))
        #expect(m.unseen, "an answer that came while minimized isn't marked")
        m.expand()
        #expect(m.showsCard && !m.unseen)
        // Finished, the × puts it away; the history stays.
        m.dismiss()
        #expect(m.phase == .idle && m.card == .hidden && m.history.count == 1)
    }
}

@Suite struct DemoAskerTests {
    @Test func theDemoMacMovesTheLinearMailAndSaysSo() async throws {
        let s = demo(.ask)
        let before = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows
        let linear = before.filter { $0.senders == "Linear" }
        #expect(linear.count == 3)
        #expect(linear.map(\.messageCount).reduce(0, +) == 14)
        let asker = DemoAsker(service: s, waiting: .milliseconds(20), working: .milliseconds(20))
        let id = UUID()
        try await asker.send(id: id, text: "move all my Linear emails to the Technology folder", context: nil)
        #expect(try await asker.status(id: id).state == .waiting)
        try await Task.sleep(for: .milliseconds(25))
        #expect(try await asker.status(id: id).state == .working)
        try await Task.sleep(for: .milliseconds(25))
        #expect(try await asker.status(id: id) == AskStatus(state: .done, answer: "Moved 14 emails from Linear to Technology."))
        // Asked again, the same answer (it isn't done twice).
        #expect(try await asker.status(id: id) == AskStatus(state: .done, answer: "Moved 14 emails from Linear to Technology."))
        let after = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows
        #expect(!after.contains { $0.senders == "Linear" })
        // Everything else stays.
        #expect(Set(before.filter { $0.senders != "Linear" }.map(\.id)).isSubset(of: Set(after.map(\.id))))
        let tech = try await s.listPage(place: .label(DemoData.work, DemoData.technology), tab: nil, after: nil, limit: 50).rows
        #expect(tech.filter { $0.senders == "Linear" }.count == 3)
        await #expect(throws: AskError.expired) { _ = try await asker.status(id: UUID()) }
    }

    @Test func theDemoMacMovesTheConversationsOnScreen() async throws {
        let s = demo(.ask)
        let rows = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows
        let shown = Array(rows.prefix(8))
        let context = AskContext(screen: .list, title: "All inboxes", account: nil, tab: "Important", selected: false,
                                 items: shown.map(AskContext.Item.init))
        let work = shown.filter { $0.accountID == DemoData.work }
        let answer = await s.carryOut("move the emails on this screen to Technology", context: context)
        #expect(answer == "Moved \(work.count) conversations on this screen to Technology. \(shown.count - work.count) are in accounts without a Technology folder, so they stayed.")
        let after = try await s.listPage(place: .allInboxes, tab: .important, after: nil, limit: 50).rows
        #expect(!after.contains { row in work.contains { $0.id == row.id } })
        #expect(shown.filter { $0.accountID != DemoData.work }.allSatisfy { row in after.contains { $0.id == row.id } })
        let tech = try await s.listPage(place: .label(DemoData.work, DemoData.technology), tab: nil, after: nil, limit: 50).rows
        #expect(Set(tech.map(\.id)) == Set(work.map(\.id)))
        // Without a screen, it's the Linear request as before.
        #expect(await s.carryOut("move the emails on this screen to Technology", context: nil) == "The demo's Mac only knows how to move Linear mail.")
    }
}
