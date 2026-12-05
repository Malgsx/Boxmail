import SwiftUI
#if canImport(LinkPresentation) && canImport(UIKit)
import LinkPresentation
import UIKit
#endif

/// A web link as a card under a message, as Messages shows one: the page's picture, its title
/// and the site. A tap opens it. With the person's "Link previews" switch on (the default) the
/// card asks the site for these as it comes on screen, https links only, never one with
/// credentials, an odd port, an address for a host or mixed alphabets (`LinkPreviews.opensDirectly`),
/// with a 12 s limit; anything else only when asked ("Load preview"). Until they're here (or if
/// the site gives none) it shows the site's name alone.
struct LinkCard: View {
    let url: URL
    let open: () -> Void
    var allowsAutoFetch: Bool = false
    var handOff: (@MainActor (String?) async -> Void)? = nil
    @Environment(\.palette) private var palette
    @State private var facts: LinkFacts?

    private var host: String {
        let raw = url.host ?? url.absoluteString
        return raw.lowercased().hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
    }
    private var canHandOff: Bool { handOff != nil && LinkPreviews.opensDirectly(url) }
    private var canFetchPreview: Bool { LinkPreviews.opensDirectly(url) }
    /// Fetched without asking: https alone.
    private var fetchesItself: Bool { allowsAutoFetch && canFetchPreview && url.scheme?.lowercased() == "https" }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                if let picture = facts?.picture {
                    picture.resizable().scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 150).clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(facts?.title ?? host)
                        .inboxFont(.row, weight: 600)
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(host)
                        .inboxFont(.meta)
                        .foregroundStyle(palette.faint)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 300)
            .background(palette.fill)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Link: \(facts?.title ?? host), \(host)")
        .accessibilityHint("Opens in your browser")
        .accessibilityIdentifier("link-card")
        .contextMenu { actions }
        .accessibilityActions { actions }
        .task(id: url) {
            guard fetchesItself else { return }
            facts = await LinkFacts.load(url)
        }
    }

    @ViewBuilder private var actions: some View {
        Button(action: open) { Label("Open", systemImage: "safari") }
        if facts == nil && !fetchesItself && canFetchPreview {
            Button {
                Task { facts = await LinkFacts.load(url) }
            } label: {
                Label("Load preview", systemImage: "photo")
            }
        }
        if canHandOff, let handOff {
            Button {
                let title = facts?.title
                Task { await handOff(title) }
            } label: {
                Label("Open on Mac", systemImage: "desktopcomputer")
            }
        }
    }
}

/// What a card shows of a page.
struct LinkFacts: Sendable {
    var title: String?
    var picture: Image?

    @MainActor private static var known: [URL: LinkFacts] = [:]

    @MainActor static func load(_ url: URL) async -> LinkFacts? {
        guard LinkPreviews.opensDirectly(url) else { return nil }
        if let facts = known[url] { return facts }
        #if canImport(LinkPresentation) && canImport(UIKit)
        let provider = LPMetadataProvider()
        provider.timeout = 12
        guard let meta = try? await provider.startFetchingMetadata(for: url) else { return nil }
        var facts = LinkFacts(title: meta.title?.trimmingCharacters(in: .whitespacesAndNewlines), picture: nil)
        if facts.title?.isEmpty == true { facts.title = nil }
        if let item = meta.imageProvider ?? meta.iconProvider, item.canLoadObject(ofClass: UIImage.self) {
            let image: UIImage? = await withCheckedContinuation { done in
                _ = item.loadObject(ofClass: UIImage.self) { object, _ in done.resume(returning: object as? UIImage) }
            }
            // An icon alone is too small to stretch across a card.
            if let image, meta.imageProvider != nil, image.size.width >= 120 { facts.picture = Image(uiImage: image) }
        }
        known[url] = facts
        if known.count > 200 { known.removeAll() }
        return facts
        #else
        return nil
        #endif
    }
}
