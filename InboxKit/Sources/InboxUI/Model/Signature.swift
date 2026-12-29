import Foundation

/// An account's signature: the lines put under what the person writes in a new message, a reply
/// or a forward from it. Cached on this iPhone (UserDefaults), one per account; empty means none.
public enum Signature {
    public static let title = "Signatures"
    public static func key(_ account: AccountID) -> String { "BoxMail.signature.\(account.rawValue)" }

    public static func text(for account: AccountID, _ defaults: UserDefaults = .standard) -> String {
        (defaults.string(forKey: key(account)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The body a draft starts with: room to write, a blank line, the signature.
    public static func starting(_ body: String, signature: String) -> String {
        guard !signature.isEmpty, !body.hasSuffix(signature) else { return body }
        return body.isEmpty ? "\n\n" + signature : body + "\n\n" + signature
    }

    /// The body when the message moves to another account: the old signature at its end gives
    /// way to the new one; one the person changed stays as they left it.
    public static func replacing(_ body: String, old: String, new: String) -> String {
        guard !old.isEmpty, body.hasSuffix(old) else { return starting(body, signature: new) }
        let kept = String(body.dropLast(old.count))
        if new.isEmpty { return kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : kept.replacingOccurrences(of: "\\n+$", with: "", options: .regularExpression) }
        return kept + new
    }

    /// Nothing written yet: only the signature that was put there.
    public static func isOnly(_ body: String, signature: String) -> Bool {
        !signature.isEmpty && body.trimmingCharacters(in: .whitespacesAndNewlines) == signature
    }
}

public struct SignatureLink: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var label: String
    public var url: String

    public init(id: UUID = UUID(), label: String = "", url: String = "") {
        self.id = id
        self.label = label
        self.url = url
    }

    public var normalizedURL: String? { Self.href(url) }

    /// Match Crypt's href allowlist, including its restriction on the first character of a host.
    public static func href(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)
            .union(CharacterSet(charactersIn: "\\<>\""))) == nil else { return nil }
        for scheme in ["https://", "http://", "mailto:"] where value.lowercased().hasPrefix(scheme) {
            let rest = value.dropFirst(scheme.count)
            guard let first = rest.first, scheme == "mailto:" || !"/?#".contains(first) else { return nil }
            return scheme + rest
        }
        return nil
    }
}

public enum SignatureImagePlacement: String, Codable, Hashable, Sendable, CaseIterable {
    case above, below, leading
}

public struct SignatureImage: Codable, Hashable, Sendable {
    public var mime: String
    public var data: Data
    /// Display dimensions, normally half the encoded pixel dimensions.
    public var width: Int
    public var height: Int
    public var alt: String
    public var linkURL: String?

    public init(mime: String, data: Data, width: Int, height: Int, alt: String = "", linkURL: String? = nil) {
        self.mime = mime
        self.data = data
        self.width = width
        self.height = height
        self.alt = alt
        self.linkURL = linkURL
    }

    public var isValid: Bool {
        ["image/png", "image/jpeg", "image/gif"].contains(mime) && !data.isEmpty && data.count <= 256 * 1024
    }
}

public struct RichSignature: Codable, Hashable, Sendable {
    public var text: String
    public var links: [SignatureLink]
    public var image: SignatureImage?
    public var placement: SignatureImagePlacement

    public init(text: String = "", links: [SignatureLink] = [], image: SignatureImage? = nil,
                placement: SignatureImagePlacement = .below) {
        self.text = text
        self.links = links
        self.image = image
        self.placement = placement
    }

    public var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !links.contains { $0.normalizedURL != nil } && image == nil
    }
}

public extension Signature {
    static func rich(for account: AccountID, _ defaults: UserDefaults = .standard) -> RichSignature? {
        let plain = text(for: account, defaults)
        guard !plain.isEmpty else { return nil }
        if let data = defaults.data(forKey: key(account) + ".rich"),
           let rich = try? JSONDecoder().decode(RichSignature.self, from: data),
           SignatureBuilder.plainText(for: rich) == plain { return rich }
        return RichSignature(text: plain)
    }

    /// A legacy phone-only signature remains available until the first successful save.
    static func legacy(for account: AccountID, _ defaults: UserDefaults = .standard) -> RichSignature? {
        defaults.data(forKey: key(account) + ".rich") == nil ? rich(for: account, defaults) : nil
    }

    static func store(_ signature: RichSignature?, for account: AccountID, _ defaults: UserDefaults = .standard) {
        let name = key(account)
        guard let signature, !signature.isEmpty else {
            defaults.removeObject(forKey: name)
            defaults.removeObject(forKey: name + ".rich")
            return
        }
        defaults.set(try? JSONEncoder().encode(signature), forKey: name + ".rich")
        defaults.set(SignatureBuilder.plainText(for: signature), forKey: name)
    }
}
