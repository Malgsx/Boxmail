import Foundation
import Testing
@testable import InboxUI

@Suite struct MoveStaggerTests {
    @Test func neverLongerThanTheCapHoweverManyMove() {
        for count in [1, 2, 4, 6, 7, 12, 25, 200] {
            let total = MoveStagger.total(count: count, flight: MoveAnimation.flight, gap: MoveAnimation.gap)
            #expect(total <= MoveStagger.cap + 0.0001, "\(count) rows take \(total)s")
        }
        #expect(MoveStagger.total(count: 0, flight: MoveAnimation.flight, gap: MoveAnimation.gap) == 0)
    }

    @Test func theFirstFewGoInTurnTheRestTogether() {
        let d = MoveStagger.delays(count: 9, flight: 0.6, gap: 0.08)
        #expect(d.count == 9)
        #expect(zip(d.prefix(6), [0, 0.08, 0.16, 0.24, 0.32, 0.4]).allSatisfy { abs($0 - $1) < 1e-9 })
        #expect(d[6...].allSatisfy { abs($0 - 0.4) < 1e-9 })
        // A slow flight: delays shrink to fit.
        let slow = MoveStagger.delays(count: 6, flight: 1.0, gap: 0.08)
        #expect(slow.max()! <= 0.2 + 1e-9)
    }
}

@Suite struct MoveInferenceTests {
    let tech = ListTab.label(LabelID("work/technology"))
    let receipts = ListTab.label(LabelID("work/receipts"))

    private func tabs(important: Int = 9, other: Int = 12, tech techTotal: Int = 0, receipts receiptsTotal: Int = 2) -> [TabInfo] {
        [TabInfo(tab: .important, title: "Important", unread: 0, total: important),
         TabInfo(tab: .other, title: "Other", unread: 0, total: other),
         TabInfo(tab: tech, title: "Technology", unread: 0, total: techTotal),
         TabInfo(tab: receipts, title: "Receipts", unread: 0, total: receiptsTotal)]
    }

    @Test func theFolderWhoseCountRose() {
        #expect(MoveInference.destination(goneCount: 4, before: tabs(other: 12), after: tabs(other: 8, tech: 4),
                                          current: .other, hints: []) == tech)
    }

    @Test func severalRoseThePickIsTheOneThatRoseByAsManyAsLeft() {
        let after = tabs(important: 5, tech: 1, receipts: 6)
        #expect(MoveInference.destination(goneCount: 4, before: tabs(), after: after, current: .important, hints: []) == receipts)
    }

    @Test func splitsAndTheCurrentTabDontCount() {
        // Other rising (the list's own split) is no folder; the rows went nowhere it can see.
        #expect(MoveInference.destination(goneCount: 3, before: tabs(), after: tabs(important: 6, other: 15),
                                          current: .important, hints: []) == nil)
    }

    @Test func noCountMovedTheWordsNameIt() {
        #expect(MoveInference.destination(goneCount: 2, before: tabs(), after: tabs(), current: .important,
                                          hints: ["Moved 2 emails to technology."]) == tech)
        #expect(MoveInference.destination(goneCount: 2, before: tabs(), after: tabs(), current: .important,
                                          hints: ["Archived them."]) == nil)
        // A whole word only: "Receiptsy" isn't Receipts.
        #expect(MoveInference.destination(goneCount: 2, before: tabs(), after: tabs(), current: .important,
                                          hints: ["Receiptsy"]) == nil)
    }

    @Test func nothingLeftNothingToSay() {
        #expect(MoveInference.destination(goneCount: 0, before: tabs(), after: tabs(tech: 4), current: .important, hints: []) == nil)
    }
}

@MainActor
@Suite struct MoveFlightTests {
    private func loaded() async -> InboxModel {
        let m = InboxModel(service: demo(.ask), pageSize: 40, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        // As the list would report them: every row on screen, one under another.
        for (i, row) in m.rows.enumerated() {
            m.rowAppeared(row.id)
            m.rowFrames[row.id] = CGRect(x: 0, y: 140 + Double(i) * 56, width: 414, height: 56)
        }
        return m
    }

    private var tech: ListTab { .label(DemoData.technology) }

    @Test func rowsTheMacFiledWhileAnAskRanFlyIntoTheTabTheCountsPointTo() async throws {
        let m = await loaded()
        let service = try #require(m.service as? DemoMailService)
        let linear = m.rows.filter { $0.senders == "Linear" }
        #expect(linear.count == 3)
        m.askHints = { ["Move all my Linear emails to the Technology folder"] }
        _ = await service.carryOut("move all my Linear emails to the Technology folder")
        await m.reloadList(keepingCount: true)
        let f = try #require(m.flight)
        #expect(f.destination == tech)
        #expect(f.rows.map(\.id) == linear.map(\.id))
        #expect(f.countsIncludeThem && m.arriving[tech] == 3)
        #expect(!m.rows.contains { $0.senders == "Linear" }, "the list waited for the animation")
        for row in f.rows { m.landed(row, flight: f.id) }
        #expect(m.arriving[tech] == 0 && m.landings[tech] == 3)
    }

    @Test func noAskNoMoveNothingFlies() async throws {
        let m = await loaded()
        let service = try #require(m.service as? DemoMailService)
        _ = await service.carryOut("move all my Linear emails to the Technology folder")
        await m.reloadList(keepingCount: true)
        #expect(m.flight == nil, "a background change replayed as a move")
        #expect(!m.rows.contains { $0.senders == "Linear" })
    }

    @Test func archiveAndDeleteDontFly() async throws {
        let m = await loaded()
        m.askHints = { ["tidy up"] }
        let first = try #require(m.rows.first { !$0.readOnly })
        await m.archive(first.id, subject: first.subject)
        let second = try #require(m.rows.first { !$0.readOnly })
        await m.trash(second.id, subject: second.subject)
        await m.reloadList(keepingCount: true)
        #expect(m.flight == nil)
    }

    @Test func moveToFliesIntoTheFolderAtOnce() async throws {
        let m = await loaded()
        let row = try #require(m.rows.first { $0.accountID == DemoData.work && !$0.readOnly })
        let label = MailLabel(id: DemoData.receipts, name: "Receipts")
        await m.move(row.id, to: label, subject: row.subject)
        let f = try #require(m.flight)
        #expect(f.destination == .label(DemoData.receipts) && f.rows.map(\.id) == [row.id])
        #expect(!f.countsIncludeThem, "the count comes with the Mac's change, not before")
    }

    @Test func aBulkMoveFliesTheRowsThatWent() async throws {
        let m = await loaded()
        let picks = Array(m.rows.filter { $0.accountID == DemoData.work && !$0.readOnly }.prefix(3))
        m.beginSelection(with: picks[0])
        m.toggleSelection(of: picks[1])
        m.toggleSelection(of: picks[2])
        await m.applySelection(.move(MailLabel(id: DemoData.travel, name: "Travel")))
        let f = try #require(m.flight)
        #expect(f.destination == .label(DemoData.travel))
        #expect(Set(f.rows.map(\.id)) == Set(picks.map(\.id)))
    }

    @Test func rowsOffScreenDontFly() async throws {
        let m = InboxModel(service: demo(.ask), pageSize: 40, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        m.launch(m.rows, to: tech, countsIncludeThem: true)
        #expect(m.flight == nil)
    }

    @Test func reduceMotionFadesWithoutCounting() async throws {
        let m = await loaded()
        m.reduceMotion = true
        m.launch(Array(m.rows.prefix(2)), to: tech, countsIncludeThem: true)
        let f = try #require(m.flight)
        #expect(!f.countsIncludeThem && m.arriving[tech] == 0)
    }

    @Test func externalAutoClassifiedMoveFliesWhenEnabled() async throws {
        let m = await loaded()
        m.animateExternalMoves = true
        let service = try #require(m.service as? DemoMailService)
        let linear = m.rows.filter { $0.senders == "Linear" }
        #expect(linear.count == 3)
        _ = await service.carryOut("move all my Linear emails to the Technology folder")
        await m.reloadList(keepingCount: true)
        let f = try #require(m.flight)
        #expect(f.destination == tech)
        #expect(f.rows.map(\.id) == linear.map(\.id))
        #expect(f.countsIncludeThem && m.arriving[tech] == 3)
    }

    @Test func externalMoveDoesNotFlyOnArchiveOrDelete() async throws {
        let m = await loaded()
        m.animateExternalMoves = true
        let first = try #require(m.rows.first { !$0.readOnly })
        await m.archive(first.id, subject: first.subject)
        await m.reloadList(keepingCount: true)
        #expect(m.flight == nil)
    }
}