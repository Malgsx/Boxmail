import SwiftUI

/// The latest exchange minimized to a slim pill above the field. It keeps saying it's working
/// while the Mac has the request, shows that the answer came (a dot and its first words), and
/// brings the card back at a tap.
enum AskMinimizedState: Equatable {
    case working(String)
    case answered(String)
    case failed(String)

    @MainActor init?(_ model: AskModel) {
        switch model.phase {
        case .idle: return nil
        case .sending, .waiting: self = .working(Words.askWaiting)
        case .working: self = .working(Words.askWorking)
        case .answered(_, let said): self = .answered(said)
        case .failed(_, let said): self = .failed(said)
        }
    }

    var words: String {
        switch self {
        case .working(let w), .answered(let w), .failed(let w): w
        }
    }

    var isWorking: Bool { if case .working = self { true } else { false } }

    /// What VoiceOver reads for the minimized answer.
    var spoken: String {
        switch self {
        case .working(let w): "\(Words.askThreadTitle): \(w)"
        case .answered(let w): "\(Words.askAnswerArrived): \(w)"
        case .failed(let w): "\(Words.askThreadTitle): \(w)"
        }
    }
}

/// The small accent dot that says an answer came while no one was looking.
struct AskUnseenDot: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Circle()
            .fill(palette.accent)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(palette.page, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

/// A slim glass pill above the field: a status glyph and the first words of the answer.
struct AskPill: View {
    let model: AskModel
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let state = AskMinimizedState(model) {
            Button(action: model.expand) {
                HStack(spacing: 8) {
                    glyph(state)
                    Text(state.words.replacingOccurrences(of: "\n", with: " "))
                        .inboxFont(.small, weight: state.isWorking ? 400 : 500)
                        .foregroundStyle(stateColor(state))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        // The words change in place, without the old and new crossfading.
                        .transaction { $0.animation = nil }
                    if model.unseen { AskUnseenDot() }
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.faint)
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
                .frame(minHeight: 38)
                .frame(maxWidth: 320, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .glass(in: Capsule(), fallback: palette.raised, interactive: true)
                .overlay(Capsule().strokeBorder(palette.muted.opacity(0.28), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.height < -20 { model.expand() } })
            .accessibilityLabel(state.spoken)
            .accessibilityHint(Words.askShowCard)
            .accessibilityIdentifier("ask-minimized")
        }
    }

    @ViewBuilder private func glyph(_ state: AskMinimizedState) -> some View {
        switch state {
        case .working:
            if reduceMotion {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.faint)
            } else {
                ProgressView().controlSize(.mini).tint(palette.faint)
            }
        case .answered:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(palette.accent)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 15)).foregroundStyle(palette.danger)
        }
    }

    private func stateColor(_ state: AskMinimizedState) -> Color {
        switch state {
        case .working: palette.muted
        case .answered: palette.ink
        case .failed: palette.danger
        }
    }
}
