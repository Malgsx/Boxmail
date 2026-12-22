import SwiftUI
import InboxUI

/// Settings › Read receipts: the paired Mac's own setting (one for the whole Mac), asking for read
/// receipts by default where the Mac can, and what a receipt can and can't say.
struct ReceiptSettingRow: View {
    private let model: State<ReceiptSettingModel>

    init(source: any ReceiptSource) {
        model = State(initialValue: ReceiptSettingModel(source: source))
    }

    // Each switch is its own Settings row (they overlapped when stacked in one); the footnote sits
    // under the last of them with no line between.
    @ViewBuilder var body: some View {
        let m = model.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            Toggle(ReceiptWords.title, isOn: Binding(get: { m.enabled }, set: { on in Task { await m.set(on) } }))
                .disabled(m.state != .ready)
                .accessibilityIdentifier("receipts-setting")
            if let line = m.notReadyLine {
                Label(line, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("receipts-not-ready")
            }
        }
        .task { await m.load() }
        // Only on a Mac that can ask the recipient's mail app for one.
        if m.state == .ready && m.canAsk {
            Toggle(ReceiptWords.askByDefault, isOn: Binding(get: { m.askByDefault }, set: { on in Task { await m.setAskByDefault(on) } }))
                .accessibilityIdentifier("receipts-ask-by-default")
        }
        Group {
            if m.state == .unsupported {
                Text(ReceiptWords.unsupported)
            } else if let problem = m.problem {
                Text(problem).foregroundStyle(Color.red)
            } else {
                Text(ReceiptWords.footnote + " " + ReceiptWords.contactsNote)
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .listRowSeparator(.hidden, edges: .top)
        .accessibilityIdentifier("receipts-footnote")
    }
}