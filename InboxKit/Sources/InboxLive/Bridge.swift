import Foundation
import InboxAPI
import InboxUI

// MARK: Names

typealias WireAccount = InboxAPI.Account
typealias WireAccountID = InboxAPI.AccountID
typealias WireConversationID = InboxAPI.ConversationID
typealias WireMessageID = InboxAPI.MessageID
typealias WireDraftID = InboxAPI.DraftID
typealias WireDraft = InboxAPI.Draft
typealias WireListPage = InboxAPI.ListPage
typealias WireKey = InboxAPI.ConversationKey

typealias UIAccount = InboxUI.Account
typealias UIAccountID = InboxUI.AccountID
typealias UIConversationID = InboxUI.ConversationID
typealias UIMessageID = InboxUI.MessageID
typealias UIDraftID = InboxUI.DraftID
typealias UIDraft = InboxUI.Draft
typealias UIListPage = InboxUI.ListPage
typealias UIMessageBody = InboxUI.MessageBody

// MARK: Identifiers

/// How the wire's ids travel through the screens' opaque strings.
///
/// A conversation needs its account as well as its id (`Key`), and the service's conversation ids
/// are not unique across accounts (the demo profile has `t0001` in several), so the screens' id
/// carries both, split by a unit separator no id contains.
enum LiveID {
    static let separator: Character = "\u{1F}"

    static func conversation(_ key: WireKey) -> UIConversationID {
        UIConversationID("\(key.account.rawValue)\(separator)\(key.id.rawValue)")
    }

    static func key(_ id: UIConversationID) -> WireKey? {
        let raw = id.rawValue
        guard let cut = raw.firstIndex(of: separator) else { return nil }
        let account = String(raw[..<cut])
        let conversation = String(raw[raw.index(after: cut)...])
        guard !account.isEmpty, !conversation.isEmpty, account != draftAccount else { return nil }
        return WireKey(account: WireAccountID(account), id: WireConversationID(conversation))
    }

    /// A Drafts row's id: never a conversation's.
    static let draftAccount = "draft"
    static func draftRow(_ id: String) -> UIConversationID { UIConversationID("\(draftAccount)\(separator)\(id)") }

    static func account(_ id: WireAccountID) -> UIAccountID { UIAccountID(id.rawValue) }
    static func account(_ id: UIAccountID) -> WireAccountID { WireAccountID(id.rawValue) }
    static func message(_ id: WireMessageID) -> UIMessageID { UIMessageID(id.rawValue) }
    static func message(_ id: UIMessageID) -> WireMessageID { WireMessageID(id.rawValue) }
    static func draft(_ id: WireDraftID) -> UIDraftID { UIDraftID(id.rawValue) }
    static func draft(_ id: UIDraftID) -> WireDraftID { WireDraftID(id.rawValue) }
    static func label(_ box: BoxID) -> LabelID { LabelID(box.rawValue) }
    static func box(_ label: LabelID) -> BoxID { BoxID(label.rawValue) }

    /// An archive or delete's undo: the operation, or nothing to undo (`NoChange`).
    static func undo(_ op: OperationID?) -> UndoToken { op.map { UndoToken("op:\($0.rawValue)") } ?? .noChange }
    static func operation(_ token: UndoToken) -> OperationID? {
        guard token.rawValue.hasPrefix("op:"), let n = Int64(token.rawValue.dropFirst(3)) else { return nil }
        return OperationID(n)
    }

    /// The demo mail's undo (`Act` → `Undo`), kept apart from an account's (`UndoMail`).
    static func localUndo(_ op: OperationID?) -> UndoToken { op.map { UndoToken("act:\($0.rawValue)") } ?? .noChange }
    static func localOperation(_ token: UndoToken) -> OperationID? {
        guard token.rawValue.hasPrefix("act:"), let n = Int64(token.rawValue.dropFirst(4)) else { return nil }
        return OperationID(n)
    }

    /// A label change's undo (`UndoLabel`), kept apart from mail's.
    static func labelUndo(_ undo: Int64) -> UndoToken { UndoToken("label:\(undo)") }
    static func labelOperation(_ token: UndoToken) -> Int64? {
        guard token.rawValue.hasPrefix("label:") else { return nil }
        return Int64(token.rawValue.dropFirst(6))
    }

    static func outgoing(_ id: SubmissionID) -> OutgoingID { OutgoingID("sub:\(id.rawValue)") }
    static func submission(_ id: OutgoingID) -> SubmissionID? {
        guard id.rawValue.hasPrefix("sub:"), let n = Int64(id.rawValue.dropFirst(4)) else { return nil }
        return SubmissionID(n)
    }
}

extension Date {
    init(ms: Int64) { self.init(timeIntervalSince1970: TimeInterval(ms) / 1000) }
}
