import Testing
@testable import InboxUI

@Suite struct ConversationReplyBarTests {
    @Test func aSendingAccountOffersTheBarForTheLayout() {
        #expect(ConversationReplyBar.kind(asThread: true, canSend: true) == .thread)
        #expect(ConversationReplyBar.kind(asThread: false, canSend: true) == .bar)
    }

    @Test func anAccountThatCantSendOffersNeitherBar() {
        #expect(ConversationReplyBar.kind(asThread: true, canSend: false) == .none)
        #expect(ConversationReplyBar.kind(asThread: false, canSend: false) == .none)
    }
}
