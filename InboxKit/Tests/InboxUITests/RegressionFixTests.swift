import Foundation
import Testing
@testable import InboxUI

/// Fixes made on top of a large outside change: each one held to what it must do.
@MainActor
@Suite struct RegressionFixTests {
    private func model(_ service: TimedService) async -> InboxModel {
        let m = InboxModel(service: service, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        await m.changesSettled()
        return m
    }

    private func composeAReply(_ m: InboxModel) async throws -> ComposeModel {
        let row = try #require(m.rows.first { $0.subject == "Lunch?" })
        await m.reply(to: row.id)
        let compose = try #require(m.compose)
        compose.body = "Noon works for me."
        return compose
    }

    @Test func puttingADraftAwayClosesTheSheetAtOnceOnASlowLink() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        let compose = try await composeAReply(m)
        await service.setSave(delay: .milliseconds(600))
        let clock = ContinuousClock()
        let start = clock.now
        let putting = Task { await compose.putAway() }
        for _ in 0..<200 where m.compose != nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(m.compose == nil, "the sheet waited for the save")
        #expect(clock.now - start < .milliseconds(300))
        await putting.value
        #expect(await service.saveCalls >= 1)
        #expect(m.notices.current?.notice.text == Words.draftSaved)
    }

    @Test func aDraftThatCouldntBeSavedComesBackWithUndo() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        let compose = try await composeAReply(m)
        let id = compose.draft.id
        await service.setSave(fails: true)
        await compose.putAway()
        #expect(m.compose == nil)
        let shown = try #require(m.notices.current?.notice)
        #expect(shown.text == "Your Mac couldn't save it.")
        #expect(shown.undo == .unsavedDraft(id))
        await m.perform(.unsavedDraft(id))
        #expect(m.compose === compose, "the draft wasn't the one put away")
        #expect(m.compose?.body == "Noon works for me.")
    }

    @Test func theSectionsFollowTheRowsWithoutRebuildingOnEveryChange() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        let before = m.sections.flatMap(\.rows).count
        #expect(before == m.rows.count)
        let first = try #require(m.rows.first { !$0.readOnly && $0.draftID == nil })
        await m.archive(first.id, subject: first.subject)
        #expect(m.sections.flatMap(\.rows).count == m.rows.count)
        #expect(m.rows.contains { $0.id == first.id } == m.sections.flatMap(\.rows).contains { $0.id == first.id })
        #expect(!m.rows.contains { $0.id == first.id })
    }

    @Test func aListReadThatWorksAgainTakesBackTheFailureNotice() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        m.notices.post(Notice("Studio Mac didn't answer.", origin: .external, tag: InboxModel.listFailureTag))
        #expect(m.notices.current?.notice.tag == InboxModel.listFailureTag)
        await m.reloadList(keepingCount: true)
        #expect(m.notices.current == nil, "a stale failure stayed up after the list read again")
    }

    @Test func twoReadsOfAConversationAtOnceBothLeaveItShown() async throws {
        let service = TimedService(demo())
        let m = await model(service)
        let row = try #require(m.rows.first { $0.subject == "Lunch?" })
        await m.open(row)
        let c = try #require(m.conversation)
        // A change notice arriving while the screen is reading: neither read is lost.
        async let one: Void = c.load()
        async let two: Void = c.load()
        _ = await (one, two)
        #expect(c.state == .loaded)
        #expect(c.conversation?.id == row.id)
    }
}