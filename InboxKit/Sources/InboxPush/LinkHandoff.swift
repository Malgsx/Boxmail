import Foundation

/// A short-lived request left on the Mac in this device's push preferences.
public struct LinkHandoff: Codable, Equatable, Sendable {
    public static let lifetime: TimeInterval = 10 * 60
    public static let maxURL = 2048
    public static let maxTitle = 200
    public static let maxFrom = 254
    public static let maxSubject = 200

    public let id: UUID
    public let url: String
    public let title: String?
    public let from: String?
    public let subject: String?
    /// Milliseconds since the Unix epoch.
    public let at: Int64

    public init?(id: UUID = UUID(), url: String, title: String? = nil, from: String? = nil,
                 subject: String? = nil, now: Date = Date()) {
        self.init(id: id, url: url, title: title, from: from, subject: subject,
                  at: Int64((now.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    private init?(id: UUID, url: String, title: String?, from: String?, subject: String?, at: Int64) {
        guard Self.webURL(url) != nil else { return nil }
        self.id = id
        self.url = url
        self.title = Self.singleLine(title, limit: Self.maxTitle)
        self.from = Self.singleLine(from, limit: Self.maxFrom)
        self.subject = Self.singleLine(subject, limit: Self.maxSubject)
        self.at = at
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let url = try c.decode(String.self, forKey: .url)
        guard let value = Self(id: try c.decode(UUID.self, forKey: .id), url: url,
                               title: try? c.decodeIfPresent(String.self, forKey: .title),
                               from: try? c.decodeIfPresent(String.self, forKey: .from),
                               subject: try? c.decodeIfPresent(String.self, forKey: .subject),
                               at: try c.decode(Int64.self, forKey: .at)) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "Invalid handoff URL")
        }
        self = value
    }

    public func isRecent(at now: Date) -> Bool {
        let age = now.timeIntervalSince1970 - Double(at) / 1000
        // Tolerate clock skew, but don't let a far-future timestamp keep a request alive.
        return age >= -Self.lifetime && age <= Self.lifetime
    }

    private static let forbidden = CharacterSet.controlCharacters.union(.newlines)

    public static func singleLine(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.lazy.filter { !forbidden.contains($0) }.prefix(limit)
        let line = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    public static func webURL(_ value: String) -> URL? {
        // Do not truncate or rewrite a URL: it could send the user somewhere else.
        guard value.unicodeScalars.count <= maxURL,
              !value.unicodeScalars.contains(where: { forbidden.contains($0) }),
              let url = URL(string: value, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty,
              !host.unicodeScalars.contains(where: { forbidden.contains($0) }) else { return nil }
        return url
    }
}
