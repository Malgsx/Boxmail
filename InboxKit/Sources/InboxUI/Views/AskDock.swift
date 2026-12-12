import SwiftUI

/// The Ask field: one line to type (or dictate, with the keyboard's microphone) a request for
/// the Mac, a send button once there's text, and room at the trailing edge for a small control
/// (the history). Shared by the bar under the list and the Ask window.
struct AskField: View {
    let model: AskModel
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var fieldID = "ask-field"
    var sendID = "ask-send"
    /// Inside the trailing edge while there's no text (the history).
    var trailing: AnyView? = nil
    /// What VoiceOver adds about the field (while selecting: it asks about the selection).
    var hint: String? = nil
    let send: () -> Void
    @Environment(\.palette) private var palette

    private var ready: Bool { AskLimit.prepared(text) != nil }
    private var over: Int { AskLimit.over(text) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(Words.askPlaceholder, text: $text,
                      prompt: Text(Words.askPlaceholder).foregroundStyle(palette.muted), axis: .vertical)
                .inboxFont(.row)
                .lineLimit(1...5)
                .focused(focused)
                .padding(.leading, 18)
                .padding(.trailing, text.isEmpty && trailing == nil ? 18 : 0)
                .padding(.vertical, 14)
                .accessibilityIdentifier(fieldID)
                .accessibilityHint(model.isRunning ? "Send to queue after the current request." : (hint ?? ""))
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
                .accessibilityIdentifier(sendID)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            } else if let trailing {
                trailing.padding(.trailing, 6)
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
    }
}

/// A 44-point glyph button for the Ask field's edges.
struct AskFieldGlyph<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 40, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Ask bar under the list: the field with New message beside it (stepping aside while the
/// field is written in), and above it the latest exchange as a card, or minimized.
struct AskDock: View {
    @Bindable var model: AskModel
    /// Whether the field is being written in, shared with the list (a tap outside puts the
    /// keyboard away).
    @Binding var editing: Bool
    /// Under the selection's actions: no New message beside the field, and no fade reaching up
    /// over the actions.
    var selecting = false
    /// New message (the list's button, here instead of floating over the rows).
    let newMessage: () -> Void
    /// Feedback, beside New message, when it can be sent.
    var feedback: (() -> Void)? = nil
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            if model.showsCard {
                AskCard(model: model)
                    .padding(.horizontal, 16)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else if model.showsMinimized {
                AskPill(model: model)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
            if !model.queue.isEmpty {
                Button { model.openThread() } label: {
                    Label("\(model.queue.count) queued", systemImage: "clock")
                        .inboxFont(.small, weight: 500)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("ask-queue")
            }
            HStack(alignment: .bottom, spacing: 10) {
                AskField(model: model, text: $model.draft, focused: $focused, trailing: trailing,
                         hint: selecting ? Words.askAboutSelected : nil, send: send)
                if !focused && !selecting {
                    HStack(alignment: .bottom, spacing: 8) {
                        if let feedback, model.feedbackEnabled {
                            FeedbackButton(action: feedback)
                        }
                        NewMessageButton(action: newMessage)
                            .padding(.trailing, -4)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, focused || selecting ? 16 : 0)
        }
        .padding(.top, selecting ? 0 : 6)
        .padding(.bottom, 4)
        // The rows end under the dock as they do under the selection toolbar and the notice:
        // the page's colour down to the screen's foot, faded in over the last row, so nothing
        // reads through the glass or shows beside the home indicator.
        .background(alignment: .top) {
            VStack(spacing: 0) {
                LinearGradient(colors: [palette.page.opacity(0), palette.page], startPoint: .top, endPoint: .bottom)
                    .frame(height: selecting ? 0 : 24)
                palette.page
            }
            .padding(.top, selecting ? 0 : -24)
            .ignoresSafeArea(edges: .bottom)
            .accessibilityHidden(true)
        }
        .animation(Motion.fade(reduceMotion), value: focused)
        .animation(Motion.rows(reduceMotion), value: selecting)
        .animation(Motion.place(reduceMotion), value: model.phase)
        .animation(Motion.place(reduceMotion), value: model.card)
        .animation(Motion.fade(reduceMotion), value: model.draft.isEmpty)
        .onChange(of: model.returned) { _, back in
            if !model.showingThread, back != nil, let words = model.takeReturned(), model.draft.isEmpty { model.draft = words }
        }
        .onChange(of: focused) { _, now in editing = now }
        .onChange(of: editing) { _, now in if !now { focused = false } }
    }

    /// The history, when there is some and nothing else shows it.
    private var trailing: AnyView? {
        guard !model.showsCard, !model.showsMinimized, !model.history.isEmpty else { return nil }
        return AnyView(
            AskFieldGlyph(action: model.openThread) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 17))
                    .foregroundStyle(palette.muted)
            }
            .accessibilityLabel(Words.askOpenHistory)
            .accessibilityIdentifier("ask-history")
        )
    }

    private func send() {
        let typed = model.draft
        guard AskLimit.prepared(typed) != nil else { return }
        model.draft = ""
        focused = false
        Task { await model.submit(typed) }
    }
}

/// The latest exchange over the list: what was asked, a working line, then the answer or why it
/// didn't happen. A tap opens the Ask window; the chevron (or a swipe down) minimizes it; the ×
/// puts it away (the history stays).
struct AskCard: View {
    let model: AskModel
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(model.request?.text ?? "")
                    .inboxFont(.meta)
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("You asked: \(model.request?.text ?? "")")
                    .accessibilityIdentifier("ask-request")
                cardButton("chevron.down", label: Words.askMinimize, id: "ask-minimize", action: model.minimize)
                cardButton("xmark", label: Words.askDismiss, id: "ask-dismiss", action: model.dismiss)
                    .padding(.trailing, -10)
            }
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                outcome.frame(maxWidth: .infinity, alignment: .leading)
                // It opens: the whole card does, this says so.
                Button(action: model.openThread) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.faint)
                        .frame(width: 32, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -8)
                .accessibilityLabel(Words.askOpenHistory)
                .accessibilityIdentifier("ask-open")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(NoticeSurface())
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .offset(y: max(0, drag))
        .onTapGesture { model.openThread() }
        // A swipe down minimizes. The card isn't in the list's scroll view, so it doesn't fight it.
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height > 40 || value.predictedEndTranslation.height > 120 { model.minimize() }
                    withAnimation(Motion.place(reduceMotion)) { drag = 0 }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask-card")
        .accessibilityAction(named: Words.askOpenHistory) { model.openThread() }
        .accessibilityAction(named: Words.askMinimize) { model.minimize() }
        .onChange(of: model.phase) { _, phase in
            switch phase {
            case .answered(_, let said), .failed(_, let said):
                AccessibilityNotification.Announcement(said).post()
            default: break
            }
        }
    }

    private func cardButton(_ glyph: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: glyph)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.faint)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -10)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var outcome: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .sending, .waiting:
            AskWorkingLine(words: Words.askWaiting)
        case .working:
            AskWorkingLine(words: Words.askWorking)
        case .answered(_, let said):
            // The first lines; the window has it whole, to select and copy.
            Text(said)
                .inboxFont(.row)
                .foregroundStyle(palette.ink)
                .lineLimit(4)
                .accessibilityIdentifier("ask-answer")
        case .failed(_, let said):
            Text(said)
                .inboxFont(.row)
                .foregroundStyle(palette.danger)
                .lineLimit(4)
                .accessibilityIdentifier("ask-failure")
        }
    }
}

/// "Waiting for your Mac" / "Working", with a quiet spinner (a still glyph with Reduce Motion).
struct AskWorkingLine: View {
    let words: String
    var id = "ask-status"
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
        .accessibilityIdentifier(id)
    }
}