import Foundation

/// One request asked in the Ask bar and what came of it, as the Ask window lists it.
public struct AskExchange: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        case answered(String)
        case failed(String)
    }

    public var id: UUID
    public var request: String
    public var asked: Date
    /// Nil while the Mac still has it.
    public var outcome: Outcome?
    public var finished: Date?

    public init(id: UUID, request: String, asked: Date, outcome: Outcome? = nil, finished: Date? = nil) {
        self.id = id
        self.request = request
        self.asked = asked
        self.outcome = outcome
        self.finished = finished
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
