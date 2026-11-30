import Foundation

/// What one iPhone wants to be told about, kept on the Mac with its push registration
/// (`PUT /api/push`, `prefs`) so the notifier there applies it. The app edits it in Settings;
/// the notifier (box-mail/notifier) reads it. Both use this one type, so the JSON can't drift.
///
/// Defaults (see `Alerts.inboxAndPeople`): alert for what lands in an inbox, and for mail from
/// people wherever a filter filed it. That keeps an account whose inbox a triage service empties
/// (Gmail with Cora) from going silent, without alerting for every newsletter it files.
public struct PushPreferences: Codable, Equatable, Sendable {
    /// Which mail of an account alerts.
    public enum Alerts: String, Codable, CaseIterable, Sendable {
        /// Every new unread message, wherever it's filed (never spam or trash).
        case everything
        /// New mail that stays in the inbox, and mail from people (Crypt's People category)
        /// wherever it's filed. The default.
        case inboxAndPeople
        /// Mail from people (Crypt's People category) wherever it's filed.
        case people
        /// Only VIP senders.
        case vipOnly

        public var title: String {
            switch self {
            case .everything: "Everything"
            case .inboxAndPeople: "Inbox and people"
            case .people: "People only"
            case .vipOnly: "VIPs only"
            }
        }

        /// One line under the choice in Settings.
        public var detail: String {
            switch self {
            case .everything: "Every new message, wherever it's filed. Never spam or trash."
            case .inboxAndPeople: "New mail that stays in the inbox, and mail from people wherever it's filed."
            case .people: "Mail from people, wherever it's filed. Not newsletters, notifications or promotions."
            case .vipOnly: "Only the senders in VIPs."
            }
        }
    }

    public struct Account: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var alerts: Alerts

        public init(enabled: Bool = true, alerts: Alerts = .inboxAndPeople) {
            self.enabled = enabled
            self.alerts = alerts
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
            // A choice this build doesn't know (a newer app's) falls back to the default.
            alerts = (try? c.decodeIfPresent(Alerts.self, forKey: .alerts)) ?? .inboxAndPeople
        }
    }

    /// The layout's version.
    public var v: Int
    /// The whole switch: off, nothing alerts and the badge is cleared.
    public var enabled: Bool
    /// Off: an alert says only "New message in <account>"; no sender or subject leaves the Mac.
    public var previews: Bool
    /// Per account, by its id on the Mac ("gmail", "nightmail"). One not listed uses `Account()`.
    public var accounts: [String: Account]
    /// Addresses that always alert (lowercased), unless their account or everything is off.
    public var vip: [String]

    public static let currentVersion = 1
    /// The most VIPs kept (the Mac takes 16 KiB of preferences).
    public static let maxVIPs = 200

    public init(enabled: Bool = true, previews: Bool = true, accounts: [String: Account] = [:], vip: [String] = []) {
        v = Self.currentVersion
        self.enabled = enabled
        self.previews = previews
        self.accounts = accounts
        self.vip = Self.cleaned(vip)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = (try? c.decodeIfPresent(Int.self, forKey: .v)) ?? Self.currentVersion
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        previews = (try? c.decodeIfPresent(Bool.self, forKey: .previews)) ?? true
        accounts = (try? c.decodeIfPresent([String: Account].self, forKey: .accounts)) ?? [:]
        vip = Self.cleaned((try? c.decodeIfPresent([String].self, forKey: .vip)) ?? [])
    }

    public func account(_ id: String) -> Account {
        accounts[id] ?? Account()
    }

    public mutating func set(_ account: Account, for id: String) {
        accounts[id] = account
    }

    public func isVIP(_ address: String?) -> Bool {
        guard let address = address.map(Self.normalized), !address.isEmpty else { return false }
        return vip.contains(address)
    }

    /// Adds an address to VIPs: whether it was new.
    @discardableResult
    public mutating func addVIP(_ address: String) -> Bool {
        let a = Self.normalized(address)
        guard Self.looksLikeAddress(a), !vip.contains(a), vip.count < Self.maxVIPs else { return false }
        vip.append(a)
        vip.sort()
        return true
    }

    public mutating func removeVIP(_ address: String) {
        let a = Self.normalized(address)
        vip.removeAll { $0 == a }
    }

    public static func normalized(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func looksLikeAddress(_ a: String) -> Bool {
        let parts = a.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && a.count <= 254 && !a.contains(" ")
    }

    static func cleaned(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for a in list.map(normalized) where looksLikeAddress(a) && seen.insert(a).inserted {
            out.append(a)
            if out.count == maxVIPs { break }
        }
        return out.sorted()
    }

    /// The JSON object the Mac keeps.
    public func jsonObject() throws -> [String: Any] {
        let data = try JSONEncoder().encode(self)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
