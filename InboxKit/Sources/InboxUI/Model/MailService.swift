import Foundation

/// Everything the screens ask of the Mac. The demo implements it (`DemoMailService`); the
/// integration step adapts the real protocol client to it. All methods are async and may throw
/// `MailError`, whose message is shown as written.
public protocol MailService: Sendable {
    func signature(for account: AccountID) async throws -> RichSignature?
    func saveSignature(_ signature: RichSignature?, for account: AccountID) async throws
    /// Read with nil, or change IMAP subfolder creation for this Mac.
    func nestedFolders(enabled: Bool?) async throws -> Bool
    /// Places with counts and the accounts with their labels and states.
    func directory() async throws -> MailDirectory
    /// Which Mac, and whether its mail is up to date.
    func connection() async -> ConnectionState
    /// One page of a place's list, newest first. `tab` is nil where the place has no tabs.
    func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> ListPage
    /// A conversation with its messages, oldest first. Bodies not fetched yet come as `.loading`
    /// and arrive later through a `.conversation` change.
    func conversation(_ id: ConversationID) async throws -> Conversation
    /// Try a message's text again after `.failed`.
    func reloadBody(_ message: MessageID, in conversation: ConversationID) async throws -> MessageBody
    func setRead(_ ids: [ConversationID], read: Bool) async throws
    func setStarred(_ id: ConversationID, starred: Bool) async throws
    /// Mark done (archive). The token undoes it.
    func archive(_ id: ConversationID) async throws -> UndoToken
    /// Delete (to Trash). The token undoes it.
    func trash(_ id: ConversationID) async throws -> UndoToken
    /// File under a label (a folder): out of where it is, into it. The token undoes it.
    func move(_ id: ConversationID, to label: LabelID) async throws -> UndoToken
    /// To Spam (`spam`), or out of it back to the Inbox. The token undoes it.
    func setSpam(_ id: ConversationID, spam: Bool) async throws -> UndoToken
    /// A label on or off, leaving the conversation where it is otherwise (it stays in the
    /// Inbox). The token undoes it.
    func setLabel(_ id: ConversationID, label: LabelID, apply: Bool) async throws -> UndoToken
    /// A new folder (IMAP) or label (Gmail) in an account.
    func createLabel(account: AccountID, name: String) async throws -> MailLabel
    /// A new name for a folder or label. The token undoes it.
    @discardableResult
    func renameLabel(account: AccountID, label: LabelID, to name: String) async throws -> UndoToken
    /// A folder or label gone. The token undoes it.
    @discardableResult
    func deleteLabel(account: AccountID, label: LabelID) async throws -> UndoToken
    func undo(_ token: UndoToken) async throws
    func search(_ query: String, limit: Int) async throws -> [ListRow]
    /// People matching `query`, for completing recipients (written to first, then recent).
    func people(matching query: String, account: AccountID?, limit: Int) async throws -> [PersonSuggestion]
    /// A new draft: blank, or a reply or forward of a conversation (to, from, subject and the
    /// quoted message filled in).
    func newDraft(_ kind: DraftKind) async throws -> Draft
    func draft(_ id: DraftID) async throws -> Draft
    func saveDraft(_ draft: Draft) async throws -> Draft
    func discardDraft(_ id: DraftID) async throws
    /// Adds a file or picture to a draft. The draft as it is then.
    func attach(to draft: Draft, name: String, mime: String, data: Data) async throws -> Draft
    /// Takes a file off a draft. The draft as it is then.
    func removeAttachment(_ id: String, from draft: Draft) async throws -> Draft
    /// Send: the message is held for `SendHold.seconds`, then goes unless `undoSend` comes first.
    func send(_ draft: Draft) async throws -> OutgoingHold
    /// Take a held message back; it returns as its draft.
    func undoSend(_ id: OutgoingID) async throws -> Draft
    /// Change notices for as long as the stream is held.
    func changes() async -> AsyncStream<MailChange>
    /// Where a message is now: the conversation it's in, when `dead` no longer opens (its mail
    /// was merged into another thread). Nil when it can't be found.
    func locate(message: MessageID, account: AccountID, notIn dead: ConversationID) async throws -> ConversationID?
}

public extension MailService {
    func signature(for account: AccountID) async throws -> RichSignature? { Signature.rich(for: account) }
    func saveSignature(_ signature: RichSignature?, for account: AccountID) async throws {
        throw MailError("Signatures can't be saved here.")
    }
    func people(matching query: String, account: AccountID?, limit: Int) async throws -> [PersonSuggestion] { [] }
    func locate(message: MessageID, account: AccountID, notIn dead: ConversationID) async throws -> ConversationID? { nil }

    func move(_ id: ConversationID, to label: LabelID) async throws -> UndoToken {
        throw MailError(Words.cantMove)
    }
    func setSpam(_ id: ConversationID, spam: Bool) async throws -> UndoToken {
        throw MailError(Words.cantChangeHere)
    }
    func setLabel(_ id: ConversationID, label: LabelID, apply: Bool) async throws -> UndoToken {
        throw MailError(Words.cantChangeHere)
    }
    func nestedFolders(enabled: Bool?) async throws -> Bool {
        throw MailError(Words.labelsUnsupported)
    }
    func createLabel(account: AccountID, name: String) async throws -> MailLabel {
        throw MailError(Words.labelsUnsupported)
    }
    @discardableResult
    func renameLabel(account: AccountID, label: LabelID, to name: String) async throws -> UndoToken {
        throw MailError(Words.labelsUnsupported)
    }
    @discardableResult
    func deleteLabel(account: AccountID, label: LabelID) async throws -> UndoToken {
        throw MailError(Words.labelsUnsupported)
    }
    func attach(to draft: Draft, name: String, mime: String, data: Data) async throws -> Draft {
        throw MailError("Files can't be added here.")
    }
    func removeAttachment(_ id: String, from draft: Draft) async throws -> Draft {
        throw MailError("Files can't be removed here.")
    }
}

/// The most one file may weigh: it travels inside one command to the Mac, base64 inside a 32 MiB
/// frame (upstream docs/api.md, "Files go up only inside a command"). Base64 makes 3 bytes 4 and
/// the command's own JSON keeps 64 KiB, so the most is 25,116,672 bytes, not a round 24 MiB.
public enum AttachLimit {
    public static let maxBytes = (32 * 1024 * 1024 - 64 * 1024) / 4 * 3
    public static let tooBig = "That file is too big to send from here. The most is about 24 MB."
}
