import Foundation
import Testing
@testable import InboxUI

@Suite @MainActor struct LinkHandoffNoticeTests {
    @Test func reportsSuccessAndFailureAndDoesNotHandOffSuspiciousLinks() async {
        let service = demo()
        let inbox = InboxModel(service: service)
        let conversation = ConversationModel(id: "example", service: service, parent: inbox)
        let request = LinkHandoffRequest(url: URL(string: "https://example.com/form")!, title: "Form",
                                         from: "sender@example.com", subject: "Invite")
        await conversation.handOffLink(request) { sent in
            #expect(sent == request)
            return nil
        }
        #expect(inbox.notices.current?.notice.text == "Sent to your Mac")
        await conversation.handOffLink(request) { _ in "Turn on notifications first." }
        #expect(inbox.notices.current?.notice.text == "Turn on notifications first.")
        await conversation.handOffLink(LinkHandoffRequest(url: URL(string: "https://example.com:8080/")!)) { _ in
            Issue.record("A link that needs confirmation can't be handed off")
            return nil
        }
        #expect(inbox.notices.current?.notice.text == "Turn on notifications first.")
    }
}
