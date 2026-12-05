import SwiftUI

/// One message of a conversation shown as a thread: a bubble on the right for the person's own,
/// on the left for anyone else's, who and when in small type, files under it. A long press
/// offers the message in full.
struct ThreadBubble: View {
    let message: Message
    let clock: MailClock
    /// The sender's name over the bubble (left out when the one before was theirs too).
    let showsName: Bool
    let showFull: () -> Void
    var openLink: (URL) -> Void = { _ in }
    var subject: String? = nil
    var onHandOffLink: (@MainActor (LinkHandoffRequest) async -> Void)? = nil
    @AppStorage(LinkPreviews.key) private var previews = LinkPreviews.defaultValue
    @Environment(\.palette) private var palette

    var body: some View {
        let mine = message.isMe
        let rawText: String = {
            if case .text(let t) = message.body { return t }
            return ""
        }()
        let parsed = ThreadStyle.parts(rawText)
        let ownText: String = {
            if !parsed.body.isEmpty { return ThreadStyle.tidy(parsed.body) }
            if let sig = parsed.signature { return ThreadStyle.tidy(sig) }
            return rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : ThreadStyle.onlyQuote
        }()
        let wholeTrimmed = rawText.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCuts = parsed.body.isEmpty ? (parsed.signature == nil && !wholeTrimmed.isEmpty) : (parsed.body != wholeTrimmed)
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            if showsName && !mine {
                Text(message.displayName)
                    .inboxFont(.meta, weight: 500)
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 12)
            }
            Text(ThreadStyle.display(ownText))
                .inboxFont(.body)
                .foregroundStyle(mine ? palette.onAccent : palette.ink)
                .tint(mine ? palette.onAccent : palette.accent)
                // A link in the words goes the way a card's does (mail addresses write here).
                .environment(\.openURL, OpenURLAction { url in openLink(url); return .handled })
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .bubbleSurface(mine: mine, palette: palette)
                .contextMenu {
                    Button(action: showFull) { Label("Show full message", systemImage: "doc.plaintext") }
                }
            if hasCuts {
                // The signature or the quoted reply was left out: the whole message is a tap away.
                Button(action: showFull) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.faint)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 44, minHeight: 28)
                        .background(palette.fill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show full message")
            }
            if previews, case .text(let whole) = message.body {
                ForEach(LinkPreviews.links(in: whole), id: \.self) { url in
                    // The person's own "Link previews" switch (on by default) governs both: off, no cards.
                    LinkCard(url: url, open: { openLink(url) }, allowsAutoFetch: true, handOff: onHandOffLink.map { send in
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
            Text(clock.listDate(message.date))
                .inboxFont(.meta, tabular: true)
                .foregroundStyle(palette.faint)
                .padding(.horizontal, 12)
        }
        .bubbleRow(mine: mine)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mine ? "Me" : message.displayName), \(clock.fullDate(message.date)): \(ownText)")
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
