import Foundation
import Observation
import UIKit
import UserNotifications
import InboxLive
import InboxPush
import InboxUI

/// New-mail notifications on this iPhone. The Mac sends them: its notifier (box-mail/notifier)
/// follows the mail and pushes through Apple; this iPhone leaves its device token and its choices
/// there (`AppSession.push`). Here: asking permission (after pairing, or from Settings), the
/// token, the choices, what a tap or an action does, and banners while the app is open.
///
/// The demo has none: no prompt, no registration.
@MainActor @Observable
final class NotificationCoordinator: NSObject {
    static let shared = NotificationCoordinator()

    /// Opens what a tapped notification names (handed to InboxRootView).
    let opener = MailOpener()
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var prefs: PushPreferences
    /// A sentence about the Mac's side, when it can't take the registration.
    private(set) var problem: String?

    @ObservationIgnored private weak var session: AppSession?
    @ObservationIgnored private var token: Data?
    @ObservationIgnored private var registrationFailed = false
    @ObservationIgnored private var fetchedPrefsForGeneration: Int?
    /// The session (by generation) whose registration the Mac has confirmed taken away: not asked
    /// again on each return to the foreground while notifications stay off. A failed attempt
    /// leaves it unset, so the next one tries again.
    @ObservationIgnored private var unregisteredFor: (generation: Int, mac: String?)?
    @ObservationIgnored private var restoring: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var syncing: Task<String?, Never>?
    static let prefsKey = "BoxMail.notificationPreferences"
    static let topic = Bundle.main.bundleIdentifier ?? "com.example.boxmail"

    override init() {
        if let data = UserDefaults.standard.data(forKey: Self.prefsKey), let saved = try? JSONDecoder().decode(PushPreferences.self, from: data) {
            prefs = saved
        } else {
            prefs = PushPreferences()
        }
        super.init()
        prefs.clearHandoffs()
    }

    /// Before the app finishes launching, so a notification that launched it is delivered here.
    func install(session: AppSession) {
        self.session = session
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Self.categories)
    }

    /// Notifications need a paired Mac (not the demo).
    var available: Bool { session?.phase == .mail }
    var isDemo: Bool { session?.phase == .demo }
    var denied: Bool { authorization == .denied }
    /// What the switch shows: on in the choices, and allowed by iOS.
    var on: Bool { prefs.enabled && (authorization == .authorized || authorization == .provisional || authorization == .ephemeral) }

    // MARK: Launch and pairing

    /// The saved session, read once however many ask (the app's launch, or an action that launched
    /// it in the background).
    func restoreOnce(_ work: @escaping @MainActor () async -> Void) async {
        if let restoring {
            await restoring.value
            return
        }
        let task = Task { @MainActor in await work() }
        restoring = task
        await task.value
    }

    /// The session changed (restored, paired, signed out, turned away).
    func sessionChanged() async {
        await refreshAuthorization()
        guard let session else { return }
        switch session.phase {
        case .mail:
            if defaults.data(forKey: Self.prefsKey) == nil,
               fetchedPrefsForGeneration != session.generation,
               let push = session.push {
                fetchedPrefsForGeneration = session.generation
                if let kept = try? await push.preferences() {
                    // Paired again (or installed again): what the Mac kept.
                    setPrefs(kept)
                }
            }
            if on {
                UIApplication.shared.registerForRemoteNotifications()
            } else if unregisteredFor?.generation != session.generation || unregisteredFor?.mac != session.servingMac {
                // Either notifications are off in settings or iOS permission was revoked:
                // make sure any prior Mac registration is removed (once; a failed one again).
                sync()
            }
        case .connect:
            fetchedPrefsForGeneration = nil
            await clearDelivered()
        case .demo, .starting:
            break
        }
    }

    /// Just paired: the moment to ask, once.
    func didPair() async {
        await refreshAuthorization()
        if authorization == .notDetermined, prefs.enabled {
            _ = await requestPermission()
        }
        await sessionChanged()
    }

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func requestPermission() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await refreshAuthorization()
        return granted
    }

    /// iOS gave this iPhone's token (every launch; it may change).
    func didRegister(token: Data) {
        self.token = token
        registrationFailed = false
        sync()
    }

    func didFailToRegister(error: any Error) {
        token = nil
        registrationFailed = true
        if on {
            problem = "This iPhone couldn't register for push notifications."
        }
    }

    // MARK: Choices

    /// The switch in Settings. On asks iOS first when it hasn't been asked.
    func setEnabled(_ enabled: Bool) async {
        if enabled {
            await refreshAuthorization()
            if authorization == .notDetermined { _ = await requestPermission() }
            update { $0.enabled = true }
            if on { UIApplication.shared.registerForRemoteNotifications() }
        } else {
            update { $0.enabled = false }
            await clearDelivered()
        }
    }

    func update(_ change: (inout PushPreferences) -> Void) {
        var p = prefs
        change(&p)
        setPrefs(p)
        sync()
    }

    private func setPrefs(_ p: PushPreferences) {
        var choices = p
        // Handoffs live only on the current Mac's registration, not in cross-pairing defaults.
        choices.clearHandoffs()
        prefs = choices
        if let data = try? JSONEncoder().encode(choices) { defaults.set(data, forKey: Self.prefsKey) }
    }

    /// Leaves the registration on the Mac with the choices, or takes it away when notifications are
    /// off. The latest choice wins; one at a time.
    private func sync() {
        let previous = syncing
        syncing = Task { @MainActor [weak self] in
            _ = await previous?.value
            await self?.syncNow()
            return nil
        }
    }

    private func syncNow() async {
        guard let session, session.phase == .mail, let push = session.push else { return }
        do {
            if on {
                guard token != nil else {
                    if registrationFailed {
                        problem = "This iPhone couldn't register for push notifications."
                    }
                    return
                }
                do {
                    let serving = session.servingMac
                    let kept = try await push.preferences()
                    guard session.push === push, on, let token else { return }
                    var outgoing = prefs
                    // Only merge handoffs when still bound to the same server (never copy Mac A's handoff to Mac B).
                    if let kept, session.servingMac == serving { outgoing.replaceHandoffs(with: kept) }
                    try await push.register(token: token, environment: .thisBuild, topic: Self.topic, prefs: outgoing)
                    unregisteredFor = nil
                } catch {
                    // The Mac in use didn't take it: the others still do, so one that takes over
                    // can notify this iPhone.
                    await syncStandby(session)
                    throw error
                }
                await syncStandby(session)
            } else {
                do {
                    try await push.unregister()
                } catch {
                    await session.unregisterStandbyPush()
                    throw error
                }
                if session.push === push { unregisteredFor = (session.generation, session.servingMac) }
                await session.unregisterStandbyPush()
            }
            problem = nil
        } catch PushClientError.unsupported {
            problem = "Inbox on your Mac can't send notifications yet. Update it there."
        } catch {
            problem = "Your Mac couldn't be reached to save this. It's tried again next time Box Mail opens."
        }
    }

    /// The registration on the person's other Macs too, so one that takes over while the app is
    /// closed notifies this iPhone at once. Best effort, and never with a link handoff (those stay
    /// with the Mac in use).
    private func syncStandby(_ session: AppSession) async {
        guard on, let token, session.phase == .mail else { return }
        await session.syncStandbyPush(token: token, environment: .thisBuild, topic: Self.topic, prefs: prefs)
    }

    func handOff(_ link: LinkHandoffRequest) async -> String? {
        guard let push = session?.push else { return "Connect to your Mac before sending a link." }
        let previous = syncing
        let task = Task<String?, Never> { @MainActor [weak self] in
            _ = await previous?.value
            guard let self, session?.push === push else { return "Your Mac connection changed. Try again." }
            return await handOffNow(link, through: push)
        }
        syncing = task
        return await task.value
    }

    private func handOffNow(_ link: LinkHandoffRequest, through push: PushClient) async -> String? {
        let needsRegistration = "Turn on notifications in Settings first: that's how this iPhone reaches your Mac."
        guard on, let token else { return needsRegistration }
        do {
            try await push.requestHandoff(link, token: token, environment: .thisBuild, topic: Self.topic, prefs: prefs)
            return nil
        } catch PushClientError.notRegistered {
            return needsRegistration
        } catch PushClientError.unsupported {
            return "Inbox on your Mac doesn't support notifications yet. Update it to send links."
        } catch PushClientError.invalidHandoffLink {
            return "This link can't be sent to your Mac."
        } catch {
            return "Couldn't send the link to your Mac. Try again."
        }
    }

    // MARK: VIPs

    func isVIP(_ address: String) -> Bool { prefs.isVIP(address) }

    func toggleVIP(_ address: String) {
        update { p in
            if p.isVIP(address) { p.removeVIP(address) } else { p.addVIP(address) }
        }
    }

    /// "Notify Me About This Sender" in a conversation's More menu (not in the demo).
    var menuExtras: [ConversationMenuExtra] {
        [ConversationMenuExtra(id: "vip", label: { [weak self] conversation in
            guard let self, self.available, let address = conversation.latestSenderAddress else { return nil }
            return self.isVIP(address) ? ("Stop VIP Alerts for This Sender", "bell.slash") : ("Notify Me About This Sender", "bell")
        }, action: { [weak self] conversation in
            guard let self, let address = conversation.latestSenderAddress else { return }
            self.toggleVIP(address)
        })]
    }

    // MARK: Delivered notifications

    private func clearDelivered() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllDeliveredNotifications()
        try? await center.setBadgeCount(0)
    }

    // MARK: Categories and actions

    static var categories: Set<UNNotificationCategory> {
        func action(_ a: PushPayload.Action) -> UNNotificationAction {
            let icon: String
            switch a {
            case .markRead: icon = "envelope.open"
            case .markDone: icon = "checkmark"
            case .reply: icon = "arrowshape.turn.up.left"
            }
            // In the background, but only on an unlocked iPhone: the actions change mail.
            let options: UNNotificationActionOptions = a.inBackground ? [.authenticationRequired] : [.foreground]
            return UNNotificationAction(identifier: a.rawValue, title: a.title, options: options, icon: UNNotificationActionIcon(systemImageName: icon))
        }
        return Set(PushPayload.Category.allCases.map {
            UNNotificationCategory(identifier: $0.rawValue, actions: $0.actions.map(action), intentIdentifiers: [], options: [])
        })
    }

    /// A tap: the conversation (marked read as it opens), or for a summary its account's inbox.
    fileprivate func opened(_ target: PushPayload.Target?, account: String?, reply: Bool) async {
        if let target {
            opener.open(.conversation(PushLink.conversationID(target), account: PushLink.accountID(target), reply: reply,
                                      message: PushLink.messageID(target)))
        } else if let account {
            opener.open(.place(.inbox(InboxUI.AccountID(account))))
        } else {
            opener.open(.place(.allInboxes))
        }
    }

    /// Mark as Read or Mark Done, without opening the app: through the paired Mac with the saved
    /// session. When that can't be done (no session, the Mac out of reach, the account read-only),
    /// a notification says so, and tapping it opens the conversation.
    fileprivate func perform(_ action: PushPayload.Action, on target: PushPayload.Target) async {
        if let session, session.phase == .starting {
            await restoreOnce { await session.restore() }
        }
        guard let live = session?.service as? LiveMailService else {
            await couldNot(action, target)
            return
        }
        let id = PushLink.conversationID(target)
        do {
            switch action {
            case .markRead: try await live.setRead([id], read: true)
            case .markDone: _ = try await live.archive(id)
            case .reply: break
            }
        } catch {
            await couldNot(action, target)
        }
    }

    private func couldNot(_ action: PushPayload.Action, _ target: PushPayload.Target) async {
        let content = UNMutableNotificationContent()
        content.body = "\(action == .markDone ? "Mark Done" : "Mark as Read") didn't reach your Mac. Open the message to try again."
        content.userInfo = [PushPayload.accountKey: target.account, PushPayload.conversationKey: target.conversation]
        content.threadIdentifier = target.account
        let request = UNNotificationRequest(identifier: "couldnot-\(target.conversation)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}

extension NotificationCoordinator: UNUserNotificationCenterDelegate {
    /// While the app is open: a banner only when the conversation isn't on screen already.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let target = PushPayload.Target(userInfo: info)
        let filedIn = info[PushPayload.filedInKey] as? String
        let showing = await MainActor.run {
            if let folder = filedIn, !folder.isEmpty {
                self.opener.expectMove(folder: folder)
            }
            return target.map { self.opener.isShowing(PushLink.conversationID($0)) } ?? false
        }
        return showing ? [] : [.banner, .list, .sound, .badge]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let target = PushPayload.Target(userInfo: info)
        let account = info[PushPayload.accountKey] as? String
        let identifier = response.actionIdentifier
        switch PushPayload.Action(rawValue: identifier) {
        case .markRead?, .markDone?:
            guard let target, let action = PushPayload.Action(rawValue: identifier) else { return }
            await perform(action, on: target)
        case .reply?:
            await opened(target, account: account, reply: true)
        case nil:
            if identifier == UNNotificationDismissActionIdentifier { return }
            await opened(target, account: account, reply: false)
        }
    }
}

/// The token iOS gives, and the coordinator in place before launch ends.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NotificationCoordinator.shared.didRegister(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        NotificationCoordinator.shared.didFailToRegister(error: error)
    }
}
