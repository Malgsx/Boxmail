import Foundation

/// An account's signature: the lines put under what the person writes in a new message, a reply
/// or a forward from it. Kept on this iPhone (UserDefaults), one per account; empty means none.
public enum Signature {
    public static let title = "Signatures"
    public static func key(_ account: AccountID) -> String { "BoxMail.signature.\(account.rawValue)" }

    public static func text(for account: AccountID, _ defaults: UserDefaults = .standard) -> String {
        (defaults.string(forKey: key(account)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func set(_ text: String, for account: AccountID, _ defaults: UserDefaults = .standard) {
        defaults.set(text, forKey: key(account))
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
