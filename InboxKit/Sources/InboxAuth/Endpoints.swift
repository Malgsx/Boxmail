import Foundation
import Security

/// The fields of GET /api/mesh needed by authentication. Supply lists obtained over a trusted connection.
public struct AuthMesh: Decodable, Sendable {
    public let answeringServerID: String
    public let servers: [Server]
    public let devices: [Device]

    enum CodingKeys: String, CodingKey {
        case answeringServerID = "self"
        case servers, devices
    }

    public struct Server: Decodable, Sendable {
        public let id: String
        public let key: String
        public let state: String
        public let addresses: [Address]
        public let protocolVersion: Int

        enum CodingKeys: String, CodingKey {
            case id, key, state, addresses
            case protocolVersion = "protocol"
        }
    }

    public struct Address: Decodable, Sendable {
        public let url: String
        public let trust: String
    }

    public struct Device: Decodable, Sendable {
        public let id: String
        public let removedMilliseconds: Int64?

        enum CodingKeys: String, CodingKey {
            case id
            case removedMilliseconds = "removed_ms"
        }
    }
}

public enum EndpointTrust: String, Codable, Sendable {
    case local, key, web
}

public struct AuthEndpoint: Equatable, Sendable {
    public var baseURL: URL { origin.url }
    public let serverID: String
    public let trust: EndpointTrust
    let origin: ServiceOrigin
    let pin: Data?

    init?(url: String, trust: EndpointTrust, serverID: String, pin: Data?) {
        guard DeviceIdentity.isServerID(serverID), url.utf8.count <= 2_048,
              url.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
              var components = URLComponents(string: url),
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else { return nil }
        switch components.scheme?.lowercased() {
        case "ws": components.scheme = "http"
        case "wss": components.scheme = "https"
        default: break
        }
        guard let origin = ServiceOrigin(components) else { return nil }
        switch trust {
        case .key:
            guard origin.isTLS, let pin, let hash = try? DeviceIdentity.id(for: pin),
                  serverID == "s_\(hash)" else { return nil }
        case .web:
            guard origin.isTLS, pin == nil else { return nil }
        case .local:
            guard !origin.isTLS, pin == nil else { return nil }
        }
        self.origin = origin
        self.serverID = serverID
        self.trust = trust
        self.pin = pin
    }
}

public enum EndpointSelector: Sendable {
    /// Prefers the chosen Mac (otherwise the answering Mac), preserving the mesh order for the
    /// other Macs and the advertised address order for each. Does not discard unreachable Macs.
    public static func candidates(in mesh: AuthMesh, preferredServerID: String? = nil) -> [AuthEndpoint] {
        let preferred = preferredServerID ?? mesh.answeringServerID
        // The mesh caps membership at 64 and can include one additional removed answering Mac.
        let advertised = mesh.servers.prefix(65)
        let servers = advertised.filter { $0.id == preferred } + advertised.filter { $0.id != preferred }
        return servers
            .filter { ["here", "connected", "unreachable"].contains($0.state) && $0.protocolVersion == 1 }
            .flatMap { server in
                server.addresses.prefix(9).compactMap { address in
                    guard let trust = EndpointTrust(rawValue: address.trust) else { return nil }
                    var pin: Data?
                    if trust == .key {
                        guard server.key.utf8.count == 87, let decoded = Base64URL.decode(server.key) else {
                            return nil
                        }
                        pin = decoded
                    }
                    return AuthEndpoint(url: address.url, trust: trust, serverID: server.id, pin: pin)
                }
            }
    }
}

public enum TLSPinDecision: Equatable, Sendable {
    case useSystemTrust
    case acceptPinnedKey
    case reject

    public static func evaluate(trust: EndpointTrust, expectedKey: Data?, leafKey: Data?) -> Self {
        if trust == .web { return .useSystemTrust }
        guard trust == .key, let expectedKey, let leafKey,
              expectedKey.count == 65, leafKey.count == 65,
              expectedKey.first == 4, leafKey.first == 4 else { return .reject }
        let difference = zip(expectedKey, leafKey).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        return difference == 0 ? .acceptPinnedKey : .reject
    }
}

/// Use a separate session per endpoint. Redirects are always declined.
public final class InboxTLSDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let origin: ServiceOrigin
    private let trust: EndpointTrust
    private let pin: Data?

    public init(endpoint: AuthEndpoint) {
        origin = endpoint.origin
        trust = endpoint.trust
        pin = endpoint.pin
    }

    init(pairingOrigin: ServiceOrigin) {
        origin = pairingOrigin
        trust = pairingOrigin.isTLS ? .web : .local
        pin = nil
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    public func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if trust == .web {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard trust == .key, space.host.lowercased() == origin.host,
              space.port == (origin.url.port ?? 443), let serverTrust = space.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Do not fetch issuers or revocation metadata for this self-signed leaf.
        _ = SecTrustSetNetworkFetchAllowed(serverTrust, false)
        guard let certificates = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = certificates.first, let key = SecCertificateCopyKey(leaf),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              attributes[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeECSECPrimeRandom as String,
              attributes[kSecAttrKeySizeInBits as String] as? Int == 256,
              let keyBytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              TLSPinDecision.evaluate(trust: trust, expectedKey: pin, leafKey: keyBytes) == .acceptPinnedKey else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: serverTrust))
    }
}
