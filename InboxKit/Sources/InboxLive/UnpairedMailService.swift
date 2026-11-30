import Foundation
import InboxUI

/// What the screens hold while no Mac is paired: it says `.notPaired`, so InboxRootView shows
/// Connect, and everything else is refused.
public struct UnpairedMailService: MailService {
    public init() {}

    private static var refusal: MailError { MailError("Connect this iPhone to your Mac first.") }

    public func directory() async throws -> MailDirectory { throw Self.refusal }
    public func connection() async -> ConnectionState { ConnectionState(macName: nil, status: .notPaired) }
    public func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> InboxUI.ListPage { throw Self.refusal }
    public func conversation(_ id: InboxUI.ConversationID) async throws -> Conversation { throw Self.refusal }
    public func reloadBody(_ message: InboxUI.MessageID, in conversation: InboxUI.ConversationID) async throws -> InboxUI.MessageBody { throw Self.refusal }
    public func setRead(_ ids: [InboxUI.ConversationID], read: Bool) async throws { throw Self.refusal }
    public func setStarred(_ id: InboxUI.ConversationID, starred: Bool) async throws { throw Self.refusal }
    public func archive(_ id: InboxUI.ConversationID) async throws -> UndoToken { throw Self.refusal }
    public func trash(_ id: InboxUI.ConversationID) async throws -> UndoToken { throw Self.refusal }
    public func undo(_ token: UndoToken) async throws { throw Self.refusal }
    public func search(_ query: String, limit: Int) async throws -> [ListRow] { throw Self.refusal }
    public func newDraft(_ kind: DraftKind) async throws -> InboxUI.Draft { throw Self.refusal }
    public func draft(_ id: InboxUI.DraftID) async throws -> InboxUI.Draft { throw Self.refusal }
    public func saveDraft(_ draft: InboxUI.Draft) async throws -> InboxUI.Draft { throw Self.refusal }
    public func discardDraft(_ id: InboxUI.DraftID) async throws { throw Self.refusal }
    public func send(_ draft: InboxUI.Draft) async throws -> OutgoingHold { throw Self.refusal }
    public func undoSend(_ id: OutgoingID) async throws -> InboxUI.Draft { throw Self.refusal }
    public func changes() async -> AsyncStream<MailChange> { AsyncStream { $0.finish() } }
}
