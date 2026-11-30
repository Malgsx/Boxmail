import Foundation

/// Readable plain text from mail, never markup. The reader's plain text, the list's previews,
/// a folded message's line and the long press all go through here.
///
/// Sender HTML becomes text the way upstream's inbox_core::html_to_text does it, with more of
/// what real mail carries: the head, styles, scripts, comments (Outlook's conditional ones too)
/// and anything the sender hid (display:none, the hidden attribute, mso-hide:all: preheaders)
/// are dropped; blocks become lines; paragraphs, headings, tables and lists get a blank line
/// after them; list items a bullet or their number; table cells a space; a link keeps its words,
/// a picture nothing; entities decode; whitespace collapses. Then, for any text: zero-width and
/// direction characters and invisible padding (U+034F, U+3164, ...) go, as do runs of three or
/// more box-drawing or block characters.
public enum HTMLText {
    // MARK: What callers use

    /// Text as a person reads it: the text itself when it's plain (its lines kept), or the words
    /// of its markup when it's HTML.
    public static func readable(_ text: String) -> String {
        looksLikeMarkup(text) ? plain(fromHTML: text) : cleanPlain(text)
    }

    /// One line for a list's preview or a folded message: 'readable', with every run of
    /// whitespace one space.
    public static func previewLine(_ text: String) -> String {
        oneLine(readable(text))
    }

    /// Whether the text is HTML rather than words: a doctype, an html, head, body or style
    /// element, Outlook's conditional comments, or two or more of the elements mail is made of.
    /// One "<b>" in a sentence about markup is still words.
    public static func looksLikeMarkup(_ text: String) -> Bool {
        guard text.utf8.contains(lt) else { return false }
        let bytes = Array(text.utf8)
        var tags = 0
        var i = 0
        let n = bytes.count
        while i < n {
            guard bytes[i] == lt, i + 1 < n else { i += 1; continue }
            var j = i + 1
            if bytes[j] == bang {
                // "<!doctype", "<!--[if mso]>", "<![endif]-->"
                let rest = lowerASCII(bytes, from: j + 1, count: 8)
                if rest.hasPrefix("doctype") || rest.hasPrefix("--[if") || rest.hasPrefix("[endif]") { return true }
                i += 1
                continue
            }
            if bytes[j] == slash { j += 1 }
            let start = j
            while j < n, isNameByte(bytes[j]) || bytes[j] == colon { j += 1 }
            guard j > start, j - start <= 10 else { i += 1; continue }
            // A tag's name ends at a space, ">", "/", or the end of a cut-off preview.
            if j < n, !(isSpace(bytes[j]) || bytes[j] == gt || bytes[j] == slash) { i += 1; continue }
            let name = String(decoding: bytes[start..<j], as: UTF8.self).lowercased()
            if ["html", "head", "body", "style"].contains(name) { return true }
            if mailElements.contains(name) {
                tags += 1
                if tags >= 2 { return true }
            }
            i = j
        }
        return false
    }

    /// The words of sender HTML, as described above.
    public static func plain(fromHTML html: String) -> String {
        let first = finish(convert(html, dropHidden: true))
        // A hidden element left open would hide the rest: then everything rather than nothing.
        return first.isEmpty ? finish(convert(html, dropHidden: false)) : first
    }

    /// Plain text tidied: invisible characters and box-drawing runs gone, trailing spaces gone,
    /// at most one blank line between paragraphs, no blank lines at either end.
    public static func cleanPlain(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        t = stripInvisible(t)
        t = stripBoxRuns(t)
        var lines: [String] = []
        var blank = 0
        for raw in t.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            while let last = line.last, last.isWhitespace { line.removeLast() }
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                blank += 1
                continue
            }
            if !lines.isEmpty, blank > 0 { lines.append("") }
            blank = 0
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// Every run of whitespace one space, trimmed.
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    // MARK: Characters

    /// Zero-width, joiner, direction-control and filler characters senders use as invisible
    /// padding (guard.rs display_text's set, plus U+034F, U+115F/1160, U+17B4/5, U+180E,
    /// U+2061-2064, U+206A-206F, U+2800, U+3164 and U+FFA0).
    public static func isInvisible(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E,
             0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x206F,
             0x2800, 0x3164, 0xFEFF, 0xFFA0:
            return true
        default:
            return false
        }
    }

    /// Box drawing (U+2500-257F), block elements (U+2580-259F) and the black rectangle.
    public static func isBoxDrawing(_ s: Unicode.Scalar) -> Bool {
        (0x2500...0x259F).contains(s.value) || s.value == 0x25AC
    }

    static func stripInvisible(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isInvisible) else { return text }
        var out = String.UnicodeScalarView()
        for s in text.unicodeScalars where !isInvisible(s) { out.append(s) }
        return String(out)
    }

    /// Runs of three or more box-drawing characters in a row are taken out; one or two (a "│"
    /// between words) stay.
    static func stripBoxRuns(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isBoxDrawing) else { return text }
        let scalars = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            guard isBoxDrawing(scalars[i]) else { out.append(scalars[i]); i += 1; continue }
            var j = i
            while j < scalars.count, isBoxDrawing(scalars[j]) { j += 1 }
            if j - i < 3 { out.append(contentsOf: scalars[i..<j]) }
            i = j
        }
        return String(out)
    }

    // MARK: The conversion

    private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/"), bang = UInt8(ascii: "!")
    private static let quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'"), question = UInt8(ascii: "?")
    private static let dash = UInt8(ascii: "-"), equals = UInt8(ascii: "="), colon = UInt8(ascii: ":")

    /// Elements mail is made of, for 'looksLikeMarkup'.
    private static let mailElements: Set<String> = [
        "table", "tbody", "thead", "tr", "td", "th", "div", "span", "p", "br", "a", "img", "font", "center",
        "meta", "link", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "b", "i", "u", "strong", "em",
        "blockquote", "hr", "title", "script", "section", "o:p",
    ]
    /// Elements whose whole content is dropped.
    private static let skipped: Set<String> = [
        "head", "style", "script", "title", "noscript", "template", "xml", "svg", "math", "object",
        "iframe", "select", "textarea", "audio", "video", "canvas", "map",
    ]
    /// Elements whose content is raw text: only their own end tag ends them.
    private static let rawText: Set<String> = ["style", "script", "title", "textarea", "xml"]
    /// Elements with no end tag.
    private static let void: Set<String> = [
        "br", "img", "meta", "link", "input", "hr", "wbr", "col", "area", "base", "source", "track", "embed", "param", "basefont",
    ]
    /// Blocks: a line of their own.
    private static let blocks: Set<String> = [
        "div", "tr", "li", "dt", "dd", "section", "article", "header", "footer", "nav", "aside", "main",
        "center", "address", "figure", "figcaption", "form", "fieldset", "details", "summary", "caption", "tbody", "thead", "tfoot",
    ]
    /// Blocks with a blank line after them.
    private static let paragraphs: Set<String> = [
        "p", "h1", "h2", "h3", "h4", "h5", "h6", "table", "blockquote", "dl",
    ]

    private struct Builder {
        var out = String.UnicodeScalarView()
        /// The lists the text is in, innermost last: ordered ones with their next number.
        var lists: [(ordered: Bool, next: Int)] = []
        var pre = 0

        mutating func text(_ s: String) {
            if pre > 0 {
                // Preformatted: its spaces are kept through the tidying (see 'kept').
                for c in s.unicodeScalars {
                    switch c {
                    case " ", "\u{A0}": out.append(HTMLText.kept)
                    case "\t": out.append(contentsOf: [HTMLText.kept, HTMLText.kept, HTMLText.kept, HTMLText.kept])
                    case "\r": break
                    default: out.append(c)
                    }
                }
                return
            }
            // Line breaks in HTML source are only whitespace; tags make the lines.
            var space = false
            for c in s.unicodeScalars {
                if c == " " || c == "\n" || c == "\r" || c == "\t" || c == "\u{0C}" || c == "\u{A0}" {
                    space = true
                } else {
                    if space { out.append(" ") }
                    space = false
                    out.append(c)
                }
            }
            if space { out.append(" ") }
        }

        mutating func add(_ s: String) { out.append(contentsOf: s.unicodeScalars) }

        /// Ends the current line so that n line breaks follow the text so far. Empty blocks add
        /// nothing, so they never open blank lines.
        mutating func endLines(_ n: Int) {
            while let last = out.last, last == " " || last == "\t" { out.removeLast() }
            if out.isEmpty { return }
            var have = 0
            for c in out.reversed() {
                if c == "\n" { have += 1 } else { break }
            }
            if have < n { add(String(repeating: "\n", count: n - have)) }
        }
    }

    /// The conversion's raw lines. Text before a body tag that holds no letter is the head's
    /// leftovers (Outlook's "96" from o:PixelsPerInch in a preview cut short), not words.
    private static func convert(_ html: String, dropHidden: Bool) -> String {
        let b = Array(html.utf8)
        let n = b.count
        let bodyAt = find(b, "<body", from: 0)
        var w = Builder()
        var skipping: (name: String, depth: Int)?
        var i = 0
        var textStart = 0

        func flush(_ end: Int) {
            guard skipping == nil, end > textStart else { return }
            var s = String(decoding: b[textStart..<end], as: UTF8.self)
            if s.contains("&") { s = decodeEntities(s) }
            if let bodyAt, end <= bodyAt, !s.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) { return }
            w.text(s)
        }

        while i < n {
            guard b[i] == lt, i + 1 < n else { i += 1; continue }
            let c = b[i + 1]
            // Comments, conditional comments, CDATA, doctype and processing instructions.
            if c == bang || c == question {
                flush(i)
                if c == bang, i + 3 < n, b[i + 2] == dash, b[i + 3] == dash {
                    i = commentEnd(b, from: i + 4)
                } else {
                    i = (indexOf(b, gt, from: i + 2).map { $0 + 1 }) ?? n
                }
                textStart = i
                continue
            }
            let closing = c == slash
            var j = i + (closing ? 2 : 1)
            let nameStart = j
            while j < n, isNameByte(b[j]) || b[j] == colon { j += 1 }
            guard j > nameStart, isLetter(b[nameStart]) else { i += 1; continue }
            let name = String(decoding: b[nameStart..<j], as: UTF8.self).lowercased()
            // The tag's end, past quoted values. A tag cut off (a preview cut short) ends the text.
            guard let end = tagEnd(b, from: j) else {
                flush(i)
                textStart = n
                break
            }
            flush(i)
            let attributes = String(decoding: b[j..<end], as: UTF8.self)
            let selfClosing = attributes.hasSuffix("/")
            i = end + 1
            textStart = i

            if var skip = skipping {
                if name == skip.name {
                    if closing { skip.depth -= 1 } else if !selfClosing { skip.depth += 1 }
                    skipping = skip.depth > 0 ? skip : nil
                } else if skip.name == "head", name == "body", !closing {
                    // A head left open ends where the body starts.
                    skipping = nil
                    apply(name, closing: false, into: &w)
                }
                continue
            }
            if !closing, !selfClosing, !void.contains(name), skipped.contains(name) || (dropHidden && hidden(attributes)) {
                skipping = (name, 1)
                if rawText.contains(name) {
                    // Its text may hold "<": straight to its end tag.
                    i = find(b, "</" + name, from: i) ?? n
                    textStart = i
                }
                continue
            }
            apply(name, closing: closing, into: &w)
        }
        flush(n)
        return String(w.out)
    }

    private static func apply(_ name: String, closing: Bool, into w: inout Builder) {
        switch (name, closing) {
        case ("br", _):
            w.add("\n")
        case ("li", false):
            w.endLines(1)
            w.add(String(repeating: "  ", count: max(0, w.lists.count - 1)))
            if var list = w.lists.last, list.ordered {
                w.add("\(list.next). ")
                list.next += 1
                w.lists[w.lists.count - 1] = list
            } else {
                w.add("• ")
            }
        case ("ul", false), ("ol", false):
            w.endLines(w.lists.isEmpty ? 2 : 1)
            w.lists.append((ordered: name == "ol", next: 1))
        case ("ul", true), ("ol", true):
            if !w.lists.isEmpty { w.lists.removeLast() }
            w.endLines(w.lists.isEmpty ? 2 : 1)
        case ("pre", false):
            w.endLines(2)
            w.pre += 1
        case ("pre", true):
            w.pre = max(0, w.pre - 1)
            w.endLines(2)
        case ("td", true), ("th", true):
            w.add(" ")
        case ("hr", _):
            w.endLines(2)
        default:
            if paragraphs.contains(name) {
                w.endLines(2)
            } else if blocks.contains(name) {
                w.endLines(1)
            }
        }
    }

    /// Hidden by its sender: display:none, mso-hide:all, or the hidden attribute.
    private static func hidden(_ attributes: String) -> Bool {
        let a = attributes.lowercased()
        guard a.contains("none") || a.contains("hid") else { return false }
        let squeezed = a.filter { !$0.isWhitespace }
        if squeezed.contains("display:none") || squeezed.contains("mso-hide:all") { return true }
        // The bare hidden attribute (not aria-hidden, not visibility:hidden).
        let words = a.split(whereSeparator: { $0.isWhitespace || $0 == "/" })
        return words.contains { $0 == "hidden" || $0.hasPrefix("hidden=") }
    }

    /// Collapses runs of spaces, trims each line (a nested list item keeps its indent) and keeps
    /// at most one blank line between blocks.
    /// A space inside <pre>, held apart from the spaces that collapse until the end.
    fileprivate static let kept: Unicode.Scalar = "\u{E001}"

    private static func finish(_ text: String) -> String {
        var t = stripInvisible(text)
        t = stripBoxRuns(t)
        var out: [String] = []
        var blank = 0
        for line in t.split(separator: "\n", omittingEmptySubsequences: false) {
            let leading = line.prefix(while: { $0 == " " }).count
            let collapsed = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            if collapsed.isEmpty {
                blank += 1
                continue
            }
            if !out.isEmpty, blank > 0 { out.append("") }
            blank = 0
            let isItem = collapsed.hasPrefix("• ") || collapsed.first?.isNumber == true
            out.append(isItem && leading > 0 ? String(repeating: " ", count: leading) + collapsed : collapsed)
        }
        return out.joined(separator: "\n").replacingOccurrences(of: String(Character(kept)), with: " ")
    }

    // MARK: Scanning bytes

    private static func isNameByte(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == dash
    }

    private static func isLetter(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }

    private static func isSpace(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C
    }

    private static func lowerASCII(_ b: [UInt8], from: Int, count: Int) -> String {
        guard from < b.count else { return "" }
        return String(decoding: b[from..<min(b.count, from + count)], as: UTF8.self).lowercased()
    }

    private static func indexOf(_ b: [UInt8], _ c: UInt8, from: Int) -> Int? {
        var i = from
        while i < b.count {
            if b[i] == c { return i }
            i += 1
        }
        return nil
    }

    /// Where the needle (ASCII, matched without case) starts at or after 'from'.
    static func find(_ b: [UInt8], _ needle: String, from: Int) -> Int? {
        let nb = Array(needle.lowercased().utf8)
        guard !nb.isEmpty, b.count >= nb.count, from <= b.count - nb.count else { return nil }
        var i = from
        let last = b.count - nb.count
        while i <= last {
            var k = 0
            while k < nb.count {
                var c = b[i + k]
                if c >= 0x41 && c <= 0x5A { c += 32 }
                if c != nb[k] { break }
                k += 1
            }
            if k == nb.count { return i }
            i += 1
        }
        return nil
    }

    /// Past a comment's end ("-->", "--!>", or the ">" of "<!-->"), or the end of the text.
    private static func commentEnd(_ b: [UInt8], from: Int) -> Int {
        if from < b.count, b[from] == gt { return from + 1 }
        if from + 1 < b.count, b[from] == dash, b[from + 1] == gt { return from + 2 }
        var i = from
        while i + 2 < b.count {
            if b[i] == dash, b[i + 1] == dash {
                if b[i + 2] == gt { return i + 3 }
                if i + 3 < b.count, b[i + 2] == bang, b[i + 3] == gt { return i + 4 }
            }
            i += 1
        }
        return b.count
    }

    /// The ">" that ends a tag, past quoted attribute values (a quote opens a value only after "=").
    private static func tagEnd(_ b: [UInt8], from: Int) -> Int? {
        var i = from
        var afterEquals = false
        while i < b.count {
            let c = b[i]
            if c == gt { return i }
            if afterEquals, c == quote || c == apostrophe {
                guard let close = indexOf(b, c, from: i + 1) else { return nil }
                i = close + 1
                afterEquals = false
                continue
            }
            if c == equals {
                afterEquals = true
            } else if !isSpace(c) {
                afterEquals = false
            }
            i += 1
        }
        return nil
    }

    // MARK: Entities

    /// "&name;", "&#nnn;" and "&#xhh;" as characters; a few legacy names without the semicolon.
    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        out.reserveCapacity(s.utf8.count)
        var rest = Substring(s)
        while let ampIndex = rest.firstIndex(of: "&") {
            out += rest[..<ampIndex]
            let after = rest[rest.index(after: ampIndex)...]
            if let semi = after.prefix(32).firstIndex(of: ";"), let ch = entity(String(after[..<semi])) {
                out += ch
                rest = after[after.index(after: semi)...]
                continue
            }
            // Legacy names browsers accept without ";".
            var matched = false
            for legacy in ["nbsp", "amp", "lt", "gt", "quot", "copy", "reg"] where after.hasPrefix(legacy) {
                let next = after.dropFirst(legacy.count).first
                if next.map({ !($0.isLetter || $0.isNumber) }) ?? true {
                    out += named[legacy] ?? ""
                    rest = after.dropFirst(legacy.count)
                    matched = true
                    break
                }
            }
            if !matched {
                out += "&"
                rest = after
            }
        }
        out += rest
        return out
    }

    static func entity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let code: UInt32?
            if digits.hasPrefix("x") || digits.hasPrefix("X") {
                code = UInt32(digits.dropFirst(), radix: 16)
            } else {
                code = UInt32(digits)
            }
            guard let code, code > 0 else { return nil }
            // Windows-1252's C1 range, as browsers read it (&#150; is an en dash).
            if let mapped = cp1252[code] { return String(mapped) }
            guard let scalar = Unicode.Scalar(code) else { return nil }
            return String(Character(scalar))
        }
        return named[name]
    }

    private static let cp1252: [UInt32: Character] = [
        0x80: "€", 0x82: "‚", 0x83: "ƒ", 0x84: "„", 0x85: "…", 0x86: "†", 0x87: "‡", 0x88: "ˆ", 0x89: "‰", 0x8A: "Š",
        0x8B: "‹", 0x8C: "Œ", 0x8E: "Ž", 0x91: "‘", 0x92: "’", 0x93: "“", 0x94: "”", 0x95: "•", 0x96: "–", 0x97: "—",
        0x98: "˜", 0x99: "™", 0x9A: "š", 0x9B: "›", 0x9C: "œ", 0x9E: "ž", 0x9F: "Ÿ",
    ]

    private static let named: [String: String] = [
        "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "copy": "©", "reg": "®", "trade": "™",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”",
        "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›", "middot": "·", "bull": "•", "times": "×",
        "divide": "÷", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "curren": "¤", "deg": "°", "plusmn": "±",
        "sect": "§", "para": "¶", "dagger": "†", "Dagger": "‡", "permil": "‰", "prime": "′", "Prime": "″",
        "iexcl": "¡", "iquest": "¿", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup1": "¹", "sup2": "²", "sup3": "³",
        "micro": "µ", "ordf": "ª", "ordm": "º", "not": "¬", "macr": "¯", "acute": "´", "cedil": "¸", "uml": "¨", "brvbar": "¦",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "rArr": "⇒", "lArr": "⇐",
        "hearts": "♥", "spades": "♠", "clubs": "♣", "diams": "♦", "check": "✓",
        "ensp": " ", "emsp": " ", "thinsp": " ", "hairsp": " ", "numsp": " ", "puncsp": " ",
        "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}", "shy": "\u{00AD}", "NoBreak": "\u{2060}",
        "ZeroWidthSpace": "\u{200B}",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Igrave": "Ì", "Iacute": "Í", "Icirc": "Î", "Iuml": "Ï",
        "ETH": "Ð", "Ntilde": "Ñ", "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô", "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø",
        "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü", "Yacute": "Ý", "THORN": "Þ", "szlig": "ß",
        "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç",
        "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï",
        "eth": "ð", "ntilde": "ñ", "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø",
        "ugrave": "ù", "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "thorn": "þ", "yuml": "ÿ",
        "OElig": "Œ", "oelig": "œ", "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ", "fnof": "ƒ", "circ": "ˆ", "tilde": "˜",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "pi": "π", "mu": "μ", "Omega": "Ω", "omega": "ω",
        "infin": "∞", "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈", "minus": "−", "radic": "√", "sum": "∑",
    ]
}
