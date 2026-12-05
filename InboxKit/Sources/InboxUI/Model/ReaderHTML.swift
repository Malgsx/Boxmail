import Foundation

/// Sender HTML made safe to hand to a web view, following upstream's rules (docs/html.md,
/// sections 5 and 10; inbox-html's preprocess, sanitize and guard):
///
/// - Nothing runs: script, frames, objects, embeds, forms' fields, every on* attribute and
///   javascript:/vbscript:/data: links are taken out, a form becomes an inert block, and the page
///   is loaded with JavaScript off. The mail's own meta, base and link elements go.
/// - Nothing is fetched: a Content-Security-Policy of our own comes first in the document:
///   default-src 'none'; pictures only from data: (the message's own cid: parts are written in as
///   data:), styles only inline, fonts only data:, no forms, no base. After the person taps Show
///   for this message (or chose on their Mac to always show the sender's), https pictures are
///   allowed too; never http. Tracking pixels (2 px or less each way) are dropped either way.
/// - Remote pictures are counted so the reader can say "N images hidden · Show".
public enum ReaderHTML {
    /// What a message is shown on.
    public enum Surface: Sendable, Hashable {
        /// The reader's own page: light mode, mail with no design of its own, or mail that brings
        /// its own dark styles.
        case page
        /// A light band reaching the column's edges: mail designed for a light page, shown while
        /// the app is dark (style.md, "Reading").
        case lightBand
    }

    public struct Prepared: Sendable, Hashable {
        /// The document to load (base URL nil: about:blank).
        public var document: String
        public var surface: Surface
        /// Whether the web view should lay it out as light (designed mail) or follow the app.
        public var forcesLight: Bool
        /// Remote pictures waiting for Show (0 once shown).
        public var hiddenImages: Int
        /// Whether anything remote (a picture, a background) is held back.
        public var hasHiddenContent: Bool
    }

    /// The policy the document carries.
    public static func policy(showImages: Bool) -> String {
        let images = showImages ? "data: https:" : "data:"
        return "default-src 'none'; img-src \(images); style-src 'unsafe-inline'; font-src data:; media-src 'none'; "
            + "object-src 'none'; frame-src 'none'; child-src 'none'; script-src 'none'; connect-src 'none'; "
            + "form-action 'none'; base-uri 'none'"
    }

    /// The document for a web view. 'showImages' is the person's Show for this message;
    /// the sender's own 'imagesAllowed' counts the same.
    public static func prepare(_ html: MessageHTML, showImages: Bool, dark: Bool) -> Prepared {
        let show = showImages || html.imagesAllowed
        let cleaned = sanitize(html.source, showImages: show, inline: html.inlineImages)
        let lower = html.source.lowercased()
        let darkAware = lower.contains("prefers-color-scheme") || lower.contains("color-scheme")
        let unstyled = !lower.contains("background") && !lower.contains("bgcolor")
        let surface: Surface = dark && !darkAware && !unstyled ? .lightBand : .page
        let followsDark = dark && (darkAware || unstyled)
        var head = "<meta charset=\"utf-8\">"
        head += "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy(showImages: show))\">"
        head += "<meta name=\"referrer\" content=\"no-referrer\">"
        head += "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1, shrink-to-fit=no\">"
        head += "<meta name=\"color-scheme\" content=\"\(followsDark ? "light dark" : "light")\">"
        head += "<style>\(baseStyle(dark: followsDark, unstyled: unstyled))</style>"
        let (doctype, rest) = splitDoctype(cleaned.html)
        return Prepared(document: doctype + head + rest, surface: surface, forcesLight: !followsDark,
                        hiddenImages: cleaned.hidden, hasHiddenContent: cleaned.hidden > 0 || cleaned.remoteStyles && !show)
    }

    static func baseStyle(dark: Bool, unstyled: Bool) -> String {
        let ink = dark ? "#e7e7ea" : "#1d1d20"
        let link = dark ? "#8cb8ff" : "#2a62c9"
        var css = "html{-webkit-text-size-adjust:100%;}"
        css += "body{margin:0;padding:0;font-family:-apple-system,system-ui,'Helvetica Neue',sans-serif;font-size:16px;"
        css += "line-height:1.5;color:\(ink);background:transparent;overflow-wrap:break-word;word-wrap:break-word;}"
        css += "img{max-width:100%;height:auto;}pre{white-space:pre-wrap;}a{color:\(link);}"
        css += "blockquote{margin:0 0 0 2px;padding-left:12px;border-left:2px solid rgba(128,128,128,.35);}"
        css += "img[data-inbox-src]{outline:1px solid rgba(128,128,128,.3);outline-offset:-1px;}"
        if dark && unstyled {
            // Mail that only colours its words follows the app (upstream follow_theme_ink).
            css += "body *:not(a){color:\(ink) !important;}a, a *{color:\(link) !important;}"
        }
        return css
    }

    /// The mail's doctype stays first, so its layout mode is the sender's.
    static func splitDoctype(_ html: String) -> (String, String) {
        var s = Substring(html)
        while let f = s.first, f.isWhitespace || f == "\u{FEFF}" { s = s.dropFirst() }
        guard s.prefix(9).lowercased() == "<!doctype", let end = s.firstIndex(of: ">") else { return ("", String(s)) }
        return (String(s[...end]), String(s[s.index(after: end)...]))
    }

    // MARK: Cleaning

    struct Cleaned {
        var html: String
        /// Remote pictures held back.
        var hidden: Int
        /// Remote url()s in styles (the policy blocks them).
        var remoteStyles: Bool
    }

    /// Tags that go, alone (their content, if any, stays).
    private static let dropAlone: Set<String> = ["meta", "base", "link", "embed", "frame", "input", "param", "source", "track",
                                                 "keygen", "portal", "bgsound", "plaintext"]
    private static let linkAttributes = ["href", "action", "formaction", "xlink:href"]
    private static let droppedAttributeNames: Set<String> = [
        "srcset", "srcdoc", "ping", "dynsrc", "lowsrc", "formaction", "http-equiv", "autofocus"
    ]

    struct HTMLAttribute: Sendable, Hashable {
        var name: String { didSet { key = name.lowercased() } }
        var value: String?
        /// The name in lower case (looked up by it).
        private(set) var key: String

        init(name: String, value: String?) {
            self.name = name
            self.value = value
            self.key = name.lowercased()
        }
    }

    /// One pass over the mail (HTMLScan: linear time, at most `HTMLScan.maxBytes`), each tag
    /// re-made by the rules above.
    static func sanitize(_ source: String, showImages: Bool, inline: [MessageHTML.InlineImage]) -> Cleaned {
        var (bytes, clipped) = HTMLScan.bytes(source)
        // The message's own parts: cid: references become the picture itself.
        if !inline.isEmpty {
            var byID: [String: MessageHTML.InlineImage] = [:]
            for image in inline { byID[normalizedCID(image.contentID)] = image }
            let text = replace("cid:([^\"'\\s)>]+)", in: String(decoding: bytes, as: UTF8.self)) { groups in
                let id = normalizedCID(groups[1])
                guard let image = byID[id] ?? byID[normalizedCID(groups[1].removingPercentEncoding ?? groups[1])],
                      isPicture(image.mime) else { return groups[0] }
                return "data:\(image.mime);base64,\(image.data.base64EncodedString())"
            }
            bytes = Array(text.utf8)
        }
        var hidden = 0
        var out = HTMLScan.rewrite(bytes) { tag in
            let name = tag.lower
            if dropAlone.contains(name) { return .drop }
            if tag.closing { return name == "form" ? .replace("</div>") : .keep(tag) }
            var t = tag
            if t.attributes.isEmpty { return name == "form" ? .replace("<div>") : .keep(t) }
            var attrs = dropAttributes(t.attributes)
            if name == "img" {
                let src = attributeValue("src", in: attrs) ?? ""
                if isRemote(src) {
                    if isTracker(attrs) { return .drop }
                    if !showImages || !isHTTPS(src) {
                        renameAttribute("src", to: "data-inbox-src", in: &attrs)
                        hidden += 1
                    } else if src.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("//") {
                        setAttribute("src", "https:" + src.trimmingCharacters(in: .whitespacesAndNewlines), in: &attrs)
                    }
                } else if !(src.lowercased().hasPrefix("data:image/") || src.isEmpty) {
                    // file:, a cid: part that isn't here, anything else: nothing to load.
                    removeAttribute("src", in: &attrs)
                }
            }
            if let background = attributeValue("background", in: attrs), isRemote(background), !showImages || !isHTTPS(background) {
                renameAttribute("background", to: "data-inbox-background", in: &attrs)
                hidden += 1
            }
            for key in linkAttributes {
                if let value = attributeValue(key, in: attrs), !safeLink(value) {
                    removeAttribute(key, in: &attrs)
                }
            }
            if name == "form" {
                removeAttribute("action", in: &attrs)
                return .replace("<div" + serializeAttributes(attrs) + ">")
            }
            t.attributes = attrs
            return .keep(t)
        }
        let remoteStyles = HTMLScan.hasRemoteURL(out)
        if clipped { out.append(contentsOf: HTMLScan.clippedNote.utf8) }
        return Cleaned(html: String(decoding: out, as: UTF8.self), hidden: hidden, remoteStyles: remoteStyles)
    }

    static func normalizedCID(_ id: String) -> String {
        var t = id.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("cid:") { t = String(t.dropFirst(4)) }
        if t.hasPrefix("<") { t.removeFirst() }
        if t.hasSuffix(">") { t.removeLast() }
        return t.lowercased()
    }

    /// Only raster pictures are written in (SVG can carry script; upstream refuses it for Show).
    static func isPicture(_ mime: String) -> Bool {
        ["image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp", "image/heic", "image/bmp"].contains(mime.lowercased())
    }

    static func isRemote(_ url: String) -> Bool {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return u.hasPrefix("http:") || u.hasPrefix("https:") || u.hasPrefix("//")
    }

    static func isHTTPS(_ url: String) -> Bool {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return u.hasPrefix("https:") || u.hasPrefix("//")
    }

    /// A tracking pixel: 2 px or less each way (upstream preprocess; a 600 x 1 rule isn't one).
    static func isTracker(_ attrs: [HTMLAttribute]) -> Bool {
        func parseDimension(_ raw: String) -> Int? {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.hasSuffix("!important") {
                t = String(t.dropLast("!important".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if t.hasSuffix("px") { t = String(t.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !t.isEmpty else { return nil }
            if let n = Int(t) { return n }
            if let d = Double(t), d.isFinite { return Int(d) }
            return nil
        }
        func size(_ key: String) -> Int? {
            if let v = attributeValue(key, in: attrs), let n = parseDimension(v) { return n }
            guard let style = attributeValue("style", in: attrs) else { return nil }
            for decl in style.split(separator: ";") {
                guard let colon = decl.firstIndex(of: ":") else { continue }
                let prop = decl[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if prop == key {
                    return parseDimension(String(decl[decl.index(after: colon)...]))
                }
            }
            return nil
        }
        guard let w = size("width"), let h = size("height") else { return false }
        return w <= 2 && h <= 2
    }

    /// Links that may stay: web, mail, and the page's own anchors.
    static func safeLink(_ value: String) -> Bool {
        let v = HTMLText.decodeEntities(value).filter { !$0.isWhitespace && !($0.unicodeScalars.first.map(HTMLText.isInvisible) ?? false) }.lowercased()
        guard let colon = v.firstIndex(of: ":") else { return true }
        let scheme = v[..<colon]
        if scheme.contains("/") || scheme.contains("?") || scheme.contains("#") { return true }
        return ["http", "https", "mailto", "tel"].contains(String(scheme))
    }

    // MARK: Attributes

    /// The attributes of a tag's inside (what follows its name), read as HTMLScan reads a tag:
    /// unquoted values end at a space or '>', never at '/'.
    static func parseAttributes(_ raw: String) -> [HTMLAttribute] {
        let bytes = Array(("x " + raw + ">").utf8)
        return HTMLScan.readTag(bytes, from: 0, closing: false)?.0.attributes ?? []
    }

    static func serializeAttributes(_ attrs: [HTMLAttribute]) -> String {
        var out = ""
        for attr in attrs {
            if let value = attr.value {
                let escaped = value.replacingOccurrences(of: "\"", with: "&quot;")
                out += " \(attr.name)=\"\(escaped)\""
            } else {
                out += " \(attr.name)"
            }
        }
        return out
    }

    static func dropAttributes(_ attrs: [HTMLAttribute]) -> [HTMLAttribute] {
        attrs.filter { attr in
            let lower = attr.key
            if droppedAttributeNames.contains(lower) { return false }
            if lower.hasPrefix("on") && lower.count > 2 && lower.dropFirst(2).allSatisfy({ $0.isASCII && $0.isLetter }) {
                return false
            }
            return true
        }
    }

    static func attributeValue(_ key: String, in attrs: [HTMLAttribute]) -> String? {
        let target = key.lowercased()
        return attrs.first { $0.key == target }?.value
    }

    static func renameAttribute(_ key: String, to newKey: String, in attrs: inout [HTMLAttribute]) {
        let target = key.lowercased()
        for i in attrs.indices where attrs[i].key == target {
            attrs[i].name = newKey
        }
    }

    static func removeAttribute(_ key: String, in attrs: inout [HTMLAttribute]) {
        let target = key.lowercased()
        attrs.removeAll { $0.key == target }
    }

    static func setAttribute(_ key: String, _ value: String, in attrs: inout [HTMLAttribute]) {
        let target = key.lowercased()
        for i in attrs.indices where attrs[i].key == target {
            attrs[i].value = value
            return
        }
        attrs.append(HTMLAttribute(name: key, value: value))
    }

    // MARK: Regular expressions

    static func replace(_ pattern: String, in s: String, with template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    static func replace(_ pattern: String, in s: String, _ transform: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var groups: [String] = []
            for g in 0..<m.numberOfRanges {
                let r = m.range(at: g)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            out += transform(groups)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    static func firstMatch(_ pattern: String, in s: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        return re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
}

/// What the reader says about a link before opening it (upstream guard.rs check_link and
/// link_opens): where it really goes, and what's odd about it.
public struct MailLink: Sendable, Hashable {
    public enum Opens: Sendable, Hashable {
        /// https and http: the person's browser, after they confirm.
        case browser
        /// mailto: a new message here.
        case composer
        /// Anything else: never opened.
        case never
    }

    public var url: URL
    public var opens: Opens
    /// The host as it should be shown (lowercase; for mailto, the address).
    public var host: String
    /// The site it belongs to ("evil.test" for "a.b.evil.test").
    public var domain: String
    /// The link's words name another site than where it goes.
    public var namedHost: String?
    public var credentials: Bool
    public var port: Int?
    public var ipHost: Bool
    /// The host mixes letters of different alphabets (a Cyrillic "а" among Latin ones).
    public var mixedScripts: Bool

    public init(url: URL, words: String? = nil) {
        self.url = url
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "http", "https": opens = (url.host?.isEmpty == false) ? .browser : .never
        case "mailto": opens = .composer
        default: opens = .never
        }
        if scheme == "mailto" {
            let address = url.absoluteString.dropFirst("mailto:".count).split(separator: "?").first.map(String.init) ?? ""
            host = address.removingPercentEncoding ?? address
            domain = Self.registrable(host.split(separator: "@").last.map(String.init) ?? host)
        } else {
            let h = (url.host ?? "").lowercased()
            host = h
            domain = Self.registrable(h)
        }
        credentials = url.user != nil || url.password != nil
        let defaultPort = scheme == "https" ? 443 : 80
        port = url.port.flatMap { $0 == defaultPort ? nil : $0 }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        ipHost = scheme != "mailto" && (bare.contains(":") || (!bare.isEmpty && bare.allSatisfy { $0.isNumber || $0 == "." }))
        mixedScripts = Self.mixesScripts(host)
        namedHost = nil
        if let words, let named = Self.namedHost(words), opens != .never {
            let namedDomain = Self.registrable(named.split(separator: "@").last.map(String.init) ?? named)
            if namedDomain != domain { namedHost = named }
        }
    }

    /// Something about the link is worth a second look.
    public var doubtful: Bool { namedHost != nil || credentials || port != nil || ipHost || mixedScripts }

    /// The registrable domain, roughly: the last two labels, three under a two-letter country's
    /// second level ("co.uk", "com.au"). An address is its own.
    public static func registrable(_ host: String) -> String {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let labels = h.split(separator: ".")
        guard labels.count > 2, !h.allSatisfy({ $0.isNumber || $0 == "." }) else { return h }
        let second = labels[labels.count - 2]
        let countrySecond = labels.last!.count == 2 && ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or", "go", "gv", "nhs", "ltd", "plc"].contains(String(second))
        return labels.suffix(countrySecond ? 3 : 2).joined(separator: ".")
    }

    /// The address a link's words name, if they look like one: a URL, a bare domain or an email
    /// address (upstream named_host).
    public static func namedHost(_ words: String) -> String? {
        let t = HTMLText.stripInvisible(words).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        var rest = Substring(t)
        if let r = rest.range(of: "://") { rest = rest[r.upperBound...] }
        let hostPart = rest.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? ""
        let host = (hostPart.split(separator: "@").last.map(String.init) ?? hostPart).split(separator: ":").first.map(String.init) ?? ""
        let trimmed = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard let dot = trimmed.lastIndex(of: ".") else { return nil }
        let name = trimmed[..<dot], tld = trimmed[trimmed.index(after: dot)...]
        let files: Set<String> = ["exe", "jpg", "jpeg", "png", "gif", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt",
                                  "zip", "js", "mov", "mp3", "mp4", "csv", "html", "htm", "svg", "webp", "heic"]
        guard !name.isEmpty, tld.count >= 2, tld.allSatisfy({ $0.isLetter || $0.isNumber }), !tld.allSatisfy(\.isNumber),
              !files.contains(String(tld)) else { return nil }
        return trimmed
    }

    static func mixesScripts(_ host: String) -> Bool {
        var seen: Int?
        for s in host.unicodeScalars where CharacterSet.letters.contains(s) {
            let script: Int
            switch s.value {
            case 0x0041...0x024F, 0x1E00...0x1EFF: script = 1
            case 0x0370...0x03FF, 0x1F00...0x1FFF: script = 2
            case 0x0400...0x052F: script = 3
            default: script = 4
            }
            if let seen, seen != script { return true }
            seen = script
        }
        return false
    }

    /// The words of the link in 'html' that goes to 'url', if one does (for the mismatch check).
    /// If multiple anchors share the same destination, prefer one whose words name a different site.
    public static func words(for url: URL, in html: String) -> String? {
        let target = canonicalURL(url)
        let targetHost = (url.host ?? "").lowercased()
        let targetDomain = Self.registrable(targetHost)
        var firstMatch: String?
        var mismatched: String?
        for anchor in HTMLScan.anchors(html) {
            guard mismatched == nil else { break }
            guard let href = anchor.href else { continue }
            let decoded = HTMLText.decodeEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)
            // Only an href naming the same host can be the same link (a cheap look before parsing).
            if !targetHost.isEmpty, decoded.utf8.allSatisfy({ $0 < 0x80 && $0 != 0x25 }),
               decoded.range(of: targetHost, options: .caseInsensitive) == nil { continue }
            let matches = decoded == url.absoluteString
                || URL(string: decoded).map({ canonicalURL($0) == target }) == true
                || decoded.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(.urlQueryAllowed))
                    .flatMap(URL.init(string:)).map({ canonicalURL($0) == target }) == true
            if matches {
                let text = HTMLText.oneLine(HTMLText.plain(fromHTML: anchor.inner))
                if firstMatch == nil { firstMatch = text }
                if let named = Self.namedHost(text) {
                    let namedDomain = Self.registrable(named.split(separator: "@").last.map(String.init) ?? named)
                    if namedDomain != targetDomain { mismatched = text }
                }
            }
        }
        return mismatched ?? firstMatch
    }

    private static func canonicalURL(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        comps.scheme = comps.scheme?.lowercased()
        comps.host = comps.host?.lowercased()
        if (comps.scheme == "https" && comps.port == 443) || (comps.scheme == "http" && comps.port == 80) {
            comps.port = nil
        }
        if comps.path == "/" { comps.path = "" }
        return comps.string ?? url.absoluteString
    }
}
