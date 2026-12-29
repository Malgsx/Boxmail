import Foundation
import InboxAPI
import InboxAuth
import InboxUI

/// The service's answers as the screens' values. Pure functions: everything they need is passed
/// in, so the tests drive them with fixture JSON. Each rule names the upstream source it follows.
enum LiveMap {
    // MARK: Accounts

    /// A mailbox's role (apps/desktop/src/mail/dir.rs `Role::of`).
    enum Role: Equatable {
        case inbox, archive, all, trash, sent, drafts, junk, starred, other
        init(_ name: String) {
            switch name {
            case "inbox": self = .inbox
            case "archive": self = .archive
            case "all": self = .all
            case "trash": self = .trash
            case "sent": self = .sent
            case "drafts": self = .drafts
            case "junk": self = .junk
            case "flagged": self = .starred
            default: self = .other
            }
        }
    }

    /// What the app may change in an account (dir.rs `Rights::of` and `read_only`): the demo's
    /// synthetic accounts by their capabilities, an account of the person's own by what the engine
    /// can write on its server (`write_rights`, kept in `extra`). A Google account waiting for
    /// its upgrade counts as read-only, as upstream's does.
    static func readOnly(_ a: WireAccount) -> Bool {
        func allowed(_ x: Authority) -> Bool {
            switch x {
            case .remote, .localOnly: true
            default: false
            }
        }
        let fromCapabilities = !(allowed(a.rights.mark) || allowed(a.rights.star) || allowed(a.rights.archive) || allowed(a.rights.trash))
        if a.info.kind == "synthetic" { return fromCapabilities }
        guard let w = a.extra["write_rights"], case .object = w else { return fromCapabilities }
        func bool(_ k: String) -> Bool { if case .bool(let b)? = w[k] { b } else { false } }
        func some(_ k: String) -> Bool {
            switch w[k] {
            case .string?: true
            case .array(let items)?: !items.isEmpty
            default: false
            }
        }
        let upgrade = bool("upgrade") && a.info.kind == "google"
        if upgrade { return true }
        return !(bool("read") || bool("star") || some("archive") || some("trash") || some("labels") || some("folders"))
    }

    /// Whether new mail can go from an account (compose.rs `can_account`): the demo's always, the
    /// person's own when the engine says `can_send`. Apart from `readOnly`: sending needs SMTP
    /// (or Google's send right) and a passed send check, not rights to change mail on the server.
    static func canSend(_ a: WireAccount) -> Bool {
        a.info.kind == "synthetic" || a.rights.canSend
    }

    /// The account a blank new message starts from when the person didn't choose. As before, the
    /// first of their own that can send and isn't read-only; then one that can send though the
    /// app may not change its mail (an IMAP account with SMTP whose writes aren't allowed); then
    /// the demo's; then any that isn't read-only; then the first. One that can't send still begins
    /// a draft; sending it says why.
    static func defaultSender(_ accounts: [WireAccount]) -> WireAccount? {
        let own = accounts.filter { $0.info.kind != "synthetic" }
        return own.first { canSend($0) && !readOnly($0) }
            ?? own.first(where: canSend)
            ?? accounts.first { $0.info.kind == "synthetic" && !readOnly($0) }
            ?? accounts.first { !readOnly($0) }
            ?? accounts.first
    }

    /// The account's mark (dir.rs `initial`): its name's first letter or digit, uppercased.
    static func letter(_ name: String) -> String {
        name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
    }

    static func kind(_ a: WireAccount) -> AccountKind {
        a.info.kind == "google" ? .google : .imap
    }

    static func sync(_ s: SyncState) -> SyncActivity {
        switch s {
        case .syncing: .syncing
        case .retry: .retrying
        case .signInNeeded: .signInNeeded
        default: .idle
        }
    }

    /// `Trouble` as the screens word it (words.rs `trouble`: "serverUnreachable" is its own
    /// sentence; the next try is said only while it's ahead).
    static func trouble(_ t: InboxAPI.Trouble?, now: Date) -> AccountTrouble? {
        guard let t else { return nil }
        let kind: AccountTrouble.Kind
        if t.reason == "serverUnreachable" {
            kind = .serverUnreachable
        } else {
            switch t.kind {
            case "Offline": kind = .offline
            case "SignIn": kind = .signIn
            case "Certificate": kind = .certificate
            case "ServerRefusing": kind = .serverRefusing
            case "RateLimited": kind = .rateLimited
            case "Unavailable": kind = .unavailable
            case "Storage": kind = .storage
            default: kind = .other
            }
        }
        let since = t.sinceMs > 0 ? Date(ms: t.sinceMs) : nil
        let next = t.nextAttemptMs.map(Date.init(ms:)).flatMap { $0 > now ? $0 : nil }
        return AccountTrouble(kind, since: since, nextTry: next)
    }

    private static func troubleActs(_ a: WireAccount) -> Bool {
        guard let t = a.trouble else { return false }
        return ["SignIn", "Certificate", "Storage"].contains(t.kind)
    }

    private static func stopped(_ a: WireAccount) -> Bool {
        if case .signInNeeded = a.sync { return true }
        if case .removed = a.sync { return true }
        return troubleActs(a)
    }

    /// dir.rs `first_pass`: the first download of older mail is under way, so counts climb.
    static func firstPass(_ a: WireAccount) -> Bool {
        guard !stopped(a) else { return false }
        let partial: Bool
        switch a.backfill {
        case .notStarted, .partial: partial = true
        default: partial = false
        }
        guard partial else { return false }
        if a.info.kind == "google" {
            return a.inventory.eta != nil || (a.inventory.ofAbout.map { $0 > a.inventory.messages } ?? false)
        }
        return a.info.kind != "synthetic"
    }

    /// dir.rs `climbing`: its counts are only of what's here so far.
    static func climbing(_ a: WireAccount) -> Bool {
        if firstPass(a) { return true }
        let complete: Bool
        if case .complete = a.backfill { complete = true } else { complete = false }
        return a.info.kind == "google" && a.inventory.ofAbout == nil && !complete && !stopped(a)
    }

    /// No sync has ever finished or checked (dir.rs `empty_note`'s "first syncs only").
    static func neverSynced(_ a: WireAccount) -> Bool {
        a.lastSyncedMs == nil && a.lastCheckedMs == nil
    }

    static func labels(of a: WireAccount, in page: DirectoryPage) -> [MailLabel] {
        let unsettled = climbing(a)
        return page.boxes(of: a.id)
            .filter { Role($0.role) == .other && !$0.hidden }
            .map { b in
                let unread = unsettled ? (b.provider?.unread ?? 0) : b.count.unread
                return MailLabel(id: LiveID.label(b.id), name: b.name, unread: unread, depth: b.depth, leaf: b.leaf)
            }
    }

    static func account(_ a: WireAccount, in page: DirectoryPage, now: Date) -> UIAccount {
        let address = a.info.address ?? a.identities.first(where: \.isDefault)?.address ?? a.identities.first?.address ?? ""
        return UIAccount(id: LiveID.account(a.id), name: a.info.name, address: address, kind: kind(a),
                         readOnly: readOnly(a), labels: labels(of: a, in: page),
                         firstSync: climbing(a) || neverSynced(a), sync: sync(a.sync),
                         trouble: trouble(a.trouble, now: now), canSend: canSend(a), synthetic: a.info.kind == "synthetic")
    }

    // MARK: Places

    /// The unified scope a place lists, by the ids the service gives them (api.md, "Directory").
    static func unifiedBox(_ place: Place) -> BoxID? {
        switch place {
        case .allInboxes: .inboxes
        case .starred: .starred
        case .drafts: .drafts
        case .sent: .sent
        case .allMail: .live
        case .spam: .junk
        case .trash: .trash
        case .inbox, .label: nil
        }
    }

    /// The box a place's actions are scoped to (`SubmitMail.scope`: the list it was shown in).
    static func box(for place: Place, in page: DirectoryPage?) -> BoxID? {
        switch place {
        case .inbox(let a):
            return page?.boxes(of: LiveID.account(a)).first { Role($0.role) == .inbox }?.id
        case .label(_, let l):
            return LiveID.box(l)
        default:
            return unifiedBox(place)
        }
    }

    /// The list scope for `View`.
    static func scope(for place: Place, in page: DirectoryPage?) -> MailScope? {
        switch place {
        case .allInboxes: return .inboxes
        case .starred: return .starred
        default: return box(for: place, in: page).map(MailScope.mailbox)
        }
    }

    /// The drawer's places: the unified scopes in the order the service lists them, with Drafts
    /// (the phone's own drafts, from `DraftRows`) after Starred when the service has no @drafts.
    /// Only the inbox is counted (dir.rs `Role::counted`), with no number while an account's
    /// first download makes it untrue (dir.rs `shown_unread`).
    static func places(_ page: DirectoryPage, drafts: Int?) -> [PlaceEntry] {
        let unsettled = page.accounts.contains(where: climbing)
        var out: [PlaceEntry] = []
        for b in page.unified {
            let place: Place
            switch b.id {
            case .inboxes: place = .allInboxes
            case .starred: place = .starred
            case .drafts: place = .drafts
            case .sent: place = .sent
            case .live: place = .allMail
            case .junk: place = .spam
            case .trash: place = .trash
            default: continue
            }
            guard !out.contains(where: { $0.place == place }) else { continue }
            switch place {
            case .allInboxes:
                let count = unsettled ? page.providerInbox?.unread : page.inbox.unread
                out.append(PlaceEntry(place: place, name: "All inboxes", count: count))
            case .drafts:
                out.append(PlaceEntry(place: place, name: b.name.isEmpty ? "Drafts" : b.name, count: drafts))
            default:
                out.append(PlaceEntry(place: place, name: b.name.isEmpty ? InboxUI.MailDirectory(places: [], accounts: []).name(of: place) : b.name))
            }
        }
        if !out.contains(where: { $0.place == .drafts }) {
            let at = (out.firstIndex { $0.place == .starred }).map { $0 + 1 } ?? min(1, out.count)
            out.insert(PlaceEntry(place: .drafts, name: "Drafts", count: drafts), at: at)
        }
        return out
    }

    static func directory(_ page: DirectoryPage, drafts: Int?, now: Date) -> MailDirectory {
        MailDirectory(places: places(page, drafts: drafts), accounts: page.accounts.map { account($0, in: page, now: now) })
    }

    // MARK: Rows

    static func subject(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Words.noSubject : s
    }

    static func row(_ s: Summary, account: WireAccount?) -> ListRow {
        let f = s.facts
        return ListRow(id: LiveID.conversation(s.key), accountID: LiveID.account(s.key.account),
                       accountLetter: letter(account?.info.name ?? s.key.account.rawValue),
                       senders: s.participants.isEmpty ? f.sender : s.participants,
                       messageCount: max(1, f.messages), subject: subject(f.subject), preview: HTMLText.previewLine(f.preview),
                       date: Date(ms: f.date), unread: f.unread, starred: f.starred, hasAttachment: f.attachment,
                       hasDraft: f.draft, readOnly: account.map(readOnly) ?? false,
                       labelIDs: Set(s.mailboxes.map(LiveID.label)))
    }

    /// "To Ana" (the demo's and the mockup's wording for a draft's row).
    static func draftRow(_ r: DraftRow, account: WireAccount?) -> ListRow? {
        guard let id = r.draftID else { return nil }
        let who = r.to.first.map { first in
            let name = first.split(separator: "<").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? first
            return "To \(name.split(separator: " ").first.map(String.init) ?? name)"
        } ?? "To no one yet"
        return ListRow(id: LiveID.draftRow(r.id), accountID: LiveID.account(r.account),
                       accountLetter: letter(account?.info.name ?? r.account.rawValue), senders: who, messageCount: 1,
                       subject: subject(r.subject), preview: HTMLText.previewLine(r.preview), date: Date(ms: r.date), unread: false,
                       draftID: LiveID.draft(id), readOnly: false)
    }

    /// The inbox's splits as the page reports them (`PresetId::Splits`: Important, then Other),
    /// with the engine's counts. An inbox with nothing in any split is a place, not splits
    /// (mail/mod.rs `splits`): no tabs.
    static func splitTabs(_ page: WireListPage) -> [TabInfo] {
        let tabs: [TabInfo] = page.sections.compactMap { s in
            let tab: ListTab
            switch s.id {
            case "important": tab = .important
            case "other": tab = .other
            default: return nil
            }
            return TabInfo(tab: tab, title: s.name, unread: s.count.unread, total: s.count.total)
        }
        return tabs.allSatisfy { $0.total == 0 } ? [] : tabs
    }

    static func tabID(_ tab: ListTab?) -> String {
        tab == .other ? "other" : "important"
    }

    // MARK: Reader

    /// "to me", "to Ana, Sasha": first names, the person's own addresses as "me".
    static func toLine(_ h: Header, own: Set<String>) -> String {
        let names = (h.to + h.cc).map { p -> String in
            if let a = p.address?.lowercased(), own.contains(a) { return "me" }
            let name = p.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains("@") { return p.address ?? name }
            return name.split(separator: " ").first.map(String.init) ?? name
        }
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }
        return unique.isEmpty ? "to undisclosed recipients" : "to " + unique.joined(separator: ", ")
    }

    static func ownAddresses(_ a: WireAccount?) -> Set<String> {
        guard let a else { return [] }
        var out = Set(a.identities.map { $0.address.lowercased() })
        if let address = a.info.address { out.insert(address.lowercased()) }
        return out
    }

    static func cleanText(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n")
        while let last = t.last, last.isWhitespace { t.removeLast() }
        return t
    }

    static let notDownloaded = "Not downloaded yet."
    static let noText = "This message has no text."

    /// Readable text for a message, never markup. The service's display text is used as it
    /// is unless it's markup itself (or empty) and the message's HTML is here: then the text is
    /// the HTML's words (upstream app.rs does the same: 'h.text', else html_to_text of the body).
    /// Markup with no HTML beside it is turned into its words too.
    static func readableText(_ text: String?, html: HtmlBody?) -> String {
        let raw = cleanText(text ?? "")
        if let html, raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || HTMLText.looksLikeMarkup(raw) {
            let words = HTMLText.plain(fromHTML: html.html)
            if !words.isEmpty { return words }
        }
        return HTMLText.readable(raw)
    }

    /// A message's text as the reader has it (api.md "ReaderWithBodies"; parts/thread.rs
    /// 'not_here'). Text that's coming is '.loading'; text that can't come says why.
    static func body(_ m: ReaderMessage, failure: String?, offline: Bool, html: HtmlBody? = nil) -> UIMessageBody {
        switch m.text {
        case .here:
            let text = readableText(m.header.text ?? m.header.preview, html: html)
            return .text(text.isEmpty ? noText : text)
        case .noText:
            let preview = readableText(m.header.preview, html: html)
            return .text(preview.isEmpty ? noText : preview)
        case .notFetched:
            if let failure { return .failed(reason: failure) }
            if case .failed(let fault) = m.content { return .failed(reason: faultSentence(fault)) }
            if offline { return .failed(reason: Words.offlineLine) }
            if !m.header.fetchable { return .failed(reason: notDownloaded) }
            return .loading(expectedLines: m.header.sizeEstimate.map { max(1, $0 / 160) })
        case .unknown:
            let text = readableText(m.header.text ?? m.header.preview, html: html)
            return .text(text.isEmpty ? noText : text)
        }
    }

    /// A message's HTML for the reader, with the pictures it carries.
    static func html(_ b: HtmlBody?, header: Header) -> MessageHTML? {
        guard let b, !b.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let images = b.inlineImages.map { MessageHTML.InlineImage(contentID: $0.contentID, mime: $0.mime, data: $0.bytes) }
        return MessageHTML(source: b.html, inlineImages: images, imagesAllowed: header.imagesAllowed)
    }

    /// A message's one-line preview: the service's, unless that's markup and the text is here.
    static func preview(_ h: Header, body: UIMessageBody) -> String {
        if HTMLText.looksLikeMarkup(h.preview), case .text(let text) = body, text != noText {
            return String(HTMLText.oneLine(text).prefix(200))
        }
        return HTMLText.previewLine(h.preview)
    }

    static func message(_ m: ReaderMessage, own: Set<String>, failure: String?, offline: Bool, html wire: HtmlBody? = nil) -> InboxUI.Message {
        let h = m.header
        let name = h.from.name.trimmingCharacters(in: .whitespaces)
        let fromName = name.isEmpty ? (h.from.address ?? (m.fromRaw.isEmpty ? "Unknown sender" : m.fromRaw)) : name
        let files = h.attachments.filter { !$0.inline }.map {
            InboxUI.Attachment(id: $0.id.rawValue, name: $0.name, byteCount: Int(clamping: $0.size))
        }
        let text = body(m, failure: failure, offline: offline, html: wire)
        var message = InboxUI.Message(id: LiveID.message(h.id), fromName: fromName, fromAddress: h.from.address ?? "",
                                      isMe: m.fromMe, toLine: toLine(h, own: own), date: h.dateValue, unread: h.unread,
                                      preview: preview(h, body: text), body: text, attachments: files,
                                      html: html(wire, header: h))
        message.recipients = (h.to + h.cc).compactMap { p in
            p.address.map { MessageRecipient(name: p.name.trimmingCharacters(in: .whitespaces), address: $0) }
        }
        return message
    }

    static func conversation(_ page: ReaderPage, messages: [ReaderMessage], account: WireAccount?,
                             failures: [WireMessageID: String], offline: Bool, bodies: [WireMessageID: HtmlBody] = [:]) -> Conversation {
        let own = ownAddresses(account)
        let name = account?.info.name ?? page.key.account.rawValue
        return Conversation(id: LiveID.conversation(page.key), subject: subject(page.title),
                            accountID: LiveID.account(page.key.account), accountName: name, accountLetter: letter(name),
                            readOnly: account.map(readOnly) ?? false, starred: messages.contains { $0.header.starred },
                            messages: messages.map { message($0, own: own, failure: failures[$0.id], offline: offline, html: bodies[$0.id]) },
                            labelIDs: Set(messages.flatMap(\.header.mailboxes).map(LiveID.label)))
    }

    // MARK: Drafts

    static func draft(_ d: WireDraft, account: WireAccount?) -> UIDraft {
        let replying: Bool
        switch d.mode {
        case .reply, .replyAll: replying = true
        default: replying = false
        }
        let replyTo = replying ? d.thread.map { LiveID.conversation(WireKey(account: d.account, id: WireConversationID($0))) } : nil
        let address = d.from ?? account?.info.address ?? ""
        let identity = account?.identities.first { $0.address.lowercased() == address.lowercased() }
        let fromName = identity.map { $0.name.isEmpty ? (account?.info.name ?? "") : $0.name } ?? account?.info.name ?? ""
        // The engine's text is the person's words, a blank line, then the quote (make_draft,
        // set_parts): shown apart, so a reply starts in an empty field above the quote.
        let parts = DraftText.split(body: d.fields.body, quote: d.quote)
        var ui = UIDraft(id: LiveID.draft(d.id), replyTo: replyTo, accountID: LiveID.account(d.account), fromName: fromName,
                         fromAddress: address, to: d.fields.to, subject: d.fields.subject, body: parts.body,
                         quoted: parts.quote)
        ui.cc = d.fields.cc
        ui.bcc = d.fields.bcc
        ui.attachments = d.attachments.map { DraftFile(id: $0.id, name: $0.name, byteCount: Int(clamping: $0.size)) }
        ui.askReceipt = d.fields.askReceipt
        return ui
    }

    // MARK: Connection

    enum Stream: Sendable, Equatable {
        /// Not opened yet, or opening for the first time.
        case connecting
        case up
        /// It dropped and is coming back.
        case down
    }

    /// Which Mac and how its mail stands: the stream's health first (the phone can't speak for
    /// the Mac while it can't reach it), then the Mac's network, then the accounts' sync. Only
    /// accounts able to sync count: one stopped until the person acts (signed out, its
    /// certificate, no space; `stopped`) has its own red line in the foot and would otherwise
    /// hold the time back for as long as it stays stopped. "Up to date at" is the time by which
    /// every other account had been checked: the oldest of the newest check of each. An account
    /// the Mac retries by itself still counts. Every account stopped: "Not syncing".
    static func status(_ page: DirectoryPage?, stream: Stream, now: Date) -> ConnectionState.Status {
        if stream == .down { return .reconnecting }
        guard let page else { return .connecting }
        let accounts = page.accounts.filter { !stopped($0) }
        if accounts.isEmpty && !page.accounts.isEmpty {
            if case .offline = page.network { return .offline(since: nil) }
            return .notSyncing
        }
        let offlineTroubles = accounts.compactMap { a -> Date? in
            guard let t = a.trouble, t.kind == "Offline", t.reason != "serverUnreachable" else { return nil }
            return t.sinceMs > 0 ? Date(ms: t.sinceMs) : .distantFuture
        }
        let networkOffline: Bool
        if case .offline = page.network { networkOffline = true } else { networkOffline = false }
        if networkOffline || (!accounts.isEmpty && offlineTroubles.count == accounts.count) {
            let since = offlineTroubles.filter { $0 != .distantFuture }.min()
            return .offline(since: since)
        }
        if accounts.contains(where: { a in
            if case .syncing = a.sync { return climbing(a) }
            return false
        }) {
            return .syncing
        }
        let checks = accounts.compactMap { a -> Int64? in
            let latest = [a.lastCheckedMs, a.lastSyncedMs].compactMap { $0 }.max()
            return latest
        }
        guard !checks.isEmpty else { return accounts.isEmpty ? .upToDate(at: now) : .syncing }
        return .upToDate(at: Date(ms: checks.min()!))
    }

    // MARK: Errors

    /// An engine fault as one plain sentence (dir.rs `sentence`, `provider_sentence`). Where
    /// upstream's sentence means the engine at work ("Inbox tries again"), the phone says "your
    /// Mac"; where it means the app on screen ("Inbox can't do that here"), the app's name.
    static func faultSentence(_ f: Fault) -> String {
        let app = AppIdentity.displayName
        switch f {
        case .offline: return "The server can't be reached. Your Mac tries again when it can."
        case .authRequired: return "The account needs to be signed in again."
        case .certificate: return "The server's certificate isn't trusted."
        case .serverRefused: return "The server refused. Try again in a moment."
        case .credentials: return "Inbox on your Mac couldn't open its keychain. Unlock it, then try again."
        case .readOnly: return Words.readOnlyLine
        case .stale: return "The mailbox changed. Try again."
        case .invalid: return "\(app) can't do that here."
        case .storage: return "The mail on your Mac couldn't be updated. Quit and reopen Inbox there."
        case .busy: return "Another copy of Inbox has this mail open on your Mac. Quit it, then try again."
        case .rateLimited: return "The server asked your Mac to slow down. Trying again shortly."
        case .full, .closed: return "Your Mac is busy. Try again in a moment."
        case .provider(let p):
            switch p.kind {
            case .rateLimited: return "The server asked your Mac to slow down. Trying again shortly."
            case .permission: return "The server doesn't allow this."
            case .notFound: return "This mail is no longer on the server."
            case .invalidRequest: return "The server turned this down. Try again later."
            case .refused: return "The server refused. Try again in a moment."
            case .unavailable: return "The server is unavailable for now. Your Mac tries again by itself."
            case .invalidResponse: return "The server's answer couldn't be read."
            case .limit: return "This message is too large to show."
            case .unknown: return "The server refused. Try again in a moment."
            }
        case .unknown: return "Your Mac couldn't do that."
        }
    }

    /// A label or folder change that didn't happen, in a sentence (upstream words.rs
    /// `label_failed`); anything else as `mailError`.
    static func labelError(_ error: any Error, kind: AccountKind, mac: String?) -> MailError {
        if case InboxError.fault(let f) = error {
            switch f {
            case .provider(let p):
                let reason = p.reason
                if reason == "nestedFoldersDisabled" { return MailError(Words.nestingDisabled) }
                if reason == "labelsGmailOnly" { return MailError(Words.labelsUnsupported) }
                if reason == "modifyScopeRequired" { return MailError(Words.readOnlyLine) }
                if p.status == 409 || reason.contains("xists") || reason.contains("onflict") { return MailError(Words.labelExists(kind)) }
                let r = reason.lowercased()
                if r.contains("notempty") || r.contains("nonempty") || r.contains("haschildren") { return MailError(Words.folderNotEmpty) }
            case .invalid: return MailError(Words.badLabelName(kind))
            case .stale: return MailError(Words.labelGone(kind))
            default: break
            }
        }
        return mailError(error, mac: mac)
    }

    static let pairAgain = "This iPhone isn't connected to your Mac anymore. Connect it again."
    /// An operation cut off because the app moved to another of the person's Macs meanwhile.
    static let macChanged = "Your other Mac took over while this was under way. Check whether it happened, then try again."

    /// Anything the client throws, as a sentence the screens show.
    /// Why a Mac that answers won't sign this iPhone in, and what to do about it; nil for anything
    /// else. `name` is the Mac's.
    static func refusal(_ error: any Error, name: String?) -> String? {
        let who = name.map { "Your \($0)" }
        switch error {
        case InboxError.tokenUnavailable(let inner), InboxError.transport(let inner):
            return refusal(inner, name: name)
        case AuthError.staleList:
            return "\(who ?? "Your Mac") hasn't heard from your other Macs for a day, so it can't let this iPhone in. Open Inbox there to bring it up to date."
        case AuthError.listUnavailable:
            return "\(who ?? "Your Mac") can't check which devices are yours right now, so it can't let this iPhone in. If this lasts, open Inbox there."
        case AuthError.rateLimited:
            return "\(who ?? "Your Mac") is limiting sign-ins for now. This iPhone keeps trying."
        case let auth as AuthError where auth.isRefusal:
            return "\(who ?? "Your Mac") isn't letting this iPhone in right now. This iPhone keeps trying."
        default:
            return nil
        }
    }

    static func mailError(_ error: any Error, mac: String?) -> MailError {
        if let e = error as? MailError { return e }
        let who = mac ?? "Your Mac"
        if Admission.lost(error) { return MailError(pairAgain) }
        if let why = refusal(error, name: mac) { return MailError(why) }
        switch error {
        case InboxError.fault(let f): return MailError(faultSentence(f))
        case InboxError.unavailable: return MailError("\(who) is busy. Try again in a moment.")
        case InboxError.unsupportedProtocol(let n):
            return MailError("\(who) runs a version of Inbox that \(AppIdentity.displayName) can't talk to (protocol \(n)).")
        case InboxError.forbidden: return MailError("\(who) doesn't let this iPhone do that.")
        case InboxError.requestTooLarge: return MailError("That's too large to send from this iPhone.")
        case InboxError.malformedResponse, InboxError.unexpectedAnswer:
            return MailError("\(who) answered in a way \(AppIdentity.displayName) couldn't read.")
        default: return MailError("\(who) didn't answer.")
        }
    }
}
