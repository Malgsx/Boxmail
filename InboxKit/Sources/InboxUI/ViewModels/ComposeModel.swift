import Foundation
import Observation

/// Which field of the composer has the keyboard.
public enum ComposeFocus: Hashable, Sendable {
    case to, body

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
    @ObservationIgnored let service: any MailService
    @ObservationIgnored weak var parent: InboxModel?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored let saveDelay: Duration
    @ObservationIgnored private(set) var hasSaved: Bool

    init(draft: Draft, service: any MailService, parent: InboxModel?, saved: Bool = false, saveDelay: Duration = .milliseconds(900)) {
        self.draft = draft
        self.service = service
        self.parent = parent
        self.saveState = saved ? .saved : .unsaved
        self.hasSaved = saved
        self.saveDelay = saveDelay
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
        }
    }

    public var ccText: String {
        get { ccTyped }
        set { ccTyped = newValue; scheduleCommit() }
    }

    public var bccText: String {
        get { bccTyped }
        set { bccTyped = newValue; scheduleCommit() }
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

    static func addresses(_ typed: String) -> [String] {
        typed.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func showTyped() {
        toTyped = draft.to.joined(separator: ", ")
        ccTyped = draft.cc.joined(separator: ", ")
        bccTyped = draft.bcc.joined(separator: ", ")
        hasRecipient = !draft.to.isEmpty
        if !draft.cc.isEmpty || !draft.bcc.isEmpty { showsCopies = true }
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
