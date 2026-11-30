import Foundation
import Testing
@testable import InboxUI

/// The long press's preview: it reads the newest message through the service without marking
/// the conversation read, and stands on the row's own line until the Mac answers.
@MainActor
@Suite struct ConversationPreviewTests {
    @Test func showsTheNewestMessageWithoutMarkingRead() async {
        let m = model()
        await m.start()
        let pip = m.rows.first { $0.subject == "Pip's party on Saturday" }!
        #expect(pip.unread)

        let preview = ConversationPreviewModel(row: pip, service: m.service)
        // Before the Mac answers: the row's own subject, sender, date and line.
        #expect(preview.subject == pip.subject)
        #expect(preview.sender == pip.senders)
        #expect(preview.date == pip.date)
        #expect(preview.text == pip.preview)

        await preview.load()
        #expect(preview.subject == "Pip's party on Saturday")
        #expect(preview.sender == "Sasha Ellis")
        #expect(preview.date == date(2026, 11, 25, 7, 35))
        #expect(preview.text.hasPrefix("Perfect. The party starts at 4 so that's plenty of time."))

        // Reading through the service is not a read receipt: nothing in the list changed…
        #expect(m.rows.first { $0.id == pip.id }?.unread == true)
        // …and the conversation the service returns still has unread mail.
        let again = try? await m.service.conversation(pip.id)
        #expect(again?.messages.contains(where: \.unread) == true)
    }

    @Test func aBodyNotHereYetStandsOnTheRowsLine() async {
        let m = model()
        await m.start()
        let flaky = m.rows.first { $0.subject == "Flaky sync test on CI" }!
        let preview = ConversationPreviewModel(row: flaky, service: m.service)
        await preview.load()
        // The newest body is still loading when the conversation first comes.
        #expect(preview.sender == "Marcus Bell")
        #expect(preview.text == flaky.preview)
    }

    @Test func aDraftRowReadsNothing() async {
        let m = model()
        await m.start()
        await m.select(place: .drafts)
        let draft = m.rows.first!
        let preview = ConversationPreviewModel(row: draft, service: m.service)
        await preview.load()
        #expect(preview.conversation == nil)
        #expect(preview.subject == draft.subject)
        #expect(preview.text == draft.preview)
    }
}
