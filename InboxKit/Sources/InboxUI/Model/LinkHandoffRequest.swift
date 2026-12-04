import Foundation

/// The context the reader can supply when the person sends a link to their Mac.
public struct LinkHandoffRequest: Sendable, Equatable {
    public let url: URL
    public let title: String?
    public let from: String?
    public let subject: String?

    public init(url: URL, title: String? = nil, from: String? = nil, subject: String? = nil) {
        self.url = url
        self.title = title
        self.from = from
        self.subject = subject
    }
}
