import Foundation

/// The drawer's folders with some folded away: a folder's children follow it one level deeper
/// (the service's sidebar order), so folding one hides every row after it that is deeper.
public enum FolderTree {
    public struct Row: Identifiable, Hashable, Sendable {
        public var label: MailLabel
        public var hasChildren: Bool
        public var collapsed: Bool
        public var id: LabelID { label.id }
        /// What the row says: its own name under a parent, the whole name at the top.
        public var title: String { label.leaf.flatMap { $0.isEmpty ? nil : $0 } ?? label.name }
    }

    public static func rows(_ labels: [MailLabel], collapsed: Set<String>) -> [Row] {
        var out: [Row] = []
        var hiddenBelow: Int?
        for (i, label) in labels.enumerated() {
            if let d = hiddenBelow {
                if label.depth > d { continue }
                hiddenBelow = nil
            }
            let hasChildren = i + 1 < labels.count && labels[i + 1].depth > label.depth
            let isCollapsed = hasChildren && collapsed.contains(label.id.rawValue)
            if isCollapsed { hiddenBelow = label.depth }
            out.append(Row(label: label, hasChildren: hasChildren, collapsed: isCollapsed))
        }
        return out
    }
}

/// Which folders and sections are folded, kept between launches.
public struct FoldedFolders: Sendable, Equatable {
    public static let defaultsKey = "folders.folded"
    public private(set) var ids: Set<String>

    public init(ids: Set<String> = []) { self.ids = ids }

    public init(defaults: UserDefaults) {
        ids = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    public func contains(_ id: String) -> Bool { ids.contains(id) }

    public mutating func toggle(_ id: String) {
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(ids.sorted(), forKey: Self.defaultsKey)
    }

    /// The id a whole account's folder section folds under.
    public static func section(_ account: AccountID) -> String { "section:" + account.rawValue }
}
