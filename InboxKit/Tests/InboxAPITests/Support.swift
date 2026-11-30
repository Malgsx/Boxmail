import Foundation
@testable import InboxAPI

enum Fixture {
    static func data(_ name: String) throws -> Data {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        if let url = Bundle.module.url(forResource: base, withExtension: ext)
            ?? Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "Fixtures") {
            return try Data(contentsOf: url)
        }
        throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name])
    }

    static func json(_ name: String) throws -> JSONValue {
        try JSONValue.parse(data(name))
    }

    /// Decodes a `{"answer":…}` fixture the way the client does.
    static func answer(_ name: String) throws -> Answer {
        try InboxClient.answer(from: data(name), head: HTTPResponseHead(status: 200))
    }
}

func encodeJSON(_ command: Command) throws -> JSONValue {
    try JSONValue.parse(InboxClient.encodeBody(command))
}

/// A scripted transport. Thread-safe enough for tests: a lock around its state.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    enum Reply {
        case data(Int, Data)
        case file(Int, Data)
        /// A stream: status, then chunks.
        case stream(Int, [Data])
        case fail(any Error)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    private func next(_ request: URLRequest) -> Reply {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        return replies.isEmpty ? .data(599, Data()) : replies.removeFirst()
    }

    var recorded: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPResponseHead) {
        switch next(request) {
        case .data(let s, let d), .file(let s, let d): return (d, HTTPResponseHead(status: s))
        case .stream(let s, let chunks): return (chunks.reduce(Data(), +), HTTPResponseHead(status: s))
        case .fail(let e): throw e
        }
    }

    func download(for request: URLRequest) async throws -> (URL, HTTPResponseHead) {
        switch next(request) {
        case .data(let s, let d), .file(let s, let d):
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("stub-\(UUID().uuidString)")
            try d.write(to: url)
            return (url, HTTPResponseHead(status: s))
        case .stream: throw URLError(.badServerResponse)
        case .fail(let e): throw e
        }
    }

    func stream(for request: URLRequest) -> AsyncThrowingStream<StreamPart, any Error> {
        let reply = next(request)
        return AsyncThrowingStream { c in
            switch reply {
            case .stream(let s, let chunks):
                c.yield(.head(HTTPResponseHead(status: s)))
                for chunk in chunks { c.yield(.bytes(chunk)) }
                c.finish()
            case .data(let s, let d), .file(let s, let d):
                c.yield(.head(HTTPResponseHead(status: s)))
                if !d.isEmpty { c.yield(.bytes(d)) }
                c.finish()
            case .fail(let e):
                c.finish(throwing: e)
            }
        }
    }
}

func client(_ transport: StubTransport, base: String = "https://route.tunnel.example") -> InboxClient {
    InboxClient(baseURL: URL(string: base)!, transport: transport) { "tok-123" }
}

extension Data {
    init(_ string: String) { self = Data(string.utf8) }
}

/// A JSON literal for comparisons (a bad literal is a bug in the test).
func j(_ text: String) -> JSONValue {
    // swiftlint:disable:next force_try
    try! JSONValue.parse(Data(text.utf8))
}
