import Foundation

/// The notification's own keys, beside `aps`, and the categories and actions both sides know.
/// The notifier writes them; the app reads them when one is tapped or acted on.
public enum PushPayload {
    /// The account's id on the Mac.
    public static let accountKey = "account"
    /// The conversation's id (Crypt's `Key.id`).
    public static let conversationKey = "conversation"
    /// The message's id (Crypt's `header.id`), for a reply.
    public static let messageKey = "message"
    /// "summary" for "30 new messages", "test" for a test notification.
    public static let kindKey = "kind"
    /// Folder name when the Mac's auto-classifier filed the message (e.g. "Technology").
    public static let filedInKey = "filed_in"

    /// The categories: which actions an alert has, by what its account allows.
    public enum Category: String, CaseIterable, Sendable {
        /// Mark as read, Mark done, Reply.
        case full = "BOXMAIL_MESSAGE"
        /// Mark as read and Reply (the account can't archive).
        case readReply = "BOXMAIL_MESSAGE_READ_REPLY"
        /// Reply only (the account's mail can't be changed from here: Gmail today).
        case reply = "BOXMAIL_MESSAGE_REPLY"
        /// No actions.
        case plain = "BOXMAIL_MESSAGE_PLAIN"

        public static func of(canMarkRead: Bool, canArchive: Bool, canSend: Bool) -> Category {
            switch (canMarkRead, canArchive, canSend) {
            case (true, true, _): .full
            case (true, false, _): .readReply
            case (false, _, true): .reply
            default: .plain
            }
        }

        public var actions: [Action] {
            switch self {
            case .full: [.markRead, .markDone, .reply]
            case .readReply: [.markRead, .reply]
            case .reply: [.reply]
            case .plain: []
            }
        }
    }

    public enum Action: String, CaseIterable, Sendable {
        case markRead = "BOXMAIL_MARK_READ"
        case markDone = "BOXMAIL_MARK_DONE"
        case reply = "BOXMAIL_REPLY"

        public var title: String {
            switch self {
            case .markRead: "Mark as Read"
            case .markDone: "Mark Done"
            case .reply: "Reply"
            }
        }

        /// Runs without opening the app (Reply opens it on a draft).
        public var inBackground: Bool { self != .reply }
    }

    /// What a tapped or acted-on notification points at.
    public struct Target: Sendable, Equatable {
        public var account: String
        public var conversation: String
        public var message: String?

        public init(account: String, conversation: String, message: String? = nil) {
            self.account = account
            self.conversation = conversation
            self.message = message
        }

        /// From a notification's userInfo; nil for a summary, a test or anything else.
        public init?(userInfo: [AnyHashable: Any]) {
            guard let account = userInfo[PushPayload.accountKey] as? String, !account.isEmpty,
                  let conversation = userInfo[PushPayload.conversationKey] as? String, !conversation.isEmpty
            else { return nil }
            self.init(account: account, conversation: conversation, message: (userInfo[PushPayload.messageKey] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }
}
