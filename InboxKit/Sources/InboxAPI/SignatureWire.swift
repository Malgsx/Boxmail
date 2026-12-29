/// Crypt returns the original, unsanitized HTML fragment. Never display it directly.
public struct SignatureWire: Codable, Hashable, Sendable {
    public let text: String
    public let html: String
    public let image: SignatureImageWire?

    public init(text: String, html: String, image: SignatureImageWire? = nil) {
        self.text = text
        self.html = html
        self.image = image
    }
}

public struct SignatureImageWire: Codable, Hashable, Sendable {
    public let mime: String
    /// Standard padded base64 without a data URI prefix.
    public let data: String
    public let size: Int?

    public init(mime: String, data: String, size: Int? = nil) {
        self.mime = mime
        self.data = data
        self.size = size
    }
}
