import Foundation

/// "Show as a message thread": a conversation reads like a chat (the person's own messages on
/// the right, everyone else's on the left, oldest at the top, quoted replies left out), kept on
/// this iPhone (UserDefaults). On by default.
public enum ThreadStyle {
    public static let key = "BoxMail.threadStyle"
    public static let defaultValue = true
    public static let title = "Show as a message thread"
    /// Longer than this (after the quote is cut) and a message shows in full instead of a bubble.
    public static let bubbleLimit = 1500

    /// Whether the bubble leaves something of the message out (a quote, a signature).
    public static func cuts(_ text: String) -> Bool {
        own(text) != text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the person wrote in this message: its text without the reply it quotes (the
    /// "On … wrote:" line and what follows, "> " lines, a forwarded or original-message block)
    /// and without its signature.
    public static func own(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var kept: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(">") { break }
            // The signature ("--" on a line of its own, RFC 3676) and all under it.
            if line == "--" || line == "\u{2014}" { break }
            if line.hasPrefix("-----Original Message-----") || line.hasPrefix("---------- Forwarded message") { break }
            if line.hasPrefix("On "), attribution(lines, from: i) { break }
            kept.append(lines[i])
            i += 1
        }
        let own = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        // A message that is only a quote (a forward with nothing added) shows as it is.
        return own.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : own
    }

    /// "On Tue, 3 Dec 2026 at 18:24, Ana <ana@x.example> wrote:", on one line or wrapped over a
    /// few, with the quote (or the text's end) right after.
    private static func attribution(_ lines: [String], from start: Int) -> Bool {
        for end in start..<min(lines.count, start + 4) {
            let line = lines[end].trimmingCharacters(in: .whitespaces)
            if end > start && line.isEmpty { return false }
            if line.hasSuffix("wrote:") || line.hasSuffix("writes:") { return true }
        }
        return false
    }

    /// Whether a message reads as a bubble: text that's here, and short once its quote is cut.
    public static func isBubble(_ message: Message) -> Bool {
        guard case .text(let text) = message.body else { return false }
        return own(text).count <= bubbleLimit
    }
}

/// "Link previews": a card under a message for the web links it carries, kept on this iPhone
/// (UserDefaults). Building a card asks the linked site for its title and picture.
public enum LinkPreviews {
    public static let key = "BoxMail.linkPreviews"
    public static let defaultValue = true
    public static let title = "Link previews"
    public static let most = 2

    /// The web links in what the person wrote (not in the quote or signature), each once, at
    /// most two.
    public static func links(in text: String) -> [URL] {
        let own = ThreadStyle.own(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var out: [URL] = []
        for match in detector.matches(in: own, range: NSRange(own.startIndex..., in: own)) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  url.host?.isEmpty == false, !out.contains(url) else { continue }
            out.append(url)
            if out.count == most { break }
        }
        return out
    }

    /// Whether a card may open its link at a tap: an ordinary web address. One with something
    /// odd about it (a name or password in it, a numeric host, mixed alphabets, an unusual port)
    /// asks first, as links in formatted mail do.
    public static func opensDirectly(_ url: URL) -> Bool {
        let check = MailLink(url: url)
        return check.opens == .browser && !check.credentials && check.port == nil && !check.ipHost && !check.mixedScripts
    }
}
