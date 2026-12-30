import Foundation

// Plain values for what the screens show. The real client is adapted into these; nothing here
// knows about the wire protocol.

public enum AccountKind: String, Sendable, Hashable, CaseIterable {
    case imap, google

    /// "IMAP", "Google" (the drawer, beside the account's name).
    public var displayName: String { self == .google ? "Google" : "IMAP" }
    /// What a sentence calls the account's server: "Gmail", or "the server" (words.rs `server_of`).
    public var serverName: String { self == .google ? "Gmail" : "the server" }
    /// What its labels are called in a sentence: "label" on Gmail, "folder" on IMAP.
    public var labelNoun: String { self == .google ? "label" : "folder" }
}

/// An account that isn't syncing (upstream `Account.trouble`).
public struct AccountTrouble: Sendable, Hashable {
    public enum Kind: Sendable, Hashable, CaseIterable {
        case offline, serverUnreachable, signIn, certificate, serverRefusing, rateLimited, unavailable, storage, other
    }
    public var kind: Kind
    public var since: Date?
    /// When the Mac tries again, if it will.
    public var nextTry: Date?

    public init(_ kind: Kind, since: Date? = nil, nextTry: Date? = nil) {
        self.kind = kind
        self.since = since
        self.nextTry = nextTry
    }

    /// Whether the person must act (sign in, the certificate, space): said in the danger tone.
    public var needsPerson: Bool { [.signIn, .certificate, .storage].contains(kind) }
}

/// What an account's sync is doing now.
public enum SyncActivity: Sendable, Hashable {
    case idle, syncing, retrying, signInNeeded
}

public struct MailLabel: Identifiable, Sendable, Hashable {
    public var id: LabelID
    public var name: String
    public var unread: Int
    /// How deep it sits under other folders (0 at the top); a folder's children follow it.
    public var depth: Int
    /// Its own name without its parents' ("Clients" of "Work/Clients"); nil: the whole name.
    public var leaf: String?
    public init(id: LabelID, name: String, unread: Int = 0, depth: Int = 0, leaf: String? = nil) {
        self.id = id
        self.name = name
        self.unread = unread
        self.depth = depth
        self.leaf = leaf
    }
}

public struct Account: Identifiable, Sendable, Hashable {
    public var id: AccountID
    public var name: String
    public var address: String
    public var kind: AccountKind
    /// The app can read this account's mail but not change it: changes aren't offered.
    public var readOnly: Bool
    public var labels: [MailLabel]
    /// No sync has ever finished for it (its empty lists say so instead of "Nothing in …").
    public var firstSync: Bool
    public var sync: SyncActivity
    public var trouble: AccountTrouble?
    /// New mail and replies can go from it (the engine's `can_send`). Apart from `readOnly`:
    /// an account may send while the app may not change its mail, and the other way round.
    public var canSend: Bool
    /// Made-up mail (the demo's). Its accounts aren't offered as a choice of sender.
    public var synthetic: Bool

    /// `canSend` is `!readOnly` unless said.
    public init(id: AccountID, name: String, address: String, kind: AccountKind, readOnly: Bool = false,
                labels: [MailLabel] = [], firstSync: Bool = false, sync: SyncActivity = .idle, trouble: AccountTrouble? = nil,
                canSend: Bool? = nil, synthetic: Bool = false) {
        self.id = id
        self.name = name
        self.address = address
        self.kind = kind
        self.readOnly = readOnly
        self.labels = labels
        self.firstSync = firstSync
        self.sync = sync
        self.trouble = trouble
        self.canSend = canSend ?? !readOnly
        self.synthetic = synthetic
    }

    /// The chip's letter.
    public var letter: String { name.first.map { String($0).uppercased() } ?? "?" }

    /// A new folder (IMAP) or label (Gmail) can be made from here.
    public var canCreateLabels: Bool { !readOnly }
    /// Its folders (IMAP) or labels (Gmail) can be renamed and deleted from here.
    public var canEditLabels: Bool { !readOnly }
    /// A conversation can carry several labels at once and keep its place in the Inbox: Gmail's.
    public var canApplyLabels: Bool { !readOnly && kind == .google }
}

/// Where the list is: one place at a time.
public enum Place: Hashable, Sendable {
    case allInboxes
    case inbox(AccountID)
    case starred, drafts, sent, allMail, spam, trash
    case label(AccountID, LabelID)

    /// Inboxes show their splits and pinned labels as tabs; anywhere else the place's name
    /// takes the tabs' room.
    public var hasTabs: Bool {
        switch self {
        case .allInboxes, .inbox: true
        default: false
        }
    }
}

/// An inbox's tabs: its splits, Important (mail from people) and Other, then pinned labels.
public enum ListTab: Hashable, Sendable {
    case important, other
    case label(LabelID)

    public var isSplit: Bool {
        switch self {
        case .important, .other: true
        case .label: false
        }
    }
}

public struct TabInfo: Hashable, Sendable, Identifiable {
    public var tab: ListTab
    public var title: String
    /// Unread conversations in it.
    public var unread: Int
    /// All conversations in it (a split with none hides unless it's on screen).
    public var total: Int
    public var id: ListTab { tab }

    public init(tab: ListTab, title: String, unread: Int, total: Int) {
        self.tab = tab
        self.title = title
        self.unread = unread
        self.total = total
    }
}

/// A place in the drawer with its quiet count.
public struct PlaceEntry: Hashable, Sendable, Identifiable {
    public var place: Place
    public var name: String
    /// Shown only when it's true and above zero.
    public var count: Int?
    public var id: Place { place }

    public init(place: Place, name: String, count: Int? = nil) {
        self.place = place
        self.name = name
        self.count = count
    }
}

public struct MailDirectory: Sendable, Hashable {
    public var places: [PlaceEntry]
    public var accounts: [Account]
    public init(places: [PlaceEntry], accounts: [Account]) {
        self.places = places
        self.accounts = accounts
    }

    public func account(_ id: AccountID) -> Account? { accounts.first { $0.id == id } }

    /// A place's name as the band says it.
    public func name(of place: Place) -> String {
        if let entry = places.first(where: { $0.place == place }) { return entry.name }
        switch place {
        case .allInboxes: return "All inboxes"
        case .inbox(let a): return account(a)?.name ?? "Inbox"
        case .starred: return "Starred"
        case .drafts: return "Drafts"
        case .sent: return "Sent"
        case .allMail: return "All mail"
        case .spam: return "Spam"
        case .trash: return "Trash"
        case .label(let a, let l): return account(a)?.labels.first { $0.id == l }?.name ?? "Label"
        }
    }

    /// A first download is under way somewhere: counts aren't true yet, so none show.
    public var firstDownload: Bool { accounts.contains { $0.firstSync } }
}

/// One conversation's line in a list.
public struct ListRow: Identifiable, Sendable, Hashable {
    public var id: ConversationID
    public var accountID: AccountID
    public var accountLetter: String
    /// "Ana, me", "Priya Raman", "To Ana" for a draft.
    public var senders: String
    public var messageCount: Int
    public var subject: String
    public var preview: String
    public var date: Date
    public var unread: Bool
    public var starred: Bool
    public var hasAttachment: Bool
    /// Opening it opens this draft in the composer (Drafts' rows).
    public var draftID: DraftID?
    public var hasDraft: Bool
    /// Its account is read-only: no swipe, no changes offered.
    public var readOnly: Bool
    /// The mailboxes and labels its messages are in (the account's labels among them carry a
    /// check in the Labels menu).
    public var labelIDs: Set<LabelID>

    public init(id: ConversationID, accountID: AccountID, accountLetter: String, senders: String, messageCount: Int,
                subject: String, preview: String, date: Date, unread: Bool, starred: Bool = false,
                hasAttachment: Bool = false, draftID: DraftID? = nil, hasDraft: Bool = false, readOnly: Bool = false,
                labelIDs: Set<LabelID> = []) {
        self.id = id
        self.accountID = accountID
        self.accountLetter = accountLetter
        self.senders = senders
        self.messageCount = messageCount
        self.subject = subject
        self.preview = preview
        self.date = date
        self.unread = unread
        self.starred = starred
        self.hasAttachment = hasAttachment
        self.draftID = draftID
        self.hasDraft = hasDraft
        self.readOnly = readOnly
        self.labelIDs = labelIDs
    }
}

public struct ListPage: Sendable {
    public var rows: [ListRow]
    /// Nil at the list's end.
    public var next: PageCursor?
    /// The place's tabs with their counts as of this page (empty where the place has none).
    public var tabs: [TabInfo]
    public init(rows: [ListRow], next: PageCursor?, tabs: [TabInfo]) {
        self.rows = rows
        self.next = next
        self.tabs = tabs
    }
}

public struct Attachment: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var byteCount: Int
    public init(id: String, name: String, byteCount: Int) {
        self.id = id
        self.name = name
        self.byteCount = byteCount
    }
}

/// A message's text as the Mac has it.
public enum MessageBody: Sendable, Hashable {
    /// Not here yet: quiet bars, as many as its size suggests (three when unknown).
    case loading(expectedLines: Int?)
    case text(String)
    /// A sentence saying why, shown after "Couldn't load this message." with Try again.
    case failed(reason: String)
}

/// A message's HTML as its sender wrote it, with the pictures it carries. Untrusted: the reader
/// shows it only through 'ReaderHTML' (no script, nothing remote unless the person says).
public struct MessageHTML: Sendable, Hashable {
    /// A picture the HTML refers to by Content-ID ("cid:").
    public struct InlineImage: Sendable, Hashable {
        public var contentID: String
        public var mime: String
        public var data: Data
        public init(contentID: String, mime: String, data: Data) {
            self.contentID = contentID
            self.mime = mime
            self.data = data
        }
    }

    public var source: String
    public var inlineImages: [InlineImage]
    /// The person chose on their Mac to always show this sender's images (the header's
    /// images_allowed): they show without asking.
    public var imagesAllowed: Bool

    public init(source: String, inlineImages: [InlineImage] = [], imagesAllowed: Bool = false) {
        self.source = source
        self.inlineImages = inlineImages
        self.imagesAllowed = imagesAllowed
    }
}

/// Someone a message went to.
public struct MessageRecipient: Sendable, Hashable {
    public var name: String
    public var address: String
    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }
}

/// A person suggested as a recipient in the composer.
public struct PersonSuggestion: Identifiable, Sendable, Hashable {
    public var name: String
    public var address: String
    public var id: String { address.lowercased() }

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }

    /// The display name when it is non-empty and differs from the address.
    public var displayName: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(address) != .orderedSame else { return nil }
        return trimmed
    }

    /// Spoken label: "name, address" when named, else the address.
    public var accessibilityLabel: String {
        if let displayName { return "\(displayName), \(address)" }
        return address
    }
}

public struct Message: Identifiable, Sendable, Hashable {
    public var id: MessageID
    public var fromName: String
    public var fromAddress: String
    /// Written by the person: shown as "me".
    public var isMe: Bool
    /// "to me", "to Ana, Sasha".
    public var toLine: String
    public var date: Date
    public var unread: Bool
    public var preview: String
    /// Its text, always readable plain text (never markup): what the reader shows when there's no
    /// HTML, or when the person asks for plain text.
    public var body: MessageBody
    public var attachments: [Attachment]
    /// The sender's formatted message, when it has one and it's here.
    public var html: MessageHTML?
    /// Who it went to (To and Cc), by name and address: read receipts name who read it.
    public var recipients: [MessageRecipient] = []

    public init(id: MessageID, fromName: String, fromAddress: String, isMe: Bool = false, toLine: String, date: Date,
                unread: Bool = false, preview: String, body: MessageBody, attachments: [Attachment] = [],
                html: MessageHTML? = nil) {
        self.id = id
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.isMe = isMe
        self.toLine = toLine
        self.date = date
        self.unread = unread
        self.preview = preview
        self.body = body
        self.attachments = attachments
        self.html = html
    }

    /// "me" for the person's own, else the sender's name.
    public var displayName: String { isMe ? "me" : fromName }
}

public struct Conversation: Identifiable, Sendable, Hashable {
    public var id: ConversationID
    public var subject: String
    public var accountID: AccountID
    public var accountName: String
    public var accountLetter: String
    public var readOnly: Bool
    public var starred: Bool
    /// Oldest first.
    public var messages: [Message]
    /// The mailboxes and labels any of its messages are in.
    public var labelIDs: Set<LabelID>

    public init(id: ConversationID, subject: String, accountID: AccountID, accountName: String, accountLetter: String,
                readOnly: Bool, starred: Bool, messages: [Message], labelIDs: Set<LabelID> = []) {
        self.id = id
        self.subject = subject
        self.accountID = accountID
        self.accountName = accountName
        self.accountLetter = accountLetter
        self.readOnly = readOnly
        self.starred = starred
        self.messages = messages
        self.labelIDs = labelIDs
    }

    /// Who a reply goes to: the newest message not from the person.
    public var replyTarget: Message? { messages.last { !$0.isMe } ?? messages.last }
}

/// A file on a draft, to go with the message.
public struct DraftFile: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var byteCount: Int
    public init(id: String, name: String, byteCount: Int) {
        self.id = id
        self.name = name
        self.byteCount = byteCount
    }
}

public struct Draft: Identifiable, Sendable, Hashable {
    public var id: DraftID
    public var replyTo: ConversationID?
    public var accountID: AccountID
    public var fromName: String
    public var fromAddress: String
    public var to: [String]
    public var cc: [String] = []
    public var bcc: [String] = []
    public var subject: String
    public var body: String
    /// What the person writes: never the quote.
    ///
    /// (The 'body' above.) The quoted original, shown under it and sent after it: an
    /// attribution and "> " lines for a reply, the forwarded header block and text for a forward.
    public var quoted: String?
    /// Files added to it, in order.
    public var attachments: [DraftFile] = []
    /// Ask for a read receipt; nil while the Mac can't ask (or nothing was chosen).
    public var askReceipt: Bool?

    public init(id: DraftID, replyTo: ConversationID? = nil, accountID: AccountID, fromName: String, fromAddress: String,
                to: [String] = [], subject: String = "", body: String = "", quoted: String? = nil) {
        self.id = id
        self.replyTo = replyTo
        self.accountID = accountID
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.to = to
        self.subject = subject
        self.body = body
        self.quoted = quoted
    }

    public var isEmpty: Bool {
        to.isEmpty && cc.isEmpty && bcc.isEmpty && attachments.isEmpty
            && subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The message's text as it goes: the person's words, a blank line, the quote.
    public var messageText: String { DraftText.join(body: body, quote: quoted) }

    /// A forward: its quote is the forwarded message.
    public var isForward: Bool { quoted?.hasPrefix(DraftText.forwardMark) == true || subject.hasPrefix("Fwd:") }
}

/// What a new draft starts as.
public enum DraftKind: Sendable, Hashable {
    /// Blank, from the account the Mac would pick.
    case new
    /// Blank, from this account (the person chose it).
    case newFrom(AccountID)
    case reply(ConversationID)
    /// A reply to everyone the newest message went to.
    case replyAll(ConversationID)
    case forward(ConversationID)
}

/// A sent message in its hold: it goes at `until` unless taken back.
public struct OutgoingHold: Sendable, Hashable {
    public var id: OutgoingID
    public var until: Date
    public var subject: String
    public init(id: OutgoingID, until: Date, subject: String) {
        self.id = id
        self.until = until
        self.subject = subject
    }
}

/// Which Mac the phone reads from, and how its mail stands.
public struct ConnectionState: Sendable, Hashable {
    public enum Status: Sendable, Hashable {
        /// No Mac yet: the Connect screen.
        case notPaired
        /// "Opening your mail…"
        case connecting
        /// The phone lost the Mac: "Reconnecting…"
        case reconnecting
        /// The Mac answers but won't let this iPhone in, and none of the others does: why, and what to
        /// do, in a sentence.
        case refused(String)
        case upToDate(at: Date)
        case syncing
        /// Every account is stopped until the person acts (each has its red line): "Not syncing".
        case notSyncing
        /// The Mac has no network.
        case offline(since: Date?)
    }
    public var macName: String?
    public var status: Status
    public init(macName: String?, status: Status) {
        self.macName = macName
        self.status = status
    }
}

/// What changed on the Mac; the screens ask again for what they show.
public enum MailChange: Sendable, Hashable {
    case directory
    case list
    case conversation(ConversationID)
    /// What's known about mail the person sent in this conversation may have changed (read
    /// receipts), even when its messages didn't.
    case receipts(ConversationID)
    case connection
    /// A message left its hold and went.
    case sent(OutgoingID)
}

/// A failure the screens can show: `message` is one plain sentence.
public struct MailError: Error, Sendable, Hashable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    /// "That conversation isn't here anymore": the id doesn't open (gone, or merged elsewhere).
    public static let gone = MailError(Words.targetGone)
    public var errorDescription: String? { message }
}

/// The hold before a sent message goes: short enough to feel instant while keeping Undo.
public enum SendHold {
    public static let seconds: TimeInterval = 2
}
