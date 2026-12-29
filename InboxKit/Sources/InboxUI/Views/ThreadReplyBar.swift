import SwiftUI

/// The reply line under a conversation shown as a thread, as Messages has one: a clean floating
/// glass field so writing and sending feels like a continuous chat flow. Full reply, Reply all
/// and Forward live in the top-right More menu.
struct ThreadReplyBar: View {
    let placeholder: String
    /// Sends what was typed; true when it went (the field clears), false to keep it.
    let send: (String) async -> Bool
    @Environment(\.palette) private var palette
    @State private var text = ""
    @FocusState private var focused: Bool

    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(placeholder, text: $text,
                      prompt: Text(placeholder).foregroundStyle(palette.muted), axis: .vertical)
                .inboxFont(.row)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.leading, 18)
                .padding(.trailing, ready ? 0 : 18)
                .padding(.vertical, 14)
                .accessibilityIdentifier("thread-reply-text")
            Button {
                // The words leave the field at once (their bubble rises into the thread); if they
                // couldn't go, they come back. Focus stays put so rapid replies flow like a chat.
                let typed = text
                text = ""
                Task {
                    let ok = await send(typed)
                    if !ok && text.isEmpty {
                        text = typed
                    }
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(ready ? palette.accent : palette.faint.opacity(0.45))
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .padding(.trailing, 3)
            .accessibilityLabel(Words.send)
            .accessibilityIdentifier("thread-reply-send")
        }
        .frame(minHeight: 50)
        .glass(in: RoundedRectangle(cornerRadius: 25, style: .continuous), fallback: palette.raised, interactive: true)
        .overlay { RoundedRectangle(cornerRadius: 25, style: .continuous).strokeBorder(palette.muted.opacity(0.28), lineWidth: 1) }
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}