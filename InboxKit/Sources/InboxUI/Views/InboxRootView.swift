import SwiftUI

/// The app's root: Connect while no Mac is paired, else the mailbox. Show it from the app target:
///
///     InboxRootView(service: DemoMailService())
public struct InboxRootView: View {
    // Stored as State<…> rather than with the attribute: on SDKs where @State is a macro, this
    // builds without Xcode's macro plugins too. SwiftUI finds it by type either way.
    private let modelState: State<InboxModel>
    private var model: InboxModel { modelState.wrappedValue }
    private let scanner: any CodeScanner
    private let onPairingLink: @MainActor (String) async -> String?
    private let onOpenSettings: @MainActor () -> Void
    private let opener: MailOpener?

    /// - Parameters:
    ///   - service: the Mac's mail, or `DemoMailService`.
    ///   - scanner: the camera on Connect (a placeholder by default).
    ///   - onPairingLink: hands a scanned or pasted link to pairing; return a sentence if it
    ///     didn't work, nil when it did.
    ///   - onOpenSettings: the drawer's Settings.
    ///   - opener: opens conversations from outside the screens (notifications).
    public init(service: any MailService,
                scanner: any CodeScanner = PlaceholderCodeScanner(),
                onPairingLink: @escaping @MainActor (String) async -> String? = { _ in nil },
                onOpenSettings: @escaping @MainActor () -> Void = {},
                opener: MailOpener? = nil) {
        modelState = State(initialValue: InboxModel(service: service))
        self.scanner = scanner
        self.onPairingLink = onPairingLink
        self.onOpenSettings = onOpenSettings
        self.opener = opener
    }

    init(model: InboxModel) {
        modelState = State(initialValue: model)
        scanner = PlaceholderCodeScanner()
        onPairingLink = { _ in nil }
        onOpenSettings = {}
        opener = nil
    }

    public var body: some View {
        Group {
            if model.connection.status == .notPaired {
                ConnectScreen(scanner: scanner) { link in
                    let problem = await onPairingLink(link)
                    if problem == nil { await model.start() }
                    return problem
                }
            } else {
                MailboxView(model: model, onSettings: onOpenSettings)
            }
        }
        .inboxTheme()
        .task {
            opener?.attach(model)
            await model.start()
        }
    }
}

/// The list with what lies over it: a conversation, search, the drawer, the reply sheet. Nothing
/// moves between them (style.md: no motion between places, the drawer included).
struct MailboxView: View {
    @Bindable var model: InboxModel
    let onSettings: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack(alignment: .topLeading) {
            ListScreen(model: model)
                .edgeSwipeOpensDrawer(enabled: model.selection == nil && !model.drawerOpen) { model.drawerOpen = true }
                .accessibilityHidden(model.conversation != nil || model.searching || model.drawerOpen)
            if let conversation = model.conversation {
                ConversationScreen(model: conversation, inbox: model)
                    .edgeSwipeBack { model.closeConversation() }
                    .accessibilityHidden(model.drawerOpen)
            }
            if model.searching && model.conversation == nil {
                SearchScreen(model: model)
                    .edgeSwipeBack { model.closeSearch() }
            }
            if model.drawerOpen {
                FoldersDrawer(model: model, onSettings: onSettings)
                    .swipeClosesDrawer { model.drawerOpen = false }
            }
        }
        .background(palette.page)
        .transaction { $0.animation = nil }
        .sheet(isPresented: Binding(
            get: { model.compose != nil },
            set: { shown in
                if !shown, let compose = model.compose { Task { await compose.putAway() } }
            }
        )) {
            if let compose = model.compose {
                ComposeSheet(model: compose).inboxTheme()
            }
        }
    }
}
