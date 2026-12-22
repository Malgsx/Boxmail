import Foundation
import InboxAuth

/// The person's fallback pick: which of their Macs to go to first when the preferred one (their
/// pick, else the automatic choice) stops answering. Kept in the roster (`MacRoster.fallback`),
/// so it lasts across launches.
///
/// - On failover the fallback is tried first; if it doesn't let this iPhone in, the other Macs are
///   tried as before (`MacRoster.failoverOrder`).
/// - Going back to the preferred Mac once it answers and is in step is unchanged.
/// - The preferred Mac can't be the fallback. If it becomes the preferred one later (the person picks
///   it, or the automatic choice moves to it), the fallback pick is set aside: `fallbackServerID` reads
///   nil and failover ignores it. It counts again once the preferred Mac is another one. A Mac that
///   leaves the mesh takes its fallback pick with it.
extension AppSession {
    /// The Mac to go to first when the preferred one stops answering; nil to choose automatically
    /// (also while the pick is set aside because it's the preferred Mac, and while the mail isn't open).
    public var fallbackServerID: String? {
        guard phase == .mail else { return nil }
        return roster?.activeFallback
    }

    /// The Macs that may be picked as the fallback, in `pairedMacs` order: every one but the preferred Mac.
    public var fallbackCandidates: [PairedMac] {
        guard let roster else { return [] }
        return pairedMacs.filter { roster.canBeFallback($0.id) }
    }

    /// Keeps `id` as the fallback pick, or nil to choose automatically. Takes effect at once and is
    /// saved right away; nothing moves now. Returns false, leaving the pick as it was, when the mail
    /// isn't open, `id` isn't one of the person's Macs, or it's the preferred Mac.
    @discardableResult
    public func setFallbackServer(_ id: String?) -> Bool {
        guard phase == .mail, var next = roster else { return false }
        if let id {
            guard next.canBeFallback(id) else { return false }
        }
        guard next.fallback != id else { return true }
        next.fallback = id
        do {
            try MacRosterStore(stores.roster).save(next)
        } catch {
            failoverProblem = "Couldn’t save the fallback on this iPhone. Try again."
            return false
        }
        roster = next
        return true
    }
}
