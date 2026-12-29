import Foundation

/// A command for the engine (`inbox_api::Command`), the part of it a phone mail client uses.
/// Anything else can be sent with `.raw`. Local-only commands (`AttachFile`, `SaveAttachment`,
/// `ExportMessages` and the like) are left out: a phone gets `Fault.invalid` for them.
public enum Command: Sendable, Hashable, Encodable {
    // Reading
    case directory
    case view(ViewQuery)
    /// A conversation's messages. `after` continues a long page.
    case reader(ConversationKey, after: String? = nil)
    /// The reader and formatted bodies in one read. `bodies` nil: the unread and newest.
    case readerWithBodies(ConversationKey, after: String? = nil, bodies: [MessageID]? = nil)
    /// A long conversation from its end (newest 50).
    case readerTail(ConversationKey)
    /// The 200 messages before a page's `earlier`.
    case readerEarlier(ConversationKey, before: String)
    /// Fetch one message's text. `message` is a message id, never the conversation's.
    case hydrate(ConversationKey, message: MessageID)
    /// One message's HTML, once its text is here.
    case richBody(ConversationKey, message: MessageID)
    /// Open a conversation in a view (marks it read; the answer carries the undo).
    case open(ConversationKey, view: ViewQuery, revision: UInt64)
    case summaries(scope: BoxID, keys: [ConversationKey])
    case searchMail(text: String, scope: BoxID, limit: Int, after: String? = nil)
    case newMail(after: Int64, limit: Int)
    case people(account: AccountID?, query: String, limit: Int)
    /// Look for new mail now (one account, or all).
    case checkNow(AccountID?)
    /// The account's display name. Answers `Configured`.
    case renameAccount(AccountID, name: String)

    case getSignature(account: String)
    case setSignature(account: String, text: String, html: String, image: SignatureImageWire?)

    // Labels and folders
    case nestedFolders(enabled: Bool?)
    /// Gmail or IMAP: "A/B" nests B under A. A name in use
    /// is Provider "labelExists". Answers `Label { undo, label }`.
    case createLabel(account: AccountID, name: String)
    /// Gmail: rename a label (`label`: its full `BoxInfo.id`). Answers `Label`.
    case renameLabel(account: AccountID, label: BoxID, name: String)
    /// Gmail: delete a label; its conversations keep everything else. Answers `Label`.
    case deleteLabel(account: AccountID, label: BoxID)
    /// Undo a label change by its `undo`. Answers `Label`.
    case undoLabel(Int64)

    // Acting
    case submitMail(ConversationKey, scope: BoxID, revision: UInt64, action: MailAction)
    case submitMailKeys(scope: BoxID, revision: UInt64, action: MailAction, keys: [ConversationKey])
    case submitMailAll(scope: BoxID, revision: UInt64, action: MailAction, except: [ConversationKey])
    case undoMail(OperationID)
    case mailSummary(OperationID)
    /// The view-bound action (`Act`); undo with `.undo`.
    case act(Target, view: ViewQuery, revision: UInt64, edit: Edit)
    case undo(OperationID)
    case snooze(ConversationKey, untilMs: Int64)
    case unsnooze(ConversationKey)

    // Writing
    /// `parent` is a message id for a reply or forward. `id`: the client's own uuid, so asking
    /// again returns the same draft.
    case beginDraft(account: AccountID, mode: ComposeMode, from: String? = nil, parent: MessageID? = nil, id: DraftID? = nil)
    case putDraft(id: DraftID, account: AccountID, mode: ComposeMode, parent: MessageID?, from: String?, revision: Int64, fields: DraftFields, quote: String)
    case saveDraft(id: DraftID, revision: Int64, fields: DraftFields, from: String? = nil)
    /// The person's text and the quoted original apart: the engine keeps `quote` and makes the
    /// message's text `fields.body`, a blank line, then the quote (`Draft::set_parts`).
    case saveDraftParts(id: DraftID, revision: Int64, fields: DraftFields, quote: String, from: String? = nil)
    case getDraft(DraftID)
    case draftRows(account: AccountID?, limit: Int)
    case flushDraft(DraftID)
    case discardDraft(DraftID, revision: Int64)
    case undoDiscardDraft(DraftID, revision: Int64)
    /// Bytes for a draft, as base64 inside the command: the whole body must fit the 32 MiB frame
    /// (about 24 MiB of file). `id`: the client's own uuid for the file.
    case attachBytes(draft: DraftID, name: String, mime: String, bytes: Data, id: String? = nil)
    /// A message's own file (a forward's).
    case attachPart(draft: DraftID, key: ConversationKey, message: MessageID, part: PartID)
    case removeAttachment(draft: DraftID, id: String)
    case sendDraft(DraftID, revision: Int64)
    case sendLater(DraftID, revision: Int64, atMs: Int64)
    case undoSend(SubmissionID)
    case cancelSend(SubmissionID)
    case outgoing(SubmissionID)
    case listOutgoing(AccountID)

    // Files
    /// Fetch one part. The answer's `path` is a one-time `/api/files/<id>`.
    case attachment(ConversationKey, message: MessageID, part: PartID)

    /// Any other command, by its variant name and data (nil: a unit variant).
    case raw(name: String, data: JSONValue?)

    /// The variant name on the wire.
    public var name: String {
        switch self {
        case .directory: return "Directory"
        case .view: return "View"
        case .reader: return "Reader"
        case .readerWithBodies: return "ReaderWithBodies"
        case .readerTail: return "ReaderTail"
        case .readerEarlier: return "ReaderEarlier"
        case .hydrate: return "Hydrate"
        case .richBody: return "RichBody"
        case .open: return "Open"
        case .summaries: return "Summaries"
        case .searchMail: return "SearchMail"
        case .newMail: return "NewMail"
        case .people: return "People"
        case .checkNow: return "CheckNow"
        case .renameAccount: return "RenameAccount"
        case .getSignature: return "GetSignature"
        case .setSignature: return "SetSignature"
        case .nestedFolders: return "NestedFolders"
        case .createLabel: return "CreateLabel"
        case .renameLabel: return "RenameLabel"
        case .deleteLabel: return "DeleteLabel"
        case .undoLabel: return "UndoLabel"
        case .submitMail: return "SubmitMail"
        case .submitMailKeys: return "SubmitMailKeys"
        case .submitMailAll: return "SubmitMailAll"
        case .undoMail: return "UndoMail"
        case .mailSummary: return "MailSummary"
        case .act: return "Act"
        case .undo: return "Undo"
        case .snooze: return "Snooze"
        case .unsnooze: return "Unsnooze"
        case .beginDraft: return "BeginDraft"
        case .putDraft: return "PutDraft"
        case .saveDraft: return "SaveDraft"
        case .saveDraftParts: return "SaveDraftParts"
        case .getDraft: return "GetDraft"
        case .draftRows: return "DraftRows"
        case .flushDraft: return "FlushDraft"
        case .discardDraft: return "DiscardDraft"
        case .undoDiscardDraft: return "UndoDiscardDraft"
        case .attachBytes: return "AttachBytes"
        case .attachPart: return "AttachPart"
        case .removeAttachment: return "RemoveAttachment"
        case .sendDraft: return "SendDraft"
        case .sendLater: return "SendLater"
        case .undoSend: return "UndoSend"
        case .cancelSend: return "CancelSend"
        case .outgoing: return "Outgoing"
        case .listOutgoing: return "ListOutgoing"
        case .attachment: return "Attachment"
        case .raw(let name, _): return name
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let n = name
        switch self {
        case .directory:
            try encoder.encodeUnit(n)
        case .view(let q):
            try encoder.encodeVariant(n, q)
        case .reader(let key, let after):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(after, "after") }
        case .readerWithBodies(let key, let after, let bodies):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(after, "after"); try f.put(bodies, "bodies") }
        case .readerTail(let key):
            try encoder.encodeVariant(n) { f in try f.put(key, "key") }
        case .readerEarlier(let key, let before):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(before, "before") }
        case .hydrate(let key, let message), .richBody(let key, let message):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(message, "message") }
        case .open(let key, let view, let revision):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(view, "view"); try f.put(revision, "revision") }
        case .summaries(let scope, let keys):
            try encoder.encodeVariant(n) { f in try f.put(scope, "scope"); try f.put(keys, "keys") }
        case .searchMail(let text, let scope, let limit, let after):
            try encoder.encodeVariant(n) { f in
                try f.put(text, "text"); try f.put(scope, "scope"); try f.put(limit, "limit"); try f.put(after, "after")
            }
        case .newMail(let after, let limit):
            try encoder.encodeVariant(n) { f in try f.put(after, "after"); try f.put(limit, "limit") }
        case .people(let account, let query, let limit):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(query, "query"); try f.put(limit, "limit") }
        case .checkNow(let account):
            try encoder.encodeVariant(n, account)
        case .renameAccount(let account, let name):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(name, "name") }
        case .getSignature(let account):
            try encoder.encodeVariant(n) { f in try f.put(account, "account") }
        case .setSignature(let account, let text, let html, let image):
            try encoder.encodeVariant(n) { f in
                try f.put(account, "account"); try f.put(text, "text"); try f.put(html, "html")
                // size is returned by GetSignature only.
                try f.put(image.map { SignatureImageWire(mime: $0.mime, data: $0.data) }, "image")
            }
        case .nestedFolders(let enabled):
            try encoder.encodeVariant(n) { f in try f.putIfPresent(enabled, "enabled") }
        case .createLabel(let account, let name):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(name, "name") }
        case .renameLabel(let account, let label, let name):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(label, "label"); try f.put(name, "name") }
        case .deleteLabel(let account, let label):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(label, "label") }
        case .undoLabel(let undo):
            try encoder.encodeVariant(n, undo)
        case .submitMail(let key, let scope, let revision, let action):
            try encoder.encodeVariant(n) { f in
                try f.put(key, "key"); try f.put(scope, "scope"); try f.put(revision, "revision"); try f.put(action, "action")
            }
        case .submitMailKeys(let scope, let revision, let action, let keys):
            try encoder.encodeVariant(n) { f in
                try f.put(scope, "scope"); try f.put(revision, "revision"); try f.put(action, "action"); try f.put(keys, "keys")
            }
        case .submitMailAll(let scope, let revision, let action, let except):
            try encoder.encodeVariant(n) { f in
                try f.put(scope, "scope"); try f.put(revision, "revision"); try f.put(action, "action"); try f.put(except, "except")
            }
        case .undoMail(let op), .mailSummary(let op), .undo(let op):
            try encoder.encodeVariant(n, op)
        case .act(let target, let view, let revision, let edit):
            try encoder.encodeVariant(n) { f in
                try f.put(target, "target"); try f.put(view, "view"); try f.put(revision, "revision"); try f.put(edit, "edit")
            }
        case .snooze(let key, let until):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(until, "until_ms") }
        case .unsnooze(let key):
            try encoder.encodeVariant(n, key)
        case .beginDraft(let account, let mode, let from, let parent, let id):
            try encoder.encodeVariant(n) { f in
                try f.put(from, "from"); try f.put(account, "account"); try f.put(mode, "mode"); try f.put(parent, "parent")
                try f.putIfPresent(id, "id")
            }
        case .putDraft(let id, let account, let mode, let parent, let from, let revision, let fields, let quote):
            try encoder.encodeVariant(n) { f in
                try f.put(id, "id"); try f.put(account, "account"); try f.put(mode, "mode"); try f.put(parent, "parent")
                try f.put(from, "from"); try f.put(revision, "revision"); try f.put(fields, "fields"); try f.put(quote, "quote")
            }
        case .saveDraft(let id, let revision, let fields, let from):
            try encoder.encodeVariant(n) { f in
                try f.put(from, "from"); try f.put(id, "id"); try f.put(revision, "revision"); try f.put(fields, "fields")
            }
        case .saveDraftParts(let id, let revision, let fields, let quote, let from):
            try encoder.encodeVariant(n) { f in
                try f.put(id, "id"); try f.put(revision, "revision"); try f.put(fields, "fields"); try f.put(quote, "quote"); try f.put(from, "from")
            }
        case .getDraft(let id):
            try encoder.encodeVariant(n, id)
        case .flushDraft(let id):
            try encoder.encodeVariant(n) { f in try f.put(id, "id") }
        case .draftRows(let account, let limit):
            try encoder.encodeVariant(n) { f in try f.put(account, "account"); try f.put(limit, "limit") }
        case .discardDraft(let id, let revision), .undoDiscardDraft(let id, let revision), .sendDraft(let id, let revision):
            try encoder.encodeVariant(n) { f in try f.put(id, "id"); try f.put(revision, "revision") }
        case .attachBytes(let draft, let name, let mime, let bytes, let id):
            try encoder.encodeVariant(n) { f in
                try f.put(draft, "draft"); try f.put(name, "name"); try f.put(mime, "mime")
                try f.put(Base64Bytes.encode(bytes), "bytes")
                try f.putIfPresent(id, "id")
            }
        case .attachPart(let draft, let key, let message, let part):
            try encoder.encodeVariant(n) { f in
                try f.put(draft, "draft"); try f.put(key, "key"); try f.put(message, "message"); try f.put(part, "part")
            }
        case .removeAttachment(let draft, let id):
            try encoder.encodeVariant(n) { f in try f.put(draft, "draft"); try f.put(id, "id") }
        case .sendLater(let id, let revision, let at):
            try encoder.encodeVariant(n) { f in try f.put(id, "id"); try f.put(revision, "revision"); try f.put(at, "at_ms") }
        case .undoSend(let id), .cancelSend(let id), .outgoing(let id):
            try encoder.encodeVariant(n, id)
        case .listOutgoing(let account):
            try encoder.encodeVariant(n, account)
        case .attachment(let key, let message, let part):
            try encoder.encodeVariant(n) { f in try f.put(key, "key"); try f.put(message, "message"); try f.put(part, "part") }
        case .raw(let name, let data):
            if let data { try encoder.encodeVariant(name, data) } else { try encoder.encodeUnit(name) }
        }
    }
}

/// The body of `POST /api/command`: `{"command":…}`, with the optional envelope the service
/// also reads (`at`: the server id the command's numbers belong to; `key`: the client's own id
/// for one intent, so a retry is not done twice).
struct CommandRequest: Encodable {
    var command: Command
    var at: String?
    var key: String?

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(command, "command")
        try c.putIfPresent(at, "at")
        try c.putIfPresent(key, "key")
    }
}
