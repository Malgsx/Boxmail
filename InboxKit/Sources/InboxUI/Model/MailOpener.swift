import Foundation
import Observation

/// Opens a conversation, or a place, from outside the screens (a notification tapped, its Reply
/// action). Hand one to `InboxRootView(…, opener:)`; a request made before the mailbox is there
/// (the app launched by the tap) waits for it.
@MainActor @Observable
public final class MailOpener {
    public enum Request: Equatable, Sendable {
        /// A conversation of an account; `reply` also starts a reply to it. `message`: one of its
        /// messages (a notification's), to find it by if the id no longer opens.
        case conversation(ConversationID, account: AccountID, reply: Bool, message: MessageID? = nil)
        case place(Place)
        /// The Feedback sheet (Settings' "Send feedback").
        case feedback
    }

    public private(set) var pending: Request?
    @ObservationIgnored private weak var model: InboxModel?

    public init() {}

    public func open(_ request: Request) {
        pending = request
        Task { await deliver() }
    }

    /// Hint that the Mac just filed an email into `folder` so the row flies into its tab.
    public func expectMove(folder: String) {
        model?.expectExternalMove(hints: [folder])
    }

    func attach(_ model: InboxModel) {
        self.model = model
        Task { await deliver() }
    }

    private func deliver() async {
        guard let model, let request = pending else { return }
        pending = nil
        await model.open(request)
    }

    /// Whether this conversation is on screen now: open, or a row of the list shown (so a banner
    /// for it would say nothing new).
    public func isShowing(_ id: ConversationID) -> Bool {
        guard let model else { return false }
        if model.conversation?.id == id { return true }
        return model.conversation == nil && !model.searching && !model.drawerOpen && model.rows.contains { $0.id == id }
    }
}

extension InboxModel {
    /// What a notification asks: its conversation (as if its row were tapped: opened and marked
    /// read), and a reply to it when that's what was asked.
    func open(_ request: MailOpener.Request) async {
        switch request {
        case .feedback:
            onFeedbackRequested?()
        case .place(let place):
            closeConversation()
            searching = false
            drawerOpen = false
            await select(place: place)
        case .conversation(let id, let account, let reply, let message):
            if directory == nil { await reloadDirectory() }
            let known = directory?.accounts.first { $0.id == account }
            let row = rows.first { $0.id == id } ?? ListRow(
                id: id, accountID: account, accountLetter: String((known?.name ?? account.rawValue).prefix(1)).uppercased(),
                senders: "", messageCount: 1, subject: "", preview: "", date: Date(), unread: true,
                readOnly: known?.readOnly ?? true)
            searching = false
            drawerOpen = false
            await open(row, message: message)
            // A reply goes to where the conversation is now.
            if reply, known?.canSend ?? true, conversation?.state == .loaded { await self.reply(to: conversation?.id ?? id) }
        }
    }
}
