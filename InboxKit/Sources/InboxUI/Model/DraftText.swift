import Foundation

/// A reply's or forward's text as the composer shows it: what the person writes, and under it
/// the quoted original (upstream inbox_mail: 'Draft.quote', 'authored_body', 'set_parts').
///
/// The engine's message text ('fields.body') is the whole of it: the person's words, a blank
/// line, then the quote. A new reply's text is only "\n\n" and the quote (make_draft), so shown
/// as one field the cursor lands after the quote. Here the two are apart, exactly:
/// 'join(split(x))' is x for every text the engine makes.
public enum DraftText {
    /// What 'make_draft' puts first in a forward's quote (apps/desktop compose.rs FORWARD_MARK).
    public static let forwardMark = "---------- Forwarded message ----------"

    /// The person's words and the quote, from the engine's message text and its recorded quote.
    ///
    /// - With a recorded quote at the end of the text: the words are what's before it and its
    ///   blank line (upstream 'authored_body'). A quote recorded but not in the text (the person's
    ///   words alone): the words are the whole text.
    /// - With none recorded (a draft saved before quotes were kept apart, or by another app): a
    ///   trailing block that is the engine's own attribution, "On <date>, <name> wrote:" or
    ///   "<name> wrote:", then only lines starting with ">"; or a forward's block from its
    ///   forwardMark line. It may start the text (nothing written yet) or follow a blank line.
    public static func split(body: String, quote: String) -> (body: String, quote: String?) {
        let text = body.replacingOccurrences(of: "\r\n", with: "\n")
        let recorded = quote.replacingOccurrences(of: "\r\n", with: "\n")
        if !recorded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if text.hasSuffix(recorded) {
                let before = String(text.dropLast(recorded.count))
                if before.hasSuffix("\n\n") { return (String(before.dropLast(2)), recorded) }
                if before.isEmpty || before == "\n" { return ("", recorded) }
            }
            return (text, recorded)
        }
        if let at = quoteStart(text) {
            let head = String(text[..<at])
            let tail = String(text[at...])
            let words = head.hasSuffix("\n\n") ? String(head.dropLast(2)) : (head.trimmingCharacters(in: .newlines).isEmpty ? "" : head)
            return (words, tail)
        }
        return (text, nil)
    }

    /// The message text the engine keeps and sends for these parts ('Draft::set_parts'): the
    /// words, a blank line, the quote.
    public static func join(body: String, quote: String?) -> String {
        guard let quote, !quote.isEmpty else { return body }
        return body + "\n\n" + quote
    }

    /// Where a trailing attribution-and-quote (or forward) block starts, at the text's start or
    /// after a blank line.
    static func quoteStart(_ text: String) -> String.Index? {
        var starts: [String.Index] = [text.startIndex]
        var search = text.startIndex
        while let r = text.range(of: "\n\n", range: search..<text.endIndex) {
            starts.append(r.upperBound)
            search = text.index(after: r.lowerBound)
        }
        for start in starts {
            let block = text[start...]
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let first = lines.first else { continue }
            if first == forwardMark { return start }
            guard isAttribution(first) else { continue }
            var rest = Array(lines.dropFirst())
            while rest.last == "" { rest.removeLast() }
            if !rest.isEmpty, rest.allSatisfy({ $0.hasPrefix(">") }) { return start }
        }
        return nil
    }

    /// "On Mon, 30 Nov 2026 11:41:40 -0500, Name <a@b> wrote:" or "Name <a@b> wrote:".
    static func isAttribution(_ line: String) -> Bool {
        guard line.hasSuffix(" wrote:"), line.count < 600 else { return false }
        let who = line.dropLast(" wrote:".count)
        return who.hasPrefix("On ") || who.contains("@")
    }

    /// The engine's attribution date (inbox_mail rfc5322_date): "Mon, 30 Nov 2026 11:41:40 -0500".
    public static func attributionDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }

    /// A reply's quote as 'make_draft' writes it: the attribution, then each line of the
    /// original behind "> " (">" for a line already quoted).
    public static func replyQuote(from: String, date: Date?, text: String, timeZone: TimeZone = .current) -> String {
        var out = date.map { "On \(attributionDate($0, timeZone: timeZone)), \(from) wrote:\n" } ?? "\(from) wrote:\n"
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            out += line.hasPrefix(">") ? ">" : "> "
            out += line + "\n"
        }
        return out
    }

    /// A forward's quote as 'make_draft' writes it: the header block, then the original as it was.
    public static func forwardQuote(from: String, date: Date?, subject: String, to: [String], text: String,
                                    timeZone: TimeZone = .current) -> String {
        var out = forwardMark + "\nFrom: \(from)\n"
        if let date { out += "Date: \(attributionDate(date, timeZone: timeZone))\n" }
        out += "Subject: \(subject)\n"
        if !to.isEmpty { out += "To: \(to.joined(separator: ", "))\n" }
        out += "\n"
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            out += line + "\n"
        }
        return out
    }
}
