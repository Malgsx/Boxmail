import Foundation

/// One request asked in the Ask bar and what came of it, as the Ask window lists it.
public struct AskExchange: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        case answered(String)
        case failed(String)
    }

    /// A request for the Mac, or feedback sent to OpenCode on it.
    public enum Kind: String, Codable, Sendable {
        case ask
        case feedback
    }

    public var id: UUID
    public var request: String
    public var asked: Date
    /// Nil while the Mac still has it.
    public var outcome: Outcome?
    public var finished: Date?
    public var kind: Kind

    public init(id: UUID, request: String, asked: Date, outcome: Outcome? = nil, finished: Date? = nil, kind: Kind = .ask) {
        self.id = id
        self.request = request
        self.asked = asked
        self.outcome = outcome
        self.finished = finished
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey { case id, request, asked, outcome, finished, kind }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        request = try c.decode(String.self, forKey: .request)
        asked = try c.decode(Date.self, forKey: .asked)
        outcome = try c.decodeIfPresent(Outcome.self, forKey: .outcome)
        finished = try c.decodeIfPresent(Date.self, forKey: .finished)
        // Kept by a build before feedback: a request.
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .ask
    }

    /// What it's worth as an earlier exchange: its words and what came of them (nil while open).
    /// A request that didn't happen is left out unless `failures` (then marked as failed: its
    /// words are this iPhone's or the Mac's reason, not an answer).
    public func earlier(failures: Bool = false) -> AskAttachment.Earlier? {
        switch outcome {
        case .answered(let said)?: AskAttachment.Earlier(question: request, answer: said, at: asked)
        case .failed(let said)?: failures ? AskAttachment.Earlier(question: request, answer: said, at: asked, failed: true) : nil
        case nil: nil
        }
    }
}

/// The Ask window's history: the last `limit` exchanges, kept on this iPhone only (a small JSON
/// file in Application Support, protected until first unlock and left out of backups). Signing out
/// or forgetting the Mac clears it; the demo keeps its own in memory.
@MainActor
public final class AskHistoryStore {
    public static let limit = 20

    /// The app's own file (Application Support/BoxMailAsk/history.json).
    public static let standard = AskHistoryStore(file: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appendingPathComponent("BoxMailAsk", isDirectory: true)
        .appendingPathComponent("history.json"))

    /// Kept for the process only (the demo, tests).
    public static func inMemory() -> AskHistoryStore { AskHistoryStore(file: nil) }

    public let file: URL?
    private var memory: [AskExchange] = []
    /// False when the file is there but couldn't be read (still locked, say): nothing is written
    /// over it until it can be.
    private var readable = true

    public init(file: URL?) {
        self.file = file
    }

    public func load() -> [AskExchange] {
        guard let file else { return memory }
        guard FileManager.default.fileExists(atPath: file.path) else {
            readable = true
            return []
        }
        do {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            readable = true
            return Self.trimmed(try decoder.decode([AskExchange].self, from: data))
        } catch let error as DecodingError {
            // A file this build can't make sense of: start over rather than fail forever.
            _ = error
            readable = true
            return []
        } catch {
            readable = false
            return []
        }
    }

    /// Keeps the newest `limit`, oldest first.
    public func save(_ items: [AskExchange]) {
        let kept = Self.trimmed(items)
        guard let file else {
            memory = kept
            return
        }
        guard readable else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .millisecondsSince1970
            let data = try encoder.encode(kept)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: file, options: .atomic)
            #endif
            var url = file
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            // Not kept this time; the window still shows it until the app closes.
        }
    }

    public func clear() {
        memory = []
        guard let file else { return }
        try? FileManager.default.removeItem(at: file)
        readable = true
    }

    static func trimmed(_ items: [AskExchange]) -> [AskExchange] {
        Array(items.suffix(limit))
    }
}
