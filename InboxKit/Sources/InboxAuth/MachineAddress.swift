import Foundation

extension MacRoster {
    /// Only a route advertised by the trusted roster may use public CA trust.
    /// A custom LAN or VPN address must present the selected machine's own key.
    public func machineEndpoint(_ address: String, for id: String) -> AuthEndpoint? {
        guard let machine = server(id), let pin = Base64URL.decode(machine.key) else { return nil }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = text.contains("://") ? text : "https://" + text
        guard let direct = AuthEndpoint(url: url, trust: .key, serverID: id, pin: pin) else { return nil }
        return endpoints(for: id).first { $0.baseURL == direct.baseURL } ?? direct
    }
}
