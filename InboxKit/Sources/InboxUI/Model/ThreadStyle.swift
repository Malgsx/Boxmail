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
    /// What a bubble says for a message with nothing written above its quote.
    public static let onlyQuote = "(No new text: the earlier message is quoted)"

    /// Whether the bubble leaves something of the message out (a quote, a signature).
    public static func cuts(_ text: String) -> Bool {
        let whole = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let p = parts(text)
        if p.body.isEmpty { return p.signature == nil && !whole.isEmpty }
        return p.body != whole
    }

    // MARK: Signatures
    //
    // What `parts` takes for a signature (left out of a bubble, never a link card, the whole
    // message one "···" tap away), in the order it looks:
    //  1. "--" (or "-- ", or a lone "—") on a line of its own, and everything under it (RFC 3676).
    //  2. A rule line: 3+ of one rule character (- – — ― ─ ━ _ = * ~), spaces allowed, with
    //     short signature-like lines under it to the end (or to the quote): at most 12 lines,
    //     none long or prose, no other rule, no table, no "From:" header block. Not a heading
    //     underline ("Title\n=====", "Title\n-----").
    //  3. Table and link leftovers of a formatted signature ("|Title", "[photo]", "[x][1]",
    //     "[1]: tel:…"), two or more lines at the end.
    //  4. A closing contact block: the last paragraph, 3–8 short lines with a phone number or a
    //     mail address in it ("Best,\nName\nTitle\n555-0100").
    // The quoted reply ("On … wrote:", "> " lines, "-----Original Message-----", "----------
    // Forwarded message") is cut before any of these. Every known shape is pinned, one line
    // each, in ThreadStyleTests.signatureCorpus: add new shapes there.

    /// A message's text apart: what the person wrote, and their signature when it has one. The
    /// reply it quotes (the "On … wrote:" line and what follows, "> " lines, a forwarded or
    /// original-message block) is in neither.
    public static func parts(_ text: String) -> (body: String, signature: String?) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var kept: [String] = []
        var signed: [String]?
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(">") {
                if kept.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { break }
                continue
            }
            if line.hasPrefix("-----Original Message-----") || line.hasPrefix("---------- Forwarded message") { break }
            if line.hasPrefix("On "), attribution(lines, from: i) { break }
            // The signature ("--" on a line of its own, RFC 3676) and all under it.
            if signed == nil, line == "--" || line == "\u{2014}" { signed = []; continue }
            if signed != nil { signed?.append(raw) } else { kept.append(raw) }
        }
        if signed == nil, let r = ruleDivider(kept) {
            signed = Array(kept[(r + 1)...])
            kept = Array(kept[..<r])
        }
        var body = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var signature = signed.map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        if signature?.isEmpty == true { signature = nil }
        if signature == nil, let cut = markupBlock(body) ?? closingBlock(body) {
            signature = String(body[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(body[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (body, signature)
    }

    /// The characters a rule line ("————————", "________", "=======") is drawn with.
    private static let ruleCharacters: Set<Character> = [
        "-", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2500}", "\u{2501}", "_", "=", "*", "~",
    ]

    /// Whether a line is a rule: three or more of one rule character, spaces allowed.
    static func isRule(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, ruleCharacters.contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// The rule line a signature hangs under: the last rule in what was kept, when everything
    /// under it reads as a signature (see the shapes listed above `parts`).
    private static func ruleDivider(_ lines: [String]) -> Int? {
        guard let r = lines.lastIndex(where: { isRule($0) }) else { return nil }
        let rule = lines[r].filter { !$0.isWhitespace }
        // "Title\n=====" or "Title\n-----" underlines a heading rather than opening a signature.
        if r > 0, rule.first == "=" || rule.first == "-",
           !lines[r - 1].trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        let under = lines[(r + 1)...].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard (1...12).contains(under.count), under.allSatisfy({ $0.count <= 90 }) else { return nil }
        // An Outlook-style reply header ("From: …", "Sent: …") is a quote, not a signature.
        let header = #"^(From|Sent|To|Cc|Subject|Date):\s"#
        if under.contains(where: { $0.range(of: header, options: [.regularExpression, .caseInsensitive]) != nil }) { return nil }
        // A table: rows drawn with pipes.
        if under.contains(where: { $0.hasPrefix("|") && $0.hasSuffix("|") && $0.count > 1 }) { return nil }
        // Prose: a long line, or a sentence of some length.
        func prose(_ line: String) -> Bool {
            let words = line.split(whereSeparator: \.isWhitespace).count
            return words >= 16 || (words >= 8 && line.last.map { ".!?".contains($0) } == true)
        }
        if under.contains(where: prose) { return nil }
        // Signature-like: a way to reach the person (a link, a mail address, a phone number), or
        // only names and titles (no sentence endings), as a short section after a "***" isn't.
        let text = under.joined(separator: "\n")
        let contact = text.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) != nil
            || text.range(of: #"(https?://|www\.)\S+|\b[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}/\S*"#, options: [.regularExpression, .caseInsensitive]) != nil
            || text.range(of: #"\+?\d[\d\s().-]{7,}\d"#, options: .regularExpression) != nil
        let titles = under.count <= 5 && under.allSatisfy { line in
            line.split(whereSeparator: \.isWhitespace).count <= 6 && !(line.last.map { ".!?".contains($0) } ?? false)
        }
        return contact || titles ? r : nil
    }

    /// Where a formatted signature turned to text starts: the run of lines at the end that are
    /// table and link leftovers ("|Business Analyst", "[photo]|**Name**", "[555-0100][1]",
    /// "[1]: tel:555-0100"), two or more of them, after what was written.
    private static func markupBlock(_ body: String) -> String.Index? {
        var lines: [(start: String.Index, text: Substring)] = []
        var at = body.startIndex
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append((at, line))
            at = body.index(at, offsetBy: line.count + 1, limitedBy: body.endIndex) ?? body.endIndex
        }
        func leftover(_ line: Substring) -> Bool {
            let l = line.trimmingCharacters(in: .whitespaces)
            return l.hasPrefix("|") || l.hasPrefix("[photo]") || l.hasPrefix("[image")
                || l.range(of: #"\]\[\d+\]"#, options: .regularExpression) != nil
                || l.range(of: #"^\[\d+\]:\s"#, options: .regularExpression) != nil
        }
        var first: Int?
        var count = 0
        for i in lines.indices.reversed() {
            let blank = lines[i].text.trimmingCharacters(in: .whitespaces).isEmpty
            if blank { continue }
            guard leftover(lines[i].text) else { break }
            first = i
            count += 1
        }
        guard let first, count >= 2 else { return nil }
        return lines[first].start
    }

    /// Where a signature without the "--" line starts: the last paragraph, when it reads as a
    /// contact block (three to eight short lines with a phone number or an address in them).
    private static func closingBlock(_ body: String) -> String.Index? {
        let start = body.range(of: "\n\n", options: .backwards).map(\.upperBound) ?? body.startIndex
        let block = body[start...]
        let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
        guard (3...8).contains(lines.count), lines.allSatisfy({ $0.count <= 90 }) else { return nil }
        let text = String(block)
        let phone = text.range(of: #"(\+?\d[\d\s().-]{7,}\d)"#, options: .regularExpression) != nil
        let address = text.range(of: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, options: .regularExpression) != nil
        return phone || address ? start : nil
    }

    /// What a bubble says: what the person wrote, or (a message that is nothing else) their
    /// signature or the quote, tidied.
    public static func own(_ text: String) -> String {
        let p = parts(text)
        if !p.body.isEmpty { return tidy(p.body) }
        if let signature = p.signature { return tidy(signature) }
        // Nothing written above the quote (a reply sent empty, a bare forward): said so, with
        // the whole message a tap away, rather than the quote filling a bubble.
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return whole.isEmpty ? "" : onlyQuote
    }

    /// Plain text made from formatted mail repeats each link after its words
    /// ("555-0100 <tel:555-0100>", "ana@x.example <mailto:ana@x.example>", "<https://…>"): the
    /// repeats go, and a web address loses its brackets.
    public static func tidy(_ text: String) -> String {
        // A repeat on a line of its own goes with its line.
        var out = text.replacingOccurrences(of: #"(?m)^[ \t]*<(?:tel|mailto|sms):[^>\s]*>[ \t]*\n"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"[ \t]*<(?:tel|mailto|sms):[^>\s]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"<(https?://[^>\s]+)>"#, with: "$1", options: .regularExpression)
        // A table and its links turned to text: "|" at a line's start, "[photo]", "**bold**",
        // "[words][1]" with "[1]: address" lines under it.
        out = out.replacingOccurrences(of: #"(?m)^[ \t]*\[\d+\]:[ \t]*\S*[ \t]*$"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\[(?:photo|image[^\]\n]*)\]"#, with: "", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: #"\[([^\]\n]*)\]\[\d+\]"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\*\*([^*\n]+?)\s*\*\*"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?m)^[ \t]*(?:\|[ \t]*)+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A bubble's text with its links live: web addresses (shown short, without "https://www."),
    /// mail addresses and phone numbers.
    public static func display(_ text: String) -> AttributedString {
        let types: NSTextCheckingResult.CheckingType = [.link, .phoneNumber]
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return AttributedString(text) }
        var out = AttributedString()
        var at = text.startIndex
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), range.lowerBound >= at else { continue }
            var url = match.url
            if url == nil, let number = match.phoneNumber {
                url = URL(string: "tel:" + number.filter { $0.isNumber || $0 == "+" })
            }
            guard let url, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) else { continue }
            out += AttributedString(String(text[at..<range.lowerBound]))
            var words = String(text[range])
            if scheme == "http" || scheme == "https" {
                words = words.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
                if words.hasSuffix("/") { words.removeLast() }
                if words.count > 42 { words = String(words.prefix(41)) + "…" }
            }
            var link = AttributedString(words)
            link.link = url
            link.underlineStyle = .single
            out += link
            at = range.upperBound
        }
        out += AttributedString(String(text[at...]))
        return out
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

    /// The web links in what the person wrote (not in the quote or signature): a document, a
    /// cart, a wish list. Each once, at most two.
    public static func links(in text: String) -> [URL] {
        // Only what the person wrote: a link in their signature (a profile, a home page) is no
        // reason for a card.
        let own = ThreadStyle.tidy(ThreadStyle.parts(text).body)
        guard !own.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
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
