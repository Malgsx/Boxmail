import Foundation

/// "New messages from": the account a new message starts from without asking, kept on this
/// iPhone (UserDefaults). None: with several accounts that can send, the person is asked.
public enum DefaultSender {
    public static let key = "BoxMail.defaultSender"
    public static let title = "New messages from"
    public static let ask = "Ask each time"

    public static func current(_ defaults: UserDefaults = .standard) -> AccountID? {
        guard let raw = defaults.string(forKey: key), !raw.isEmpty else { return nil }
        return AccountID(raw)
    }

    public static func set(_ account: AccountID?, _ defaults: UserDefaults = .standard) {
        defaults.set(account?.rawValue ?? "", forKey: key)
    }
}
