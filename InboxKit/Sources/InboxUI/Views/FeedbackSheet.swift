import SwiftUI

/// Feedback beside New message: a smaller round glass button of the same family. Its glyph grows
/// with the text size; the button is never under 44 points, nor over 56 (at the largest sizes the
/// Ask field beside it needs the room).
struct FeedbackButton: View {
    let action: () -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 44
    @ScaledMetric(relativeTo: .body) private var glyph: CGFloat = 17

    var body: some View {
        Button(action: action) {
            Image(systemName: "exclamationmark.bubble")
                .font(.system(size: min(glyph, 23), weight: .medium))
                .foregroundStyle(FabSurface.usesGlass || palette.isDark ? palette.ink : palette.page)
                .frame(width: min(max(44, side), 56), height: min(max(44, side), 56))
                .modifier(FabSurface())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 7)
        .accessibilityLabel(Words.feedbackButton)
        .accessibilityIdentifier("feedback-button")
    }
}

/// What the Feedback sheet opens with: empty from the button, or an Ask exchange's words.
public struct FeedbackComposer: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    /// The Ask exchange the words quote (not sent again among the recent asks).
    public var about: UUID?

    public init(id: UUID = UUID(), text: String = "", about: UUID? = nil) {
        self.id = id
        self.text = text
        self.about = about
    }
}

/// "Feedback": what should change or what went wrong, sent to OpenCode on the Mac, where the owner
/// reads the plan it makes and approves the work. With the switch on (the default) this screen
/// and the recent asks go too. While it's being sent the sheet stays (Cancel and the swipe are
/// off); if it can't go, why shows at the top with Try again, and the words stay. Cancelled, the
/// words are kept for next time.
struct FeedbackSheet: View {
    let model: AskModel
    let start: FeedbackComposer
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var includeContext = true
    @State private var sending = false
    @State private var sent = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    private var ready: Bool { AskLimit.prepared(text) != nil && !sending }

    var body: some View {
        VStack(spacing: 0) {
            band
                .accessibilitySortPriority(1)
            Hairline()
            if let problem {
                problemLine(problem)
                    .accessibilitySortPriority(4)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField(Words.feedbackPlaceholder, text: $text,
                              prompt: Text(Words.feedbackPlaceholder).foregroundStyle(palette.muted), axis: .vertical)
                        .inboxFont(.body)
                        .lineLimit(5...12)
                        .focused($focused)
                        .disabled(sending)
                        .padding(14)
                        .background(palette.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityIdentifier("feedback-text")
                        .accessibilitySortPriority(3)
                    if AskLimit.over(text) > 0 {
                        Text(Words.askTooLong(AskLimit.over(text)))
                            .inboxFont(.meta)
                            .foregroundStyle(palette.danger)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $includeContext) {
                            Text(Words.feedbackInclude).inboxFont(.row)
                        }
                        .tint(palette.accent)
                        .disabled(sending)
                        .accessibilityIdentifier("feedback-include")
                        Text(includeContext ? Words.feedbackIncludeOn : Words.feedbackIncludeOff)
                            .inboxFont(.meta)
                            .foregroundStyle(includeContext ? palette.muted : palette.faint)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("feedback-include-note")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(2)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.page)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // Not away while it's going: it would still go, and then say so to no one.
        .interactiveDismissDisabled(sending)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("feedback-sheet")
        .onAppear {
            text = start.text
            focused = true
        }
        .onDisappear {
            // Cancelled (or swiped away): the words wait for next time.
            if !sent { model.feedbackDraft = text }
        }
    }

    private func problemLine(_ why: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(palette.danger)
                .accessibilityHidden(true)
            Text(why)
                .inboxFont(.row)
                .foregroundStyle(palette.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("feedback-problem")
            Button(action: send) {
                Text(Words.tryAgain)
                    .inboxFont(.row, weight: 600)
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .accessibilityIdentifier("feedback-try-again")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(palette.danger.opacity(0.08))
        .accessibilityElement(children: .contain)
    }

    /// Cancel, the title, Send: as the composer's band.
    private var band: some View {
        HStack(spacing: 0) {
            Button {
                dismiss()
            } label: {
                Text(Words.cancel)
                    .inboxFont(.row)
                    .foregroundStyle(sending ? palette.faint : palette.ink)
                    .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(sending)
            .accessibilityIdentifier("feedback-cancel")
            Text(Words.feedback)
                .inboxFont(.bandTitle, weight: 600)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Button(action: send) {
                Group {
                    if sending {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(Words.feedbackSendingShort)
                    } else {
                        Text(Words.send)
                            .inboxFont(.row, weight: 600)
                            .foregroundStyle(ready ? palette.accent : palette.faint)
                    }
                }
                .frame(minWidth: 64, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!ready)
            .accessibilityLabel(sending ? Words.feedbackSendingShort : Words.send)
            .accessibilityIdentifier("feedback-send")
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    private func send() {
        guard ready else { return }
        sending = true
        problem = nil
        let words = text, include = includeContext, about = start.about
        Task {
            let why = await model.sendFeedback(words, includeContext: include, about: about)
            sending = false
            if let why {
                problem = Words.feedbackFailed(why)
                AccessibilityNotification.Announcement(Words.feedbackFailed(why)).post()
            } else {
                sent = true
                dismiss()
            }
        }
    }
}