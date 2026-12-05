import SwiftUI

/// Under a message the person sent: what's known about it (replied, read, opened, delivered, not
/// delivered, not opened yet), in the meta style. A tap lists everything heard back and the opens.
struct ReceiptLine: View {
    let info: ReceiptLineInfo
    let receipt: MessageReceipt
    let clock: MailClock
    var recipients: [MessageRecipient] = []
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingDetails = false

    var body: some View {
        Button {
            if receipt.hasDetails { showingDetails = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: info.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(info.text)
                    .inboxFont(.meta)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(info.isProblem ? palette.danger : palette.faint)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // With nothing to list it does nothing, but isn't dimmed: "Not opened yet" reads as clearly.
        .allowsHitTesting(receipt.hasDetails)
        // A change while the thread is open: the words cross over in place.
        .animation(Motion.fade(reduceMotion), value: info)
        .accessibilityLabel("Read receipt: \(info.text)")
        .accessibilityHint(receipt.hasDetails ? "Shows what's known" : "")
        .accessibilityIdentifier("receipt-\(receipt.message.rawValue)")
        .popover(isPresented: $showingDetails, arrowEdge: .top) {
            details
                .presentationCompactAdaptation(.popover)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(receipt.events.isEmpty ? ReceiptWords.opensTitle : ReceiptWords.detailsTitle)
                .inboxFont(.meta, weight: 600)
                .foregroundStyle(palette.muted)
            ForEach(Array(ReceiptWords.details(receipt, clock: clock, recipients: recipients).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .inboxFont(.small)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if receipt.onlyAutomatic && receipt.events.isEmpty {
                Text("Apple Mail fetches pictures by itself, so this may not mean it was read.")
                    .inboxFont(.meta)
                    .foregroundStyle(palette.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(minWidth: 240, maxWidth: 320, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("receipt-opens")
    }
}