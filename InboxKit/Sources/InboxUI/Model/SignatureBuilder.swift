import Foundation

public enum SignatureBuilder {
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func capped(_ s: String, bytes: Int) -> String {
        guard s.utf8.count > bytes else { return s }
        var remaining = bytes
        return String(s.prefix { remaining -= $0.utf8.count; return remaining >= 0 })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func unescape(_ s: Substring) -> String {
        s.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func anchor(_ content: String, _ href: String) -> String {
        "<a href=\"\(escape(href))\">\(content)</a>"
    }

    private static func autoLink(_ word: Substring) -> String {
        let start = word.drop(while: { "([{'".contains($0) })
        let candidate = String(start.reversed().drop(while: { ".,!?;:)]}'".contains($0) }).reversed())
        let url: String
        if let href = SignatureLink.href(candidate) {
            url = href
        } else if candidate.wholeMatch(of: /[A-Za-z0-9_+-]+(?:\.[A-Za-z0-9_+-]+)*@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/) != nil {
            url = "mailto:" + candidate
        } else { return escape(String(word)) }
        return String(word.prefix(upTo: start.startIndex)) + anchor(escape(candidate), url) + String(start.dropFirst(candidate.count))
    }

    private static func body(_ sig: RichSignature, html: Bool) -> String {
        let text = clean(sig.text)
        func literal(_ part: Substring) -> String {
            guard html else { return String(part) }
            // Escape delimiters as well as words without ever autolinking generated markup.
            return part.replacing(/[^<>"\s]+|[<>"\s]+/) { token in
                if token.0.first?.isWhitespace == true || token.0.first.map({ "<>\"".contains($0) }) == true {
                    return escape(String(token.0))
                }
                return autoLink(token.0)
            }.replacingOccurrences(of: "\n", with: "<br>")
        }
        var result = ""
        var cursor = text.startIndex
        for m in text.matches(of: /\[([^\[\]\n]+)\]\(([^()\s]+)\)/) {
            guard let url = SignatureLink.href(String(m.2)) else { continue }
            result += literal(text[cursor..<m.range.lowerBound])
            result += html ? anchor(escape(String(m.1)), url) : "\(m.1) (\(url))"
            cursor = m.range.upperBound
        }
        result += literal(text[cursor...])
        let links = sig.links.compactMap { link -> String? in
            guard let url = link.normalizedURL else { return nil }
            let label = clean(link.label).isEmpty ? url : clean(link.label)
            return html ? anchor(escape(label), url) : "\(label): \(url)"
        }
        if !links.isEmpty {
            if !result.isEmpty { result += html ? "<br>" : "\n" }
            result += html ? "<span>" + links.joined(separator: " · ") + "</span>" : links.joined(separator: "\n")
        }
        // Crypt requires a nonempty text match even for an image-only signature.
        if !html, result.isEmpty, let image = sig.image {
            let alt = clean(image.alt)
            result = alt.isEmpty ? (image.linkURL.flatMap(SignatureLink.href) ?? "[Logo]") : alt
        }
        return result
    }

    public static func plainText(for sig: RichSignature) -> String {
        capped(body(sig, html: false), bytes: 4096)
    }

    private static func fragment(_ sig: RichSignature, preview: Bool) -> String {
        let plain = body(sig, html: false)
        guard !plain.isEmpty else { return "" }
        let short = capped(plain, bytes: 4096)
        var content = plain == short ? body(sig, html: true) : ""
        // Fall back to escaped text instead of cutting through tags or a UTF-8 sequence.
        if plain != short || content.utf8.count > 25_000 {
            content = escape(short).replacingOccurrences(of: "\n", with: "<br>")
        }
        var logo = ""
        if let image = sig.image, image.isValid {
            let src = preview ? "data:\(image.mime);base64,\(image.data.base64EncodedString())" : "cid:signature-image"
            let width = min(9999, max(1, image.width)), height = min(9999, max(1, image.height))
            let alt = escape(capped(image.alt, bytes: 512))
            logo = "<img src=\"\(src)\" alt=\"\(alt)\" width=\"\(width)\" height=\"\(height)\">"
            if let url = image.linkURL.flatMap(SignatureLink.href), escape(url).utf8.count <= 3072 {
                logo = anchor(logo, url)
            }
        }
        if !logo.isEmpty {
            let line = content.isEmpty ? "" : "<br>"
            switch sig.placement {
            case .above: content = logo + line + content
            case .below: content += line + logo
            case .leading:
                content = "<table><tr><td style=\"vertical-align:middle\">\(logo)&#160;</td><td style=\"vertical-align:middle\">\(content)</td></tr></table>"
            }
        }
        return "<div>\(content)</div>"
    }

    public static func html(for sig: RichSignature) -> String { fragment(sig, preview: false) }

    public static func previewHTML(for sig: RichSignature) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>:root{color-scheme:light dark}body{font:14px -apple-system,Helvetica,Arial,sans-serif;overflow-wrap:anywhere}
        a{color:LinkText}img{max-width:100%;height:auto}</style></head><body>\(fragment(sig, preview: true))</body></html>
        """
    }

    /// Recover our own small HTML dialect without loading arbitrary server markup or remote assets.
    /// For other editors the plain part is authoritative.
    public static func parse(text: String, html: String, image: SignatureImage?) -> RichSignature {
        var sig = RichSignature(text: text, image: image)
        if var logo = image, let tag = html.firstMatch(of: /<img\b[^>]*>/)?.0 {
            if let m = tag.firstMatch(of: /width="([0-9]{1,4})"/) { logo.width = Int(m.1) ?? logo.width }
            if let m = tag.firstMatch(of: /height="([0-9]{1,4})"/) { logo.height = Int(m.1) ?? logo.height }
            if let m = tag.firstMatch(of: /alt="([^"]*)"/) { logo.alt = unescape(m.1) }
            if let m = html.firstMatch(of: /<a href="([^"]+)">\s*<img\b/) {
                logo.linkURL = SignatureLink.href(unescape(m.1))
            }
            sig.image = logo
            if html.contains("<table>") { sig.placement = .leading }
            else if html.contains("<br><img") || html.contains(/<br><a href="[^"]+"><img/) { sig.placement = .below }
            else if html.contains("<br>") { sig.placement = .above }
        }
        let fallback = sig
        let linkPattern = /<a href="([^"]+)">([^<]*)<\/a>/
        if let row = html.firstMatch(of: /<span>(.*?)<\/span>/) {
            sig.links = row.1.matches(of: linkPattern).compactMap { m in
                guard let url = SignatureLink.href(unescape(m.1)) else { return nil }
                return SignatureLink(label: unescape(m.2), url: url)
            }
            let suffix = plainText(for: RichSignature(links: sig.links))
            if sig.text.hasSuffix(suffix) { sig.text = clean(String(sig.text.dropLast(suffix.count))) }
        }
        for m in html.matches(of: linkPattern) {
            let label = unescape(m.2)
            guard let url = SignatureLink.href(unescape(m.1)),
                  let range = sig.text.range(of: "\(label) (\(url))") else { continue }
            sig.text.replaceSubrange(range, with: "[\(label)](\(url))")
        }
        if sig.image != nil, sig.links.isEmpty, !html.contains("<br>"), !html.contains(">\(escape(text))<"),
           html.contains("<img"), plainText(for: RichSignature(image: sig.image)) == text {
            sig.text = ""
        }
        return plainText(for: sig) == text ? sig : fallback
    }
}
