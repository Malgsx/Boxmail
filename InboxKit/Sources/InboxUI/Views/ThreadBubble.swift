import SwiftUI

/// One message of a conversation shown as a thread: a bubble on the right for the person's own,
/// on the left for anyone else's, who and when in small type, files under it. Every message is
/// a bubble: a long one shows its start, one whose text is still coming shows quiet bars, one
/// that couldn't load says why with Try again. "···" (or a long press) offers the message in full.
struct ThreadBubble: View {
    let message: Message
    let clock: MailClock
    /// The sender's name over the bubble (left out when the one before was theirs too).
    let showsName: Bool
    /// The time under the bubble (left out when the next one is theirs too, moments later).
    var showsTime: Bool = true
    /// Expanded in place ("Show full message"): keeps the exact same chat-bubble format.
    var expanded: Bool = false
    let showFull: () -> Void
    var showLess: () -> Void = {}
    /// Optional escape hatch in the context menu for messages with rich HTML.
    var showOriginalHTML: (() -> Void)? = nil
    /// A link in the words tapped: its address, and its words when they aren't the address.
    var openLink: (URL, String?) -> Void = { _, _ in }
    var subject: String? = nil
    var onHandOffLink: (@MainActor (LinkHandoffRequest) async -> Void)? = nil
    var retry: () -> Void = {}
    @AppStorage(LinkPreviews.key) private var previews = LinkPreviews.defaultValue
    @Environment(\.palette) private var palette

    var body: some View {
        let mine = message.isMe
        let rawText: String? = {
            if case .text(let t) = message.body { return t }
            return nil
        }()
        let bubble: ThreadStyle.Bubble? = rawText.map { ThreadStyle.bubble($0) }
        let displayText: String? = {
            guard let rawText else { return nil }
            if expanded { return ThreadStyle.full(rawText) }
            return bubble?.text
        }()
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            if showsName && !mine {
                Text(message.displayName)
                    .inboxFont(.meta, weight: 500)
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 12)
            }
            switch message.body {
            case .text:
                if let displayText { words(displayText, mine: mine) }
            case .loading(let expected):
                BubbleBars(count: min(3, ConversationRules.loadingBars(expected)), mine: mine)
                    .bubbleSurface(mine: mine, palette: palette)
                    .accessibilityIdentifier("bubble-loading")
            case .failed(let reason):
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(Words.couldntLoadMessage) \(reason)")
                        .inboxFont(.body)
                        .foregroundStyle(mine ? palette.onAccent : palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(Words.tryAgain, action: retry)
                        .buttonStyle(ChipButtonStyle())
                }
                .bubbleSurface(mine: mine, palette: palette)
                .accessibilityIdentifier("bubble-failed")
            }
            if expanded {
                Button(action: showLess) {
                    Label(ThreadStyle.showLess, systemImage: "chevron.up")
                        .inboxFont(.meta, weight: 500)
                        .foregroundStyle(palette.faint)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .background(palette.fill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ThreadStyle.showLess)
                .accessibilityIdentifier("bubble-show-less")
            } else if let bubble, bubble.hasCuts {
                // A signature, a quoted reply, a footer or the rest of a long message was left
                // out: the whole message expands in place in the same bubble.
                Button(action: showFull) {
                    Group {
                        if bubble.excerpted {
                            Text(ThreadStyle.showFull)
                                .inboxFont(.meta, weight: 500)
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 44, minHeight: 28)
                    .background(palette.fill, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ThreadStyle.showFull)
                .accessibilityIdentifier("bubble-show-full")
            }
            if previews, let bubble {
                ForEach(bubble.links, id: \.self) { url in
                    // The person's own "Link previews" switch (on by default) governs both: off, no cards.
                    LinkCard(url: url, open: { openLink(url, nil) }, allowsAutoFetch: true, handOff: onHandOffLink.map { send in
                        let action: @MainActor (String?) async -> Void = { title in
                            await send(LinkHandoffRequest(url: url, title: title, from: message.fromAddress, subject: subject))
                        }
                        return action
                    })
                }
            }
            ForEach(message.attachments) { file in
                AttachmentRow(file: file).frame(maxWidth: 300)
            }
            if showsTime {
                Text(clock.listDate(message.date))
                    .inboxFont(.meta, tabular: true)
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 12)
            }
        }
        .bubbleRow(mine: mine)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mine ? "Me" : message.displayName), \(clock.fullDate(message.date)): \(spoken(bubble))")
    }

    private func words(_ text: String, mine: Bool) -> some View {
        Text(ThreadStyle.display(text))
            .inboxFont(.body)
            .foregroundStyle(mine ? palette.onAccent : palette.ink)
            .tint(mine ? palette.onAccent : palette.accent)
            // A link in the words goes the way a card's does (mail addresses write here); one
            // whose words hide its address shows where it goes first.
            .environment(\.openURL, OpenURLAction { url in
                openLink(url, ThreadStyle.words(for: url, in: text))
                return .handled
            })
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .bubbleSurface(mine: mine, palette: palette)
            .contextMenu {
                if expanded {
                    Button(action: showLess) { Label(ThreadStyle.showLess, systemImage: "chevron.up") }
                } else {
                    Button(action: showFull) { Label(ThreadStyle.showFull, systemImage: "doc.plaintext") }
                }
                if let showOriginalHTML {
                    Button(action: showOriginalHTML) { Label("Original formatting", systemImage: "doc.richtext") }
                }
            }
    }

    private func spoken(_ bubble: ThreadStyle.Bubble?) -> String {
        if let bubble { return bubble.visible }
        if case .failed(let reason) = message.body { return "\(Words.couldntLoadMessage) \(reason)" }
        return "Loading message"
    }
}

/// Quiet bars in a bubble while a message's text comes: they breathe, slowly, unless Reduce
/// Motion is on.
struct BubbleBars: View {
    let count: Int
    let mine: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var bar: CGFloat = 9
    @State private var dim = false

    private static let widths: [CGFloat] = [188, 164, 104]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<max(1, count), id: \.self) { i in
                RoundedRectangle(cornerRadius: bar / 2, style: .continuous)
                    .fill((mine ? palette.onAccent : palette.faint).opacity(mine ? 0.5 : 0.32))
                    .frame(width: count == 1 ? Self.widths[2] : Self.widths[i == count - 1 ? 2 : i % 2], height: bar)
                    .frame(height: line, alignment: .center)
            }
        }
        .opacity(dim ? 0.45 : 1)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading message")
    }
}

/// The thread's bubble, shared by the mail thread and the Ask window: the person's own on the
/// accent, everyone else's on the fill.
extension View {
    func bubbleSurface(mine: Bool, palette: Palette) -> some View {
        self
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(mine ? palette.accent : palette.fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// A bubble's line: to the right for the person's own, the left for others, never full width.
    func bubbleRow(mine: Bool) -> some View {
        self
            .frame(maxWidth: 560, alignment: mine ? .trailing : .leading)
            .padding(mine ? .leading : .trailing, 44)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}