import Foundation

/// The labels (folders) shown as tabs at the top of the inbox, beside Important and Other, in the
/// order they were pinned. Kept on this iPhone (UserDefaults).
public enum PinnedLabels {
    public static let key = "BoxMail.pinnedLabels"
    public static let pin = "Show at top"
    public static let unpin = "Remove from top"

    public static func current(_ defaults: UserDefaults = .standard) -> [String] {
        (defaults.string(forKey: key) ?? "").split(separator: "\n").map(String.init)
    }

    public static func set(_ ids: [String], _ defaults: UserDefaults = .standard) {
        defaults.set(ids.joined(separator: "\n"), forKey: key)
    }

    public static func contains(_ label: LabelID, _ defaults: UserDefaults = .standard) -> Bool {
        current(defaults).contains(label.rawValue)
    }

    public static func toggle(_ label: LabelID, _ defaults: UserDefaults = .standard) {
        var ids = current(defaults)
        if let i = ids.firstIndex(of: label.rawValue) { ids.remove(at: i) } else { ids.append(label.rawValue) }
        set(ids, defaults)
    }
}
