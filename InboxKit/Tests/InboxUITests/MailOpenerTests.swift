import Foundation
import Testing
@testable import InboxUI

@MainActor @Suite struct MailOpenerTests {
    @Test func aRequestMadeBeforeTheMailboxWaitsForIt() async throws {
        let service = DemoMailService()
        let page = try await service.listPage(place: .allInboxes, tab: .important, after: nil, limit: 20)
        let row = try #require(page.rows.first { $0.draftID == nil })
        let opener = MailOpener()
        opener.open(.conversation(row.id, account: row.accountID, reply: false))
        #expect(opener.pending != nil)
        let model = InboxModel(service: service)
        await model.start()
        opener.attach(model)
        for _ in 0..<200 where model.conversation?.id != row.id { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.conversation?.id == row.id)
        #expect(opener.pending == nil)
        #expect(opener.isShowing(row.id))
    }

    @Test func whatTheListShowsIsOnScreen() async throws {
        let model = InboxModel(service: DemoMailService())
        await model.start()
        let opener = MailOpener()
        opener.attach(model)
        let shown = try #require(model.rows.first)
        #expect(opener.isShowing(shown.id))
        #expect(!opener.isShowing(ConversationID("nowhere")))
        model.drawerOpen = true
        #expect(!opener.isShowing(shown.id), "covered by the drawer")
    }

    @Test func theConversationsLatestSenderForVIPs() {
        let them = Message(id: "m1", fromName: "Ana", fromAddress: "ana@x.example", isMe: false, toLine: "", date: Date(), unread: false, preview: "", body: .text(""), attachments: [])
        var me = them
        me.id = "m2"
        me.isMe = true
        me.fromAddress = "me@x.example"
        let c = Conversation(id: "c", subject: "s", accountID: "a", accountName: "A", accountLetter: "A", readOnly: false, starred: false, messages: [them, me])
        #expect(c.latestSenderAddress == "ana@x.example")
    }
}
