import CryptoKit
import Foundation
import Security

public protocol DeviceKeyStore: Sendable {
    /// Returns nil if there is no device key. Never returns private key material.
    func publicKey() throws -> Data?
    func createKeyIfNeeded() throws -> Data
    /// Signs with the existing key, returning a DER ECDSA signature.
    func sign(_ message: Data) throws -> Data
    func deleteKey() throws
}

public final class InMemoryDeviceKeyStore: DeviceKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey?

    public init() {}

    public func publicKey() -> Data? {
        lock.withLock { key?.publicKey.x963Representation }
    }

    public func createKeyIfNeeded() -> Data {
        lock.withLock {
            let existing = key ?? P256.Signing.PrivateKey()
            key = existing
            return existing.publicKey.x963Representation
        }
    }

    public func sign(_ message: Data) throws -> Data {
        try lock.withLock {
            guard let key else { throw AuthError.secureStorageFailure }
            return try storageOperation { try key.signature(for: message).derRepresentation }
        }
    }

    public func deleteKey() {
        lock.withLock { key = nil }
    }
}

public struct KeychainDeviceKeyStore: DeviceKeyStore {
    private let item: KeychainItem

    public init(service: String) {
        item = KeychainItem(service: service, account: "device-signing-key")
    }

    public func publicKey() throws -> Data? {
        try load()?.publicKey
    }

    public func createKeyIfNeeded() throws -> Data {
        if let key = try load() { return key.publicKey }
        let key: SigningKey
        if SecureEnclave.isAvailable {
            key = try storageOperation {
                var error: Unmanaged<CFError>?
                guard let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error
                ) else {
                    _ = error?.takeRetainedValue()
                    throw AuthError.secureStorageFailure
                }
                return .enclave(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
            }
        } else {
            key = .software(P256.Signing.PrivateKey())
        }
        var encoded = key.encoded
        defer { encoded.resetBytes(in: encoded.indices) }
        if try item.insert(encoded) { return key.publicKey }
        // Another instance created the identity in the meantime.
        guard let existing = try load() else { throw AuthError.secureStorageFailure }
        return existing.publicKey
    }

    public func sign(_ message: Data) throws -> Data {
        guard let key = try load() else { throw AuthError.secureStorageFailure }
        return try storageOperation {
            switch key {
            case .enclave(let key): try key.signature(for: message).derRepresentation
            case .software(let key): try key.signature(for: message).derRepresentation
            }
        }
    }

    public func deleteKey() throws {
        try item.delete()
    }

    private func load() throws -> SigningKey? {
        guard var bytes = try item.read() else { return nil }
        defer { bytes.resetBytes(in: bytes.indices) }
        guard (2...4_096).contains(bytes.count) else { throw AuthError.secureStorageFailure }
        return try storageOperation {
            switch bytes.first {
            case 1:
                return .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: bytes.dropFirst()))
            case 2:
                return .software(try P256.Signing.PrivateKey(rawRepresentation: bytes.dropFirst()))
            default:
                throw AuthError.secureStorageFailure
            }
        }
    }

    private enum SigningKey {
        case enclave(SecureEnclave.P256.Signing.PrivateKey)
        case software(P256.Signing.PrivateKey)

        var publicKey: Data {
            switch self {
            case .enclave(let key): key.publicKey.x963Representation
            case .software(let key): key.publicKey.x963Representation
            }
        }

        // Secure Enclave data is a device-bound encrypted representation, not the private scalar.
        // Software keys are protected by the device-only Keychain and have no public export API.
        var encoded: Data {
            switch self {
            case .enclave(let key): Data([1]) + key.dataRepresentation
            case .software(let key): Data([2]) + key.rawRepresentation
            }
        }
    }
}

/// Stores an opaque credential record. Use a separate service identifier for each app profile.
public protocol SessionStore: Sendable {
    func read() throws -> Data?
    /// Replaces the record atomically, or clears it when nil.
    func write(_ data: Data?) throws
}

public struct KeychainSessionStore: SessionStore {
    private let item: KeychainItem

    public init(service: String) {
        item = KeychainItem(service: service, account: "session")
    }

    /// Another record beside the session, under the same protection (the Macs' roster).
    public init(service: String, account: String) {
        item = KeychainItem(service: service, account: account)
    }

    public func read() throws -> Data? { try item.read() }
    public func write(_ data: Data?) throws {
        if let data {
            try item.replace(data)
        } else {
            try item.delete()
        }
    }
}

public final class InMemorySessionStore: SessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var record: Data?

    public init() {}

    public func read() -> Data? { lock.withLock { record } }
    public func write(_ data: Data?) { lock.withLock { record = data } }
}

private struct KeychainItem: Sendable {
    let service: String
    let account: String

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    private static func mapStatus(_ status: OSStatus) -> AuthError {
        switch status {
        case errSecInteractionNotAllowed, errSecNotAvailable, errSecAuthFailed:
            return .secureStorageTemporarilyUnavailable
        default:
            return .secureStorageFailure
        }
    }

    func read() throws -> Data? {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw Self.mapStatus(status)
        }
        return data
    }

    func insert(_ data: Data) throws -> Bool {
        var request = query
        request[kSecValueData as String] = data
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(request as CFDictionary, nil)
        if status == errSecDuplicateItem { return false }
        guard status == errSecSuccess else { throw Self.mapStatus(status) }
        return true
    }

    func replace(_ data: Data) throws {
        if try insert(data) { return }
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        guard status == errSecSuccess else {
            throw Self.mapStatus(status)
        }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.mapStatus(status)
        }
    }
}

func storageOperation<T>(_ operation: () throws -> T) throws -> T {
    do { return try operation() }
    catch let error as AuthError { throw error }
    catch { throw AuthError.secureStorageFailure }
}
