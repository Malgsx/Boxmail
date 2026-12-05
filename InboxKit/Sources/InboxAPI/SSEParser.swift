import Foundation

/// An incremental Server-Sent Events parser, for `GET /api/events`.
///
/// Feed it bytes as they come; it returns the `data` of each complete event. Lines end with LF,
/// CRLF or CR (a CR at the end of one chunk and an LF at the start of the next count once).
/// Comment lines (`:` keep-alives, every 15 s) are skipped; `event`, `id` and `retry` fields
/// are ignored (the service sends none). An event with no `data` line dispatches nothing, and an
/// incomplete event at the end of the stream is dropped, as the SSE spec says.
public struct SSEParser: Sendable {
    private var line = Data()
    private var lineOverflow = false
    private var dataLines: [String] = []
    private var hasData = false
    private var lastWasCR = false
    /// Keeps a runaway line from growing without bound: over the frame limit it is dropped.
    private let maxLine: Int

    public init(maxLineBytes: Int = InboxLimits.frameLimit + 64) {
        maxLine = maxLineBytes
    }

    /// Takes the next bytes and returns the data of every event they complete.
    public mutating func feed(_ bytes: Data) -> [String] {
        var events: [String] = []
        for byte in bytes {
            if lastWasCR {
                lastWasCR = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0A:
                endLine(into: &events)
            case 0x0D:
                lastWasCR = true
                endLine(into: &events)
            default:
                if line.count < maxLine {
                    line.append(byte)
                } else {
                    lineOverflow = true
                }
            }
        }
        return events
    }

    private mutating func endLine(into events: inout [String]) {
        defer {
            line.removeAll(keepingCapacity: true)
            lineOverflow = false
        }
        if lineOverflow { return }
        if line.isEmpty {
            if hasData { events.append(dataLines.joined(separator: "\n")) }
            dataLines.removeAll()
            hasData = false
            return
        }
        let text = String(decoding: line, as: UTF8.self)
        if text.hasPrefix(":") { return }
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(text)
            value = ""
        }
        if field == "data" {
            dataLines.append(String(value))
            hasData = true
        }
    }
}
