import Foundation
import Testing
@testable import InboxUI

@Suite @MainActor struct SenderAndBackTests {
    @Test func changingTheSenderKeepsWhatWasTyped() async {
        let m = model(.twoSenders)
        await m.start()
        await m.newMessage(from: DemoData.family)
        let compose = m.compose!
        #expect(compose.otherSenders.map(\.id) == [DemoData.work, DemoData.family])
        compose.toText = "ana@x.example"
        compose.subject = "Plans"
        compose.body = "Saturday?"
        await compose.saveNow()
        let old = compose.draft.id
        await compose.changeSender(to: DemoData.work)
        #expect(m.compose === compose)
        #expect(compose.draft.accountID == DemoData.work)
        #expect(compose.draft.fromAddress == "jordan@northwind.example")
        #expect(compose.draft.id != old)
        #expect(compose.draft.to == ["ana@x.example"])
        #expect(compose.draft.subject == "Plans")
        #expect(compose.draft.body == "Saturday?")
        #expect(compose.error == nil)
        // The old account's draft is gone.
        await #expect(throws: MailError.self) { _ = try await m.service.draft(old) }
    }

    @Test func aDraftWithFilesStaysWhereItIs() async {
        let m = model(.twoSenders)
        await m.start()
        await m.newMessage(from: DemoData.family)
        let compose = m.compose!
        await compose.attach(name: "a.txt", mime: "text/plain", data: Data("x".utf8))
        await compose.changeSender(to: DemoData.work)
        #expect(compose.draft.accountID == DemoData.family)
        #expect(compose.error == Words.changeSenderWithFiles)
    }

    @Test func aReplyHasNoOtherSenders() async {
        let m = model(.twoSenders)
        await m.start()
        await m.reply(to: m.rows[0].id)
        #expect(m.compose?.otherSenders.isEmpty == true)
    }

    @Test func oneSenderMeansNoMenu() async {
        let m = model()
        await m.start()
        await m.newMessage()
        #expect(m.compose?.otherSenders.isEmpty == true)
    }

    @Test func replyAllAddressesEveryoneElseInTheConversation() async throws {
        let service = DemoMailService()
        let m = InboxModel(service: service)
        await m.start()
        let row = try #require(m.rows.first { $0.messageCount > 1 })
        let all = try await service.newDraft(.replyAll(row.id))
        let one = try await service.newDraft(.reply(row.id))
        #expect(all.replyTo == row.id)
        #expect(all.subject.hasPrefix("Re: "))
        #expect(all.to.count >= one.to.count)
        #expect(Set(one.to).isSubset(of: Set(all.to)))
        await m.replyAll(to: row.id)
        #expect(m.compose?.draft.replyTo == row.id)
    }

    @Test func forwardStartsWithNoRecipients() async throws {
        let m = model()
        await m.start()
        await m.forward(m.rows[0].id)
        let d = try #require(m.compose?.draft)
        #expect(d.to.isEmpty)
        #expect(d.subject.hasPrefix("Fwd: "))
        #expect(d.replyTo == nil)
    }

    @Test func edgePullThresholds() {
        #expect(EdgeSwipeBack.goesBack(translation: 200, predicted: 220, width: 390))
        #expect(!EdgeSwipeBack.goesBack(translation: 60, predicted: 80, width: 390))
        #expect(EdgeSwipeBack.goesBack(translation: 50, predicted: 400, width: 390))   // a flick
        #expect(!EdgeSwipeBack.goesBack(translation: -150, predicted: -300, width: 390))
        #expect(EdgeSwipeBack.begins(atEdge: 10, width: 390, rtl: false))
        #expect(!EdgeSwipeBack.begins(atEdge: 160, width: 390, rtl: false))
        #expect(EdgeSwipeBack.begins(atEdge: 380, width: 390, rtl: true))
    }
}
