import Foundation

/// A response's status and headers, without Foundation's non-Sendable response object.
public struct HTTPResponseHead: Sendable, Hashable {
    public var status: Int
    /// Header names lowercased.
    public var headers: [String: String]

    public init(status: Int, headers: [String: String] = [:]) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    }

    init(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw InboxError.malformedResponse("not an HTTP response")
        }
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { h[k.lowercased()] = v }
        }
        self.init(status: http.statusCode, headers: h)
    }
}

/// One piece of a streamed response: its head first, then its bytes as they arrive.
public enum StreamPart: Sendable {
    case head(HTTPResponseHead)
    case bytes(Data)
}

/// The HTTP the client needs, over URLSession or a stub in tests.
public protocol HTTPTransport: Sendable {
    /// A whole response.
    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead)
    /// A response written to a file the caller then owns.
    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead)
    /// A streaming response: `.head` first, then `.bytes` until the server ends it.
    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error>
}

/// `HTTPTransport` over a URLSession.
public struct URLSessionTransport: HTTPTransport {
    public let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        let (data, response) = try await session.data(for: request, delegate: InboxRedirectDelegate.shared)
        return (data, try HTTPResponseHead(response))
    }

    public func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) {
        let (temporary, response) = try await session.download(for: request, delegate: InboxRedirectDelegate.shared)
        // Move it somewhere that lasts until the caller is done with it.
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-\(UUID().uuidString)", isDirectory: false)
        try FileManager.default.moveItem(at: temporary, to: kept)
        return (kept, try HTTPResponseHead(response))
    }

    public func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> {
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request, delegate: InboxRedirectDelegate.shared)
                    continuation.yield(.head(try HTTPResponseHead(response)))
                    var chunk = Data()
                    chunk.reserveCapacity(4096)
                    for try await byte in bytes {
                        chunk.append(byte)
                        // Hand over each line as it ends, so events are not held back.
                        if byte == 0x0A || chunk.count >= 16_384 {
                            continuation.yield(.bytes(chunk))
                            chunk.removeAll(keepingCapacity: true)
                        }
                    }
                    if !chunk.isEmpty { continuation.yield(.bytes(chunk)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// The Inbox API does not require redirects. Keep bearer requests on their original authority
// and scheme, including when the caller injects a session with a TLS pinning delegate.
private final class InboxRedirectDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = InboxRedirectDelegate()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
