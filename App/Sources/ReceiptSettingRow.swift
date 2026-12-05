import SwiftUI
import InboxUI

/// Settings › Read receipts: the paired Mac's own setting (one for the whole Mac), with what a
/// receipt can and can't say under it.
struct ReceiptSettingRow: View {
    private let model: State<ReceiptSettingModel>

    init(source: any ReceiptSource) {
        model = State(initialValue: ReceiptSettingModel(source: source))
    }

    var body: some View {
        let m = model.wrappedValue
        VStack(alignment: .leading, spacing: 4) {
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
            Text(m.state == .unsupported ? ReceiptWords.unsupported : (m.problem ?? ReceiptWords.footnote))
                .font(.footnote)
                .foregroundStyle(m.problem != nil ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("receipts-footnote")
        }
        .task { await m.load() }
    }
}