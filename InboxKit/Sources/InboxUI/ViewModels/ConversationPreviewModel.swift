import Foundation
import Observation

/// What a long press shows of a conversation: its subject, who wrote last, when, and the start
/// of that message's text. The Mac is asked for the conversation, which is a read; marking it
/// read is a separate call (setRead) this never makes. Until the newest text is here the row's
/// own line stands in.
@MainActor @Observable
final class ConversationPreviewModel {
    let row: ListRow
    @ObservationIgnored private let service: any MailService
    private(set) var conversation: Conversation?
    @ObservationIgnored private var asked = false

    init(row: ListRow, service: any MailService) {
        self.row = row
        self.service = service
    }

    /// Ask for the conversation once. A draft's row has no conversation to read.
    func load() async {
        guard !asked, row.draftID == nil else { return }
        asked = true
        conversation = try? await service.conversation(row.id)
    }

    /// The newest message, once it's here.
    var newest: Message? { conversation?.messages.last }

    var subject: String { conversation?.subject ?? row.subject }

    /// Who the newest message is from ("me" for the person's own), else the row's line.
    var sender: String {
        guard let newest else { return row.senders }
        if newest.isMe { return "me" }
        return newest.fromName.isEmpty ? newest.fromAddress : newest.fromName
    }

    var date: Date { newest?.date ?? row.date }

    /// The start of the newest message's text; the row's line while it's loading or failed.
    var text: String {
        guard let newest, case .text(let body) = newest.body else { return row.preview }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? row.preview : trimmed
    }
}
