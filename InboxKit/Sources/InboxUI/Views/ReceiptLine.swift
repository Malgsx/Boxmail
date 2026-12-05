import SwiftUI

/// Under a message the person sent and the Mac tracks: whether it was opened, in the meta style.
/// A tap lists the opens with their times.
struct ReceiptLine: View {
    let receipt: MessageReceipt
    let clock: MailClock
    var alignment: HorizontalAlignment = .leading
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingOpens = false

    private var status: String { ReceiptWords.status(receipt, clock: clock) }
    private var opened: Bool { max(receipt.count, receipt.opens.count) > 0 }

    var body: some View {
        Button {
            if !receipt.opens.isEmpty { showingOpens = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: opened ? "eye" : "eye.slash")
                    .font(.system(size: 10, weight: .semibold))
                Text(status)
                    .inboxFont(.meta)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(palette.faint)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // With no opens to list it does nothing, but isn't dimmed: "Not opened yet" reads as clearly.
        .allowsHitTesting(!receipt.opens.isEmpty)
        // A change while the thread is open: the words cross over in place.
        .animation(Motion.fade(reduceMotion), value: status)
        .accessibilityLabel("Read receipt: \(status)")
        .accessibilityHint(receipt.opens.isEmpty ? "" : "Shows when it was opened")
        .accessibilityIdentifier("receipt-\(receipt.message.rawValue)")
        .popover(isPresented: $showingOpens, arrowEdge: .top) {
            opensList
                .presentationCompactAdaptation(.popover)
        }
    }

    private var opensList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ReceiptWords.opensTitle)
                .inboxFont(.meta, weight: 600)
                .foregroundStyle(palette.muted)
            ForEach(Array(ReceiptWords.opens(receipt).enumerated()), id: \.offset) { _, o in
                Text(ReceiptWords.open(o, clock: clock))
                    .inboxFont(.small)
                    .foregroundStyle(palette.ink)
            }
            if receipt.onlyAutomatic {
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