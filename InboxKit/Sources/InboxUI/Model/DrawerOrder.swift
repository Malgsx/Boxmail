import Foundation
import Observation

/// The order the person gave the drawer's rows by dragging them: the places among themselves, the
/// accounts among themselves, and each account's folders among their siblings. Kept on this
/// iPhone (UserDefaults), one list of stable ids per group. Rows the list doesn't know yet (a new
/// folder) go at the end of their group; ids that are no longer there are forgotten. Signing out or
/// forgetting the Mac resets it.
@MainActor @Observable
public final class DrawerOrder {
    public static let standard = DrawerOrder(defaults: .standard)
    public static let prefix = "BoxMail.drawerOrder."

    public enum Group: Hashable, Sendable {
        case places
        case accounts
        case folders(AccountID)

        public var key: String {
            switch self {
            case .places: "places"
            case .accounts: "accounts"
            case .folders(let a): "folders." + a.rawValue
            }
        }
    }

    @ObservationIgnored public let defaults: UserDefaults
    /// Changes with every saved order, so the drawer redraws.
    public private(set) var revision = 0

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func saved(_ group: Group) -> [String] {
        _ = revision
        return defaults.stringArray(forKey: Self.prefix + group.key) ?? []
    }

    private func save(_ ids: [String], _ group: Group) {
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.prefix + group.key)
        } else {
            defaults.set(ids, forKey: Self.prefix + group.key)
        }
        revision += 1
    }

    // MARK: Applying it

    /// The items in the saved order; those it doesn't name after them, as they came.
    public static func apply<T>(_ items: [T], saved: [String], id: (T) -> String) -> [T] {
        var rank: [String: Int] = [:]
        for (i, s) in saved.enumerated() where rank[s] == nil { rank[s] = i }
        let known = items.filter { rank[id($0)] != nil }.sorted { rank[id($0)]! < rank[id($1)]! }
        return known + items.filter { rank[id($0)] == nil }
    }

    public func places(_ items: [PlaceEntry]) -> [PlaceEntry] {
        Self.apply(items, saved: saved(.places), id: \.place.orderID)
    }

    public func accounts(_ items: [Account]) -> [Account] {
        Self.apply(items, saved: saved(.accounts), id: \.id.rawValue)
    }

    /// An account's folders in its order: siblings sorted among themselves, each folder's own
    /// folders kept right under it.
    public func labels(_ items: [MailLabel], of account: AccountID) -> [MailLabel] {
        Self.orderedLabels(items, saved: saved(.folders(account)))
    }

    // MARK: Folders as a tree

    struct Node {
        var label: MailLabel
        var children: [Node]
    }

    /// The folders as the service lists them (a folder's folders follow it, one deeper) as a tree.
    static func tree(_ labels: [MailLabel]) -> [Node] {
        var i = 0
        func parse(_ minDepth: Int) -> [Node] {
            var out: [Node] = []
            while i < labels.count, labels[i].depth >= minDepth {
                let label = labels[i]
                i += 1
                out.append(Node(label: label, children: parse(label.depth + 1)))
            }
            return out
        }
        var out: [Node] = []
        while i < labels.count { out += parse(labels[i].depth) }
        return out
    }

    static func flatten(_ nodes: [Node]) -> [MailLabel] {
        nodes.flatMap { [$0.label] + flatten($0.children) }
    }

    static func orderedLabels(_ labels: [MailLabel], saved: [String]) -> [MailLabel] {
        func sort(_ nodes: [Node]) -> [Node] {
            apply(nodes, saved: saved, id: \.label.id.rawValue).map { Node(label: $0.label, children: sort($0.children)) }
        }
        return flatten(sort(tree(labels)))
    }

    /// Each folder's parent (nil at the top): folders move only among their siblings.
    public static func parents(_ labels: [MailLabel]) -> [LabelID: LabelID] {
        var out: [LabelID: LabelID] = [:]
        func walk(_ nodes: [Node], parent: LabelID?) {
            for n in nodes {
                if let parent { out[n.label.id] = parent }
                walk(n.children, parent: n.label.id)
            }
        }
        walk(tree(labels), parent: nil)
        return out
    }

    // MARK: Changing it

    /// Moves `id` to where `target` is in the group shown as `current` (ids in their order now).
    /// Saves the whole group, so ids no longer shown are dropped.
    public func move(_ id: String, to target: String, in group: Group, current: [String]) {
        guard id != target, let from = current.firstIndex(of: id), let to = current.firstIndex(of: target) else { return }
        var ids = current
        ids.remove(at: from)
        ids.insert(id, at: to)
        save(ids, group)
    }

    /// Moves a folder to where its sibling `target` is; its own folders go with it. `labels` are
    /// the account's folders in their order now.
    public func moveLabel(_ id: LabelID, to target: LabelID, labels: [MailLabel], of account: AccountID) {
        guard id != target else { return }
        func reorder(_ nodes: [Node]) -> [Node]? {
            let ids = nodes.map(\.label.id)
            if let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) {
                var out = nodes
                let moved = out.remove(at: from)
                out.insert(moved, at: to)
                return out
            }
            for (i, n) in nodes.enumerated() {
                if let inner = reorder(n.children) {
                    var out = nodes
                    out[i].children = inner
                    return out
                }
            }
            return nil
        }
        guard let moved = reorder(Self.tree(labels)) else { return }
        save(Self.flatten(moved).map(\.id.rawValue), .folders(account))
    }

    /// The sibling `id` would swap with going up (-1) or down (+1); nil at the group's end.
    public static func neighbour<T: Equatable>(of id: T, in siblings: [T], by step: Int) -> T? {
        guard let i = siblings.firstIndex(of: id), siblings.indices.contains(i + step) else { return nil }
        return siblings[i + step]
    }

    /// Forgets ids the directory no longer has, and accounts that are gone. Groups the directory
    /// says nothing about this time (no places yet, an account with no folders yet) are left be.
    public func prune(_ directory: MailDirectory) {
        func keep(_ group: Group, _ present: Set<String>) {
            let ids = saved(group)
            guard !ids.isEmpty, !present.isEmpty else { return }
            let kept = ids.filter(present.contains)
            if kept != ids { save(kept, group) }
        }
        keep(.places, Set(directory.places.map(\.place.orderID)))
        keep(.accounts, Set(directory.accounts.map(\.id.rawValue)))
        for account in directory.accounts {
            keep(.folders(account.id), Set(account.labels.map(\.id.rawValue)))
        }
        if !directory.accounts.isEmpty {
            let accounts = Set(directory.accounts.map { Group.folders($0.id).key })
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix + "folders.") {
                if !accounts.contains(String(key.dropFirst(Self.prefix.count))) {
                    defaults.removeObject(forKey: key)
                    revision += 1
                }
            }
        }
    }

    /// Back to the service's own order everywhere (signing out, forgetting the Mac).
    public func reset() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
        revision += 1
    }
}

public extension Place {
    /// A place's id in the drawer's saved order.
    var orderID: String {
        switch self {
        case .allInboxes: "allInboxes"
        case .inbox(let a): "inbox:" + a.rawValue
        case .starred: "starred"
        case .drafts: "drafts"
        case .sent: "sent"
        case .allMail: "allMail"
        case .spam: "spam"
        case .trash: "trash"
        case .label(let a, let l): "label:" + a.rawValue + ":" + l.rawValue
        }
    }
}