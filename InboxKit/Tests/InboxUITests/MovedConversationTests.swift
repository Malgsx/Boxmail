import Foundation
import Testing
@testable import InboxUI

/// A reply that first lands in a short-lived conversation and is merged into the real thread: a
/// notification's conversation id (or an open one's) that no longer opens is followed by its
/// message to where the mail is now.
@MainActor
@Suite struct MovedConversationTests {
    /// The demo with real-time holds; a reply from Ana landed in a thread of its own.
    private func setUp() async -> (DemoMailService, TimedService, InboxModel, solo: ConversationID, message: MessageID, real: ConversationID) {
        let s = DemoMailService(options: .init(scenario: .standard, latency: .zero, bodyDelay: .zero))
        let service = TimedService(s)
        let m = InboxModel(service: service, clock: { gbClock() }, now: { fixedNow })
        m.followRetry = .milliseconds(80)
        await m.start()
        let real = m.rows.first { $0.subject == "Lunch?" }!.id
        let (solo, message) = await s.arriveAlone(account: DemoData.work, subject: "Re: Lunch?", from: "Marcus Bell", text: "Ramen it is.")
        await m.reloadList()
        return (s, service, m, solo, message, real)
    }

    @Test func aNotificationForAMergedReplyOpensWhereItIsNow() async throws {
        let (s, _, m, solo, message, real) = await setUp()
        await s.merge(solo, into: real)
        await m.open(.conversation(solo, account: DemoData.work, reply: false, message: message))
        let c = try #require(m.conversation)
        #expect(c.state == .loaded, "it showed the dead end")
        #expect(c.id == real)
        #expect(c.conversation?.messages.contains { $0.id == message } == true)
        #expect(m.opener(isShowing: real))
    }

    @Test func itsMarkedReadWhereItIsNow() async throws {
        let (s, _, m, solo, message, real) = await setUp()
        await s.merge(solo, into: real)
        await m.open(.conversation(solo, account: DemoData.work, reply: false, message: message))
        await m.reloadList()
        #expect(m.rows.first { $0.id == real }?.unread == false, "the conversation it's in now wasn't marked read")
    }

    @Test func notFoundAtFirstOneMoreLookAMomentLater() async throws {
        let (s, service, m, solo, message, real) = await setUp()
        await s.merge(solo, into: real)
        // The Mac hasn't indexed the merge yet at the first look; it has a moment later.
        await service.script(locate: [nil, real])
        await m.open(.conversation(solo, account: DemoData.work, reply: false, message: message))
        #expect(m.conversation?.id == real && m.conversation?.state == .loaded)
        #expect(await service.locateCalls == 2)
    }

    @Test func onlyWhenEverythingFailsTheDeadEndAndTryAgainLooksAgain() async throws {
        let (s, service, m, solo, message, real) = await setUp()
        await s.merge(solo, into: real)
        await service.script(locate: [nil, nil])
        await m.open(.conversation(solo, account: DemoData.work, reply: false, message: message))
        let c = try #require(m.conversation)
        #expect(c.state == .failed(Words.targetGone))
        #expect(c.id == solo)
        // Try again: the whole search again, not the same dead id alone.
        await service.script(locate: [real])
        await c.load()
        #expect(c.state == .loaded && c.id == real)
    }

    @Test func anOlderNotificationWithoutTheMessageStillSaysSo() async throws {
        let (s, _, m, solo, _, real) = await setUp()
        await s.merge(solo, into: real)
        await m.open(.conversation(solo, account: DemoData.work, reply: false))
        #expect(m.conversation?.state == .failed(Words.targetGone))
    }

    @Test func aReplyFromTheNotificationGoesWhereItIsNow() async throws {
        let (s, _, m, solo, message, real) = await setUp()
        await s.merge(solo, into: real)
        await m.open(.conversation(solo, account: DemoData.work, reply: true, message: message))
        #expect(m.compose?.draft.replyTo == real)
    }

    @Test func theMacsAnswerForAnotherIDIsAdopted() async throws {
        let (_, service, m, solo, message, real) = await setUp()
        // The Mac answers an open of the old key with the conversation where the mail is now.
        await service.redirect(solo, to: real)
        await m.open(.conversation(solo, account: DemoData.work, reply: false, message: message))
        let c = try #require(m.conversation)
        #expect(c.id == real && c.state == .loaded)
        // Changes for the current id reach it; receipts and marking read go by it.
        let reloadsBefore = c.conversation?.messages.count
        await m.handle(.conversation(real))
        #expect(c.conversation?.messages.count == reloadsBefore)
        #expect(await service.locateCalls == 0, "searched when the Mac had already said where")
    }

    @Test func anOpenConversationMergedUnderneathIsFollowed() async throws {
        let (s, _, m, solo, _, real) = await setUp()
        await m.open(m.rows.first { $0.id == solo }!)
        #expect(m.conversation?.id == solo)
        await s.merge(solo, into: real)
        await m.handle(.conversation(solo))
        let c = try #require(m.conversation)
        #expect(c.id == real, "the open conversation didn't follow its mail")
        #expect(c.state == .loaded)
        #expect(c.conversation?.subject == "Lunch?")
    }
}

extension InboxModel {
    func opener(isShowing id: ConversationID) -> Bool { conversation?.id == id }
}