import SwiftUI

/// The one notice (.notice): raised, a hairline edge, radius 13, 16 in from each side, the list
/// ending above it. Its countdown bar shows only beside Undo. VoiceOver reads it as it appears.
struct NoticeHost: View {
    let center: NoticeCenter
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let shown = center.current {
                NoticeView(shown: shown) { Task { await center.undoCurrent() } }
                    .id(shown.id)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .padding(.top, 8)
                    // The list ends above the notice: the page's own colour down to the screen's
                    // foot, so no row shows beside or under it (faded in over the last row).
                    .frame(maxWidth: .infinity)
                    .background(alignment: .top) {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [palette.page.opacity(0), palette.page], startPoint: .top, endPoint: .bottom)
                                .frame(height: 16)
                            palette.page
                        }
                        .padding(.top, -16)
                        .accessibilityHidden(true)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.place(reduceMotion), value: center.current?.id)
    }
}

/// The notice's surface: glass where the system has it, else raised with a hairline edge.
struct NoticeSurface: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                .shadow(color: palette.isDark ? .clear : palette.shadow.opacity(0.5), radius: 15, y: 12)
        }
    }
}

struct NoticeView: View {
    let shown: NoticeQueue.Shown
    let undo: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            words
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            if let action = shown.notice.undo {
                Button(action: undo) {
                    VStack(spacing: 3) {
                        Text(action.label).inboxFont(.row, weight: 600).foregroundStyle(palette.ink)
                        CountdownBar(shown: shown, reduceMotion: reduceMotion)
                    }
                    .padding(.horizontal, 6)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.label)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, shown.notice.undo != nil ? 10 : 16)
        .padding(.vertical, shown.notice.undo != nil ? 1 : 12)
        .frame(minHeight: 46)
        .modifier(NoticeSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(shown.notice.spoken)
        .onAppear {
            AccessibilityNotification.Announcement(shown.notice.spoken).post()
        }
    }

    /// What happened, the conversation a tone back in quotes, wrapping to two lines when there's
    /// nothing to undo.
    private var words: some View {
        let text = Text(shown.notice.text).foregroundStyle(palette.ink)
        let full = shown.notice.subject.map { text + Text(" “\($0)”").foregroundStyle(palette.muted) } ?? text
        return full
            .inboxFont(.row, weight: 500)
            .lineLimit(shown.notice.undo == nil ? 2 : 1)
    }
}

/// The 2 pt bar under Undo, emptying over the notice's time: one linear glide, or with Reduce
/// Motion the remaining fraction shown once a second without animating.
struct CountdownBar: View {
    let shown: NoticeQueue.Shown
    let reduceMotion: Bool
    @Environment(\.palette) private var palette
    @State private var fraction: CGFloat = 1

    var body: some View {
        if reduceMotion {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                bar(CGFloat(shown.remaining(at: context.date)))
            }
            .accessibilityHidden(true)
        } else {
            bar(fraction)
                .onAppear {
                    let now = Date()
                    fraction = CGFloat(shown.remaining(at: now))
                    let remaining = max(0, shown.endsAt.timeIntervalSince(now))
                    guard remaining > 0 else { fraction = 0; return }
                    withAnimation(.linear(duration: remaining)) { fraction = 0 }
                }
                .accessibilityHidden(true)
        }
    }

    private func bar(_ value: CGFloat) -> some View {
        Capsule()
            .fill(palette.faint)
            .frame(height: 2)
            .scaleEffect(x: max(0, min(1, value)), y: 1, anchor: .leading)
    }
}
