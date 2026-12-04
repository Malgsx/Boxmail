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

    /// What the person wrote in this message: its text without the reply it quotes (the
    /// "On … wrote:" line and what follows, "> " lines, a forwarded or original-message block).
    public static func own(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var kept: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(">") { break }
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
