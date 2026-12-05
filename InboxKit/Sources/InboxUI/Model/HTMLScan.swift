import Foundation

/// A reader of sender HTML's markup in one pass, never going back: the time it takes grows with
/// the length of the mail and nothing else, however the markup is broken (a regular expression
/// over tags backtracks: one malformed message could freeze the reader for minutes).
///
/// It follows the HTML tokenizer where that decides what a web view would see (tag and attribute
/// boundaries, quoted and unquoted values, comments, raw-text elements), and is stricter where the
/// tokenizer would let a broken tag swallow the mail: a quoted value that runs past a `>` into
/// the next tag ends at that `>`. Whatever it writes out is re-made: tags from their parsed parts
/// with every value double-quoted, text with no `<` left in it, so a web view reads exactly the
/// tags written here and no others.
enum HTMLScan {
    /// The most of a message's HTML that's read (bytes of UTF-8); the rest is left off with a line
    /// saying so.
    static let maxBytes = 1_000_000

    static let clippedNote = "<p style=\"color:gray;font-size:14px\">The rest of this message is too long to show here.</p>"

    struct Tag {
        /// As written (letters, digits, ':', '-', '_', '.').
        var name: String
        var lower: String
        var closing: Bool
        var selfClosing: Bool
        var attributes: [ReaderHTML.HTMLAttribute]
    }

    /// What to do with a start or end tag: write it (as given back, re-made), or leave it out.
    enum Decision {
        case keep(Tag)
        case replace(String)
        case drop
    }

    /// Elements whose whole content goes with them.
    static let dropWithContent: Set<String> = ["script", "iframe", "object", "applet", "noscript", "template", "frameset",
                                               "audio", "video", "select", "textarea", "portal", "noembed", "noframes"]
    /// Raw text: their content is never markup (a style sheet, the title).
    static let rawText: Set<String> = ["style", "title", "xmp"]

    // MARK: Bytes

    @inline(__always) static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D }
    @inline(__always) static func isAlpha(_ b: UInt8) -> Bool { let l = b | 0x20; return l >= 0x61 && l <= 0x7A }
    @inline(__always) static func lower(_ b: UInt8) -> UInt8 { b >= 0x41 && b <= 0x5A ? b | 0x20 : b }
    @inline(__always) static func isNameByte(_ b: UInt8) -> Bool {
        isAlpha(b) || (b >= 0x30 && b <= 0x39) || b == 0x3A || b == 0x2D || b == 0x5F || b == 0x2E
    }

    /// The HTML's bytes, without NULs, cut at `maxBytes` (on a character's edge). True when cut.
    static func bytes(_ html: String) -> ([UInt8], Bool) {
        var b = [UInt8]()
        b.reserveCapacity(min(html.utf8.count, maxBytes))
        var clipped = false
        for byte in html.utf8 {
            if byte == 0 { continue }
            if b.count >= maxBytes { clipped = true; break }
            b.append(byte)
        }
        if clipped {
            // Not in the middle of a character.
            while let last = b.last, last & 0xC0 == 0x80 { b.removeLast() }
            if let last = b.last, last >= 0xC0 { b.removeLast() }
        }
        return (b, clipped)
    }

    /// ASCII letters lowered (names are ASCII here).
    static func asciiLower(_ b: [UInt8], _ range: Range<Int>) -> String {
        var any = false
        for k in range where b[k] >= 0x41 && b[k] <= 0x5A { any = true; break }
        guard any else { return string(b, range) }
        return String(decoding: b[range].map(lower), as: UTF8.self)
    }

    static func string(_ b: [UInt8], _ range: Range<Int>) -> String {
        String(decoding: b[range], as: UTF8.self)
    }

    /// Whether `b` at `i` starts with `ascii` (lower case), ignoring case.
    static func hasPrefix(_ b: [UInt8], _ i: Int, _ ascii: [UInt8]) -> Bool {
        guard i + ascii.count <= b.count else { return false }
        for k in 0..<ascii.count where lower(b[i + k]) != ascii[k] { return false }
        return true
    }

    // MARK: Tags

    /// Reads a tag starting at `i` (the byte after `<`, or after `</`). Returns it and where it
    /// ends (after its `>`), or nil when the mail ends inside it. A tag whose name has anything
    /// odd in it comes back with an empty name (to be left out).
    static func readTag(_ b: [UInt8], from start: Int, closing: Bool) -> (Tag, Int)? {
        let n = b.count
        var i = start
        while i < n, !isSpace(b[i]), b[i] != 0x2F, b[i] != 0x3E { i += 1 }
        let valid = b[start..<i].allSatisfy(isNameByte)
        let name = valid ? string(b, start..<i) : ""
        let lowerName = valid ? asciiLower(b, start..<i) : ""
        var attributes: [ReaderHTML.HTMLAttribute] = []
        var selfClosing = false
        while true {
            while i < n, isSpace(b[i]) || b[i] == 0x2F {
                if b[i] == 0x2F, i + 1 < n, b[i + 1] == 0x3E { selfClosing = true }
                i += 1
            }
            guard i < n else { return nil }
            if b[i] == 0x3E { i += 1; break }
            selfClosing = false
            // A name: up to a space, '/', '>' or '=' (a leading '=' is part of it).
            let nameStart = i
            i += 1
            while i < n, !isSpace(b[i]), b[i] != 0x2F, b[i] != 0x3E, b[i] != 0x3D { i += 1 }
            let validName = b[nameStart..<i].allSatisfy(isNameByte)
            let attrName = string(b, nameStart..<i)
            var j = i
            while j < n, isSpace(b[j]) { j += 1 }
            var value: String?
            if j < n, b[j] == 0x3D {
                j += 1
                while j < n, isSpace(b[j]) { j += 1 }
                if j < n, b[j] == 0x22 || b[j] == 0x27 {
                    let quote = b[j]
                    let valueStart = j + 1
                    var k = valueStart
                    var firstGT = -1
                    var closed = false
                    while k < n {
                        let c = b[k]
                        if c == quote { closed = true; break }
                        if c == 0x3E, firstGT < 0 { firstGT = k }
                        // Past a '>' and into the next tag: the quote was never closed. The
                        // value ends at that '>', and so does the tag.
                        if c == 0x3C, firstGT >= 0 { break }
                        k += 1
                    }
                    if closed {
                        value = string(b, valueStart..<k)
                        i = k + 1
                    } else if firstGT >= 0 {
                        value = string(b, valueStart..<firstGT)
                        if validName { attributes.append(.init(name: attrName, value: value)) }
                        return (Tag(name: name, lower: lowerName, closing: closing, selfClosing: false,
                                    attributes: attributes), firstGT + 1)
                    } else {
                        return nil
                    }
                } else {
                    // Unquoted: up to a space or '>' ('/' is part of it: a URL's path).
                    let valueStart = j
                    while j < n, !isSpace(b[j]), b[j] != 0x3E { j += 1 }
                    value = string(b, valueStart..<j)
                    i = j
                }
            }
            if validName { attributes.append(.init(name: attrName, value: value)) }
        }
        return (Tag(name: name, lower: lowerName, closing: closing, selfClosing: selfClosing, attributes: attributes), i)
    }

    /// Where `</name` (followed by a space, '/', '>' or the end) next starts at or after `i`.
    static func findEnd(_ b: [UInt8], _ name: String, from i: Int) -> Int? {
        let lowerName = Array(name.lowercased().utf8)
        let n = b.count
        var k = i
        while k + 1 < n {
            if b[k] == 0x3C, b[k + 1] == 0x2F, hasPrefix(b, k + 2, lowerName) {
                let after = k + 2 + lowerName.count
                if after >= n || isSpace(b[after]) || b[after] == 0x2F || b[after] == 0x3E { return k }
            }
            k += 1
        }
        return nil
    }

    /// The end of the tag that starts at `i` (a `</name …>`): after its `>`, or the mail's end.
    static func skipEndTag(_ b: [UInt8], at i: Int) -> Int {
        readTag(b, from: i + 2, closing: true)?.1 ?? b.count
    }

    // MARK: The pass

    /// Writes the HTML again: text kept (a stray `<` written `&lt;`), comments and processing
    /// instructions left out, a doctype kept, the content of `dropWithContent` elements left out,
    /// raw text kept with no `<` in it, every other tag as `decide` says.
    static func rewrite(_ b: [UInt8], decide: (Tag) -> Decision) -> [UInt8] {
        let n = b.count
        var out = [UInt8]()
        out.reserveCapacity(n + n / 8)
        var noEnd: Set<String> = []
        var i = 0
        func emit(_ s: String) { out.append(contentsOf: s.utf8) }
        while i < n {
            let c = b[i]
            guard c == 0x3C else {
                // Text, up to the next '<'.
                var k = i
                while k < n, b[k] != 0x3C { k += 1 }
                out.append(contentsOf: b[i..<k])
                i = k
                continue
            }
            let next = i + 1 < n ? b[i + 1] : 0
            if next == 0x21 {
                // <!-- comment -->, <!doctype …>, or another <! … > (a bogus comment).
                if hasPrefix(b, i + 2, Array("--".utf8)) {
                    var k = i + 4
                    if k < n, b[k] == 0x3E { i = k + 1; continue }
                    if k + 1 < n, b[k] == 0x2D, b[k + 1] == 0x3E { i = k + 2; continue }
                    var end = n
                    while k + 2 < n {
                        if b[k] == 0x2D, b[k + 1] == 0x2D {
                            if b[k + 2] == 0x3E { end = k + 3; break }
                            if k + 3 < n, b[k + 2] == 0x21, b[k + 3] == 0x3E { end = k + 4; break }
                        }
                        k += 1
                    }
                    i = end
                    continue
                }
                var k = i + 2
                while k < n, b[k] != 0x3E { k += 1 }
                let end = min(n, k + 1)
                if hasPrefix(b, i + 2, Array("doctype".utf8)), k < n, !b[(i + 2)..<k].contains(0x3C) {
                    out.append(contentsOf: b[i..<end])
                }
                i = end
                continue
            }
            if next == 0x3F {
                // <? … > : a bogus comment.
                var k = i + 2
                while k < n, b[k] != 0x3E { k += 1 }
                i = min(n, k + 1)
                continue
            }
            if next == 0x2F {
                let after = i + 2 < n ? b[i + 2] : 0
                guard isAlpha(after) else {
                    // </> is nothing; </ anything else is a bogus comment up to '>'.
                    var k = i + 2
                    while k < n, b[k] != 0x3E { k += 1 }
                    i = min(n, k + 1)
                    continue
                }
                guard let (tag, end) = readTag(b, from: i + 2, closing: true) else { i = n; continue }
                i = end
                guard !tag.name.isEmpty, !dropWithContent.contains(tag.lower) else { continue }
                switch decide(tag) {
                case .keep(let t): emit("</" + t.name + ">")
                case .replace(let s): emit(s)
                case .drop: break
                }
                continue
            }
            guard isAlpha(next) else {
                emit("&lt;")
                i += 1
                continue
            }
            guard let (tag, end) = readTag(b, from: i + 1, closing: false) else { i = n; continue }
            i = end
            guard !tag.name.isEmpty else { continue }
            if dropWithContent.contains(tag.lower) {
                // Its content goes too, up to its end tag; with none (the mail ends first) the
                // tag alone goes. One look for each name: none after here is none after later.
                if !noEnd.contains(tag.lower), let close = findEnd(b, tag.lower, from: i) {
                    i = skipEndTag(b, at: close)
                } else {
                    noEnd.insert(tag.lower)
                }
                continue
            }
            switch decide(tag) {
            case .keep(let t): emit(serialize(t))
            case .replace(let s): emit(s)
            case .drop: continue
            }
            if rawText.contains(tag.lower), !tag.selfClosing {
                // Raw text: kept up to its end tag, with no '<' left in it (a style sheet's
                // <!-- --> wrapping goes; any other '<' is escaped), so nothing in it reads as
                // a tag, however a web view takes the element.
                let close = noEnd.contains(tag.lower) ? nil : findEnd(b, tag.lower, from: i)
                if close == nil { noEnd.insert(tag.lower) }
                let stop = close ?? n
                var k = i
                let css = tag.lower == "style"
                while k < stop {
                    if b[k] == 0x3C {
                        if css, hasPrefix(b, k + 1, Array("!--".utf8)) { k += 4; continue }
                        emit(css ? "\\3c " : "&lt;")
                        k += 1
                        continue
                    }
                    if css, b[k] == 0x2D, k + 2 < stop, b[k + 1] == 0x2D, b[k + 2] == 0x3E { k += 3; continue }
                    out.append(b[k])
                    k += 1
                }
                if let close {
                    emit("</" + tag.name + ">")
                    i = skipEndTag(b, at: close)
                } else {
                    i = n
                }
            }
        }
        return out
    }

    static func serialize(_ tag: Tag) -> String {
        "<" + tag.name + ReaderHTML.serializeAttributes(tag.attributes) + (tag.selfClosing ? "/" : "") + ">"
    }

    // MARK: Looks

    /// Whether a style anywhere asks for something remote: `url(` then spaces, a quote, spaces
    /// and `//` or `http:` / `https:` and `//`.
    static func hasRemoteURL(_ b: [UInt8]) -> Bool {
        let n = b.count
        let url = Array("url(".utf8)
        var i = 0
        while i + 4 <= n {
            guard lower(b[i]) == 0x75, hasPrefix(b, i, url) else { i += 1; continue }
            var k = i + 4
            while k < n, isSpace(b[k]) { k += 1 }
            if k < n, b[k] == 0x22 || b[k] == 0x27 { k += 1 }
            while k < n, isSpace(b[k]) { k += 1 }
            if hasPrefix(b, k, Array("https:".utf8)) { k += 6 } else if hasPrefix(b, k, Array("http:".utf8)) { k += 5 }
            if k + 1 < n, b[k] == 0x2F, b[k + 1] == 0x2F { return true }
            i += 4
        }
        return false
    }

    /// Each link in the HTML: its href and the HTML of its words. A link's words end at its
    /// `</a>`, or where the next link starts (as a web view closes one link when another opens).
    static func anchors(_ html: String) -> [(href: String?, inner: String)] {
        let (b, _) = bytes(html)
        let n = b.count
        var found: [(String?, String)] = []
        var open: (href: String?, start: Int)?
        var i = 0
        while i < n {
            guard b[i] == 0x3C, i + 2 < n else { i += 1; continue }
            if lower(b[i + 1]) == 0x61, isSpace(b[i + 2]) || b[i + 2] == 0x3E || b[i + 2] == 0x2F {
                guard let (tag, end) = readTag(b, from: i + 1, closing: false) else { break }
                if let o = open { found.append((o.href, string(b, o.start..<i))) }
                open = (ReaderHTML.attributeValue("href", in: tag.attributes), end)
                i = end
                continue
            }
            if b[i + 1] == 0x2F, lower(b[i + 2]) == 0x61, i + 3 >= n || isSpace(b[i + 3]) || b[i + 3] == 0x3E {
                if let o = open { found.append((o.href, string(b, o.start..<i))) }
                open = nil
                i = skipEndTag(b, at: i)
                continue
            }
            i += 1
        }
        return found
    }
}