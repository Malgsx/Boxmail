import Foundation

/// A mailto: link's addresses, subject and words (RFC 6068), for a new message.
public struct MailtoFields: Sendable, Hashable {
    public var to: [String]
    public var subject: String
    public var body: String

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        let raw = String(url.absoluteString.dropFirst("mailto:".count))
        let parts = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        func decode(_ s: Substring) -> String {
            (String(s).replacingOccurrences(of: "+", with: "%2B").removingPercentEncoding ?? String(s))
        }
        var to = (parts.first.map(decode) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var subject = ""
        var body = ""
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = kv[0].lowercased()
                let value = kv.count > 1 ? decode(kv[1]) : ""
                switch key {
                case "to": to += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                case "subject": subject = HTMLText.oneLine(value)
                case "body": body = value
                default: break
                }
            }
        }
        guard !to.isEmpty || !subject.isEmpty || !body.isEmpty else { return nil }
        self.to = to
        self.subject = subject
        self.body = body
    }
}
