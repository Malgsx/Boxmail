import Foundation

/// One set of words for states, taken from upstream's apps/desktop/src/words.rs, mail/dir.rs,
/// parts/list.rs and style.md. Change them here, not where they show. The app's own name comes
/// from `AppIdentity.displayName` wherever upstream's sentence names the app.
public enum Words {
    static var app: String { AppIdentity.displayName }

    // words.rs
    public static let offlineLine = "You're offline. Mail comes in when you're back online."
    public static let connecting = "Opening your mail…"
    public static let reconnecting = "Reconnecting…"
    /// The drawer's foot when the Mac won't let this iPhone in; the line under the band says why.
    public static let notLetIn = "Can't sign in"
    public static let offline = "Offline"
    public static let markedDone = "Marked done"
    public static let markDone = "Mark done"
    public static let done = "Done"
    public static let delete = "Delete"
    public static let deleted = "Deleted"
    static let archive = "Archive"
    static let moveTo = "Move to"
    static let moveUp = "Move up"
    static let moveDown = "Move down"
    static let move = "Move"
    static let moved = "Moved"
    static let cantMove = "Mail can't be moved here."
    static func movedTo(_ name: String) -> String { "Moved to \(name)" }
    static let archived = "Archived"
    // Spam and labels
    public static let markSpam = "Mark as spam"
    public static let notSpam = "Not spam"
    public static let markedSpam = "Marked as spam"
    public static let movedToInbox = "Moved to Inbox"
    public static let labels = "Labels"
    public static func added(_ name: String) -> String { "Added \(name)" }
    public static func removed(_ name: String) -> String { "Removed \(name)" }
    public static let cantChangeHere = "That can't be changed here."
    // Folders and labels themselves
    public static func newLabel(_ kind: AccountKind) -> String { kind == .google ? "New label" : "New folder" }
    public static func labelName(_ kind: AccountKind) -> String { kind == .google ? "Label name" : "Folder name" }
    public static let create = "Create"
    public static let rename = "Rename"
    public static func renameLabel(_ name: String) -> String { "Rename “\(name)”" }
    public static func deleteLabelTitle(_ name: String) -> String { "Delete “\(name)”?" }
    public static func deleteLabelLine(_ kind: AccountKind) -> String {
        kind == .google
            ? "No mail is deleted. Its conversations lose this label and stay in All Mail."
            : "The empty folder is removed from the server."
    }
    public static func created(_ name: String, _ kind: AccountKind) -> String { "Created \(kind.labelNoun) “\(name)”" }
    public static func renamedTo(_ name: String) -> String { "Renamed to “\(name)”" }
    public static func deletedLabel(_ name: String, _ kind: AccountKind) -> String { "Deleted \(kind.labelNoun) “\(name)”" }
    public static func labelExists(_ kind: AccountKind) -> String { "A \(kind.labelNoun) with that name already exists." }
    public static let folderNotEmpty = "Empty this folder before deleting it."
    public static let labelsUnsupported = "This account doesn't support changing folders here."
    public static func badLabelName(_ kind: AccountKind) -> String { "That name can't be used for a \(kind.labelNoun)." }
    public static let nestingDisabled = "Turn on Nested folders in Settings to create a subfolder."
    public static let slashInFolder = "A folder's name can't contain “/”."
    public static func labelGone(_ kind: AccountKind) -> String { "That \(kind.labelNoun) is gone already." }
    static let select = "Select"
    static func selected(_ count: Int) -> String { "\(count) selected" }
    static func bulkResult(_ action: String, count: Int, unchanged: Int, failed: Int) -> String {
        var parts: [String] = []
        if count > 0 { parts.append("\(action) \(count == 1 ? "1 conversation" : "\(count) conversations")") }
        if failed > 0 { parts.append("\(failed) failed") }
        if unchanged > 0 { parts.append("\(unchanged) already up to date") }
        return parts.joined(separator: " · ")
    }
    public static let star = "Star"
    public static let unstar = "Unstar"
    public static let open = "Open"
    public static let markRead = "Mark as read"
    public static let markUnread = "Mark as unread"
    public static let reply = "Reply"
    public static let forward = "Forward"
    public static let replyAll = "Reply all"
    public static let changeSenderWithFiles = "Take the files off first to send from another account."
    public static let send = "Send"
    public static let newMessage = "New message"
    public static let folders = "Folders"
    public static let noSubject = "(No subject)"
    public static let undo = "Undo"
    public static let tryAgain = "Try again"
    public static let readOnly = "Read-only"
    public static var readOnlyLine: String { "\(app) can read this account's mail but not change it." }
    public static let targetGone = "That conversation isn't here anymore."
    // compose / mail::mod
    public static let sending = "Sending…"
    public static let sent = "Sent"
    public static let draftSaved = "Draft saved"
    // The reader's formatted mail (words.rs SHOW_PLAIN, SHOW_FORMATTED; parts/thread.rs images_line)
    public static let showPlain = "Show plain text"
    public static let showFormatted = "Show formatted message"
    public static let showImages = "Show images"
    // The ask box (not upstream's: the Mac's agent behind POST /api/ask)
    public static let askPlaceholder = "Ask"
    public static let askWaiting = "Waiting for your Mac"
    public static let askWorking = "Working"
    public static let askDismiss = "Dismiss"
    public static let askNoAnswer = "Your Mac didn't answer."
    // Feedback (the button beside New message, and "Send as feedback" in the Ask window).
    public static let feedback = "Feedback"
    public static let feedbackButton = "Send feedback"
    public static let feedbackPlaceholder = "What should change or what went wrong?"
    public static let feedbackInclude = "Include this screen and recent asks"
    /// What's true of where it goes: OpenCode on the Mac shares it with its AI model.
    public static let feedbackIncludeOn = "Your words, this screen and your recent asks go to OpenCode on your Mac, which shares them with its AI model."
    public static let feedbackIncludeOff = "Only your words and the app's version go to OpenCode on your Mac, which shares them with its AI model."
    public static let feedbackSending = "Sending to your Mac…"
    public static let feedbackSendingShort = "Sending"
    public static let feedbackSent = "Feedback sent."
    public static let feedbackAction = "Send as feedback"
    public static let feedbackLabel = "Feedback"
    public static let feedbackUnsupported = "Update Box Mail on your Mac to send feedback."
    public static func feedbackFailed(_ why: String) -> String { "Feedback not sent. \(why)" }
    public static let askUnsupported = "Update Box Mail on your Mac to ask it things from here."
    public static let askBusy = "Your Mac is busy with other requests. Try again in a minute."
    public static let askUnauthorized = "Your Mac didn't accept this iPhone. Try again, or pair it again in Settings."
    public static let askExpired = "Your Mac forgot this request. Ask again."
    public static let askUnreachable = "Your Mac couldn't be reached. Try again."
    public static let askFailed = "Your Mac couldn't do that."
    public static let askDoneQuietly = "Done."
    public static let askMinimize = "Minimize"
    public static let askAboutSelected = "Ask about the selected conversations"
    public static let askOpenHistory = "Open the Ask conversation"
    public static let askMacName = "Your Mac"
    public static let askShowCard = "Shows the request and the answer"
    public static let askThreadTitle = "Ask"
    public static let askClear = "Clear"
    public static let askClearQuestion = "Clear the Ask history on this iPhone?"
    public static let askThreadEmpty = "Ask your Mac to do something with your mail, like “Move the emails on this screen to Receipts.”"
    public static let askAnswerArrived = "Answer from your Mac"
    public static let askInvalid = "Your Mac couldn't take that request as written."
    public static func askTooLong(_ over: Int) -> String { over == 1 ? "1 character too long" : "\(over) characters too long" }
    public static let show = "Show"
    public static let messageActions = "Message actions"
    /// "Images hidden", "1 image hidden", "12 images hidden".
    public static func imagesHidden(_ n: Int) -> String {
        switch n {
        case 0: "Images hidden"
        case 1: "1 image hidden"
        default: "\(n) images hidden"
        }
    }
    public static let openLinkTitle = "Open this link?"
    public static let openLink = "Open"
    public static let cancel = "Cancel"
    /// Where a link really goes, and anything odd about it (upstream LinkCheck's facts).
    public static func linkGoesTo(_ link: MailLink) -> String {
        var lines = ["It goes to \(link.host.isEmpty ? link.url.absoluteString : link.host)."]
        if let named = link.namedHost { lines.append("Its words say \(named), but it goes somewhere else.") }
        if link.credentials { lines.append("The address carries a name or password.") }
        if let port = link.port { lines.append("It uses port \(port), which is unusual for a link in mail.") }
        if link.ipHost { lines.append("It goes to a numeric address, not a name.") }
        if link.mixedScripts { lines.append("Its address mixes letters from different alphabets.") }
        if link.url.scheme?.lowercased() == "http" { lines.append("The page isn't on a secure connection.") }
        return lines.joined(separator: "\n")
    }
    /// The question before a new message when more than one account can send.
    public static let sendFrom = "Send from"
    public static func cantSendFrom(_ name: String) -> String {
        "\(name.isEmpty ? "This account" : name) can't send mail yet. Check it on your Mac first."
    }
    public static let noSender = "There's no account on your Mac to write from."
    // style.md, "a message's text"
    public static let couldntLoadMessage = "Couldn't load this message."
    // Connect (the mockup)
    public static let connectTitle = "Connect to your Mac"
    public static var connectLead: String { "\(app) runs on your Mac. This iPhone is a window onto it, so there are no accounts to add here." }
    public static let connectStep1 = "On your Mac, open Settings › Remote access."
    public static let connectStep2 = "Point this iPhone at the code."
    public static let pasteLink = "Paste a link instead"
    public static let codeFinePrint = "A code works once, for five minutes."
    // Not upstream's: a list that couldn't be fetched from the Mac, worded as the message's is.
    public static let couldntLoadList = "Couldn't load this list."

    /// "Nothing in Important." (parts/list.rs)
    public static func nothingIn(_ name: String) -> String { "Nothing in \(name)." }

    /// "Nothing matches “lunch” anywhere." (shell/places.rs)
    public static func nothingMatches(_ query: String) -> String { "Nothing matches “\(query)” anywhere." }

    /// "3 messages"
    public static func messages(_ n: Int) -> String { n == 1 ? "1 message" : "\(n) messages" }

    /// "Reply to Sasha"
    public static func replyTo(_ name: String) -> String {
        "Reply to \(name.split(separator: " ").first.map(String.init) ?? name)"
    }

    /// "Up to date at 9:41" today; with the full date on other days (style.md's `time` and
    /// `full_date` rows for the drawer's foot).
    public static func upToDate(at date: Date, clock: MailClock) -> String {
        "Up to date at \(clock.isToday(date) ? clock.time(date) : clock.fullDate(date))"
    }

    /// The Mac's state in the drawer's foot.
    public static func connectionLine(_ status: ConnectionState.Status, clock: MailClock) -> String {
        switch status {
        case .notPaired, .connecting: connecting
        case .reconnecting: reconnecting
        case .refused: notLetIn
        case .upToDate(let at): upToDate(at: at, clock: clock)
        case .syncing: "Syncing…"
        // style.md: "Not syncing" is the foot's short form; the red lines under it say why.
        case .notSyncing: "Not syncing"
        case .offline(let since): since.map { "Offline since \(clock.listDate($0))" } ?? offline
        }
    }

    /// An account's trouble (words.rs `trouble`): "Offline since 9:40 PM", "Can't reach Gmail
    /// since 9:40 PM · trying again at 9:52 PM", "Needs to be signed in again".
    public static func trouble(_ t: AccountTrouble, server: String, clock: MailClock) -> String {
        let since = t.since.map { clock.listDate($0) } ?? ""
        let again = t.nextTry.map { " · trying again at \(clock.time($0))" } ?? ""
        switch t.kind {
        case .serverUnreachable: return "Can't reach \(server) since \(since)\(again)"
        case .offline: return "Offline since \(since)\(again)"
        case .signIn: return "Needs to be signed in again"
        case .certificate: return "The server's certificate isn't trusted"
        case .serverRefusing: return "The server has refused \(app) since \(since)\(again)"
        case .rateLimited: return "The server asked \(app) to slow down\(again)"
        case .unavailable: return "The server has been unavailable since \(since)\(again)"
        case .storage: return "Mail couldn't be saved on this Mac"
        case .other: return "Not syncing since \(since)\(again)"
        }
    }
}
