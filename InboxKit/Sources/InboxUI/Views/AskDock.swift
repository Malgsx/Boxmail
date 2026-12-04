import SwiftUI

/// The ask box under the list: one line to type (or dictate, with the keyboard's microphone) a
/// request for the Mac, and a card above it with the request, a quiet working line, then the
/// answer. New message sits beside the line, and steps aside while the line is being written in.
struct AskDock: View {
    let model: AskModel
    /// New message (the list's button, here instead of floating over the rows).
    let newMessage: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @FocusState private var focused: Bool

    private var ready: Bool { AskLimit.prepared(text) != nil && !model.isRunning }
    private var over: Int { AskLimit.over(text) }

    var body: some View {
        VStack(spacing: 8) {
            if model.phase != .idle {
                AskCard(model: model)
                    .padding(.horizontal, 16)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            HStack(alignment: .bottom, spacing: 10) {
                field
                if !focused {
                    NewMessageButton(action: newMessage)
                        .padding(.trailing, -4)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, focused ? 16 : 0)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
        // The rows end under the dock as they do under the selection toolbar and the notice:
        // the page's colour down to the screen's foot, faded in over the last row, so nothing
        // reads through the glass or shows beside the home indicator.
        .background(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [palette.page.opacity(0), palette.page], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24)
                palette.page
            }
            .padding(.top, -24)
            .ignoresSafeArea(edges: .bottom)
            .accessibilityHidden(true)
        }
        .animation(Motion.fade(reduceMotion), value: focused)
        .animation(Motion.place(reduceMotion), value: model.phase)
        .animation(Motion.fade(reduceMotion), value: text.isEmpty)
        .onChange(of: model.returned) { _, back in
            if back != nil, let words = model.takeReturned(), text.isEmpty { text = words }
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(Words.askPlaceholder, text: $text,
                      prompt: Text(Words.askPlaceholder).foregroundStyle(palette.muted), axis: .vertical)
                .inboxFont(.row)
                .lineLimit(1...5)
                .focused($focused)
                .padding(.leading, 18)
                .padding(.trailing, text.isEmpty ? 18 : 0)
                .padding(.vertical, 14)
                .disabled(model.isRunning)
                .accessibilityIdentifier("ask-field")
                .accessibilityHint(model.isRunning ? Words.askWaiting : "")
            if !text.isEmpty {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(ready ? palette.accent : palette.faint.opacity(0.5))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .padding(.trailing, 3)
                .accessibilityLabel(over > 0 ? "\(Words.send), \(Words.askTooLong(over))" : Words.send)
                .accessibilityIdentifier("ask-send")
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .overlay(alignment: .topTrailing) {
            if over > 0 {
                Text(Words.askTooLong(over))
                    .inboxFont(.meta)
                    .foregroundStyle(palette.danger)
                    .padding(.trailing, 18)
                    .offset(y: -20)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 50)
        .glass(in: RoundedRectangle(cornerRadius: 25, style: .continuous), fallback: palette.raised, interactive: true)
        // An edge and a soft lift, so the glass reads on a pale page.
        .overlay { RoundedRectangle(cornerRadius: 25, style: .continuous).strokeBorder(palette.muted.opacity(0.28), lineWidth: 1) }
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .opacity(model.isRunning ? 0.55 : 1)
    }

    private func send() {
        let typed = text
        guard ready else { return }
        text = ""
        focused = false
        Task { await model.submit(typed) }
    }
}

/// The request and what became of it: who asked what, a working line, then the answer (which
/// can be selected and copied) or why it didn't happen.
struct AskCard: View {
    let model: AskModel
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var answerHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.request?.text ?? "")
                    .inboxFont(.meta)
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("You asked: \(model.request?.text ?? "")")
                    .accessibilityIdentifier("ask-request")
                Button(action: model.dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.faint)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .padding(.vertical, -10)
                .padding(.trailing, -10)
                .accessibilityLabel(Words.askDismiss)
                .accessibilityIdentifier("ask-dismiss")
            }
            outcome
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(NoticeSurface())
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask-card")
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .answered(_, let said), .failed(_, let said):
                AccessibilityNotification.Announcement(said).post()
            default: break
            }
        }
    }

    @ViewBuilder private var outcome: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .sending, .waiting:
            working(Words.askWaiting)
        case .working:
            working(Words.askWorking)
        case .answered(_, let said):
            // A long answer scrolls inside the card rather than pushing the list away.
            ScrollView {
                Text(said)
                    .inboxFont(.row)
                    .foregroundStyle(palette.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: AnswerHeight.self, value: g.size.height)
                    })
                    .accessibilityIdentifier("ask-answer")
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(answerHeight, 20), 180))
            .onPreferenceChange(AnswerHeight.self) { answerHeight = $0 }
        case .failed(_, let said):
            Text(said)
                .inboxFont(.row)
                .foregroundStyle(palette.danger)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("ask-failure")
        }
    }

    private func working(_ words: String) -> some View {
        HStack(spacing: 8) {
            if reduceMotion {
                Image(systemName: "ellipsis").foregroundStyle(palette.faint)
            } else {
                ProgressView().controlSize(.small).tint(palette.faint)
            }
            Text(words)
                .inboxFont(.row)
                .foregroundStyle(palette.muted)
                // "Waiting" becomes "Working" in place, without the two crossfading over each other.
                .transaction { $0.animation = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ask-status")
    }
}
private struct AnswerHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
