import SwiftUI

/// Items another part of the app adds to a conversation's More menu (the app's "Notify Me About
/// This Sender"), through the environment: `.environment(\.conversationMenuExtras, […])`.
public struct ConversationMenuExtra: Identifiable, Sendable {
    public var id: String
    /// The title and symbol for this conversation; nil hides it.
    public var label: @MainActor @Sendable (Conversation) -> (title: String, systemImage: String)?
    public var action: @MainActor @Sendable (Conversation) -> Void

    public init(id: String, label: @escaping @MainActor @Sendable (Conversation) -> (title: String, systemImage: String)?,
                action: @escaping @MainActor @Sendable (Conversation) -> Void) {
        self.id = id
        self.label = label
        self.action = action
    }
}

private struct ConversationMenuExtrasKey: EnvironmentKey {
    static let defaultValue: [ConversationMenuExtra] = []
}

public extension EnvironmentValues {
    var conversationMenuExtras: [ConversationMenuExtra] {
        get { self[ConversationMenuExtrasKey.self] }
        set { self[ConversationMenuExtrasKey.self] = newValue }
    }
}

/// The extras, as menu buttons, for the conversation's More menu.
public struct ConversationMenuExtras: View {
    let conversation: Conversation
    @Environment(\.conversationMenuExtras) private var extras

    public init(conversation: Conversation) {
        self.conversation = conversation
    }

    public var body: some View {
        ForEach(extras) { extra in
            if let label = extra.label(conversation) {
                Button { extra.action(conversation) } label: { Label(label.title, systemImage: label.systemImage) }
            }
        }
    }
}

public extension Conversation {
    /// The newest message's sender that isn't the person.
    var latestSenderAddress: String? {
        messages.last { !$0.isMe && !$0.fromAddress.isEmpty }?.fromAddress
    }
}
