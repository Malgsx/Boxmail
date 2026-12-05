import Foundation

/// One new message as the notifier sees it (Crypt's `NewMailAnywhere` item, reduced to what the
/// rules read).
public struct ArrivalFacts: Sendable, Equatable {
    public var account: String
    /// Crypt's category for its conversation ("People", "Newsletters", "Notifications"...).
    public var category: String?
    /// One of its copies is in an inbox now.
    public var inbox: Bool
    public var address: String?
    /// When it arrived on the Mac.
    public var arrived: Date

    public init(account: String, category: String?, inbox: Bool, address: String?, arrived: Date) {
        self.account = account
        self.category = category
        self.inbox = inbox
        self.address = address
        self.arrived = arrived
    }

    public var fromPeople: Bool { category == "People" }
}

/// Whether one new message alerts one iPhone.
public enum PushDecision: Sendable, Equatable {
    case alert
    case skip
    /// Not yet: where it ends up decides, and a filter may still move it (`PushRules.settle`).
    case wait
}

public enum PushRules {
    /// How long after arriving a message's place is taken as settled: a triage service files new
    /// mail within seconds, and a sync may bring a message's All Mail copy before its inbox copy.
    public static let settle: TimeInterval = 20

    /// The rule. Off, or its account off: never. A VIP: always. Then the account's choice:
    /// everything, people (Crypt's People category, wherever filed), inbox and people (people at
    /// once; anything else once settled, if it's still in an inbox), VIPs only.
    ///
    /// `inboxSettle`: how long a message already in an inbox waits instead (the notifier passes 0
    /// for a lone new message to an idle device, so it alerts at once). One not in an inbox yet
    /// always waits the full `settle`: its inbox copy may still come.
    public static func decide(_ m: ArrivalFacts, prefs: PushPreferences, now: Date, settle: TimeInterval = PushRules.settle,
                              inboxSettle: TimeInterval? = nil) -> PushDecision {
        guard prefs.enabled else { return .skip }
        let account = prefs.account(m.account)
        guard account.enabled else { return .skip }
        if prefs.isVIP(m.address) { return .alert }
        switch account.alerts {
        case .everything: return .alert
        case .people: return m.fromPeople ? .alert : .skip
        case .vipOnly: return .skip
        case .inboxAndPeople:
            if m.fromPeople { return .alert }
            let age = now.timeIntervalSince(m.arrived)
            if m.inbox, let quick = inboxSettle, age >= quick { return .alert }
            guard age >= settle else { return .wait }
            return m.inbox ? .alert : .skip
        }
    }

    /// Whether a message still unread counts on the badge: what alerts, as it stands now.
    public static func counts(_ m: ArrivalFacts, prefs: PushPreferences) -> Bool {
        decide(m, prefs: prefs, now: .distantFuture, settle: 0) == .alert
    }
}
