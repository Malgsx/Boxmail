import CryptoKit
import Foundation

public enum AuthError: String, Error, LocalizedError, Sendable {
    case invalidPairingLink
    case invalidDeviceName
    case pairingCodeUnavailable
    case invalidSignature
    case unknownOrRemovedDevice
    /// The server rejected a proof; the wire response cannot identify a spent nonce separately.
    case keySessionRejected
    case staleList
    /// The Mac has no list of devices to look this one up in, for now or until someone sees to it.
    /// It says nothing of this device.
    case listUnavailable
    case rateLimited
    case signedOutEverywhere
    case notSignedIn
    case alreadyPaired
    case operationInProgress
    case noUsableEndpoint
    case unsupportedProtocol
    case invalidResponse
    case responseTooLarge
    case networkFailure
    case serverRejected
    case remoteSignOutUnconfirmed
    case secureStorageFailure
    case secureStorageTemporarilyUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidPairingLink: "This is not a valid Inbox pairing link."
        case .invalidDeviceName: "This device name is too long."
        case .pairingCodeUnavailable: "This pairing code is invalid, used, or expired."
        case .invalidSignature: "Inbox rejected the device’s signature."
        case .unknownOrRemovedDevice: "This Mac no longer recognizes the device. Pair again."
        case .keySessionRejected: "Inbox rejected the key session. The challenge may have expired or been used."
        case .staleList: "This Mac’s device list is out of date."
        case .listUnavailable: "This Mac can’t check its device list right now."
        case .rateLimited: "Inbox is limiting sign-in attempts. Try again later."
        case .signedOutEverywhere: "This device has been signed out on all Macs."
        case .notSignedIn: "Sign in to Inbox first."
        case .alreadyPaired: "This app is already paired."
        case .operationInProgress: "Another sign-in operation is in progress."
        case .noUsableEndpoint: "There is no usable Inbox address."
        case .unsupportedProtocol: "This Mac uses an unsupported Inbox protocol."
        case .invalidResponse: "Inbox returned an invalid response."
        case .responseTooLarge: "Inbox returned too much data."
        case .networkFailure: "The Inbox connection failed."
        case .serverRejected: "Inbox declined the request."
        case .remoteSignOutUnconfirmed: "Signed out on this device. Sign-out on the Macs could not be confirmed."
        case .secureStorageFailure: "Inbox could not access secure storage."
        case .secureStorageTemporarilyUnavailable: "Inbox could not access secure storage right now."
        }
    }

    /// Whether a Mac that answered won't sign this device in, though it doesn't say that the device was
    /// removed: another of the person's Macs may.
    public var isRefusal: Bool {
        switch self {
        case .staleList, .listUnavailable, .rateLimited, .keySessionRejected, .serverRejected: true
        default: false
        }
    }
}

public enum Base64URL: Sendable {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Accepts canonical base64url with optional RFC 4648 padding.
    public static func decode(_ text: String) -> Data? {
        let body = text.prefix { isAlphabet($0.asciiValue) }
        let padding = (4 - body.utf8.count % 4) % 4
        let suffix = text.dropFirst(body.count)
        guard padding != 3, suffix.isEmpty || suffix == String(repeating: "=", count: padding) else {
            return nil
        }
        let standard = body.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: padding)
        guard let data = Data(base64Encoded: standard), encode(data) == body else { return nil }
        return data
    }

    static func isAlphabet(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (65...90).contains(byte) || (97...122).contains(byte)
            || (48...57).contains(byte) || byte == 45 || byte == 95
    }
}

public enum DeviceIdentity: Sendable {
    /// Hashes the full 65-byte X9.63 point, including its leading 0x04 byte.
    public static func id(for publicKey: Data) throws -> String {
        guard publicKey.count == 65, publicKey.first == 4,
              (try? P256.Signing.PublicKey(x963Representation: publicKey)) != nil else {
            throw AuthError.invalidResponse
        }
        return SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", Int($0)) }.joined()
    }

    static func isDeviceID(_ text: String) -> Bool {
        text.utf8.count == 16 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isServerID(_ text: String) -> Bool {
        text.utf8.count == 18 && text.hasPrefix("s_") && isDeviceID(String(text.dropFirst(2)))
    }
}

enum Proof {
    // inbox-mesh/src/identity.rs: pairing_proof, device_proof, key_claim_proof
    static func pairing(serverID: String, code: String, host: String) -> Data {
        Data("inbox-device-pair-v1\n\(serverID)\n\(code)\n\(host)".utf8)
    }

    static func session(serverID: String, nonce: Data, host: String) -> Data {
        Data("inbox-device-session-v1\n\(serverID)\n\(Base64URL.encode(nonce))\n\(host)".utf8)
    }

    static func claim(serverID: String, deviceID: String, host: String) -> Data {
        Data("inbox-device-key-v1\n\(serverID)\n\(deviceID)\n\(host)".utf8)
    }
}

struct ServiceOrigin: Sendable, Equatable {
    let url: URL
    let host: String
    let authority: String
    let isTLS: Bool

    init?(_ components: URLComponents) {
        guard let scheme = components.scheme?.lowercased(),
              let rawHost = components.percentEncodedHost, let host = components.host?.lowercased(),
              rawHost.lowercased() == host,
              Self.isHost(host),
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil,
              let authority = components.string?.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
                  .dropFirst(2).first else { return nil }
        var port = components.port
        // Foundation reports nil for an absent, empty, or overflowing port.
        guard port.map({ (1...65535).contains($0) }) ?? (authority == rawHost) else { return nil }
        switch scheme {
        case "https":
            if port == 443 { port = nil }
        #if DEBUG
        case "http" where host == "127.0.0.1" && port != nil:
            break
        #endif
        default:
            return nil
        }
        var origin = URLComponents()
        origin.scheme = scheme
        origin.host = host
        origin.port = port
        guard let url = origin.url else { return nil }
        self.url = url
        self.host = host
        self.authority = port.map { "\(host):\($0)" } ?? host
        self.isTLS = scheme == "https"
    }

    private static func isHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2, labels.last != "localhost" else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { Base64URL.isAlphabet($0) && $0 != 95 }
        }
    }
}

/// A validated, single-use pairing link. The original URL and its code are not public properties.
public final class PairingLink: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let baseURL: URL
    /// Supply this only if available from the Mac separately; upstream QR/link URLs omit it.
    public let serverID: String?
    public var description: String { "Inbox pairing link" }
    public var debugDescription: String { description }

    let origin: ServiceOrigin
    private let secret: Secret

    public init(_ text: String, serverID: String? = nil) throws {
        let prefix = "/auth/connect/"
        guard text.utf8.count <= 2_048,
              text.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
              let components = URLComponents(string: text), let origin = ServiceOrigin(components),
              components.percentEncodedPath.hasPrefix(prefix),
              serverID.map(DeviceIdentity.isServerID) ?? true else {
            throw AuthError.invalidPairingLink
        }
        let code = components.percentEncodedPath.utf8.dropFirst(prefix.utf8.count)
        guard code.count == 22, code.allSatisfy({ Base64URL.isAlphabet($0) }) else {
            throw AuthError.invalidPairingLink
        }
        self.origin = origin
        self.baseURL = origin.url
        self.serverID = serverID
        self.secret = Secret(Data(code))
    }

    public convenience init(_ url: URL, serverID: String? = nil) throws {
        try self.init(url.absoluteString, serverID: serverID)
    }

    func consumeCode<T>(_ use: (String) throws -> T) throws -> T {
        try secret.consume(use)
    }

    private final class Secret: @unchecked Sendable {
        private let lock = NSLock()
        private var code: Data

        init(_ code: Data) { self.code = code }
        deinit { code.resetBytes(in: code.indices) }

        func consume<T>(_ use: (String) throws -> T) throws -> T {
            try lock.withLock {
                guard !code.isEmpty else { throw AuthError.pairingCodeUnavailable }
                defer {
                    code.resetBytes(in: code.indices)
                    code.removeAll(keepingCapacity: false)
                }
                return try use(String(decoding: code, as: UTF8.self))
            }
        }
    }
}
