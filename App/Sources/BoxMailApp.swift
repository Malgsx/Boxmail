import SwiftUI
import UIKit
import InboxUI
import InboxLive

/// The app: Connect until this iPhone is paired with a Mac, then the mailbox, driven by
/// `AppSession` over Keychain-backed stores. Everything that decides anything lives in InboxLive;
/// this file only wires it to SwiftUI.
@main
struct BoxMailApp: App {
    // State<…> stored rather than with the attribute, as InboxUI does: the same to SwiftUI, and it
    // builds where SwiftUI's @State macro plugin isn't available.
    private let sessionState: State<AppSession>
    private let settingsState: State<Bool>
    @Environment(\.scenePhase) private var scenePhase
    // Notifications: the device token, and taps and actions (Notifications.swift).
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private var session: AppSession { sessionState.wrappedValue }

    private var onHandOffLink: (@MainActor (LinkHandoffRequest) async -> String?)? {
        guard session.phase == .mail else { return nil }
        return { link in await NotificationCoordinator.shared.handOff(link) }
    }

    init() {
        let session = Self.makeSession()
        sessionState = State(initialValue: session)
        settingsState = State(initialValue: false)
        NotificationCoordinator.shared.install(session: session)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if session.phase == .starting {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                } else {
                    InboxRootView(service: session.service,
                                  scanner: CameraCodeScanner(),
                                  onPairingLink: { link in
                                      let problem = await session.pair(link: link)
                                      // Just paired: the moment to ask about notifications.
                                      if problem == nil { await NotificationCoordinator.shared.didPair() }
                                      return problem
                                  },
                                  onOpenSettings: { settingsState.wrappedValue = true },
                                  opener: NotificationCoordinator.shared.opener,
                                  onHandOffLink: onHandOffLink,
                                  asker: session.asker,
                                  askHistory: session.askHistory,
                                  receipts: session.receipts,
                                  feedback: Self.feedbackOn(session))
                        .environment(\.conversationMenuExtras, NotificationCoordinator.shared.menuExtras)
                        // A new service (paired, signed out, turned away) starts the screens over.
                        .id(session.generation)
                        .safeAreaInset(edge: .top) {
                            if session.phase == .connect, let notice = session.notice {
                                Text(notice)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 8)
                            }
                        }
                }
            }
            .sheet(isPresented: settingsState.projectedValue) {
                SettingsSheet(session: session)
            }
            .task {
                await BoxMailApp.launch(session)
            }
            .onChange(of: scenePhase) { _, phase in
                // The service has no push: coming back means catching up; leaving closes the stream.
                guard phase != .inactive else { return }
                Task { await session.sceneActive(phase == .active) }
                // Notifications may have been turned on or off in iPhone Settings meanwhile.
                if phase == .active { Task { await NotificationCoordinator.shared.sessionChanged() } }
            }
            .onChange(of: session.generation) { _, _ in
                Task { await NotificationCoordinator.shared.sessionChanged() }
            }
            // Another of the person's Macs is in use: this iPhone's notifications are registered there.
            .onChange(of: session.macChanges) { _, _ in
                Task { await NotificationCoordinator.shared.sessionChanged() }
            }
        }
    }

    /// Where the device key and session live: this app's own Keychain items.
    static var keychainService: String {
        (Bundle.main.bundleIdentifier ?? "boxmail") + ".session"
    }

    static func makeSession() -> AppSession {
        #if DEBUG
        let options = LaunchOptions.parse(arguments: ProcessInfo.processInfo.arguments,
                                          environment: ProcessInfo.processInfo.environment)
        let stores: AuthStores = options.ephemeral ? .inMemory() : .keychain(service: keychainService)
        #else
        let stores = AuthStores.keychain(service: keychainService)
        #endif
        return AppSession(stores: stores, deviceName: UIDevice.current.name)
    }

    /// Feedback goes to OpenCode on the paired Mac: there's none for the demo, unless a UI test
    /// asks for it (`-BoxMailFeedback`, DEBUG builds).
    static func feedbackOn(_ session: AppSession) -> Bool {
        if session.phase == .mail { return true }
        #if DEBUG
        if session.phase == .demo, ProcessInfo.processInfo.arguments.contains("-BoxMailFeedback") { return true }
        #endif
        return false
    }

    static func launch(_ session: AppSession) async {
        #if DEBUG
        // `-BoxMail.defaultSender ACCOUNT` at launch (the Mac setting it up) is kept as the person's
        // own choice of "New messages from"; they can change it in Settings.
        if let chosen = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[DefaultSender.key] as? String {
            DefaultSender.set(chosen.isEmpty ? nil : AccountID(chosen))
        }
        // And `-BoxMail.signature.ACCOUNT TEXT`: that account's signature, to start from.
        for (key, value) in UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain) where key.hasPrefix("BoxMail.signature.") {
            if let text = value as? String { UserDefaults.standard.set(text, forKey: key) }
        }
        // The same for `-BoxMail.pinnedLabels ID,ID`: the folders shown as tabs at the top.
        if let pins = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[PinnedLabels.key] as? String {
            PinnedLabels.set(pins.split(separator: ",").map(String.init))
        }
        // UI tests: -BoxMailDemo [scenario], -BoxMailPairingLink <url>, -BoxMailEphemeral
        // (or BOXMAIL_DEMO, BOXMAIL_PAIRING_LINK, BOXMAIL_EPHEMERAL). See LaunchOptions.
        let options = LaunchOptions.parse(arguments: ProcessInfo.processInfo.arguments,
                                          environment: ProcessInfo.processInfo.environment)
        // UI tests: -BoxMailResetDrawerOrder starts the drawer in the service's own order.
        if ProcessInfo.processInfo.arguments.contains("-BoxMailResetDrawerOrder") { DrawerOrder.standard.reset() }
        if let demo = options.demo {
            session.showDemo(demo)
            // UI tests: a feedback send that fails once, or takes a while.
            let args = ProcessInfo.processInfo.arguments
            if let asker = session.asker as? DemoAsker {
                await asker.configureFeedback(failures: args.contains("-BoxMailFeedbackFails") ? 1 : 0,
                                              delay: args.contains("-BoxMailFeedbackSlow") ? .seconds(3) : .zero)
            }
            return
        }
        await NotificationCoordinator.shared.restoreOnce { await session.restore() }
        if let link = options.pairingLink, session.phase == .connect {
            _ = await session.pair(link: link)
        }
        #else
        await NotificationCoordinator.shared.restoreOnce { await session.restore() }
        #endif
        await NotificationCoordinator.shared.sessionChanged()
    }
}
