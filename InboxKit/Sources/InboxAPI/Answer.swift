import Foundation

/// What the engine answers (`inbox_api::Answer`), the variants a phone uses. Any other arrives
/// as `.unknown` with its data, so a newer service never breaks decoding.
public enum Answer: Sendable, Hashable, Decodable {
    case directory(DirectoryPage)
    case view(ListPage)
    case reader(ReaderPage)
    case readerWithBodies(ReaderWithBodies)
    case opened(Opened)
    case hydrated
    case richBody(HtmlBody?)
    /// `Body`: the raw HTML part, base64 on the wire.
    case body(Data?)
    /// A mail action's operation: pass it to `UndoMail`.
    case action(OperationID)
    case bulk(op: OperationID, conversations: Int)
    /// A label change made (`CreateLabel`, `RenameLabel`, `DeleteLabel`, `UndoLabel`): undo it
    /// with `UndoLabel(undo)`; `label` is the label's full box id.
    case label(undo: Int64, label: String)
    case noChange
    case undone
    case configured
    case signature(SignatureWire?)
    case removed
    case nestedFolders(Bool)
    case count(Int)
    case located(ConversationKey)
    case summaries([Summary])
    case searchPage(SearchPage)
    case arrivals(ArrivalPage)
    case people([PersonHit])
    case actionSummary(ActionSummary)
    case draft(Draft)
    case draftRows([DraftRow])
    case attached(Attached)
    case submission(Outgoing)
    case outgoingList([Outgoing])
    case attachment(AttachmentFile)
    case unknown(name: String, data: JSONValue?)

    public init(from decoder: any Decoder) throws {
        let v = try Variant(from: decoder)
        switch v.name {
        case "Hydrated": self = .hydrated
        case "NoChange": self = .noChange
        case "Undone": self = .undone
        case "Configured": self = .configured
        case "Removed": self = .removed
        case _ where v.isUnit: self = .unknown(name: v.name, data: nil)
        case "Directory": self = .directory(try v.value())
        case "View": self = .view(try v.value())
        case "Reader": self = .reader(try v.value())
        case "ReaderWithBodies": self = .readerWithBodies(try v.value())
        case "Opened": self = .opened(try v.value())
        case "Signature": self = .signature(try v.value(SignatureWire?.self))
        case "RichBody": self = .richBody(try v.value(HtmlBody?.self))
        case "Body":
            if let s = try v.value(String?.self) {
                self = .body(try Base64Bytes.decode(s, codingPath: decoder.codingPath))
            } else {
                self = .body(nil)
            }
        case "Action": self = .action(try v.value())
        case "Bulk":
            let f = try v.fields()
            self = .bulk(op: try f.req("op"), conversations: try f.get("conversations", 0))
        case "Label":
            let f = try v.fields()
            self = .label(undo: try f.req("undo"), label: try f.get("label", ""))
        case "NestedFolders": self = .nestedFolders(try v.value())
        case "Count": self = .count(try v.value())
        case "Located": self = .located(try v.value())
        case "Summaries": self = .summaries(try v.value())
        case "SearchPage": self = .searchPage(try v.value())
        case "Arrivals": self = .arrivals(try v.value())
        case "People": self = .people(try v.value())
        case "ActionSummary": self = .actionSummary(try v.value())
        case "Draft": self = .draft(try v.value())
        case "DraftRows": self = .draftRows(try v.value())
        case "Attached": self = .attached(try v.value())
        case "Submission": self = .submission(try v.value())
        case "OutgoingList": self = .outgoingList(try v.value())
        case "Attachment": self = .attachment(try v.value())
        default: self = .unknown(name: v.name, data: v.raw)
        }
    }

    /// The variant name, for messages.
    public var name: String {
        switch self {
        case .directory: return "Directory"
        case .view: return "View"
        case .reader: return "Reader"
        case .readerWithBodies: return "ReaderWithBodies"
        case .opened: return "Opened"
        case .hydrated: return "Hydrated"
        case .richBody: return "RichBody"
        case .body: return "Body"
        case .action: return "Action"
        case .bulk: return "Bulk"
        case .label: return "Label"
        case .noChange: return "NoChange"
        case .undone: return "Undone"
        case .signature: return "Signature"
        case .configured: return "Configured"
        case .removed: return "Removed"
        case .nestedFolders: return "NestedFolders"
        case .count: return "Count"
        case .located: return "Located"
        case .summaries: return "Summaries"
        case .searchPage: return "SearchPage"
        case .arrivals: return "Arrivals"
        case .people: return "People"
        case .actionSummary: return "ActionSummary"
        case .draft: return "Draft"
        case .draftRows: return "DraftRows"
        case .attached: return "Attached"
        case .submission: return "Submission"
        case .outgoingList: return "OutgoingList"
        case .attachment: return "Attachment"
        case .unknown(let name, _): return name
        }
    }
}

/// The body `POST /api/command` answers with status 200: `{"answer":…}` or `{"fault":…}`.
public enum CommandOutcome: Sendable, Hashable, Decodable {
    case answer(Answer)
    case fault(Fault)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        if c.contains(AnyKey("fault")) {
            self = .fault(try c.req("fault"))
        } else if c.contains(AnyKey("answer")) {
            self = .answer(try c.req("answer"))
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "neither answer nor fault"))
        }
    }

    /// The answer, or the fault thrown as `InboxError.fault`.
    public func get() throws -> Answer {
        switch self {
        case .answer(let a): return a
        case .fault(let f): throw InboxError.fault(f)
        }
    }
}
