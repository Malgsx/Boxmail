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
    @Environment(\.palette) private var palette

    private var text: String {
        if case .text(let t) = message.body { return ThreadStyle.own(t) }
        return ""
    }

    var body: some View {
        let mine = message.isMe
        VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            if showsName && !mine {
                Text(message.displayName)
                    .inboxFont(.meta, weight: 500)
                    .foregroundStyle(palette.faint)
                    .padding(.horizontal, 12)
            }
            Text(text)
                .inboxFont(.body)
                .foregroundStyle(mine ? Color.white : palette.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(mine ? palette.accent : palette.fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contextMenu {
                    Button(action: showFull) { Label("Show full message", systemImage: "doc.plaintext") }
                }
            ForEach(message.attachments) { file in
                AttachmentRow(file: file).frame(maxWidth: 300)
            }
            Text(clock.listDate(message.date))
                .inboxFont(.meta, tabular: true)
                .foregroundStyle(palette.faint)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: 560, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 44)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mine ? "Me" : message.displayName), \(clock.fullDate(message.date)): \(text)")
    }
}
