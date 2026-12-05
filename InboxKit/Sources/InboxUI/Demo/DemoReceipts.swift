import Foundation

/// Read receipts over the demo mail, one example of each thing the Mac can say. In the standard
/// mail: "Saturday?" opened twice, "Pip's party on Saturday" not opened yet (it has the picture),
/// the notebook thread opened only by Apple Mail. With the `receipts` scenario also: replied (by
/// one of three, one of whom it didn't reach), read (a read receipt), delivered (an automatic
/// reply, no picture), not delivered, and a read receipt asked for with no picture. The setting
/// starts on, on a Mac that can ask for read receipts.
public actor DemoReceipts: ReceiptSource {
    private let service: DemoMailService
    private let now: @Sendable () -> Date
    private var enabled = true
    private var askByDefault = false

    public init(service: DemoMailService, now: @escaping @Sendable () -> Date = { Date() }) {
        self.service = service
        self.now = now
    }

    public func settings() async throws -> ReceiptSettings {
        ReceiptSettings(enabled: enabled, signals: ["reply", "mdn", "bounce"], askByDefault: askByDefault)
    }

    public func setEnabled(_ enabled: Bool) async throws { self.enabled = enabled }

    public func setAskByDefault(_ ask: Bool) async throws { askByDefault = ask }

    public func receipts(for conversation: ConversationID) async throws -> [MessageReceipt] {
        let c = try await service.conversation(conversation)
        guard let mine = c.messages.last(where: \.isMe) else { return [] }
        let t = now()
        func ago(_ minutes: Double) -> Date { t.addingTimeInterval(-minutes * 60) }
        func receipt(_ status: MessageReceipt.Status, count: Int = 0, opens: [MessageReceipt.Open] = [], tracked: Bool = true,
                     asked: Bool = false, recipients: Int = 1, at: Date? = nil, by: String? = nil,
                     events: [MessageReceipt.Event] = []) -> [MessageReceipt] {
            [MessageReceipt(message: mine.id, sentAt: mine.date, count: count, first: opens.map(\.at).min(), last: opens.map(\.at).max(),
                            opens: opens, tracked: tracked, asked: asked, recipients: recipients, status: status,
                            statusAt: at, statusBy: by, events: events)]
        }
        switch c.subject {
        case "Saturday?":
            let opens = [MessageReceipt.Open(at: ago(50), via: .direct), MessageReceipt.Open(at: ago(6), via: .google)]
            return receipt(.opened, count: 2, opens: opens, at: opens[1].at)
        case "Pip's party on Saturday":
            return receipt(.sent)
        case "New empty states for the notebook view":
            let open = MessageReceipt.Open(at: mine.date.addingTimeInterval(40), via: .apple)
            return receipt(.openedMaybe, count: 1, opens: [open], at: open.at)
        case "Venue for the offsite":
            return receipt(.replied, count: 1, opens: [.init(at: ago(25), via: .direct)], recipients: 3, at: ago(20),
                           by: "ana@cloudbox.example",
                           events: [.init(kind: .reply, at: ago(20), who: "ana@cloudbox.example", basis: "reference"),
                                    .init(kind: .bounce, at: ago(29), who: "cleo@nowhere.example", basis: "report")])
        case "Signed contract":
            return receipt(.read, tracked: false, asked: true, at: ago(40), by: "priya@mailhaven.example",
                           events: [.init(kind: .read, at: ago(40), who: "priya@mailhaven.example", basis: "report")])
        case "Holiday cover":
            return receipt(.delivered, tracked: false, at: ago(69), by: "bob@fastpost.example",
                           events: [.init(kind: .autoReply, at: ago(69), who: "bob@fastpost.example", basis: "reference")])
        case "Old address":
            return receipt(.notDelivered, tracked: false, at: ago(89), by: "lena@retired.example",
                           events: [.init(kind: .bounce, at: ago(89), who: "lena@retired.example", basis: "report")])
        case "Agenda for Monday":
            return receipt(.sent, tracked: false, asked: true)
        default:
            return []
        }
    }
}