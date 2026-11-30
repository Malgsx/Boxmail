import Foundation

/// "Most recent message on top": how a conversation is ordered, kept on this iPhone
/// (UserDefaults). On by default, as in Apple Mail's setting of that name.
public enum MessageOrder {
    public static let key = "BoxMail.mostRecentOnTop"
    public static let defaultValue = true
    public static let title = "Most recent message on top"

    public static func newestFirst(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }

    public static func set(newestFirst: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(newestFirst, forKey: key)
    }
}
