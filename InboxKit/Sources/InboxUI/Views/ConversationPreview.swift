import SwiftUI

/// A long press's preview: the subject, who wrote last and when, and the start of that message's
/// text, on the app's raised surface. It is not a screen: tapping it opens the conversation, as
/// Apple Mail's previews do, and the menu's Open does the same.
struct ConversationPreview: View {
    // Stored as State<…> rather than with the attribute, as InboxRootView does: the same to
    // SwiftUI, and it builds where SwiftUI's @State macro plugin isn't available.
    private let modelState: State<ConversationPreviewModel>
    private var model: ConversationPreviewModel { modelState.wrappedValue }
    private let clock: MailClock

    init(row: ListRow, service: any MailService, clock: MailClock) {
        modelState = State(initialValue: ConversationPreviewModel(row: row, service: service))
        self.clock = clock
    }

    var body: some View {
        // A context menu's preview is drawn outside the list, so the theme is put on here.
        PreviewCard(model: model, clock: clock)
            .inboxTheme()
    }
}

private struct PreviewCard: View {
    let model: ConversationPreviewModel
    let clock: MailClock
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.subject)
                .inboxFont(.bandTitle, weight: 600)
                .foregroundStyle(palette.ink)
                .lineLimit(2)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.sender)
                    .inboxFont(.row, weight: 500)
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(clock.rowDate(model.date))
                    .inboxFont(.meta, tabular: true)
                    .foregroundStyle(palette.faint)
                    .fixedSize()
            }
            Text(model.text)
                .inboxFont(.body)
                .foregroundStyle(palette.ink)
                .lineLimit(6)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 330, alignment: .leading)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .shadow(color: palette.isDark ? .clear : palette.shadow.opacity(0.35), radius: 18, y: 12)
        .task { await model.load() }
    }
}
