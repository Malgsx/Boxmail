import SwiftUI

/// A list row: two lines under 520 pt (the mockup's .row). Unread is the dot and heavier type,
/// never colour alone. One accessibility element: who, subject, date, then its state; the
/// preview is read after a pause.
struct ListRowView: View {
    let row: ListRow
    let date: String
    let showsAccount: Bool
    var selecting = false
    var selection: Bool? = nil

    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var dotLift: CGFloat = 5.2
    @ScaledMetric(relativeTo: .caption) private var markSize: CGFloat = 12

    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let lift = dotLift
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if selecting {
                Group {
                    if let selection {
                        Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selection ? palette.accent : palette.faint)
                    } else {
                        Color.clear
                    }
                }
                    .frame(width: 18, height: 18)
                    .padding(.leading, 17)
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + lift }
                    .accessibilityHidden(true)
            }
            // .row padding-left 36; the dot at left 17, 8 × 8.
            Circle()
                .fill(row.unread ? palette.accent : Color.clear)
                .frame(width: 8, height: 8)
                .padding(.leading, 17)
                .frame(width: 36, alignment: .leading)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + lift }
            VStack(alignment: .leading, spacing: 1) {
                if large { firstLineLarge } else { firstLine }
                secondLine
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 9)
        .padding(.trailing, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityHint(row.preview)
        .accessibilityAddTraits(.isButton)
    }

    private var sender: some View {
        Text(row.senders)
            .inboxFont(.row, weight: row.unread ? 650 : 450)
            .foregroundStyle(palette.ink)
    }

    private var count: some View {
        Text(String(row.messageCount))
            .inboxFont(.count, tabular: true)
            .foregroundStyle(palette.faint)
    }

    @ViewBuilder private var marks: some View {
        if row.hasDraft {
            Image(systemName: "pencil").font(.system(size: markSize)).foregroundStyle(palette.faint)
        }
        if row.starred {
            Image(systemName: Glyph.starFilled.rawValue).font(.system(size: markSize)).foregroundStyle(palette.faint)
        }
        if row.hasAttachment {
            Image(systemName: Glyph.clip.rawValue).font(.system(size: markSize)).foregroundStyle(palette.faint)
        }
        if showsAccount { AccountChip(letter: row.accountLetter, account: row.accountID) }
        Text(date)
            .inboxFont(.meta, tabular: true)
            .foregroundStyle(palette.faint)
            .fixedSize()
    }

    /// .l1: who (with how many), then marks, the account's letter and the time at the right.
    private var firstLine: some View {
        let lift = dotLift
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            sender.lineLimit(1).truncationMode(.tail).layoutPriority(1)
            if row.messageCount > 1 { count }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 7) { marks }
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + lift }
        }
    }

    /// At the accessibility sizes the sender takes every line it needs; marks and time follow.
    private var firstLineLarge: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                sender.fixedSize(horizontal: false, vertical: true)
                if row.messageCount > 1 { count }
            }
            HStack(alignment: .center, spacing: 7) { marks }
        }
    }

    /// .l2: the subject a tone up, the message's start a tone back, on one line.
    private var secondLine: some View {
        (Text(row.subject)
            .font(.system(size: 15 * scale, weight: cssWeight(row.unread ? 600 : 400)))
            .foregroundStyle(row.unread ? palette.ink : palette.muted)
         + Text("\u{2002}")
         + Text(row.preview)
            .font(.system(size: 15 * scale))
            .foregroundStyle(palette.faint))
            .lineLimit(large ? 4 : 1)
            .truncationMode(.tail)
    }

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var spokenLabel: String {
        var parts = [row.senders]
        if row.messageCount > 1 { parts.append(Words.messages(row.messageCount)) }
        parts.append(row.subject)
        parts.append(date)
        if row.unread { parts.append("unread") }
        if row.starred { parts.append("starred") }
        if row.hasDraft { parts.append("draft") }
        if row.hasAttachment { parts.append("with attachments") }
        if row.readOnly { parts.append(Words.readOnly) }
        return parts.joined(separator: ", ")
    }
}

/// A pressed row's fill: the cursor's ink at 7.5%, radius 8, 16 pt in.
struct RowButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? palette.selected : .clear)
                    .padding(.horizontal, 8)
            )
    }
}
