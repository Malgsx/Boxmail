import Foundation

/// Read receipts over the demo mail: "Saturday?" was opened twice, "Pip's party on Saturday"
/// not yet, and the notebook thread only by Apple Mail's own fetching. The setting starts on.
public actor DemoReceipts: ReceiptSource {
    private let service: DemoMailService
    private let now: @Sendable () -> Date
    private var enabled = true

    public init(service: DemoMailService, now: @escaping @Sendable () -> Date = { Date() }) {
        self.service = service
        self.now = now
    }

    public func settings() async throws -> ReceiptSettings { ReceiptSettings(enabled: enabled) }

    public func setEnabled(_ enabled: Bool) async throws { self.enabled = enabled }

    public func receipts(for conversation: ConversationID) async throws -> [MessageReceipt] {
        let c = try await service.conversation(conversation)
        guard let mine = c.messages.last(where: \.isMe) else { return [] }
        let t = now()
        switch c.subject {
        case "Saturday?":
            let opens = [MessageReceipt.Open(at: t.addingTimeInterval(-50 * 60), via: .direct),
                         MessageReceipt.Open(at: t.addingTimeInterval(-6 * 60), via: .google)]
            return [MessageReceipt(message: mine.id, sentAt: mine.date, count: 2, first: opens[0].at, last: opens[1].at, opens: opens)]
        case "Pip's party on Saturday":
            return [MessageReceipt(message: mine.id, sentAt: mine.date, count: 0)]
        case "New empty states for the notebook view":
            let open = MessageReceipt.Open(at: mine.date.addingTimeInterval(40), via: .apple)
            return [MessageReceipt(message: mine.id, sentAt: mine.date, count: 1, first: open.at, last: open.at, opens: [open])]
        default:
            return []
        }
    }
}