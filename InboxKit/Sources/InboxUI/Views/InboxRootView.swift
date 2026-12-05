import SwiftUI

/// The app's root: Connect while no Mac is paired, else the mailbox. Show it from the app target:
///
///     InboxRootView(service: DemoMailService())
public struct InboxRootView: View {
    // Stored as State<…> rather than with the attribute: on SDKs where @State is a macro, this
    // builds without Xcode's macro plugins too. SwiftUI finds it by type either way.
    private let modelState: State<InboxModel>
    private var model: InboxModel { modelState.wrappedValue }
    private let askState: State<AskModel?>
    private let scanner: any CodeScanner
    private let onPairingLink: @MainActor (String) async -> String?
    private let onOpenSettings: @MainActor () -> Void
    private let opener: MailOpener?
    private let onHandOffLink: (@MainActor (LinkHandoffRequest) async -> String?)?

    /// - Parameters:
    ///   - service: the Mac's mail, or `DemoMailService`.
    ///   - scanner: the camera on Connect (a placeholder by default).
    ///   - onPairingLink: hands a scanned or pasted link to pairing; return a sentence if it
    ///     didn't work, nil when it did.
    ///   - onOpenSettings: the drawer's Settings.
    ///   - opener: opens conversations from outside the screens (notifications).
    ///   - onHandOffLink: queues a link on the Mac, returning a failure sentence if it couldn't.
    ///   - asker: the Mac's agent behind the ask box under the list; nil for no ask box.
    ///   - askHistory: where the Ask window's exchanges are kept (in memory by default).
    ///   - receipts: read receipts for sent mail, shown under the person's own messages.
    public init(service: any MailService,
                scanner: any CodeScanner = PlaceholderCodeScanner(),
                onPairingLink: @escaping @MainActor (String) async -> String? = { _ in nil },
                onOpenSettings: @escaping @MainActor () -> Void = {},
                opener: MailOpener? = nil,
                onHandOffLink: (@MainActor (LinkHandoffRequest) async -> String?)? = nil,
                asker: (any MacAsker)? = nil,
                askHistory: AskHistoryStore? = nil,
                receipts: (any ReceiptSource)? = nil) {
        let model = InboxModel(service: service)
        model.receiptSource = receipts
        modelState = State(initialValue: model)
        askState = State(initialValue: Self.askModel(asker, history: askHistory, for: model))
        self.scanner = scanner
        self.onPairingLink = onPairingLink
        self.onOpenSettings = onOpenSettings
        self.opener = opener
        self.onHandOffLink = onHandOffLink
    }

    init(model: InboxModel, asker: (any MacAsker)? = nil) {
        modelState = State(initialValue: model)
        askState = State(initialValue: Self.askModel(asker, history: nil, for: model))
        scanner = PlaceholderCodeScanner()
        onPairingLink = { _ in nil }
        onOpenSettings = {}
        opener = nil
        onHandOffLink = nil
    }

    /// The ask box's model: when the Mac has done (or given up on) a request, the list reloads,
    /// so mail the agent moved leaves it.
    static func askModel(_ asker: (any MacAsker)?, history: AskHistoryStore?, for model: InboxModel) -> AskModel? {
        guard let asker else { return nil }
        let ask = AskModel(asker: asker, history: history ?? .inMemory(),
                           onFinished: { [weak model] in await model?.reloadList(keepingCount: true) })
        // Rows that leave while the Mac works on a request travel into the folder the counts or
        // the words point to (or just leave, when neither does).
        model.askHints = { [weak ask] in ask?.moveHints() }
        // Each request goes with what's on screen.
        ask.context = { [weak model] in model?.askContext() }
        // A request sent while selecting took the selection with it: selecting ends once the Mac
        // has it (and stays if it couldn't be sent, to try again).
        ask.onAccepted = { [weak model] in model?.cancelSelection() }
        return ask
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
                MailboxView(model: model, onSettings: onOpenSettings, onHandOffLink: onHandOffLink, ask: askState.wrappedValue)
            }
        }
        .inboxTheme()
        .task {
            opener?.attach(model)
            await model.start()
        }
    }
}

/// The list with what lies over it: a conversation, search, the drawer, the reply sheet. A
/// conversation slides in from the trailing edge, the drawer from the leading one, search fades;
/// with Reduce Motion nothing moves.
struct MailboxView: View {
    @Bindable var model: InboxModel
    let onSettings: () -> Void
    var onHandOffLink: (@MainActor (LinkHandoffRequest) async -> String?)? = nil
    var ask: AskModel? = nil
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ListScreen(model: model, ask: ask)
                .edgeSwipeOpensDrawer(enabled: model.selection == nil && !model.drawerOpen) { model.drawerOpen = true }
                .accessibilityHidden(model.conversation != nil || model.searching || model.drawerOpen)
            if let conversation = model.conversation {
                ConversationScreen(model: conversation, inbox: model, onHandOffLink: onHandOffLink)
                    .edgeSwipeBack { model.closeConversation() }
                    .accessibilityHidden(model.drawerOpen)
                    .transition(.move(edge: .trailing))
                    .zIndex(1)
            }
            if model.searching && model.conversation == nil {
                SearchScreen(model: model)
                    .edgeSwipeBack { model.closeSearch() }
                    .transition(.opacity)
                    .zIndex(2)
            }
            // Always there, off the leading edge while closed, so it can slide.
            FoldersDrawer(model: model, onSettings: onSettings)
                .swipeClosesDrawer { model.drawerOpen = false }
                .allowsHitTesting(model.drawerOpen)
                .accessibilityHidden(!model.drawerOpen)
                .zIndex(3)
        }
        .background(palette.page)
        .animation(Motion.place(reduceMotion), value: model.conversation?.id)
        .animation(Motion.fade(reduceMotion), value: model.searching)
        .animation(Motion.drawer(reduceMotion), value: model.drawerOpen)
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
