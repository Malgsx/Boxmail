import SwiftUI
#if os(iOS)
import WebKit
#endif

/// A message's sender HTML in the body's column, as Apple Mail shows it, sized to its content in
/// the conversation's own scroll (no scrolling of its own). In dark mode, mail designed for a
/// light page sits on a band of the light page's tone reaching the column's edges, dimmed a
/// touch; mail with no design of its own, or with its own dark styles, sits on the dark page
/// (style.md, "Reading"). Where there's no web view (a Mac build of the package), its text.
struct FormattedBody: View {
    let message: Message
    let prepared: ReaderHTML.Prepared
    let model: ConversationModel
    var bleed: CGFloat = 20
    @Environment(\.palette) private var palette
    @State private var measured: Double?
    /// The web view's process died more often than it's worth reloading: the message's text.
    @State private var gaveUp = false

    var body: some View {
        let images = model.imagesShown(for: message)
        let height = measured ?? model.knownHeight(message.id, images: images)
        let band = prepared.surface == .lightBand
        content(height: height, images: images)
            .padding(.vertical, band ? 14 : 0)
            .background {
                if band {
                    // The light page's own tone (Paper, light), to the column's edges.
                    Color(red: 0.985, green: 0.985, blue: 0.978).padding(.horizontal, -bleed)
                }
            }
            .overlay {
                if band {
                    Color.black.opacity(0.06).padding(.horizontal, -bleed).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder private func content(height: Double?, images: Bool) -> some View {
        #if os(iOS)
        if gaveUp {
            plainText
        } else {
            webView(height: height, images: images)
        }
        #else
        plainText
        #endif
    }

    @ViewBuilder private var plainText: some View {
        if case .text(let text) = message.body {
            Text(text).inboxFont(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    #if os(iOS)
    @ViewBuilder private func webView(height: Double?, images: Bool) -> some View {
        ZStack(alignment: .top) {
            MailWebView(document: prepared.document, forcesLight: prepared.forcesLight, remoteImages: images,
                        onHeight: { h in
                            measured = h
                            model.remember(height: h, of: message.id, images: images)
                        },
                        onLink: { url in Task { await model.linkTapped(url, in: message) } },
                        onGiveUp: { gaveUp = true })
                .frame(height: max(1, height ?? 1))
                .frame(maxWidth: .infinity)
            if height == nil {
                LoadingBars(count: 3).allowsHitTesting(false)
            }
        }
    }
    #endif
}

/// "Images hidden · Show" in a message's header while its remote images are held back
/// (parts/thread.rs images_line).
struct ImagesLine: View {
    let count: Int
    let show: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 2) {
            Text(Words.imagesHidden(count) + "  ·")
                .inboxFont(.meta)
                .foregroundStyle(palette.faint)
                .accessibilityLabel(Words.imagesHidden(count))
            Button(action: show) {
                Text(Words.show)
                    .inboxFont(.meta)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Words.showImages)
        }
        .padding(.top, 6)
    }
}

#if os(iOS)
/// One formatted message in a WKWebView that runs nothing and fetches nothing:
/// - JavaScript off for the page (WKWebpagePreferences.allowsContentJavaScript = false); no
///   windows; no data detectors; no media; no link previews or context menus.
/// - Loaded from a string with no base URL (about:blank), under the document's own
///   Content-Security-Policy (ReaderHTML.policy), and a content rule list that blocks every
///   load but the page itself and data: (and https pictures once the person showed them).
/// - A non-persistent website data store: no cookies or storage outlive the app.
/// - Every navigation but the first load is cancelled; a tapped link goes to 'onLink'.
struct MailWebView: UIViewRepresentable {
    let document: String
    let forcesLight: Bool
    let remoteImages: Bool
    /// The document's height in points once laid out; nil while it's measured again.
    let onHeight: (Double?) -> Void
    let onLink: (URL) -> Void
    /// The page's process died more often than `Coordinator.maxReloads`: show the text instead.
    var onGiveUp: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let view = MeasuringWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 1), configuration: MailWebSetup.configuration())
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.showsHorizontalScrollIndicator = false
        view.scrollView.showsVerticalScrollIndicator = false
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isInspectable = false
        view.accessibilityIdentifier = "message-html"
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.onWidth = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.widthChanged(view)
        }
        context.coordinator.observe(view)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        view.overrideUserInterfaceStyle = forcesLight ? .light : .unspecified
        context.coordinator.load(document, images: remoteImages, in: view)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: MailWebView
        private var loaded: String?
        private var generation = 0
        private var navigation: WKNavigation?
        private var settled = false
        private var reported: Double = 0
        private var laidOutWidth: CGFloat = 0
        private var fitting = false
        private var observation: NSKeyValueObservation?

        init(_ parent: MailWebView) { self.parent = parent }

        func observe(_ view: WKWebView) {
            observation = view.scrollView.observe(\.contentSize, options: [.new]) { [weak self, weak view] _, _ in
                Task { @MainActor in
                    guard let self, let view else { return }
                    self.sizeChanged(view)
                }
            }
        }

        func stop() {
            observation?.invalidate()
            observation = nil
            generation += 1
        }

        func load(_ document: String, images: Bool, in view: WKWebView) {
            guard document != loaded else { return }
            loaded = document
            generation += 1
            let mine = generation
            settled = false
            reported = 0
            Task { @MainActor in
                let rules = await MailWebSetup.rules(images: images)
                guard mine == self.generation else { return }
                let controller = view.configuration.userContentController
                controller.removeAllContentRuleLists()
                if let rules { controller.add(rules) }
                view.pageZoom = 1
                self.navigation = view.loadHTMLString(document, baseURL: nil)
            }
        }

        // MARK: Size

        /// After the load: a design wider than the column is scaled down to fit (to no less than
        /// half), then its height is reported. Later growth (pictures arriving) is reported too.
        private func settle(_ view: WKWebView) {
            let width = view.bounds.width
            guard width > 0 else { return }
            laidOutWidth = width
            let mine = generation
            Task { @MainActor in
                // The design's own width in CSS pixels, read from the laid-out page in the app's own
                // script world (the mail's scripts stay off); the scroll view's size if that fails.
                let zoom = max(view.pageZoom, 0.01)
                var natural = view.scrollView.contentSize.width / max(view.scrollView.zoomScale, 0.01) / zoom
                let js = "Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0)"
                if let measured = try? await view.evaluateJavaScript(js, in: nil, contentWorld: .defaultClient) as? NSNumber {
                    natural = CGFloat(measured.doubleValue)
                }
                guard mine == self.generation else { return }
                if natural > width + 1 {
                    let fit = max(0.5, width / natural * zoom)
                    if abs(fit - zoom) > 0.005 {
                        self.fitting = true
                        view.pageZoom = fit
                        try? await Task.sleep(for: .milliseconds(600))
                        guard mine == self.generation, self.fitting else { return }
                        self.fitting = false
                    }
                }
                self.finish(view)
            }
        }

        private func finish(_ view: WKWebView) {
            settled = true
            report(view)
        }

        private func report(_ view: WKWebView) {
            let raw = Double(view.scrollView.contentSize.height.rounded(.up))
            let h = settled ? max(raw, 24) : raw
            guard h > 1, abs(h - reported) > 0.5 else { return }
            reported = h
            parent.onHeight(h)
        }

        func sizeChanged(_ view: WKWebView) {
            if fitting {
                // Waiting for the scaled layout: it's in when the design fits the column.
                if view.scrollView.contentSize.width <= view.bounds.width + 1 {
                    fitting = false
                    finish(view)
                }
                return
            }
            guard settled else { return }
            // Pictures arriving make it taller; it never shrinks below what's shown, so only growth.
            if Double(view.scrollView.contentSize.height) > reported + 0.5 { report(view) }
        }

        /// The column's width changed after layout: measure again while keeping the previous height.
        func widthChanged(_ view: WKWebView) {
            guard laidOutWidth > 0, abs(view.bounds.width - laidOutWidth) > 1, let document = loaded else { return }
            loaded = nil
            load(document, images: parent.remoteImages, in: view)
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation == self.navigation else { return }
            settle(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            guard navigation == self.navigation else { return }
            finish(webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            guard navigation == self.navigation else { return }
            finish(webView)
        }

        /// The page's process died (memory pressure, a WebKit fault): loaded again, twice at most;
        /// after that the message shows as text rather than reloading for ever.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            terminations += 1
            guard terminations <= Self.maxReloads else {
                parent.onGiveUp()
                return
            }
            guard let document = loaded else { return }
            loaded = nil
            load(document, images: parent.remoteImages, in: webView)
        }

        static let maxReloads = 2
        var terminations = 0

        /// Only the document itself loads (about:blank, from the string). A tapped link is
        /// handed to the reader, which asks before opening it; everything else is refused.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? "about"
            let isMain = navigationAction.targetFrame?.isMainFrame ?? false
            if navigationAction.navigationType == .other, isMain, scheme == "about", url?.fragment == nil {
                return .allow
            }
            if navigationAction.navigationType == .linkActivated, let url, scheme != "about" {
                parent.onLink(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            navigationResponse.isForMainFrame && navigationResponse.response.url?.scheme == "about" ? .allow : .cancel
        }

        /// target=_blank: the same as a tap, never a new window.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                parent.onLink(url)
            }
            return nil
        }

        /// No link or image menus: they offer opening and sharing without the reader's check.
        func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async -> UIContextMenuConfiguration? {
            nil
        }
    }
}

/// Tells its coordinator when its width changes.
final class MeasuringWebView: WKWebView {
    var onWidth: (() -> Void)?
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastWidth) > 0.5 {
            lastWidth = bounds.width
            onWidth?()
        }
    }
}

/// The web views' shared setup.
@MainActor
enum MailWebSetup {
    /// One store for every message, kept in memory only.
    static let store = WKWebsiteDataStore.nonPersistent()
    private static var compiled: [Bool: WKContentRuleList] = [:]

    static func configuration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        c.dataDetectorTypes = []
        c.allowsInlineMediaPlayback = false
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.allowsAirPlayForMediaPlayback = false
        c.allowsPictureInPictureMediaPlayback = false
        c.upgradeKnownHostsToHTTPS = false
        c.suppressesIncrementalRendering = false
        return c
    }

    /// Blocks every load but the document and data:; with 'images', https pictures too. Nil if
    /// WebKit can't compile it (the document's policy still holds).
    static func rules(images: Bool) async -> WKContentRuleList? {
        if let done = compiled[images] { return done }
        var rules: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": ".*"], "action": ["type": "block-cookies"]],
            ["trigger": ["url-filter": "^about:"], "action": ["type": "ignore-previous-rules"]],
            ["trigger": ["url-filter": "^data:"], "action": ["type": "ignore-previous-rules"]],
        ]
        if images {
            rules.append(["trigger": ["url-filter": "^https://", "resource-type": ["image"]], "action": ["type": "ignore-previous-rules"]])
            rules.append(["trigger": ["url-filter": "^https://"], "action": ["type": "block-cookies"]])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules), let json = String(data: data, encoding: .utf8) else { return nil }
        let id = images ? "boxmail-mail-images" : "boxmail-mail-blocked"
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
        if let list { compiled[images] = list }
        return list
    }
}
#endif
