import SwiftUI

/// The Ask window: every exchange kept on this iPhone as a conversation, the person's requests on
/// their side and the Mac's answers on the other, oldest at the top, in the mail thread's bubbles.
/// A request still with the Mac shows its status as the pending reply, and the answer rises in
/// over it. The Ask field at the foot sends another; Clear forgets them all.
struct AskThreadSheet: View {
    let model: AskModel
    let clock: MailClock
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var confirmingClear = false
    @FocusState private var focused: Bool

    private var hasFinished: Bool { model.history.contains { $0.outcome != nil } }
    /// The newest finished request: "Send as feedback" shows under it (the others have it in
    /// their long-press menu).
    private var lastFinishedAsk: UUID? { model.history.last { $0.kind == .ask && $0.outcome != nil }?.id }

    var body: some View {
        VStack(spacing: 0) {
            band
            Hairline()
            thread
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AskField(model: model, text: $text, focused: $focused, fieldID: "ask-thread-field", sendID: "ask-thread-send", send: send)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .background(palette.page.ignoresSafeArea(edges: .bottom))
                .onChange(of: model.returned) { _, back in
                    if model.showingThread, back != nil, let words = model.takeReturned(), text.isEmpty { text = words }
                }
        }
        .background(palette.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask-thread")
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .sheet(item: Binding(get: { model.showingThread ? model.feedbackComposer : nil },
                             set: { if $0 == nil { model.feedbackComposer = nil } })) { start in
            FeedbackSheet(model: model, start: start).inboxTheme()
        }
        .confirmationDialog(Words.askClearQuestion, isPresented: $confirmingClear, titleVisibility: .visible) {
            Button(Words.askClear, role: .destructive) { model.clear() }
                .accessibilityIdentifier("ask-thread-clear-confirm")
        }
    }

    /// Clear, the title, Done: as the composer's band.
    private var band: some View {
        HStack(spacing: 0) {
            Button {
                confirmingClear = true
            } label: {
                Text(Words.askClear)
                    .inboxFont(.row)
                    .foregroundStyle(hasFinished ? palette.ink : palette.faint)
                    .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasFinished)
            .accessibilityIdentifier("ask-thread-clear")
            Text(Words.askThreadTitle)
                .inboxFont(.bandTitle, weight: 600)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Button {
                model.closeThread()
            } label: {
                Text(Words.done)
                    .inboxFont(.row, weight: 600)
                    .foregroundStyle(palette.ink)
                    .frame(minWidth: 64, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ask-thread-done")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    if model.history.isEmpty {
                        Text(Words.askThreadEmpty)
                            .inboxFont(.row)
                            .foregroundStyle(palette.muted)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                            .padding(.top, 60)
                    }
                    ForEach(model.history) { exchange in
                        AskExchangeView(exchange: exchange, pending: model.pendingStatus(of: exchange), clock: clock,
                                        sendAsFeedback: model.feedbackEnabled && exchange.kind == .ask && exchange.outcome != nil
                                            ? { model.composeFeedback(AskModel.feedbackDraft(for: exchange), about: exchange.id) } : nil,
                                        showsFeedbackLink: exchange.id == lastFinishedAsk)
                            .id(exchange.id)
                    }
                    ForEach(model.queue) { item in
                        HStack {
                            Spacer(minLength: 28)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(item.text).inboxFont(.row)
                                Text("Queued").inboxFont(.small).foregroundStyle(palette.muted)
                            }
                            Button { model.cancelQueued(item.id) } label: {
                                Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Remove from queue: \(item.text)")
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 16)
                .animation(Motion.place(reduceMotion), value: model.history)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // A tap on the conversation puts the keyboard away (selecting text still works: that's
            // a long press).
            .simultaneousGesture(TapGesture().onEnded { focused = false })
            .onChange(of: model.queue) { _, _ in
                withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: model.history) { _, _ in
                withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: focused) { _, now in
                if now { withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
    }

    private func send() {
        let typed = text
        guard AskLimit.prepared(typed) != nil else { return }
        text = ""
        Task { await model.submit(typed, fromThread: true) }
    }
}

/// One exchange: the request as the person's bubble, the Mac's reply (or its status, while it
/// works) as the other side's.
struct AskExchangeView: View {
    let exchange: AskExchange
    /// "Waiting for your Mac" / "Working" while there's no outcome yet.
    let pending: String?
    let clock: MailClock
    /// "Send as feedback" on this exchange (nil: not offered).
    var sendAsFeedback: (() -> Void)? = nil
    /// The link shows under the reply, not only in the long-press menu.
    var showsFeedbackLink = false
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isFeedback: Bool { exchange.kind == .feedback }

    var body: some View {
        VStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 3) {
                if isFeedback {
                    Label(Words.feedbackLabel, systemImage: "exclamationmark.bubble")
                        .inboxFont(.meta, weight: 500)
                        .foregroundStyle(palette.faint)
                        .padding(.horizontal, 12)
                        .accessibilityHidden(true)
                }
                Text(exchange.request)
                    .inboxFont(.body)
                    .foregroundStyle(palette.onAccent)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .bubbleSurface(mine: true, palette: palette)
                    .accessibilityLabel(isFeedback ? "\(Words.feedbackLabel): \(exchange.request)" : "You asked: \(exchange.request)")
                    .accessibilityIdentifier(isFeedback ? "ask-bubble-feedback" : "ask-bubble-request")
                    .contextMenu {
                        if let sendAsFeedback {
                            Button(action: sendAsFeedback) { Label(Words.feedbackAction, systemImage: "exclamationmark.bubble") }
                        }
                    }
                Text(clock.listDate(exchange.asked))
                    .inboxFont(.meta, tabular: true)
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 12)
            }
            .bubbleRow(mine: true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 0) {
                    Text(Words.askMacName)
                        .inboxFont(.meta, weight: 500)
                        .foregroundStyle(palette.faint)
                        .padding(.horizontal, 12)
                        .accessibilityHidden(true)
                    if let sendAsFeedback, !showsFeedbackLink {
                        // Older exchanges: a quiet glyph beside "Your Mac" (44 points to tap, without
                        // making the row taller).
                        Button(action: sendAsFeedback) {
                            Image(systemName: "exclamationmark.bubble")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.faint)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, -14)
                        .accessibilityLabel(Words.feedbackAction)
                        .accessibilityIdentifier("ask-send-as-feedback-older")
                    }
                }
                reply
                    .fixedSize(horizontal: false, vertical: true)
                    .bubbleSurface(mine: false, palette: palette)
                    .contextMenu {
                        if let sendAsFeedback {
                            Button(action: sendAsFeedback) { Label(Words.feedbackAction, systemImage: "exclamationmark.bubble") }
                        }
                    }
                if let sendAsFeedback, showsFeedbackLink {
                    // Also in reach without a long press (and for VoiceOver and UI tests).
                    Button(action: sendAsFeedback) {
                        Text(Words.feedbackAction)
                            .inboxFont(.meta, weight: 500)
                            .foregroundStyle(palette.muted)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ask-send-as-feedback")
                }
            }
            .bubbleRow(mine: false)
        }
    }

    /// The pending line, then (rising in over it) the answer or why it didn't happen.
    @ViewBuilder private var reply: some View {
        Group {
            switch exchange.outcome {
            case nil:
                AskWorkingLine(words: pending ?? Words.askWaiting, id: "ask-bubble-pending")
            case .answered(let said)? where isFeedback:
                VStack(alignment: .leading, spacing: 4) {
                    Label(Words.feedbackSent, systemImage: "checkmark.circle.fill")
                        .inboxFont(.row, weight: 600)
                        .foregroundStyle(palette.ink)
                    Text(said)
                        .inboxFont(.body)
                        .foregroundStyle(palette.muted)
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(Words.feedbackSent). \(said)")
                .accessibilityIdentifier("ask-bubble-feedback-sent")
            case .answered(let said)?:
                Text(said)
                    .inboxFont(.body)
                    .foregroundStyle(palette.ink)
                    .textSelection(.enabled)
                    .accessibilityLabel("\(Words.askMacName): \(said)")
                    .accessibilityIdentifier("ask-bubble-answer")
            case .failed(let said)?:
                Text(said)
                    .inboxFont(.body)
                    .foregroundStyle(palette.danger)
                    .textSelection(.enabled)
                    .accessibilityLabel("\(Words.askMacName): \(said)")
                    .accessibilityIdentifier("ask-bubble-failure")
            }
        }
        .id(exchange.outcome == nil ? "pending" : "outcome")
        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
    }
}