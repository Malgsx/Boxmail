import Foundation
import Observation

/// One open conversation: its messages, which are unfolded, and its actions.
@MainActor @Observable
public final class ConversationModel {
    /// The conversation's id. It can change while it's open: a reply that first landed in a
    /// short-lived thread is merged into the real one, and the id followed there.
    public private(set) var id: ConversationID
    /// A message known to be in it (the notification's), to find it by when its id no longer
    /// opens; and its account.
    @ObservationIgnored var lookingFor: MessageID?
    @ObservationIgnored var accountHint: AccountID?
    /// How long before the last look for a moved conversation.
    @ObservationIgnored var followRetry: Duration = .seconds(1)
    public private(set) var conversation: Conversation?
    public private(set) var state: LoadState = .loading
    public private(set) var unfolded: Set<MessageID> = []
    /// HTML messages the person asked to see as plain text ("Show plain text").
    public private(set) var plainShown: Set<MessageID> = []
    /// Messages whose remote images the person asked for ("Show"). Nothing is remembered past
    /// this conversation; a sender trusted on the Mac shows its images by itself.
    public private(set) var imagesShown: Set<MessageID> = []
    /// A tapped link waiting for the person to confirm where it goes.
    public var pendingLink: MailLink?
    /// Formatted messages' measured heights, by message, width and whether images show, so a
    /// message scrolled away and back keeps its place.
    @ObservationIgnored private var htmlHeights: [String: Double] = [:]
    /// Cleaned documents, made once per message, appearance and Show.
    @ObservationIgnored private var preparedHTML: [String: ReaderHTML.Prepared] = [:]
    /// Documents being made away from the main actor (a long message), by the same key.
    @ObservationIgnored private var preparing: Set<String> = []
    /// Moves on when one of those is ready, so the screen asks again.
    private var preparedVersion = 0
    /// HTML at least this long is cleaned away from the main actor (the screen shows a
    /// placeholder meanwhile); shorter is quicker done at once.
    nonisolated static let backgroundPrepareBytes = 64 * 1024
    /// What was unread when it opened: "New" and what shows in full stay put while it's read.
    @ObservationIgnored private var unreadAtOpen: Set<MessageID>?
    @ObservationIgnored let service: any MailService
    @ObservationIgnored weak var parent: InboxModel?
    /// Read receipts for the person's own sent messages here, by message.
    public private(set) var receipts: [MessageID: MessageReceipt] = [:]
    @ObservationIgnored let receiptSource: (any ReceiptSource)?
    @ObservationIgnored let receiptInterval: Duration
    @ObservationIgnored let receiptBackoff: Duration
    /// A request for the receipts is out.
    @ObservationIgnored private(set) var receiptsInFlight = false
    /// Something asked for the receipts while a request was out: they're read once more after it,
    /// so an answer started before a change can't be the last word.
    @ObservationIgnored private var receiptsAgain = false
    @ObservationIgnored private(set) var receiptFailures = 0
    @ObservationIgnored private var lastReceiptAttempt: ContinuousClock.Instant?
    @ObservationIgnored private let clock = ContinuousClock()
    /// Each read is numbered; an answer only lands when no later read's answer has (an older
    /// answer never replaces a newer one, but a read overtaken while still out isn't dropped).
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var appliedGeneration = 0

    init(id: ConversationID, service: any MailService, parent: InboxModel?,
         receipts: (any ReceiptSource)? = nil, receiptInterval: Duration = .seconds(5), receiptBackoff: Duration = .seconds(15),
         message: MessageID? = nil, account: AccountID? = nil) {
        self.id = id
        self.lookingFor = message
        self.accountHint = account
        self.service = service
        self.parent = parent
        self.receiptSource = receipts
        self.receiptInterval = receiptInterval
        self.receiptBackoff = receiptBackoff
    }

    // MARK: Sending, as seen in the thread

    /// A reply the person sent from here that the thread doesn't have yet: shown at once, marked
    /// as going during the hold, then as sent, until the thread's reload brings the real one.
    public struct Outgoing: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            /// Being handed to the Mac, then held (Undo still possible).
            case sending
            /// Out of the hold and gone; the reload that brings it is on its way.
            case sent
        }

        public let id: UUID
        public let text: String
        public let fromName: String
        public let date: Date
        public var hold: OutgoingID?
        public var state: State
        /// How many of the person's own messages the thread had when it was sent: one more means
        /// the real one is here.
        let mineBefore: Int

        /// As a message, for the bubble.
        public var message: Message {
            Message(id: MessageID("outgoing:" + id.uuidString.lowercased()), fromName: fromName, fromAddress: "", isMe: true,
                    toLine: "", date: date, preview: text, body: .text(text))
        }
    }

    public private(set) var outgoing: [Outgoing] = []

    private var mineCount: Int { conversation?.messages.filter(\.isMe).count ?? 0 }

    @discardableResult
    func addOutgoing(_ text: String, from name: String?, now: Date = Date()) -> UUID {
        let o = Outgoing(id: UUID(), text: text.trimmingCharacters(in: .whitespacesAndNewlines), fromName: name ?? "Me",
                         date: now, hold: nil, state: .sending, mineBefore: mineCount + outgoing.count)
        outgoing.append(o)
        return o.id
    }

    func outgoingHeld(_ id: UUID, hold: OutgoingID) {
        if let i = outgoing.firstIndex(where: { $0.id == id }) { outgoing[i].hold = hold }
    }

    /// The Mac says the held message went.
    func outgoingSent(_ hold: OutgoingID) {
        if let i = outgoing.firstIndex(where: { $0.hold == hold }) { outgoing[i].state = .sent }
    }

    func removeOutgoing(_ id: UUID) { outgoing.removeAll { $0.id == id } }
    func removeOutgoing(hold: OutgoingID) { outgoing.removeAll { $0.hold == hold } }

    /// After a reload: the ones the thread now has are dropped (oldest first, one per new message
    /// of the person's own).
    private func settleOutgoing() {
        guard !outgoing.isEmpty else { return }
        let mine = mineCount
        outgoing.removeAll { mine > $0.mineBefore }
    }

    /// Asks the Mac what's known about the person's sent messages here. Quiet when it can't: what
    /// was known stays. Asked while a request is out, it reads them again right after that one.
    /// True when the Mac answered.
    @discardableResult
    public func refreshReceipts() async -> Bool {
        guard let receiptSource, conversation?.messages.contains(where: \.isMe) == true else { return false }
        if receiptsInFlight {
            receiptsAgain = true
            return false
        }
        receiptsInFlight = true
        lastReceiptAttempt = clock.now
        var ok = false
        repeat {
            receiptsAgain = false
            let asked = id
            do {
                let list = try await receiptSource.receipts(for: asked)
                // The conversation was followed elsewhere meanwhile: read again for where it is now.
                if asked != id {
                    receiptsAgain = true
                    continue
                }
                let fresh = Dictionary(list.map { ($0.message, $0) }, uniquingKeysWith: { $1 })
                if fresh != receipts { receipts = fresh }
                receiptFailures = 0
                ok = true
            } catch is CancellationError {
                ok = false
            } catch {
                if !Task.isCancelled { receiptFailures += 1 }
                ok = false
            }
        } while receiptsAgain && !Task.isCancelled
        receiptsInFlight = false
        return ok
    }

    /// Something the Mac can still learn about: a sent message with the picture, or a read receipt
    /// asked for. Without one there's nothing to poll for (a reload still reads them again).
    public var receiptsWorthPolling: Bool {
        receipts.values.contains { $0.tracked || $0.asked }
    }

    /// The wait before the next look: every 5 seconds, 15 after three failures in a row.
    var nextReceiptWait: Duration { receiptFailures >= 3 ? receiptBackoff : receiptInterval }

    /// Keeps the receipts fresh while the conversation is on screen and the app is active (the
    /// screen runs it then, and cancels it when it goes or the app leaves the foreground). It
    /// starts with a look unless one was just made, skips a look while a request is out, and
    /// only polls while there's something to learn.
    public func followReceipts() async {
        guard receiptSource != nil else { return }
        if !receiptsInFlight, lastReceiptAttempt.map({ clock.now - $0 >= .seconds(2) }) ?? true, receiptsWorthPolling {
            await refreshReceipts()
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: nextReceiptWait)
            if Task.isCancelled { return }
            guard !receiptsInFlight, receiptsWorthPolling else { continue }
            await refreshReceipts()
        }
    }

    /// Reads the conversation. When its id no longer opens (its mail was merged into another
    /// thread), the message it's known by is followed to where it is now, with one more look after
    /// a moment; only then does it say the conversation isn't here. Try again does all of it again.
    public func load() async {
        loadGeneration += 1
        let gen = loadGeneration
        if state != .loaded && conversation == nil { state = .loading }
        do {
            let loaded = try await service.conversation(id)
            take(loaded, generation: gen)
        } catch let error as MailError where error == .gone {
            if await followMoved(generation: gen) { return }
            if conversation == nil, gen > appliedGeneration { state = .failed(InboxModel.sentence(error)) }
        } catch {
            if conversation == nil, gen > appliedGeneration { state = .failed(InboxModel.sentence(error)) }
        }
    }

    /// The conversation as read. An answer for another id (the Mac followed the mail to where it
    /// is now) is adopted: the screen, marking read and the receipts go by that id from here on.
    private func take(_ c: Conversation, generation: Int? = nil) {
        if let generation {
            guard generation > appliedGeneration else { return }
            appliedGeneration = generation
        }
        if c.id != id { adopt(c.id) }
        if unreadAtOpen == nil { unreadAtOpen = Set(c.messages.filter(\.unread).map(\.id)) }
        conversation = c
        state = .loaded
        settleOutgoing()
        // Alongside, not before: marking it read doesn't wait on the receipts.
        if receiptSource != nil { Task { await refreshReceipts() } }
    }

    func adopt(_ newID: ConversationID) {
        guard newID != id else { return }
        id = newID
        receipts = [:]
    }

    /// Finds where the conversation's mail went: by the message it's known by (the newest one
    /// shown, or the notification's), now and once more after `followRetry`. True when found.
    private func followMoved(generation: Int) async -> Bool {
        // Never the reply bubble shown while sending: it isn't on the Mac.
        guard let message = lookingFor ?? conversation?.messages.last(where: { !$0.id.rawValue.hasPrefix("outgoing:") })?.id,
              let account = conversation?.accountID ?? accountHint else { return false }
        for attempt in 0..<2 {
            if attempt == 1 {
                try? await Task.sleep(for: followRetry)
                if Task.isCancelled { return false }
                if generation < appliedGeneration { return true }
                // The Mac may have caught up: the same id first, then the search again.
                if let c = try? await service.conversation(id) {
                    take(c, generation: generation)
                    return true
                }
            }
            if let moved = try? await service.locate(message: message, account: account, notIn: id), moved != id,
               let c = try? await service.conversation(moved) {
                // A later read already landed: nothing more to do here.
                guard generation > appliedGeneration else { return true }
                adopt(moved)
                take(c, generation: generation)
                return true
            }
        }
        return false
    }

    /// The messages as they stood when opened (unread as it was then).
    private var asOpened: [Message] {
        guard let messages = conversation?.messages else { return [] }
        guard let unread = unreadAtOpen else { return messages }
        return messages.map { var m = $0; m.unread = unread.contains(m.id); return m }
    }

    public var openMessages: Set<MessageID> { ConversationRules.openMessages(asOpened, unfolded: unfolded) }

    public var firstNewIndex: Int? { ConversationRules.firstNewIndex(asOpened) }

    /// Where "New" goes in that order.
    public func firstNewIndex(newestFirst: Bool) -> Int? { ConversationRules.firstNewIndex(asOpened, newestFirst: newestFirst) }

    /// Where it opens in that order (nil: at the top).
    public func scrollAnchor(newestFirst: Bool) -> MessageID? { ConversationRules.scrollAnchor(asOpened, newestFirst: newestFirst) }

    /// Whether a message shows its formatted HTML (it has some, and plain text wasn't asked for).
    public func showsFormatted(_ message: Message) -> Bool {
        message.html != nil && !plainShown.contains(message.id)
    }

    /// "Show plain text" / "Show formatted message".
    public func togglePlain(_ message: MessageID) {
        if plainShown.contains(message) { plainShown.remove(message) } else { plainShown.insert(message) }
    }

    /// "Images hidden · Show": this message's remote images, https only.
    public func showImages(_ message: MessageID) {
        imagesShown.insert(message)
    }

    public func imagesShown(for message: Message) -> Bool {
        imagesShown.contains(message.id) || message.html?.imagesAllowed == true
    }

    /// A formatted message's cleaned document (nil when it has no HTML).
    /// A long message's comes a moment later (made away from the main actor): nil until then,
    /// while `isPreparing` says so.
    public func prepared(_ message: Message, dark: Bool) -> ReaderHTML.Prepared? {
        guard let html = message.html else { return nil }
        _ = preparedVersion
        let images = imagesShown(for: message)
        let key = preparedKey(message, html: html, images: images, dark: dark)
        if let done = preparedHTML[key] { return done }
        guard html.source.utf8.count >= Self.backgroundPrepareBytes else {
            let made = ReaderHTML.prepare(html, showImages: images, dark: dark)
            keep(made, for: key)
            return made
        }
        if !preparing.contains(key) {
            preparing.insert(key)
            Task { [weak self] in
                let made = await Self.prepareAway(html, showImages: images, dark: dark)
                guard let self else { return }
                self.preparing.remove(key)
                self.keep(made, for: key)
                self.preparedVersion += 1
            }
        }
        return nil
    }

    /// Whether a long message's document is still being made.
    public func isPreparing(_ message: Message, dark: Bool) -> Bool {
        guard let html = message.html else { return false }
        _ = preparedVersion
        return preparing.contains(preparedKey(message, html: html, images: imagesShown(for: message), dark: dark))
    }

    private func preparedKey(_ message: Message, html: MessageHTML, images: Bool, dark: Bool) -> String {
        "\(message.id.rawValue)|\(html.source.utf8.count)|\(images)|\(dark)"
    }

    private func keep(_ made: ReaderHTML.Prepared, for key: String) {
        if preparedHTML.count > 64 { preparedHTML.removeAll() }
        preparedHTML[key] = made
    }

    /// Off the main actor (a nonisolated async function runs on the shared pool).
    nonisolated private static func prepareAway(_ html: MessageHTML, showImages: Bool, dark: Bool) async -> ReaderHTML.Prepared {
        ReaderHTML.prepare(html, showImages: showImages, dark: dark)
    }

    func knownHeight(_ message: MessageID, images: Bool) -> Double? {
        htmlHeights["\(message.rawValue)|\(images)"]
    }

    func remember(height: Double?, of message: MessageID, images: Bool) {
        htmlHeights["\(message.rawValue)|\(images)"] = height
    }

    /// A link tapped in a formatted message. Web links wait for the person to confirm where they
    /// really go; a mail link starts a new message here; anything else is never opened.
    public func linkTapped(_ url: URL, in message: Message) async {
        let words = message.html.flatMap { MailLink.words(for: url, in: $0.source) }
        let check = MailLink(url: url, words: words)
        switch check.opens {
        case .browser: pendingLink = check
        case .composer: await parent?.newMessage(mailto: url)
        case .never: break
        }
    }

    /// A link card tapped: true when it may open now; otherwise the person is asked first.
    public func cardTapped(_ url: URL) -> Bool {
        if LinkPreviews.opensDirectly(url) { return true }
        let check = MailLink(url: url)
        if check.opens == .browser { pendingLink = check }
        return false
    }

    /// A link in a message's words tapped. One that shows its address goes as a card's does;
    /// one whose words hide where it goes ("Sign in") asks first, as links in formatted mail do.
    /// True when it may open now.
    public func wordsTapped(_ url: URL, words: String?) -> Bool {
        guard let words, !words.isEmpty else { return cardTapped(url) }
        let check = MailLink(url: url, words: words)
        if check.opens == .browser { pendingLink = check }
        return false
    }

    func handOffLink(_ request: LinkHandoffRequest, using send: @MainActor (LinkHandoffRequest) async -> String?) async {
        guard LinkPreviews.opensDirectly(request.url) else { return }
        let failure = await send(request)
        parent?.notices.post(Notice(failure ?? "Sent to your Mac"))
    }

    public func toggle(_ message: MessageID) {
        if unfolded.contains(message) { unfolded.remove(message) } else { unfolded.insert(message) }
    }

    /// Try again on a message that couldn't load: quiet bars, then its text or why not.
    public func retry(_ message: MessageID) async {
        setBody(message, .loading(expectedLines: nil))
        do {
            let body = try await service.reloadBody(message, in: id)
            setBody(message, body)
        } catch {
            setBody(message, .failed(reason: InboxModel.sentence(error)))
        }
    }

    private func setBody(_ message: MessageID, _ body: MessageBody) {
        guard var c = conversation, let i = c.messages.firstIndex(where: { $0.id == message }) else { return }
        c.messages[i].body = body
        conversation = c
    }

    public var readOnly: Bool { conversation?.readOnly ?? true }

    public func markDone() async {
        guard let c = conversation else { return }
        await parent?.archive(c.id, subject: c.subject)
    }

    public func delete() async {
        guard let c = conversation else { return }
        await parent?.trash(c.id, subject: c.subject)
    }

    public func toggleStar() async {
        guard var c = conversation, !c.readOnly else { return }
        let before = c.starred
        c.starred.toggle()
        conversation = c
        let ok = await parent?.setStarred(c.id, starred: c.starred) ?? true
        if !ok, var current = conversation, current.id == c.id {
            current.starred = before
            conversation = current
        }
    }

    /// Mark as unread and go back to the list, as mail apps do.
    public func markUnread() async {
        guard let c = conversation, !c.readOnly else { return }
        await parent?.setRead(c.id, read: false)
        parent?.closeConversation()
    }

    /// The conversation as a row, for actions taken from inside it.
    var asRow: ListRow? {
        guard let c = conversation else { return nil }
        return ListRow(id: c.id, accountID: c.accountID, accountLetter: c.accountLetter, senders: "", messageCount: c.messages.count,
                       subject: c.subject, preview: "", date: c.messages.last?.date ?? .distantPast,
                       unread: c.messages.contains(where: \.unread), starred: c.starred, readOnly: c.readOnly,
                       labelIDs: c.labelIDs)
    }

    /// A label shown on or off at once, before the Mac's answer (InboxModel.toggleLabel).
    func showLabel(_ label: LabelID, applied: Bool) {
        guard var c = conversation else { return }
        if applied { c.labelIDs.insert(label) } else { c.labelIDs.remove(label) }
        conversation = c
    }
}
