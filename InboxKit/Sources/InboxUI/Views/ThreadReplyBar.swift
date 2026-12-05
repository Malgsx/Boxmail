import SwiftUI

/// The reply line under a conversation shown as a thread, as Messages has one: write here and
/// send without leaving the conversation. The arrows open the full composer (To, Cc, files) and
/// forward.
struct ThreadReplyBar: View {
    let placeholder: String
    /// Sends what was typed; true when it went (the field clears), false to keep it.
    let send: (String) async -> Bool
    let openComposer: () -> Void
    let forward: () -> Void
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    private var ready: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(alignment: .bottom, spacing: 6) {
                BandButton(glyph: .reply, label: "Open the full reply", action: openComposer)
                    .foregroundStyle(palette.muted)
                HStack(alignment: .bottom, spacing: 6) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .inboxFont(.row)
                        .lineLimit(1...6)
                        .focused($focused)
                        .padding(.leading, 14)
                        .padding(.vertical, 10)
                        .accessibilityIdentifier("thread-reply-text")
                    Button {
                        // The words leave the field at once (their bubble is already in the
                        // thread); if they couldn't go, they come back.
                        let typed = text
                        text = ""
                        sending = true
                        Task {
                            if await send(typed) {
                                focused = false
                            } else if text.isEmpty {
                                text = typed
                            }
                            sending = false
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(ready ? palette.accent : palette.faint.opacity(0.5))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready)
                    .accessibilityLabel(Words.send)
                    .accessibilityIdentifier("thread-reply-send")
                }
                .background(palette.fill, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
                BandButton(glyph: .forward, label: Words.forward, action: forward)
                    .foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
        .background(palette.page)
    }
}
