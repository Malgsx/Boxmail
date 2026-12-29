import Foundation

/// The link and text clean-up a thread bubble's words go through, so mail that was written as
/// (or turned into) Markdown reads like a text message: every link is its words, never its
/// address. `ThreadStyle.tidy` runs it; the result may hold links in one form only,
/// "[words](address)" on one line, which `ThreadStyle.display` makes live.
///
/// What it settles, in the order it looks:
///  - "[words](address)", "[words] (address)", a label over several lines or with brackets or
///    a picture inside ("[\n[Sign in]\n[Sign in]\n](address)"): one link, its words once.
///  - "[words][1]" with "[1]: address" elsewhere: the same link; the "[1]: …" lines go.
///  - "![alt](picture)": gone. "[![alt](picture)](address)": a link that says the alt text,
///    unless that says nothing ("image", "logo", "spacer", "icon", "pixel").
///  - "Words (address)", "Words <address>", and words with a long or click-counting address on
///    the line under them: a link that says the words.
///  - Leftovers: "--" stuck to a sentence's end, lines that are only "[" or "]" or a picture's
///    "[alt]", divider lines of four or more, "# " heading marks, "**bold**", `code`, invisible
///    filler, "&nbsp;", runs of spaces and of blank lines.
enum MailMarkup {
    /// One link as the bubble's text holds it: "[words](address)", no brackets or line breaks
    /// in the words, no spaces or parentheses in the address.
    static let link = #"\[([^\[\]\n]+)\]\(([^()\s]+)\)"#

    /// A web address as it stands in plain text.
    private static let web = #"https?://[^\s<>()\[\]]+"#

    // MARK: Addresses

    /// Whether an address counts clicks, redirects, unsubscribes or is a tracking picture: no
    /// preview card for these, and never shown as an address.
    static func isTracking(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let labels = host.split(separator: ".")
        let first = labels.first.map(String.init) ?? ""
        let prefixes: Set<String> = ["click", "clicks", "links", "link", "track", "tracking", "email", "trk", "url",
                                     "e", "t", "click-notification", "lnk", "redirect", "mailtrack", "cl", "ct", "elink", "em"]
        if labels.count >= 3, prefixes.contains(first) || first.hasPrefix("click-") || first.hasPrefix("click.") || first.hasPrefix("track") { return true }
        // App deep-link and redirect services: where they go isn't what they say.
        let redirectors = ["smart.link", "app.link", "onelink.me", "page.link", "sng.link", "adj.st"]
        if redirectors.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        let whole = url.absoluteString.lowercased()
        let marks = ["/f/a/", "/ls/click", "unsubscribe", "optout", "opt-out", "opt_out", "preferences", "/wf/open", "/wf/click", "/click?", "/c/ey", "/e/c/", "/open.aspx", "/pixel/", "/pixel.", "pixel.gif"]
        return marks.contains { whole.contains($0) }
    }

    /// An address nobody should have to read: one that tracks, or a long one.
    static func isUgly(_ address: String) -> Bool {
        if address.count > 60 { return true }
        guard let url = URL(string: address) else { return false }
        return isTracking(url)
    }

    /// The address as a link's target, or nil when it isn't one a bubble may open. Parentheses
    /// are escaped so the link stays in its one form.
    private static func target(_ raw: String) -> String? {
        var a = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.hasPrefix("<"), a.hasSuffix(">"), a.count > 2 { a = String(a.dropFirst().dropLast()) }
        if a.lowercased().hasPrefix("www.") { a = "https://" + a }
        if a.hasPrefix("//") { a = "https:" + a }
        let lower = a.lowercased()
        guard ["http://", "https://", "mailto:", "tel:", "sms:"].contains(where: { lower.hasPrefix($0) }) else { return nil }
        a = a.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            .replacingOccurrences(of: " ", with: "%20")
        guard !a.contains(where: { $0.isWhitespace }), a.count <= 4096 else { return nil }
        return a
    }

    // MARK: Numbered links

    /// "[1]: https://…" lines, by their key (lowercased).
    static func references(in text: String) -> [String: String] {
        guard text.contains("]:") else { return [:] }
        var out: [String: String] = [:]
        guard let re = regex(#"(?m)^[ \t>]*\[([^\]\n]{1,60})\]:[ \t]*<?([^\s>]+)>?"#) else { return out }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1)).lowercased().trimmingCharacters(in: .whitespaces)
            if out[key] == nil { out[key] = ns.substring(with: m.range(at: 2)) }
        }
        return out
    }

    // MARK: Links

    /// Alt text that says nothing about where a picture's link goes.
    static func isGenericAlt(_ alt: String) -> Bool {
        let a = alt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty || !a.contains(where: \.isLetter) { return true }
        let generic: Set<String> = ["image", "img", "logo", "spacer", "icon", "pixel", "photo", "picture", "banner",
                                    "header", "footer", "divider", "tracking pixel", "open", "alt", "graphic", "hero", "untitled"]
        if generic.contains(a) { return true }
        return [".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg"].contains { a.hasSuffix($0) }
    }

    /// A link's words on one line: brackets and marks out, lines that repeat said once.
    static func label(_ raw: String) -> String {
        var seen: Set<String> = []
        var lines: [String] = []
        for piece in raw.split(whereSeparator: \.isNewline) {
            var line = piece.replacingOccurrences(of: "[", with: " ").replacingOccurrences(of: "]", with: " ")
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
            line = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "*#|").union(.whitespaces))
            guard !line.isEmpty, seen.insert(line.lowercased()).inserted else { continue }
            lines.append(line)
        }
        return lines.joined(separator: " ")
    }

    /// Every Markdown link and picture in `text` settled: links in the one form, pictures gone.
    /// `inLabel`: what's found is inside another link's words, so it gives its words only.
    static func links(_ text: String, references refs: [String: String], inLabel: Bool = false, depth: Int = 0) -> String {
        guard text.contains("[") else { return text }
        let c = Array(text)
        let n = c.count
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var i = 0
        while i < n {
            let image = c[i] == "!" && i + 1 < n && c[i + 1] == "["
            if c[i] == "[" || image, depth < 4, let (made, next) = construct(c, at: i, image: image, refs: refs, inLabel: inLabel, depth: depth) {
                out += made
                i = next
                continue
            }
            out.append(c[i])
            i += 1
        }
        return out
    }

    /// The link or picture that starts at `i`, as it should read, and where it ends; nil when
    /// what starts there isn't one.
    private static func construct(_ c: [Character], at i: Int, image: Bool, refs: [String: String], inLabel: Bool, depth: Int) -> (String, Int)? {
        let n = c.count
        let open = i + (image ? 1 : 0)
        // The matching "]": brackets inside count, a label is at most 600 characters, 10 lines.
        var level = 0
        var close: Int?
        var newlines = 0
        var j = open
        while j < n, j - open <= 600 {
            let ch = c[j]
            if ch == "[" { level += 1 } else if ch == "]" {
                level -= 1
                if level == 0 { close = j; break }
            } else if ch.isNewline {
                newlines += 1
                if newlines > 10 { return nil }
            }
            j += 1
        }
        guard let close else { return nil }
        let inner = String(c[(open + 1)..<close])
        var k = close + 1
        var spaces = 0
        while k < n, c[k] == " " || c[k] == "\t", spaces < 2 { k += 1; spaces += 1 }
        var address: String?
        var known = false
        var end = close + 1
        if k < n, c[k] == "(" {
            // "(address)" or "(address "title")": to its own ")", on one line.
            var depthP = 0
            var e = k
            var found: Int?
            while e < n, e - k <= 4200, !c[e].isNewline {
                if c[e] == "(" { depthP += 1 } else if c[e] == ")" {
                    depthP -= 1
                    if depthP == 0 { found = e; break }
                }
                e += 1
            }
            guard let found else { return nil }
            let inside = String(c[(k + 1)..<found]).trimmingCharacters(in: .whitespaces)
            let first = inside.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            guard let a = target(first) else { return image ? ("", found + 1) : nil }
            address = a
            known = true
            end = found + 1
        } else if k < n, c[k] == "[" {
            // "[words][1]": the numbered address, when there's one.
            var e = k + 1
            while e < n, e - k <= 62, c[e] != "]", !c[e].isNewline, c[e] != "[" { e += 1 }
            guard e < n, c[e] == "]" else { return nil }
            var key = String(c[(k + 1)..<e]).lowercased().trimmingCharacters(in: .whitespaces)
            if key.isEmpty { key = MailMarkup.label(inner).lowercased() }
            if let raw = refs[key] {
                address = target(raw)
                known = true
            } else if key.allSatisfy(\.isNumber), !key.isEmpty {
                known = true
            } else {
                return nil
            }
            end = e + 1
        } else if let raw = refs[MailMarkup.label(inner).lowercased()], !inner.contains(where: \.isNewline), !(k < n && c[k] == ":") {
            // "[words]" with "[words]: address" elsewhere.
            address = target(raw)
            known = true
        }
        guard known else { return nil }
        let words = label(links(inner, references: refs, inLabel: true, depth: depth + 1))
        if image {
            // A picture: nothing, or (inside a link) what it shows.
            return (inLabel && !isGenericAlt(words) ? words : "", end)
        }
        if inLabel { return (words, end) }
        guard !words.isEmpty else { return ("", end) }
        guard let address else { return (words, end) }
        let lower = address.lowercased()
        // A number or a mail address that says itself is plain words (they're live anyway).
        if lower.hasPrefix("tel:") || lower.hasPrefix("mailto:") || lower.hasPrefix("sms:") {
            let bare = String(address[address.index(after: address.firstIndex(of: ":")!)...])
            let same = bare.caseInsensitiveCompare(words) == .orderedSame
                || bare.filter(\.isNumber) == words.filter(\.isNumber) && !words.contains(where: \.isLetter) && lower.hasPrefix("tel:")
            if same || lower.hasPrefix("sms:") { return (words, end) }
        }
        // Words that are the address: the address alone.
        let plain = { (s: String) in
            s.lowercased().replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        if plain(words) == plain(address), !isUgly(address) { return (address, end) }
        return ("[\(words)](\(address))", end)
    }

    // MARK: Addresses beside their words

    private static func matches(_ pattern: String, _ text: String) -> [String]? {
        guard let re = regex(pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (text as NSString).substring(with: m.range(at: $0)) }
    }

    /// Whether a line can be a link's words: short, with no link or address of its own.
    private static func canLabel(_ line: String, most: Int) -> Bool {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard !l.isEmpty, l.count <= most, !l.contains("["), !l.contains("]"), !l.contains("://"), !l.contains("@") else { return false }
        return l.contains(where: \.isLetter)
    }

    /// The words of a line that names a link ("Sign in:" → "Sign in").
    private static func words(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: ":-–—>→ \t"))
    }

    /// "Words (address)", "Words <address>" and words with an address on the line under them
    /// become links that say the words, when the address is one nobody should read (or the
    /// line is nothing but a name and its address).
    static func pairAddresses(_ text: String) -> String {
        guard text.contains("://") else { return text }
        var out: [String] = []
        for raw in text.components(separatedBy: "\n") {
            guard raw.contains("://") else { out.append(raw); continue }
            let line = raw.trimmingCharacters(in: .whitespaces)
            // An address alone on its line, under the words for it.
            if let m = matches(#"^[<(]?("# + web + #")[>)]?$"#, line), let a = target(m[1]), isUgly(a),
               let last = out.last, canLabel(last, most: 80), !last.hasSuffix("."), !last.hasSuffix("?"), !last.hasSuffix("!"),
               last.split(whereSeparator: \.isWhitespace).count <= 10, !words(last).isEmpty {
                out[out.count - 1] = "[\(words(last))](\(a))"
                continue
            }
            // Words, then their address in brackets, to the line's end.
            if let m = matches(#"^(.*?\S)[ \t]*(?:\((?:[ \t]*)("# + web + #")(?:[ \t]*)\)|<("# + web + #")>)([.,;:!]?)$"#, line),
               let a = target(m[2].isEmpty ? m[3] : m[2]), !m[1].hasSuffix("]") {
                let before = m[1]
                let named = before.split(whereSeparator: \.isWhitespace).count <= 6 && before.first.map { $0.isUppercase || $0.isNumber } == true
                    && !before.contains(where: { ".?!,;".contains($0) }) && !before.hasSuffix(":")
                if canLabel(before, most: 120), isUgly(a) || named, !words(before).isEmpty {
                    out.append("[\(words(before))](\(a))" + m[4])
                    continue
                }
                if isUgly(a) {
                    out.append(before + " [link](\(a))" + m[4])
                    continue
                }
            }
            out.append(raw)
        }
        var joined = out.joined(separator: "\n")
        // One left in the middle of a line: "(address)" → a link that says "link".
        if joined.contains("(http"), let re = regex(#"(?<!\])\(("# + web + #")\)"#) {
            let ns = joined as NSString
            for m in re.matches(in: joined, range: NSRange(location: 0, length: ns.length)).reversed() {
                let address = ns.substring(with: m.range(at: 1))
                guard isUgly(address), let a = target(address) else { continue }
                joined = (joined as NSString).replacingCharacters(in: m.range, with: "[link](\(a))")
            }
        }
        return joined
    }

    // MARK: Polish

    // Patterns are made once: a thread tidies every message it shows, line by line.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var compiled: [String: NSRegularExpression] = [:]

    static func regex(_ pattern: String, insensitive: Bool = false) -> NSRegularExpression? {
        let key = insensitive ? "i:" + pattern : pattern
        lock.lock()
        defer { lock.unlock() }
        if let made = compiled[key] { return made }
        let made = try? NSRegularExpression(pattern: pattern, options: insensitive ? [.caseInsensitive] : [])
        compiled[key] = made
        return made
    }

    static func found(_ text: String, _ pattern: String, insensitive: Bool = false) -> Bool {
        guard let re = regex(pattern, insensitive: insensitive) else { return false }
        return re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    static func sub(_ text: String, _ pattern: String, _ with: String, insensitive: Bool = false) -> String {
        guard let re = regex(pattern, insensitive: insensitive) else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: with)
    }

    /// Finds web and mail addresses and phone numbers in plain words (and web addresses alone).
    static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType([.link, .phoneNumber]).rawValue)
    static let webDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static let linkRegex = regex(link)

    /// Invisible filler out, entities and no-break spaces as what they stand for.
    static func characters(_ text: String) -> String {
        var t = HTMLText.stripInvisible(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if t.contains("&"), t.range(of: #"&(?:nbsp|amp|quot|apos|lt|gt|#\d{1,6}|#x[0-9A-Fa-f]{1,5}|[a-z]{2,8});"#, options: .regularExpression) != nil {
            t = HTMLText.decodeEntities(t)
        }
        return t.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }

    /// Whether a line only draws a divider: four or more rule characters, of one kind or mixed.
    static func isDivider(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 4 else { return false }
        return marks.allSatisfy { "-–—―─━_=*~·•.+#".contains($0) } && !marks.allSatisfy { $0 == "." }
    }

    /// The leftovers of mail written as Markdown or turned into it.
    static func polish(_ text: String, wrap: Int? = nil) -> String {
        var out: [String] = []
        for raw in text.components(separatedBy: "\n") {
            var line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            if line.isEmpty {
                out.append("")
                continue
            }
            if isDivider(line) { line = "" }
            if line.contains("[") || line.contains("]") {
                // "[" or "]" left behind, an empty "[]", a picture's "[alt]" on a line of its own.
                if line == "[" || line == "]" || found(line, #"^(?:\[\s*\]\s*)+$"#) { line = "" }
                if line.count <= 80, found(line, #"^\[[^\[\]]*\]$"#) { line = "" }
                line = sub(line, #"\[\s*\](?!\()"#, "")
            }
            // "updated.--": the dashes go.
            if line.hasSuffix("--") { line = sub(line, #"(?<=[.!?…:])[ ]?-{2,}$"#, "") }
            // "View in browser", alone on its line: nothing to read.
            if line.count <= 90, line.count >= 11, let first = line.first, "VvRrOoSsTtPpHh[".contains(first),
               found(visible(line), #"^(view|read|open|see)( this)?( email| message| newsletter)?( online| (in|on) (your |a |the )?(web )?browser| as a web ?page)[.!]?$|^(trouble|problems?|having trouble) viewing.{0,40}$"#, insensitive: true) { line = "" }
            if ThreadStyle.isRule(line) { out.append(line); continue }
            // "# Heading", "* item", "**bold**", "__bold__", "*emphasis*", "`code`".
            if line.hasPrefix("#") {
                line = sub(line, #"^#{1,6} +(?=\S)"#, "")
                if found(line, #"^#{1,6}$"#) { line = "" }
            }
            if line.contains("*") {
                line = sub(line, #"^\* +(?=\S)"#, "• ")
                line = sub(line, #"\*\*([^*\n]+?)\s*\*\*"#, "$1")
                line = sub(line, #"(?<![\w*])\*(?=[^\s*])([^*\n]*[^\s*])\*(?![\w*])"#, "$1")
                line = line.replacingOccurrences(of: "**", with: "")
            }
            if line.contains("__") { line = sub(line, #"(?<![\w_])__([^_\n]+?)__(?![\w_])"#, "$1") }
            if line.contains("`") { line = sub(line, #"`([^`\n]+)`"#, "$1") }
            line = line.trimmingCharacters(in: .whitespaces)
            // The same line twice running is said once.
            if !line.isEmpty, line == out.last { continue }
            out.append(line)
        }
        let joined = sub(unwrap(out, width: wrap).joined(separator: "\n"), #"\n{3,}"#, "\n\n")
        return joined.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A line as read: each link its words.
    static func visible(_ text: String) -> String {
text.contains("](") ? sub(text, link, "$1") : text
    }

    private static func plainLine(_ l: String) -> Bool { !l.isEmpty && !l.contains("](") && !l.contains("://") }

    /// Each break between two plain lines: the first's length, what it would have been with
    /// the second's first word, and whether it stops mid-sentence.
    private static func breaks(_ lines: [String]) -> [(at: Int, length: Int, fitted: Int, open: Bool)] {
        func starts(_ l: String) -> Bool {
            l.hasPrefix("•") || l.hasPrefix("[") || l.hasPrefix(">") || l.hasPrefix("|")
                || l.range(of: #"^(\d{1,2}[.)]|[-–—*]) "#, options: .regularExpression) != nil
        }
        var out: [(at: Int, length: Int, fitted: Int, open: Bool)] = []
        for i in lines.indices.dropLast() where plainLine(lines[i]) && plainLine(lines[i + 1]) && !starts(lines[i + 1]) {
            guard lines[i].count >= 40, let word = lines[i + 1].split(separator: " ").first else { continue }
            let open = !(lines[i].last.map { ".!?:;".contains($0) } ?? true)
            out.append((i, lines[i].count, lines[i].count + 1 + word.count, open))
        }
        return out
    }

    /// The width a text was wrapped at (58 to 80 columns), when it shows it was: three or more
    /// lines, stopping mid-sentence, that fit one width which the next line's first word
    /// wouldn't have fitted in.
    static func wrapWidth(_ lines: [String]) -> Int? {
        let open = breaks(lines).filter(\.open)
        guard open.count >= 3 else { return nil }
        var width = 0
        var most = 0
        for w in 58...80 {
            let n = open.filter { $0.length <= w && w < $0.fitted }.count
            if n > most { most = n; width = w }
        }
        return most >= 3 ? width : nil
    }

    static func wrapWidth(of text: String) -> Int? {
        guard text.count >= 180 else { return nil }
        return wrapWidth(text.components(separatedBy: "\n").map { $0.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).joined(separator: " ") })
    }

    /// Lines broken at a fixed width (plain text wrapped at 58 to 80 columns) run on again, so
    /// a bubble breaks them where it has room. Only when the text shows it was wrapped
    /// (`wrapWidth`, of these lines or of the whole message they're from).
    static func unwrap(_ lines: [String], width: Int? = nil) -> [String] {
        guard let width = width ?? wrapWidth(lines) else { return lines }
        let joins = Set(breaks(lines).filter { $0.length <= width && width < $0.fitted }.map(\.at))
        guard !joins.isEmpty else { return lines }
        var out: [String] = []
        var join = false
        for (i, line) in lines.enumerated() {
            if join { out[out.count - 1] += " " + line } else { out.append(line) }
            join = joins.contains(i)
        }
        return out
    }

    // MARK: Cutting short

    /// `text` (links in the one form) cut to at most `limit` characters as read, at the end of
    /// a paragraph, else a sentence, else a word, and never inside a link. "…" marks the cut.
    static func excerpt(_ text: String, limit: Int) -> String {
        guard let re = linkRegex else { return String(text.prefix(limit)) }
        let ns = text as NSString
        var kept = ""        // whole pieces that fit
        var seen = 0         // their length as read
        var at = 0
        var tail = ""        // the part of the last text piece that fits
        var full = true
        func take(text piece: String) -> Bool {
            if seen + piece.count <= limit { kept += piece; seen += piece.count; return true }
            tail = String(piece.prefix(max(0, limit - seen)))
            return false
        }
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > at, !take(text: ns.substring(with: NSRange(location: at, length: m.range.location - at))) { full = false; break }
            let words = ns.substring(with: m.range(at: 1))
            if seen + words.count > limit { full = false; at = m.range.location; break }
            kept += ns.substring(with: m.range)
            seen += words.count
            at = m.range.location + m.range.length
        }
        if full {
            if at < ns.length, !take(text: ns.substring(from: at)) { full = false }
            if full { return text }
        }
        // Where to stop: a paragraph's end in the last third, else a sentence's or a word's in
        // the piece that was cut.
        let whole = kept + tail
        if let p = whole.range(of: "\n\n", options: .backwards), whole.distance(from: whole.startIndex, to: p.lowerBound) >= whole.count * 3 / 5 {
            return String(whole[..<p.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines) + " …"
        }
        var cut = tail
        if let ends = regex(#"[.!?…]["')”’]?(?=\s)"#),
           let last = ends.matches(in: cut, range: NSRange(location: 0, length: (cut as NSString).length)).last,
           last.range.location + last.range.length >= (cut as NSString).length / 2 {
            cut = (cut as NSString).substring(to: last.range.location + last.range.length)
            return (kept + cut).trimmingCharacters(in: .whitespacesAndNewlines) + " …"
        }
        if let w = cut.lastIndex(where: \.isWhitespace) { cut = String(cut[..<w]) } else if !kept.isEmpty { cut = "" }
        let made = (kept + cut).trimmingCharacters(in: .whitespacesAndNewlines)
        return made.trimmingCharacters(in: CharacterSet(charactersIn: ",;:-–—")) + "…"
    }
}