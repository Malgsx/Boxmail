import Foundation

/// "Show as a message thread": a conversation reads like a chat (the person's own messages on
/// the right, everyone else's on the left, oldest at the top, quoted replies left out), kept on
/// this iPhone (UserDefaults). On by default.
public enum ThreadStyle {
    public static let key = "BoxMail.threadStyle"
    public static let defaultValue = true
    public static let title = "Show as a message thread"
    /// Longer than this as read (after the quote, signature and footer are cut) and a bubble
    /// shows the message's start, the rest one "···" tap away.
    public static let bubbleLimit = 1500
    /// How much of a message longer than that its bubble shows.
    public static let excerptLimit = 800
    /// What "···" and a long bubble's button say.
    public static let showFull = "Show full message"
    /// What folds a message shown in full back into its bubble.
    public static let showLess = "Show less"
    /// What a bubble says for a message with nothing written above its quote.
    public static let onlyQuote = "(No new text: the earlier message is quoted)"

    /// Whether the bubble leaves something of the message out (a quote, a signature, a footer).
    public static func cuts(_ text: String) -> Bool {
        cuts(text, parts: parts(text))
    }

    private static func cuts(_ text: String, parts p: (body: String, signature: String?)) -> Bool {
        let whole = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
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
    //
    // A sender's footer (unsubscribe, preferences, ©, "you are receiving this email because",
    // "do not reply", the legal lines and mailing address) is left out with the signature: see
    // `footerStart`.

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
        // The sender's footer, under what was written.
        var footer: String?
        if let cut = footerStart(body) {
            footer = String(body[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(body[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if signature == nil, let cut = markupBlock(body) ?? closingBlock(body) {
            signature = String(body[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(body[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let footer, !footer.isEmpty {
            signature = [signature, footer].compactMap { $0 }.joined(separator: "\n\n")
        }
        return (body, signature)
    }

    // MARK: Footers

    /// Lines only a sender's footer has. One of these must be in what's cut.
    private static let footerSure = #"(^|[|\[•·] ?)unsubscribe\b|to unsubscribe|unsubscribe (here|from|at any time|link|instantly|now)|wish to unsubscribe|you(’|'| a)?re receiving this|you received this (e-?mail|message)|you have received this|this (e-?mail|message) was sent (to|by)|sent (to you )?because|no longer (want|wish) to receive|stop receiving these|(manage|update|change) (your )?(e-?mail |notification |subscription |communication |mail )?preferences|©|\(c\) ?(19|20)\d\d|copyright (©|\(c\)|(19|20)\d\d)|all rights reserved|was this (e-?mail|message) (relevant|helpful|useful)"#
    /// Lines a footer often has, that a person may write too: they count only near a sure one.
    private static let footerMaybe = #"unsubscribe|privacy (policy|notice|statement)|terms (of (service|use)|& conditions|and conditions)|(do not|don(’|')t|please do not) reply|no-?reply|not monitored|unmonitored|this is an automated|automatically generated|e-?mail preferences|notification settings|manage subscriptions?|about this (message|e-?mail)|\bp\.? ?o\.? box \d|\b(suite|ste\.?|floor) #?\d|, [A-Z]{2} \d{5}(-\d{4})?\b"#

    /// Where a sender's footer starts in what was written, when it has one: the first footer
    /// line with real words above it (40 letters or more, so a short message that only mentions
    /// its privacy policy stays whole) and a line only a footer has at or soon after it.
    static func footerStart(_ body: String) -> String.Index? {
        guard body.count >= 80 else { return nil }
        var lines: [(start: String.Index, text: String)] = []
        var at = body.startIndex
        for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append((at, line.trimmingCharacters(in: .whitespaces)))
            at = body.index(at, offsetBy: line.count + 1, limitedBy: body.endIndex) ?? body.endIndex
        }
        func hit(_ line: String, _ pattern: String) -> Bool {
            !line.isEmpty && MailMarkup.found(line, pattern, insensitive: true)
        }
        // Each line as read (no addresses), and whether it's a footer's.
        let read = lines.map { line in
            line.text.contains("](") || line.text.contains("][") || line.text.contains("://") || line.text.contains("]:")
                ? MailMarkup.sub(line.text, #"\]\([^)\s]*\)|\]\[[^\]]*\]|https?://\S+|^\[[^\]]*\]:.*$"#, " ") : line.text
        }
        let sure = read.map { hit($0, footerSure) }
        let maybe = zip(read, sure).map { $1 || (hit($0, footerMaybe) && $0.split(whereSeparator: \.isWhitespace).count <= 14) }
        guard sure.contains(true) else { return nil }
        var letters = 0
        for i in lines.indices {
            if maybe[i], letters >= 40 {
                // A sure line here, or within the next six lines that say something.
                var said = 0
                var j = i
                while j < lines.count, said <= 6 {
                    if sure[j] { return lines[i].start }
                    if !read[j].trimmingCharacters(in: .whitespaces).isEmpty { said += 1 }
                    j += 1
                }
            }
            letters += read[i].filter(\.isLetter).count
        }
        return nil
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
        if under.contains(where: { MailMarkup.found($0, header, insensitive: true) }) { return nil }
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
        // A table's or a picture's leftover: numbered links alone ("[Download][1]" over
        // "[1]: https://…") are a message's own links, not a signature.
        func table(_ line: Substring) -> Bool {
            let l = line.trimmingCharacters(in: .whitespaces)
            return l.hasPrefix("|") || l.hasPrefix("[photo]") || l.hasPrefix("[image")
        }
        var first: Int?
        var count = 0
        var tables = 0
        for i in lines.indices.reversed() {
            let blank = lines[i].text.trimmingCharacters(in: .whitespaces).isEmpty
            if blank { continue }
            guard leftover(lines[i].text) else { break }
            first = i
            count += 1
            if table(lines[i].text) { tables += 1 }
        }
        guard let first, count >= 2, tables >= 1 else { return nil }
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
    /// signature or the quote, tidied. Its links are words: "[words](address)" (see `display`,
    /// and `visibleText` for the text as read).
    public static func own(_ text: String) -> String {
        own(text, parts: parts(text))
    }

    private static func own(_ text: String, parts p: (body: String, signature: String?)) -> String {
        // A numbered link's address may sit under the signature or the quote.
        let references = MailMarkup.references(in: text)
        // Whether the text was wrapped at a fixed width shows in the whole of it.
        let wrap = MailMarkup.wrapWidth(of: text)
        if !p.body.isEmpty { return tidy(p.body, references: references, wrap: wrap) }
        if let signature = p.signature { return tidy(signature, references: references, wrap: wrap) }
        // Nothing written above the quote (a reply sent empty, a bare forward): said so, with
        // the whole message a tap away, rather than the quote filling a bubble.
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return whole.isEmpty ? "" : onlyQuote
    }

    /// Plain text made from formatted mail repeats each link after its words
    /// ("555-0100 <tel:555-0100>", "ana@x.example <mailto:ana@x.example>", "<https://…>"): the
    /// repeats go, and a web address loses its brackets. Mail written as Markdown (or turned
    /// into it) has its links made words and its leftovers taken out: see `MailMarkup`.
    public static func tidy(_ text: String) -> String {
        tidy(text, references: nil)
    }

    /// The whole message for reading as plain text: nothing cut, its links and leftovers tidied
    /// as a bubble's are.
    public static func full(_ text: String) -> String {
        if let kept = fulls.object(forKey: text as NSString) { return kept as String }
        // Remove raw email quote arrows ("> ", ">> ") so expanded replies read smoothly.
        let unquoted = MailMarkup.sub(text.replacingOccurrences(of: "\r\n", with: "\n"), #"(?m)^[ \t]*(?:>[ \t]*)+"#, "")
        let made = tidy(unquoted, references: nil, table: false)
        fulls.setObject(made as NSString, forKey: text as NSString)
        return made
    }

    nonisolated(unsafe) private static let fulls: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 40
        return cache
    }()

    static func tidy(_ text: String, references: [String: String]?, table: Bool = true, wrap: Int? = nil) -> String {
        // Far past what a bubble shows; a longer message's start is tidied.
        var out = MailMarkup.characters(text.count > 200_000 ? String(text.prefix(200_000)) : text)
        let references = references ?? MailMarkup.references(in: out)
        // A repeat on a line of its own goes with its line.
        if out.contains("<") {
            out = MailMarkup.sub(out, #"(?m)^[ \t]*<(?:tel|mailto|sms):[^>\s]*>[ \t]*\n"#, "")
            out = MailMarkup.sub(out, #"[ \t]*<(?:tel|mailto|sms):[^>\s]*>"#, "")
        }
        // "[1]: address" lines: their addresses are in `references`.
        if out.contains("]:") { out = MailMarkup.sub(out, #"(?m)^[ \t]*\[[^\]\n]{1,60}\]:[ \t]*<?[^\s>]+>?[ \t]*$"#, "") }
        // Markdown links and pictures: "[words](address)" on one line, or gone.
        out = MailMarkup.links(out, references: references)
        if table {
            // A table turned to text: "|" at a line's start, "[photo]".
            if out.contains("[") { out = MailMarkup.sub(out, #"\[(?:photo|image[^\]\n]*)\](?!\()"#, "", insensitive: true) }
            if out.contains("|") { out = MailMarkup.sub(out, #"(?m)^[ \t]*(?:\|[ \t]*)+"#, "") }
        }
        // "Words (address)", "Words <address>", words over their address: links that say the words.
        out = MailMarkup.pairAddresses(out)
        if out.contains("<http") { out = MailMarkup.sub(out, #"<(https?://[^>\s]+)>"#, "$1") }
        return MailMarkup.polish(out, wrap: wrap)
    }

    /// Tidied text as it's read: each link its words, each web address as short as it shows.
    /// For lengths, cutting short and VoiceOver.
    public static func visibleText(_ text: String) -> String {
        String(display(text).characters)
    }

    /// A bubble's text with its links live: "[words](address)" as its words, web addresses
    /// (shown short, without "https://www."), mail addresses and phone numbers.
    public static func display(_ text: String) -> AttributedString {
        guard text.contains("]("), let re = MailMarkup.linkRegex else { return detected(text) }
        let ns = text as NSString
        var out = AttributedString()
        var at = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > at { out += detected(ns.substring(with: NSRange(location: at, length: m.range.location - at))) }
            var words = AttributedString(ns.substring(with: m.range(at: 1)))
            if let url = URL(string: ns.substring(with: m.range(at: 2))), let scheme = url.scheme?.lowercased(),
               ["http", "https", "mailto", "tel"].contains(scheme) {
                words.link = url
                words.underlineStyle = .single
            }
            out += words
            at = m.range.location + m.range.length
        }
        if at < ns.length { out += detected(ns.substring(from: at)) }
        return out
    }

    /// The web links in tidied text, in the order they're read: those behind words
    /// ("[words](address)") and those written out as addresses ("https://…", "www.…", or a
    /// site with a path). A bare name that only happens to be a domain ("shop.example") is live
    /// in the words but isn't a link someone meant to send.
    static func webLinks(in text: String) -> [URL] {
        var out: [URL] = []
        func written(_ piece: String) {
            guard piece.contains("."), let detector = MailMarkup.webDetector else { return }
            for match in detector.matches(in: piece, range: NSRange(piece.startIndex..., in: piece)) {
                guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      let range = Range(match.range, in: piece) else { continue }
                let words = piece[range].lowercased()
                if words.hasPrefix("http://") || words.hasPrefix("https://") || words.hasPrefix("www.") || words.contains("/") { out.append(url) }
            }
        }
        guard text.contains("]("), let re = MailMarkup.linkRegex else {
            written(text)
            return out
        }
        let ns = text as NSString
        var at = 0
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > at { written(ns.substring(with: NSRange(location: at, length: m.range.location - at))) }
            if let url = URL(string: ns.substring(with: m.range(at: 2))), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { out.append(url) }
            at = m.range.location + m.range.length
        }
        if at < ns.length { written(ns.substring(from: at)) }
        return out
    }

    /// Plain words with the addresses and numbers in them live.
    private static func detected(_ text: String) -> AttributedString {
        guard let detector = MailMarkup.detector else { return AttributedString(text) }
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
                if MailMarkup.isTracking(url), let host = url.host {
                    // An address that counts clicks: where it's from is all there is to read.
                    words = host.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
                    if words.count > 40 { words = String(words.prefix(39)) + "…" }
                } else if words.count > 42 {
                    words = String(words.prefix(41)) + "…"
                }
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

    // MARK: The bubble

    /// What a message's bubble shows.
    public struct Bubble: Sendable, Equatable {
        /// Its words, links as "[words](address)" (for `display`).
        public let text: String
        /// The same as read (for VoiceOver).
        public let visible: String
        /// Something of the message isn't in the bubble (a quote, a signature, a footer, or the
        /// rest of a long one): "···" offers it whole.
        public let hasCuts: Bool
        /// The message is long and the bubble shows its start.
        public let excerpted: Bool
        /// The web links that get a card under the bubble (`LinkPreviews.links`).
        public let links: [URL]
    }

    private final class Kept: NSObject {
        let bubble: Bubble
        init(_ bubble: Bubble) { self.bubble = bubble }
    }

    /// Bubbles made, by their message's text: a thread redraws often, and tidying a long
    /// message isn't free.
    nonisolated(unsafe) private static let made: NSCache<NSString, Kept> = {
        let cache = NSCache<NSString, Kept>()
        cache.countLimit = 200
        return cache
    }()

    /// A message's bubble: what was written, tidied, and cut short at a paragraph, sentence or
    /// word (never inside a link) when it's longer than `bubbleLimit` as read.
    public static func bubble(_ text: String) -> Bubble {
        if let kept = made.object(forKey: text as NSString) { return kept.bubble }
        let p = parts(text)
        let whole = own(text, parts: p)
        let read = visibleText(whole)
        let long = read.count > bubbleLimit
        let shown = long ? MailMarkup.excerpt(whole, limit: excerptLimit) : whole
        let bubble = Bubble(text: shown, visible: long ? visibleText(shown) : read, hasCuts: long || cuts(text, parts: p), excerpted: long,
                            links: p.body.isEmpty ? [] : LinkPreviews.links(tidied: whole))
        made.setObject(Kept(bubble), forKey: text as NSString)
        return bubble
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

    /// The words a link shows, when they aren't its address ("[words](address)"): such a link
    /// says where it goes before it opens.
    public static func words(for url: URL, in text: String) -> String? {
        guard text.contains("]("), let re = MailMarkup.linkRegex else { return nil }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where URL(string: ns.substring(with: m.range(at: 2))) == url {
            return ns.substring(with: m.range(at: 1))
        }
        return nil
    }

    // MARK: Groups

    /// Where a bubble stands among its neighbours: bubbles from one sender, moments apart, read
    /// as one group (the time under the last, less space between). The sender's name goes over
    /// a bubble only when the one before was someone else's.
    public struct Place: Sendable, Equatable {
        public let startsGroup: Bool
        public let endsGroup: Bool
        public let showsName: Bool
    }

    /// How far apart two messages of one sender may be and still be one group.
    public static let groupWindow: TimeInterval = 5 * 60

    static func together(_ a: Message, _ b: Message) -> Bool {
        guard a.isMe == b.isMe, abs(b.date.timeIntervalSince(a.date)) <= groupWindow else { return false }
        return a.isMe || a.fromAddress.caseInsensitiveCompare(b.fromAddress) == .orderedSame
    }

    public static func places(_ messages: [Message]) -> [Place] {
        messages.indices.map { i in
            Place(startsGroup: i == 0 || !together(messages[i - 1], messages[i]),
                  endsGroup: i == messages.count - 1 || !together(messages[i], messages[i + 1]),
                  showsName: i == 0 || messages[i - 1].fromAddress.caseInsensitiveCompare(messages[i].fromAddress) != .orderedSame)
        }
    }

    /// Whether a message's text is here to fill a bubble. Every message of a thread is a bubble:
    /// one whose text is coming or couldn't come says so in its bubble, a long one shows its
    /// start (`bubble`).
    public static func isBubble(_ message: Message) -> Bool {
        if case .text = message.body { return true }
        return false
    }

    /// Whether a message's bubble shows only its start.
    public static func isLong(_ message: Message) -> Bool {
        guard case .text(let text) = message.body else { return false }
        return bubble(text).excerpted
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
        // Only what the person wrote: a link in their signature (a profile, a home page) or a
        // sender's footer is no reason for a card.
        let body = ThreadStyle.parts(text).body
        guard !body.isEmpty else { return [] }
        return links(tidied: ThreadStyle.tidy(body, references: MailMarkup.references(in: text)))
    }

    /// The same, of what was written already tidied.
    static func links(tidied own: String) -> [URL] {
        var out: [URL] = []
        // Written out or behind words ("[words](address)"), in the order they're read. Not the
        // ones that count clicks, redirect or unsubscribe: their cards say nothing.
        for url in ThreadStyle.webLinks(in: own) {
            guard url.host?.isEmpty == false, !out.contains(url), !MailMarkup.isTracking(url) else { continue }
            out.append(url)
            if out.count == most { break }
        }
        return out
    }

    /// Whether an address counts clicks, redirects or unsubscribes rather than being a page.
    public static func isTracking(_ url: URL) -> Bool { MailMarkup.isTracking(url) }

    /// Whether a card may open its link at a tap: an ordinary web address. One with something
    /// odd about it (a name or password in it, a numeric host, mixed alphabets, an unusual port)
    /// asks first, as links in formatted mail do.
    public static func opensDirectly(_ url: URL) -> Bool {
        let check = MailLink(url: url)
        return check.opens == .browser && !check.credentials && check.port == nil && !check.ipHost && !check.mixedScripts
    }
}
