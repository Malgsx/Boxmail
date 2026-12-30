import Foundation
import Observation

/// Which recipient field of the composer is being edited.
public enum RecipientField: Hashable, Sendable, CaseIterable {
    case to, cc, bcc

    public var focus: ComposeFocus {
        switch self {
        case .to: .to
        case .cc: .cc
        case .bcc: .bcc
        }
    }
}

/// Which field of the composer has the keyboard.
public enum ComposeFocus: Hashable, Sendable {
    case to, cc, bcc, subject, body

    public var recipientField: RecipientField? {
        switch self {
        case .to: .to
        case .cc: .cc
        case .bcc: .bcc
        case .subject, .body: nil
        }
    }

    public static func initial(for draft: Draft) -> ComposeFocus? {
        if draft.isForward { return draft.to.isEmpty ? .to : .body }
        if draft.replyTo != nil || draft.quoted != nil { return .body }
        return nil
    }
}

/// The reply sheet: a draft kept as the person types ("Draft saved"), and Send.
@MainActor @Observable
public final class ComposeModel: Identifiable {
    public enum SaveState: Sendable, Hashable { case unsaved, saving, saved }

    public nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
    public private(set) var draft: Draft
    public private(set) var saveState: SaveState
    public private(set) var error: String?
    public private(set) var sending = false
    /// The quoted original shows under what's written (Apple Mail's way); "···" folds it.
    public var showsQuoted = true
    /// The Mac can ask the recipient's mail app for a read receipt: the option shows.
    public private(set) var canAskReceipt = false
    /// Rich signature (logo / hyperlinks) for this draft's sending account, shown visually below
    /// the typed text while keeping `draft.body` plain text in sync for Crypt's send-time swap.
    public var richSignature: RichSignature?
    @ObservationIgnored let service: any MailService
    @ObservationIgnored weak var parent: InboxModel?
    public static let maxSuggestions = 5
    /// Suggested recipients for `suggestionField`, ranked as the service returned them.
    public private(set) var suggestions: [PersonSuggestion] = []
    /// Which recipient field `suggestions` belong to.
    public private(set) var suggestionField: RecipientField?
    @ObservationIgnored private var activeRecipientField: RecipientField?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var suggestionGeneration: UInt64 = 0
    @ObservationIgnored let suggestionDelay: Duration
    @ObservationIgnored private let suggestionSleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored let saveDelay: Duration
    @ObservationIgnored private(set) var hasSaved: Bool

    init(
        draft: Draft,
        service: any MailService,
        parent: InboxModel?,
        saved: Bool = false,
        saveDelay: Duration = .milliseconds(900),
        suggestionDelay: Duration = .milliseconds(150),
        suggestionSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.draft = draft
        self.service = service
        self.parent = parent
        self.saveState = saved ? .saved : .unsaved
        self.hasSaved = saved
        self.saveDelay = saveDelay
        self.suggestionDelay = suggestionDelay
        self.suggestionSleep = suggestionSleep
        self.richSignature = Signature.rich(for: draft.accountID)
        showTyped()
    }

    /// "To" as typed: names or addresses, separated by commas.
    ///
    /// The field keeps exactly what was typed (a comma or space just typed stays, and the cursor
    /// with it); the addresses are read out of it. Writing the tidied list back on every key
    /// fought the keyboard.
    ///
    /// A key typed changes only the field's own text. The draft takes the addresses a moment
    /// after the typing pauses (`commitTyped`), and before anything reads it (save, send, put
    /// away): changing the draft on every key redrew the whole sheet under the keyboard.
    public var toText: String {
        get { toTyped }
        set {
            toTyped = newValue
            let has = !Self.addresses(newValue).isEmpty
            if has != hasRecipient { hasRecipient = has }
            scheduleCommit()
            scheduleSuggestions(for: .to)
        }
    }

    public var ccText: String {
        get { ccTyped }
        set {
            ccTyped = newValue
            scheduleCommit()
            scheduleSuggestions(for: .cc)
        }
    }

    public var bccText: String {
        get { bccTyped }
        set {
            bccTyped = newValue
            scheduleCommit()
            scheduleSuggestions(for: .bcc)
        }
    }

    /// Suggestions currently shown under `field`.
    public func suggestions(for field: RecipientField) -> [PersonSuggestion] {
        suggestionField == field ? suggestions : []
    }

    /// Clears suggestions when focus leaves the recipient field being edited.
    public func focusChanged(to focus: ComposeFocus?) {
        let field = focus?.recipientField
        activeRecipientField = field
        if field == nil || field != suggestionField {
            clearSuggestions()
        }
    }

    /// Cancels any pending lookup and hides suggestions.
    public func clearSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionGeneration &+= 1
        if !suggestions.isEmpty { suggestions = [] }
        if suggestionField != nil { suggestionField = nil }
    }

    /// Replaces the token currently being typed in `field` with the chosen person's address,
    /// keeping earlier recipients and clearing suggestions.
    public func chooseSuggestion(_ suggestion: PersonSuggestion, in field: RecipientField? = nil) {
        let target = field ?? suggestionField ?? activeRecipientField ?? .to
        let updated = Self.replacingCurrentToken(in: recipientText(for: target), with: suggestion.address)
        switch target {
        case .to:
            toTyped = updated
            let has = !Self.addresses(updated).isEmpty
            if has != hasRecipient { hasRecipient = has }
        case .cc:
            ccTyped = updated
        case .bcc:
            bccTyped = updated
        }
        clearSuggestions()
        commitTyped()
    }

    private func recipientText(for field: RecipientField) -> String {
        switch field {
        case .to: toTyped
        case .cc: ccTyped
        case .bcc: bccTyped
        }
    }

    private func scheduleSuggestions(for field: RecipientField) {
        activeRecipientField = field
        let token = Self.currentToken(in: recipientText(for: field))
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionGeneration &+= 1
        let generation = suggestionGeneration

        guard !token.isEmpty else {
            if !suggestions.isEmpty { suggestions = [] }
            if suggestionField != nil { suggestionField = nil }
            return
        }

        let loweredToken = Self.emailAddress(of: token).lowercased()
        if suggestionField == field,
           suggestions.contains(where: { $0.address.lowercased() == loweredToken }) {
            suggestions = []
            suggestionField = nil
            return
        }

        if suggestionField != field {
            if !suggestions.isEmpty { suggestions = [] }
            suggestionField = nil
        }

        let delay = suggestionDelay
        let sleep = suggestionSleep
        let excludedCount = excludedAddresses(editing: field).count
        let requestLimit = min(Self.maxSuggestions + excludedCount, 32)

        suggestionTask = Task { [weak self] in
            if delay > .zero {
                do {
                    try await sleep(delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self, self.suggestionGeneration == generation else { return }
            let hits: [PersonSuggestion]
            do {
                hits = try await self.service.people(matching: token, account: nil, limit: requestLimit)
            } catch {
                // A failed lookup shows nothing (never an error).
                if self.suggestionGeneration == generation {
                    self.suggestions = []
                    self.suggestionField = nil
                }
                return
            }
            guard !Task.isCancelled, self.suggestionGeneration == generation else { return }
            let filtered = self.filterSuggestions(hits, token: token, in: field)
            self.suggestions = filtered
            self.suggestionField = filtered.isEmpty ? nil : field
        }
    }

    private func filterSuggestions(_ hits: [PersonSuggestion], token: String, in field: RecipientField) -> [PersonSuggestion] {
        let loweredToken = Self.emailAddress(of: token).lowercased()
        if hits.contains(where: { $0.address.lowercased() == loweredToken }) {
            return []
        }
        let excluded = excludedAddresses(editing: field)
        var seen = Set<String>()
        var out: [PersonSuggestion] = []
        out.reserveCapacity(Self.maxSuggestions)
        for hit in hits {
            let addr = hit.address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !addr.isEmpty else { continue }
            let key = addr.lowercased()
            guard !excluded.contains(key), seen.insert(key).inserted else { continue }
            out.append(PersonSuggestion(name: hit.name, address: addr))
            if out.count == Self.maxSuggestions { break }
        }
        return out
    }

    private func excludedAddresses(editing field: RecipientField) -> Set<String> {
        var out = Set<String>()
        let sender = Self.emailAddress(of: draft.fromAddress).lowercased()
        if !sender.isEmpty { out.insert(sender) }
        for f in RecipientField.allCases {
            let raw = recipientText(for: f)
            let entries = (f == field) ? Self.earlierEntries(in: raw) : Self.addresses(raw)
            for entry in entries {
                let addr = Self.emailAddress(of: entry).lowercased()
                if !addr.isEmpty { out.insert(addr) }
            }
        }
        return out
    }

    /// Whether To names anyone, as typed (Send follows it at once).
    public private(set) var hasRecipient = false
    @ObservationIgnored private var commitTask: Task<Void, Never>?

    private func scheduleCommit() {
        commitTask?.cancel()
        commitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.commitTyped()
        }
    }

    /// The draft takes what the address fields say now.
    public func commitTyped() {
        commitTask?.cancel()
        let (to, cc, bcc) = (Self.addresses(toTyped), Self.addresses(ccTyped), Self.addresses(bccTyped))
        guard to != draft.to || cc != draft.cc || bcc != draft.bcc else { return }
        edit { $0.to = to; $0.cc = cc; $0.bcc = bcc }
    }

    /// Cc and Bcc show once asked for, or when the draft already has someone there (a reply all).
    public var showsCopies = false

    private var toTyped = ""
    private var ccTyped = ""
    private var bccTyped = ""

    private static func isRecipientSeparator(_ c: Character) -> Bool {
        c == "," || c == ";" || c == "\n"
    }

    static func addresses(_ typed: String) -> [String] {
        typed.split(whereSeparator: isRecipientSeparator)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func currentToken(in typed: String) -> String {
        if let sep = typed.lastIndex(where: isRecipientSeparator) {
            return String(typed[typed.index(after: sep)...]).trimmingCharacters(in: .whitespaces)
        }
        return typed.trimmingCharacters(in: .whitespaces)
    }

    static func earlierEntries(in typed: String) -> [String] {
        guard let sep = typed.lastIndex(where: isRecipientSeparator) else { return [] }
        return addresses(String(typed[..<sep]))
    }

    static func replacingCurrentToken(in typed: String, with address: String) -> String {
        if let sep = typed.lastIndex(where: isRecipientSeparator) {
            let earlier = String(typed[..<sep]).trimmingCharacters(in: .whitespaces)
            return earlier.isEmpty ? address : "\(earlier), \(address)"
        }
        return address
    }

    static func emailAddress(of entry: String) -> String {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = trimmed.lastIndex(of: "<"),
           let close = trimmed[open...].firstIndex(of: ">"),
           open < close {
            return String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private func showTyped() {
        toTyped = draft.to.joined(separator: ", ")
        ccTyped = draft.cc.joined(separator: ", ")
        bccTyped = draft.bcc.joined(separator: ", ")
        hasRecipient = !draft.to.isEmpty
        if !draft.cc.isEmpty || !draft.bcc.isEmpty { showsCopies = true }
        clearSuggestions()
    }

    /// "Ask for a read receipt".
    public var askReceipt: Bool {
        get { draft.askReceipt ?? false }
        set { edit { $0.askReceipt = newValue } }
    }

    /// Whether the Mac can ask for read receipts, and what a new message starts as. A Mac that
    /// can't (or can't be reached) leaves the option hidden and the draft without the field.
    public func loadReceiptOptions() async {
        guard let source = parent?.receiptSource, let s = try? await source.settings(), s.canAsk else { return }
        canAskReceipt = true
        // A draft that already says keeps it; a new one starts as Settings says, sent with the
        // next save (or the send).
        if draft.askReceipt == nil { draft.askReceipt = s.askByDefault }
    }

    public var subject: String {
        get { draft.subject }
        set { edit { $0.subject = newValue } }
    }

    public var body: String {
        get { draft.body }
        set { edit { $0.body = newValue } }
    }

    /// Rich signature rendered visually under the editor when this draft ends with its plain text.
    public var visualSignature: RichSignature? {
        guard let sig = richSignature, !sig.isEmpty,
              sig.image != nil || !sig.links.isEmpty || sig.text.contains("](")
        else { return nil }
        let plain = SignatureBuilder.plainText(for: sig)
        guard !plain.isEmpty, draft.body.hasSuffix(plain) else { return nil }
        return sig
    }

    /// Message words above the visual rich signature (keeps `draft.body` ending with the exact
    /// plain-text signature Crypt expects to swap for HTML at send time).
    public var editableBody: String {
        get {
            guard let sig = visualSignature else { return draft.body }
            let plain = SignatureBuilder.plainText(for: sig)
            var kept = String(draft.body.dropLast(plain.count))
            if kept.hasSuffix("\n\n") { kept.removeLast(2) }
            else if kept.hasSuffix("\n") { kept.removeLast() }
            return kept
        }
        set {
            guard let sig = visualSignature else {
                body = newValue
                return
            }
            let plain = SignatureBuilder.plainText(for: sig)
            body = newValue.isEmpty ? "\n\n" + plain : newValue + "\n\n" + plain
        }
    }

    /// Removes the rich signature from this draft alone (does not change the saved setting).
    public func removeSignatureForThisDraft() {
        guard let sig = visualSignature else { return }
        let plain = SignatureBuilder.plainText(for: sig)
        var kept = String(draft.body.dropLast(plain.count))
        while kept.hasSuffix("\n") { kept.removeLast() }
        richSignature = nil
        body = kept
    }

    /// Refreshes the rich signature from the Mac for the current sending account.
    public func refreshRichSignature() async {
        let account = draft.accountID
        if let remote = try? await service.signature(for: account), !remote.isEmpty {
            guard draft.accountID == account else { return }
            let plain = SignatureBuilder.plainText(for: remote)
            if !plain.isEmpty, draft.body.hasSuffix(plain) {
                richSignature = remote
            }
        }
    }

    /// The quoted original under the message (editable, as upstream's composer lets it be).
    /// Emptied, there is none.
    public var quoted: String {
        get { draft.quoted ?? "" }
        set { edit { $0.quoted = newValue.isEmpty ? nil : newValue } }
    }

    /// Where the cursor starts: a reply in its message, above the quote; a forward in To until
    /// it has someone to go to; a new message nowhere until the person picks.
    public var initialFocus: ComposeFocus? { ComposeFocus.initial(for: draft) }

    public var canSend: Bool { hasRecipient && !sending }

    /// The small words beside the attach glyphs.
    public var statusLine: String? { saveState == .saved ? Words.draftSaved : nil }

    public func edit(_ change: (inout Draft) -> Void) {
        let before = draft
        change(&draft)
        guard draft != before else { return }
        error = nil
        saveState = .unsaved
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    /// Save now (the debounce calls this; so may tests).
    public func saveNow() async {
        commitTyped()
        guard !draft.isEmpty else { return }
        saveState = .saving
        let snapshot = draft
        do {
            _ = try await service.saveDraft(snapshot)
            hasSaved = true
            if draft == snapshot { saveState = .saved }
        } catch {
            saveState = .unsaved
        }
    }

    public private(set) var attaching = false

    /// Adds a file or picture: the typed text is saved first, so nothing is lost if this fails.
    public func attach(name: String, mime: String, data: Data) async {
        guard data.count <= AttachLimit.maxBytes else { error = AttachLimit.tooBig; return }
        commitTyped()
        saveTask?.cancel()
        attaching = true
        error = nil
        defer { attaching = false }
        // What is attached is what was typed when this began; text typed while it is on its way
        // keeps its own debounced save.
        let snapshot = draft
        do {
            let after = try await service.attach(to: snapshot, name: name, mime: mime, data: data)
            draft.attachments = after.attachments
            hasSaved = true
            if draft.to == snapshot.to && draft.cc == snapshot.cc && draft.bcc == snapshot.bcc && draft.subject == snapshot.subject && draft.body == snapshot.body {
                saveState = .saved
            }
        } catch let e as MailError {
            self.error = e.message
            if !draft.isEmpty { scheduleSave() }
        } catch {
            self.error = "That file couldn't be added. Try again."
            if !draft.isEmpty { scheduleSave() }
        }
    }

    public func removeAttachment(_ id: String) async {
        do {
            let after = try await service.removeAttachment(id, from: draft)
            draft.attachments = after.attachments
        } catch {
            self.error = "That file couldn't be removed. Try again."
        }
    }

    public func attachFailed(_ sentence: String) { error = sentence }

    /// The accounts this message could go from instead. A reply stays with its conversation's
    /// account, so it has none.
    public var otherSenders: [Account] {
        guard draft.replyTo == nil, let all = parent?.senders, all.count > 1 else { return [] }
        return all
    }

    public func changeSender(to account: AccountID) async {
        commitTyped()
        saveTask?.cancel()
        await parent?.changeSender(of: self, to: account)
    }

    /// The same words on another account's draft; kept as the person types from here on.
    func replaceDraft(with fresh: Draft) {
        draft = fresh
        richSignature = Signature.rich(for: fresh.accountID)
        showTyped()
        error = nil
        hasSaved = false
        saveState = .unsaved
        if !draft.isEmpty { scheduleSave() }
    }

    public func send() async {
        commitTyped()
        guard canSend else { return }
        saveTask?.cancel()
        sending = true
        await parent?.send(self)
        sending = false
    }

    func failed(_ sentence: String) {
        error = sentence
    }

    public func putAway() async {
        commitTyped()
        saveTask?.cancel()
        await parent?.putAway(self)
    }

    public func discard() async {
        commitTyped()
        saveTask?.cancel()
        await parent?.discard(self)
    }
}
