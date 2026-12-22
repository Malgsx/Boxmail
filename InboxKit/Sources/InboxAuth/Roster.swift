import Foundation

/// The person's Macs as this iPhone last heard of them (`GET /api/mesh`), kept beside the session
/// in the same protected storage: which Macs there are, their keys, names and addresses, which one
/// leads each account and how the others stand. What the app falls back to when the Mac in use
/// stops answering, and how it picks the Mac to go back to.
///
/// Trust: a list is taken only from a Mac the roster already holds (at first, the Mac this iPhone
/// paired with), read over a signed-in session held to that Mac's own trust (`SessionManager.mesh()`).
/// Membership is the signed list's: a Mac it no longer names, or names as removed, is dropped.
public struct MacRoster: Codable, Equatable, Sendable {
    public struct Address: Codable, Equatable, Sendable {
        public var url: String
        public var trust: String
        public var via: String?
    }

    public struct Server: Codable, Equatable, Sendable {
        public var id: String
        public var key: String
        public var name: String
        public var kind: String?
        public var state: String
        public var addresses: [Address]
    }

    public struct Standing: Codable, Equatable, Sendable {
        public var server: String
        public var role: String?
        public var behindMilliseconds: Int64?
        public var copying: Bool
    }

    public struct Account: Codable, Equatable, Sendable {
        public var id: String
        public var lead: String?
        public var servers: [Standing]
    }

    /// The mesh's id, when the Macs say it.
    public var mesh: String?
    /// The Mac this iPhone paired with.
    public var paired: String
    public var servers: [Server]
    public var accounts: [Account]
    /// Per Mac, the address that last worked.
    public var good: [String: String]
    /// Whether the Macs list this iPhone's key, so it can sign in to any of them.
    public var keyListed: Bool
    /// The Mac the person picked in Settings, when they did: preferred over the automatic choice
    /// while it is in the roster. Nil (choose automatically) in rosters saved before it existed.
    public var chosen: String?
    /// The Mac the person picked in Settings to go to first when the preferred Mac stops answering;
    /// the rest follow in `failoverOrder`. Kept while that Mac is in the roster, but only acted on
    /// while it isn't the preferred Mac itself (`activeFallback`): an automatic choice that moves to
    /// it leaves the pick waiting, so it counts again when the choice moves away. Nil (choose
    /// automatically) in rosters saved before it existed.
    public var fallback: String?
    /// Per Mac, an address the person entered by hand (its `baseURL.absoluteString`), tried as a
    /// direct way held to that Mac's own key. Nil in rosters saved before it existed.
    public var directRoutes: [String: String]?

    public init(mesh: String?, paired: String, servers: [Server], accounts: [Account], good: [String: String],
                keyListed: Bool, chosen: String? = nil, fallback: String? = nil, directRoutes: [String: String]? = nil) {
        self.mesh = mesh
        self.paired = paired
        self.servers = servers
        self.accounts = accounts
        self.good = good
        self.keyListed = keyListed
        self.chosen = chosen
        self.fallback = fallback
        self.directRoutes = directRoutes
    }

    private enum CodingKeys: String, CodingKey {
        case mesh, paired, servers, accounts, good, keyListed, chosen, fallback, directRoutes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mesh = try c.decodeIfPresent(String.self, forKey: .mesh)
        paired = try c.decode(String.self, forKey: .paired)
        servers = try c.decode([Server].self, forKey: .servers)
        accounts = try c.decode([Account].self, forKey: .accounts)
        good = try c.decode([String: String].self, forKey: .good)
        keyListed = try c.decode(Bool.self, forKey: .keyListed)
        // Rosters kept before a Mac could be picked have no `chosen`: automatic.
        chosen = try c.decodeIfPresent(String.self, forKey: .chosen)
        // Likewise `fallback`: none picked.
        fallback = try c.decodeIfPresent(String.self, forKey: .fallback)
        directRoutes = try c.decodeIfPresent([String: String].self, forKey: .directRoutes)
    }

    /// A Mac's copy is in step when it is this close behind (upstream's `IN_STEP_MS`).
    public static let inStepMilliseconds: Int64 = 5_000

    /// What `view` (told by `toldBy` over an authenticated session) makes of `existing`; nil when
    /// the teller isn't a Mac this iPhone already trusts, so nothing it says is taken.
    public static func taking(
        _ view: AuthMesh, toldBy: String, deviceID: String, over existing: MacRoster?, paired: String
    ) -> MacRoster? {
        guard view.answeringServerID == toldBy else { return nil }
        let trusted = existing.map { roster in roster.paired == toldBy || roster.servers.contains { $0.id == toldBy } }
            ?? (toldBy == paired)
        guard trusted else { return nil }
        let teller = view.servers.first { $0.id == toldBy }
        // A Mac that was itself removed from the others can vouch for none of them.
        if teller?.state == "removed" {
            guard var kept = existing else { return nil }
            kept.servers.removeAll { $0.id == toldBy }
            kept.good[toldBy] = nil
            if kept.chosen == toldBy { kept.chosen = nil }
            if kept.fallback == toldBy { kept.fallback = nil }
            kept.directRoutes?[toldBy] = nil
            return kept
        }
        var servers: [Server] = []
        for s in view.servers.prefix(65) where s.state != "removed" && s.protocolVersion == 1 {
            guard Self.keyMatches(id: s.id, key: s.key), !servers.contains(where: { $0.id == s.id }) else { continue }
            let addresses = s.addresses.prefix(9).compactMap { a -> Address? in
                guard EndpointTrust(rawValue: a.trust) != nil, a.via != "loopback" else { return nil }
                return Address(url: a.url, trust: a.trust, via: a.via)
            }
            let name = (s.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            servers.append(Server(id: s.id, key: s.key, name: String(name.prefix(64)), kind: s.kind, state: s.state, addresses: addresses))
        }
        let accounts = (view.accounts ?? []).prefix(256).map { a in
            Account(id: a.id, lead: a.lead, servers: (a.servers ?? []).prefix(65).map {
                Standing(server: $0.server, role: $0.role, behindMilliseconds: $0.behindMilliseconds, copying: $0.copying != nil)
            })
        }
        let ids = Set(servers.map(\.id))
        let listed = view.devices.contains { $0.id == deviceID && $0.removedMilliseconds == nil && ($0.key?.isEmpty == false) }
        return MacRoster(
            mesh: view.mesh ?? existing?.mesh,
            paired: existing?.paired ?? paired,
            servers: servers,
            accounts: Array(accounts),
            good: (existing?.good ?? [:]).filter { ids.contains($0.key) },
            keyListed: listed,
            // The person's pick stands while that Mac is still one of theirs.
            chosen: existing?.chosen.flatMap { ids.contains($0) ? $0 : nil },
            // So does the fallback pick.
            fallback: existing?.fallback.flatMap { ids.contains($0) ? $0 : nil },
            // And the addresses entered by hand, for the Macs still listed.
            directRoutes: existing?.directRoutes?.filter { ids.contains($0.key) }
        )
    }

    /// A server's id is made from its key: one that doesn't match is not taken.
    static func keyMatches(id: String, key: String) -> Bool {
        guard DeviceIdentity.isServerID(id), key.utf8.count == 87, let point = Base64URL.decode(key),
              let hash = try? DeviceIdentity.id(for: point) else { return false }
        return id == "s_\(hash)"
    }

    public func server(_ id: String) -> Server? { servers.first { $0.id == id } }

    public func name(of id: String) -> String? {
        server(id).map(\.name).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: Choosing (upstream's links.rs, for a phone)

    /// A Mac has an account in step: it leads it, or follows it with a whole copy seconds behind.
    public func inStep(_ account: Account, on server: String) -> Bool {
        if account.lead == server { return true }
        guard let s = account.servers.first(where: { $0.server == server }) else { return false }
        return s.role == "follow" && !s.copying && (s.behindMilliseconds ?? .max) < Self.inStepMilliseconds
    }

    /// A Mac has every account in step (or the Macs don't say how they stand for any).
    public func whole(_ server: String) -> Bool {
        accounts.allSatisfy { inStep($0, on: server) }
    }

    public func leads(_ server: String) -> Int {
        accounts.filter { $0.lead == server }.count
    }

    /// The Mac this iPhone belongs on: the one the person picked, while it is in the roster;
    /// otherwise `automaticPreferred`.
    public var preferred: String? {
        if let chosen, servers.contains(where: { $0.id == chosen }) { return chosen }
        return automaticPreferred
    }

    /// The Mac this iPhone would belong on with no pick: the one that leads the most accounts,
    /// desktops first, then the Mac it paired with.
    public var automaticPreferred: String? {
        servers.min { a, b in Self.sortKey(a, self) < Self.sortKey(b, self) }?.id
    }

    /// The fallback pick, while it is in the roster and isn't the preferred Mac; nil otherwise.
    public var activeFallback: String? {
        guard let fallback, canBeFallback(fallback) else { return nil }
        return fallback
    }

    /// Whether `id` may be picked as the fallback: a Mac in the roster other than the preferred one.
    public func canBeFallback(_ id: String) -> Bool {
        id != preferred && !endpoints(for: id).isEmpty
    }

    /// Always-on servers (desktops, Linux/Windows servers, VPS) rank ahead of portables (laptops).
    private static func mobilityRank(_ kind: String?) -> Int {
        kind == "portable" ? 1 : 0
    }

    private static func sortKey(_ s: Server, _ r: MacRoster) -> (Int, Int, Int, String) {
        (-r.leads(s.id), Self.mobilityRank(s.kind), s.id == r.paired ? 0 : 1, s.id)
    }

    /// Where to go when `current` stops answering, in the order to try: servers with every account
    /// in step first, then those not known to be unreachable, those that lead the most, always-on
    /// servers/desktops ahead of portables. A server behind is still tried, last: some mail beats none.
    /// The person's fallback pick (`activeFallback`), when there is one with an address, goes ahead
    /// of all of them, however it stands: they picked it.
    public func failoverOrder(from current: String) -> [String] {
        func key(_ s: Server) -> (Int, Int, Int, Int, String) {
            (whole(s.id) ? 0 : 1, s.state == "unreachable" ? 1 : 0, -leads(s.id), Self.mobilityRank(s.kind), s.id)
        }
        let order = servers.filter { $0.id != current && !endpoints(for: $0.id).isEmpty }
            .sorted { key($0) < key($1) }
            .map(\.id)
        guard let first = activeFallback, order.contains(first) else { return order }
        return [first] + order.filter { $0 != first }
    }

    /// Where to go back to of the app's own accord from `current`: the preferred Mac, once the Mac
    /// in use says it answers and it has every account in step. Never to a Mac behind.
    public func returnTarget(from current: String) -> String? {
        guard let best = preferred, best != current, let s = server(best),
              s.state != "unreachable", !endpoints(for: best).isEmpty, whole(best) else { return nil }
        return best
    }

    /// The ways to one Mac this iPhone may use, the last that worked first, then in the order the
    /// Mac gave: a tunnel's (`web`, the ordinary certificate check) or a direct one held to the
    /// Mac's own key (`key`). An address the person entered for it (`directRoutes`) comes ahead of
    /// the Mac's own, always held to the Mac's key, unless the Mac lists it already.
    public func endpoints(for id: String) -> [AuthEndpoint] {
        guard let s = server(id) else { return [] }
        let pin = Base64URL.decode(s.key)
        let listed = s.addresses.compactMap { a -> AuthEndpoint? in
            guard let trust = EndpointTrust(rawValue: a.trust) else { return nil }
            return AuthEndpoint(url: a.url, trust: trust, serverID: s.id, pin: trust == .key ? pin : nil)
        }
        var all = listed
        if let route = directRoutes?[id], pin != nil,
           let custom = AuthEndpoint(url: route, trust: .key, serverID: s.id, pin: pin),
           !listed.contains(where: { $0.baseURL.absoluteString == custom.baseURL.absoluteString }) {
            all.insert(custom, at: 0)
        }
        guard let last = good[id] else { return all }
        return all.filter { $0.baseURL.absoluteString == last } + all.filter { $0.baseURL.absoluteString != last }
    }

    /// Notes the address that just worked.
    public mutating func worked(_ endpoint: AuthEndpoint) {
        guard server(endpoint.serverID) != nil else { return }
        good[endpoint.serverID] = endpoint.baseURL.absoluteString
    }
}

/// Keeps the roster in a `SessionStore` (the Keychain in the app).
public struct MacRosterStore: Sendable {
    public let store: any SessionStore

    public init(_ store: any SessionStore) { self.store = store }

    public func load() -> MacRoster? {
        guard let bytes = try? store.read(), bytes.count <= 256 * 1024 else { return nil }
        return try? JSONDecoder().decode(MacRoster.self, from: bytes)
    }

    public func save(_ roster: MacRoster?) throws {
        try storageOperation { try store.write(roster.map { try JSONEncoder().encode($0) }) }
    }
}