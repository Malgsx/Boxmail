import SwiftUI

/// A conversation over the list: folded earlier messages one line each, space between and no
/// rules, the quiet "New", the open message, Reply under the thumb.
struct ConversationScreen: View {
    let model: ConversationModel
    let inbox: InboxModel
    var onHandOffLink: (@MainActor (LinkHandoffRequest) async -> String?)? = nil
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    /// "Most recent message on top" (Settings).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MessageOrder.key) private var newestFirst = MessageOrder.defaultValue
    @AppStorage(ThreadStyle.key) private var asThread = ThreadStyle.defaultValue
    /// Messages expanded in place ("Show full message") while staying in chat-bubble format.
    @State private var inFull: Set<MessageID> = []
    /// Messages explicitly opened in original HTML formatting from the context menu.
    @State private var inOriginalHTML: Set<MessageID> = []

    var body: some View {
        VStack(spacing: 0) {
            band
            switch model.state {
            case .loading:
                // Until the headers arrive the reader shows nothing in their place.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let why):
                EmptyLine(text: why, action: (Words.tryAgain, { Task { await model.load() } }))
            case .loaded:
                if let c = model.conversation {
                    if asThread { thread(c) } else { messages(c) }
                }
            }
        }
        .background(palette.page)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                NoticeHost(center: inbox.notices)
                if let c = model.conversation {
                    switch ConversationReplyBar.kind(asThread: asThread, canSend: inbox.canSend(from: c.accountID)) {
                    case .thread:
                        ThreadReplyBar(placeholder: Words.replyTo(c.replyTarget?.displayName ?? ""),
                                       send: { await inbox.quickReply(to: c.id, text: $0) })
                    case .bar:
                        replyBar(c)
                    case .none:
                        EmptyView()
                    }
                }
            }
        }
        .accessibilityAction(.escape) { inbox.closeConversation() }
        // Receipts refresh every 5 seconds while this is on screen and the app is in front; they
        // pause under the drawer or the composer and in the background, and look again at once
        // when it's back.
        .task(id: ReceiptFollowing(conversation: model.id, on: receiptsShowing)) {
            if receiptsShowing { await model.followReceipts() }
        }
        .animation(Motion.fade(reduceMotion), value: model.receipts)
        // A link in a formatted message opens only once the person has seen where it goes.
        .alert(Words.openLinkTitle, isPresented: Binding(get: { model.pendingLink != nil }, set: { if !$0 { model.pendingLink = nil } }),
               presenting: model.pendingLink) { link in
            Button(Words.openLink) {
                model.pendingLink = nil
                openURL(link.url)
            }
            Button(Words.cancel, role: .cancel) { model.pendingLink = nil }
        } message: { link in
            Text(Words.linkGoesTo(link))
        }
    }

    private var band: some View {
        HStack(spacing: 0) {
            BandButton(glyph: .back, label: "Back") { inbox.closeConversation() }
            Text(inbox.placeName)
                .inboxFont(.bandTitle, weight: 600)
                .lineLimit(1)
                .padding(.leading, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            // Refused actions aren't offered on a read-only account; writing is the account's
            // own right (it may send without its mail being changeable here).
            if let c = model.conversation, !c.readOnly || inbox.canSend(from: c.accountID) {
                if !c.readOnly {
                    BandButton(glyph: .archive, label: Words.markDone) { Task { await model.markDone() } }
                    BandButton(glyph: .trash, label: Words.delete) { Task { await model.delete() } }
                }
                Menu {
                    if inbox.canSend(from: c.accountID) {
                        Button { Task { await inbox.reply(to: c.id) } } label: { Label(Words.reply, systemImage: Glyph.reply.rawValue) }
                        Button { Task { await inbox.replyAll(to: c.id) } } label: { Label(Words.replyAll, systemImage: Glyph.replyAll.rawValue) }
                        Button { Task { await inbox.forward(c.id) } } label: { Label(Words.forward, systemImage: Glyph.forward.rawValue) }
                    }
                    if !c.readOnly {
                        Divider()
                        Button { Task { await model.toggleStar() } } label: { Label(c.starred ? Words.unstar : Words.star, systemImage: Glyph.star.rawValue) }
                        Button { Task { await model.markUnread() } } label: { Label(Words.markUnread, systemImage: Glyph.allMail.rawValue) }
                        let targets = inbox.moveTargets(for: c.accountID)
                        if !targets.isEmpty {
                            Menu {
                                ForEach(targets) { label in
                                    Button(label.name) { Task { await inbox.move(c.id, to: label, subject: c.subject) } }
                                }
                            } label: {
                                Label(Words.moveTo, systemImage: "folder")
                            }
                        }
                        let labels = inbox.labelTargets(for: c.accountID)
                        if !labels.isEmpty {
                            LabelsMenu(labels: labels, applied: c.labelIDs) { label, applied in
                                Task { await inbox.toggleLabel(c.id, label: label, currentlyApplied: applied) }
                            }
                        }
                        let spam = inbox.place != .spam
                        SpamButton(spam: spam) { Task { await inbox.setSpam(c.id, spam: spam, subject: c.subject) } }
                    }
                    ConversationMenuExtras(conversation: c)
                } label: {
                    GlyphView(glyph: .more).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 48)
    }

    /// The conversation as a thread: oldest at the top, open at the newest, every message a
    /// bubble (a long one its start, one still coming its bars). Only a message the person asked
    /// for in full ("···", "Show full message") shows whole on a card, with "Show less" under it.
    private func thread(_ c: Conversation) -> some View {
        let places = ThreadStyle.places(c.messages)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(c.subject)
                        .inboxFont(.subject, weight: 650)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    meta(c)
                        .padding(.top, 2)
                    ForEach(Array(c.messages.enumerated()), id: \.element.id) { index, message in
                        let originalHTML = inOriginalHTML.contains(message.id)
                        VStack(alignment: .leading, spacing: 0) {
                            if originalHTML {
                                OpenMessageView(message: message, model: model, clock: inbox.clock,
                                                canFold: true,
                                                fold: { fold(message.id) },
                                                retry: { Task { await model.retry(message.id) } })
                                    .padding(14)
                                    .background(palette.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                                Button { fold(message.id) } label: {
                                    Label(ThreadStyle.showLess, systemImage: "chevron.up")
                                        .inboxFont(.meta, weight: 500)
                                        .foregroundStyle(palette.faint)
                                        .padding(.horizontal, 12)
                                        .frame(minHeight: 28)
                                        .background(palette.fill, in: Capsule())
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("bubble-show-less")
                            } else {
                                ThreadBubble(message: message, clock: inbox.clock,
                                             showsName: places[index].showsName,
                                             showsTime: places[index].endsGroup,
                                             expanded: inFull.contains(message.id),
                                             showFull: { withAnimation(Motion.rows(reduceMotion)) { _ = inFull.insert(message.id) } },
                                             showLess: { fold(message.id) },
                                             showOriginalHTML: message.html != nil ? { withAnimation(Motion.rows(reduceMotion)) { _ = inOriginalHTML.insert(message.id) } } : nil,
                                             openLink: { url, words in
                                                 switch url.scheme?.lowercased() {
                                                 case "mailto": Task { await inbox.newMessage(mailto: url) }
                                                 case "tel": openURL(url)
                                                 default: if model.wordsTapped(url, words: words) { openURL(url) }
                                                 }
                                             },
                                             subject: c.subject,
                                             onHandOffLink: onHandOffLink.map { send in
                                                 let action: @MainActor (LinkHandoffRequest) async -> Void = { request in
                                                     await model.handOffLink(request, using: send)
                                                 }
                                                 return action
                                             },
                                             retry: { Task { await model.retry(message.id) } })
                            }
                            receiptLine(message, trailing: !originalHTML)
                        }
                        // Bubbles of one group sit close; a new sender (or a pause) gets room.
                        .padding(.top, index == 0 ? 20 : (places[index].startsGroup ? 14 : 3))
                        .id(message.id)
                        // A message that arrives while the thread is open rises into place.
                        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                    // Replies sent from here that the thread doesn't have yet: at once, marked as going.
                    ForEach(model.outgoing) { o in
                        VStack(alignment: .trailing, spacing: 0) {
                            ThreadBubble(message: o.message, clock: inbox.clock, showsName: false, showFull: {})
                                .opacity(o.state == .sending ? 0.75 : 1)
                            Text(o.state == .sending ? Words.sending : Words.sent)
                                .inboxFont(.meta)
                                .foregroundStyle(palette.faint)
                                .padding(.horizontal, 12)
                                .accessibilityIdentifier("outgoing-state")
                        }
                        .padding(.top, 10)
                        .id(o.id)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("outgoing-bubble")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 26).id("thread-end")
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            // What scrolls under the band fades out rather than being cut through its letters.
            .overlay(alignment: .top) {
                LinearGradient(colors: [palette.page, palette.page.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .scrollDismissesKeyboard(.interactively)
            .animation(Motion.rows(reduceMotion), value: c.messages.map(\.id))
            .animation(Motion.rows(reduceMotion), value: model.outgoing)
            .animation(Motion.fade(reduceMotion), value: c.messages.last?.body)
            .onChange(of: model.outgoing.count) { _, _ in
                withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("thread-end", anchor: .bottom) }
            }
            .onAppear {
                // One message opens at its subject; a longer thread at its newest message, from
                // that message's start when it's taller than the screen.
                guard c.messages.count > 1 || !model.outgoing.isEmpty, let last = c.messages.last else { return }
                if model.outgoing.isEmpty { proxy.scrollTo(last.id, anchor: .top) } else { proxy.scrollTo("thread-end", anchor: .bottom) }
            }
            .onChange(of: c.messages.count) { _, _ in
                // The thread follows the new message down, at the pace it comes in.
                withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("thread-end", anchor: .bottom) }
            }
            .onChange(of: c.messages.last?.body) { old, _ in
                // The newest message's words arrived in its bubble: the thread stays at its end.
                guard case .loading = old, c.messages.count > 1 else { return }
                withAnimation(Motion.place(reduceMotion)) { proxy.scrollTo("thread-end", anchor: .bottom) }
            }
        }
    }

    private func fold(_ message: MessageID) {
        withAnimation(Motion.rows(reduceMotion)) {
            _ = inFull.remove(message)
            _ = inOriginalHTML.remove(message)
        }
    }

    private func messages(_ c: Conversation) -> some View {
        let open = model.openMessages
        let firstNew = model.firstNewIndex(newestFirst: newestFirst)
        let shown = ConversationRules.displayed(c.messages, newestFirst: newestFirst)
        return ScrollViewReader { proxy in
            ScrollView {
                // Lazy: a long thread's formatted messages make their web views only as they come near.
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(c.subject)
                        .inboxFont(.subject, weight: 650)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    meta(c)
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, message in
                        let isOpen = open.contains(message.id)
                        let afterNew = index == firstNew
                        if afterNew {
                            Text("New")
                                .inboxFont(.meta)
                                .foregroundStyle(palette.faint)
                                .padding(.top, 20)
                                .accessibilityLabel("New messages")
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            if isOpen {
                                OpenMessageView(message: message, model: model, clock: inbox.clock,
                                                canFold: model.unfolded.contains(message.id),
                                                fold: { model.toggle(message.id) },
                                                retry: { Task { await model.retry(message.id) } })
                                    .padding(.top, afterNew ? 6 : 14)
                            } else {
                                FoldLine(message: message, date: inbox.clock.listDate(message.date)) { model.toggle(message.id) }
                                    .padding(.top, index == 0 ? 18 : 0)
                            }
                            receiptLine(message, trailing: false)
                                .padding(.leading, -12)
                        }
                        .id(message.id)
                    }
                    Color.clear.frame(height: 24)
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onAppear {
                // Newest on top opens at the top; oldest first may open on the one to read.
                if let anchor = model.scrollAnchor(newestFirst: newestFirst) { proxy.scrollTo(anchor, anchor: .top) }
            }
        }
    }

    /// The conversation is what the person is looking at.
    private var receiptsShowing: Bool {
        scenePhase == .active && !inbox.drawerOpen && inbox.compose == nil
    }

    /// Whether the person's sent message was opened, when the Mac tracks it (nothing otherwise).
    @ViewBuilder private func receiptLine(_ message: Message, trailing: Bool) -> some View {
        if message.isMe, let receipt = model.receipts[message.id],
           let info = ReceiptWords.line(receipt, clock: inbox.clock, recipients: message.recipients) {
            ReceiptLine(info: info, receipt: receipt, clock: inbox.clock, recipients: message.recipients)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
                .padding(.top, trailing ? -6 : 2)
                .transition(.opacity)
        }
    }

    /// .meta: the account's chip, its name, "Read-only" where it is, how many messages.
    private func meta(_ c: Conversation) -> some View {
        HStack(spacing: 7) {
            AccountChip(letter: c.accountLetter, account: c.accountID)
            Text(([c.accountName] + (c.readOnly ? [Words.readOnly] : []) + [Words.messages(c.messages.count)]).joined(separator: " · "))
                .inboxFont(.small)
                .foregroundStyle(palette.muted)
        }
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    /// .replybar: the field "Reply to Sasha" and Forward, on the page with a hairline over it.
    private func replyBar(_ c: Conversation) -> some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 4) {
                Button {
                    Task { await inbox.reply(to: c.id) }
                } label: {
                    HStack(spacing: 9) {
                        GlyphView(glyph: .reply)
                        Text(Words.replyTo(c.replyTarget?.displayName ?? ""))
                            .inboxFont(.row)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 13)
                    .frame(minHeight: 44)
                    .background(palette.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Words.replyTo(c.replyTarget?.displayName ?? ""))
                BandButton(glyph: .forward, label: Words.forward) { Task { await inbox.forward(c.id) } }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .background(palette.page)
    }
}

/// Which reply control sits at the bottom of a conversation: the thread's field, the page's
/// Reply/Forward bar, or neither when the account can't send.
enum ConversationReplyBar: Equatable {
    case none
    case thread
    case bar

    static func kind(asThread: Bool, canSend: Bool) -> Self {
        guard canSend else { return .none }
        return asThread ? .thread : .bar
    }
}

/// .fold: one line, the sender at 500, the start a tone back, the date. 44 tall to be a target.
struct FoldLine: View {
    let message: Message
    let date: String
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message.displayName)
                    .inboxFont(.fold, weight: message.unread ? 650 : 500)
                    .foregroundStyle(palette.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .layoutPriority(1)
                Text(message.preview)
                    .inboxFont(.fold)
                    .foregroundStyle(palette.faint)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(date)
                    .inboxFont(.meta, tabular: true)
                    .foregroundStyle(palette.faint)
                    .fixedSize()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(message.displayName), \(date)\(message.unread ? ", unread" : "")")
        .accessibilityHint(message.preview)
        .accessibilityAddTraits(.isButton)
    }
}

/// .msg: the byline (name at 600, address and time faint), "to me", the body at 16/24, files.
struct OpenMessageView: View {
    let message: Message
    let model: ConversationModel
    let clock: MailClock
    let canFold: Bool
    let fold: () -> Void
    let retry: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    /// Its formatted HTML, when it has some and the person hasn't asked for plain text.
    private var formatted: ReaderHTML.Prepared? {
        model.showsFormatted(message) ? model.prepared(message, dark: scheme == .dark) : nil
    }

    var body: some View {
        let formatted = formatted
        VStack(alignment: .leading, spacing: 0) {
            if message.html != nil {
                HStack(alignment: .top, spacing: 0) {
                    byline
                    actions
                }
            } else {
                byline
            }
            if let formatted, formatted.hasHiddenContent, !model.imagesShown(for: message) {
                ImagesLine(count: formatted.hiddenImages) { model.showImages(message.id) }
            }
            if let formatted {
                FormattedBody(message: message, prepared: formatted, model: model)
                    .padding(.top, 16)
            } else if model.showsFormatted(message), model.isPreparing(message, dark: scheme == .dark) {
                // A long message being cleaned: a moment's space, not its plain text first.
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .padding(.top, 16)
            } else {
                bodyView
            }
            ForEach(message.attachments) { file in
                AttachmentRow(file: file).padding(.top, 20)
            }
        }
    }

    /// The message's own menu: plain text or formatted, and its images.
    private var actions: some View {
        Menu {
            Button {
                model.togglePlain(message.id)
            } label: {
                Label(model.showsFormatted(message) ? Words.showPlain : Words.showFormatted,
                      systemImage: model.showsFormatted(message) ? "text.alignleft" : "doc.richtext")
            }
            if model.showsFormatted(message), !model.imagesShown(for: message),
               model.prepared(message, dark: scheme == .dark)?.hasHiddenContent == true {
                Button {
                    model.showImages(message.id)
                } label: {
                    Label(Words.showImages, systemImage: Glyph.photo.rawValue)
                }
            }
        } label: {
            GlyphView(glyph: .more, size: 17)
                .foregroundStyle(palette.faint)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(Words.messageActions)
        .padding(.top, -12)
        .padding(.trailing, -12)
    }

    private var byline: some View {
        Button(action: fold) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(message.displayName)
                        .inboxFont(.row, weight: 600)
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(message.fromAddress)
                        .inboxFont(.small)
                        .foregroundStyle(palette.faint)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(clock.listDate(message.date))
                        .inboxFont(.meta, tabular: true)
                        .foregroundStyle(palette.faint)
                        .fixedSize()
                }
                Text(message.toLine)
                    .inboxFont(.small)
                    .foregroundStyle(palette.faint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canFold)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(message.displayName), \(message.fromAddress), \(clock.fullDate(message.date)), \(message.toLine)")
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var bodyView: some View {
        switch message.body {
        case .text(let text):
            // The whole message, its links as their words (never a raw "[words](address)").
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(paragraphs(ThreadStyle.full(text)).enumerated()), id: \.offset) { _, p in
                    Text(ThreadStyle.display(p))
                        .inboxFont(.body)
                        .foregroundStyle(palette.ink)
                        .tint(palette.accent)
                        .environment(\.openURL, OpenURLAction { url in
                            switch url.scheme?.lowercased() {
                            case "mailto":
                                Task { await model.parent?.newMessage(mailto: url) }
                                return .handled
                            case "http", "https":
                                return model.wordsTapped(url, words: ThreadStyle.words(for: url, in: p)) ? .systemAction : .handled
                            default:
                                return .systemAction
                            }
                        })
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 16)
        case .loading(let expected):
            LoadingBars(count: ConversationRules.loadingBars(expected))
                .padding(.top, 16)
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 10) {
                Text("\(Words.couldntLoadMessage) \(reason)")
                    .inboxFont(.body)
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(Words.tryAgain, action: retry)
                    .buttonStyle(ChipButtonStyle())
            }
            .padding(.top, 16)
        }
    }

    private func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

/// Quiet bars at the body's line height while a message's text comes. They don't shimmer.
struct LoadingBars: View {
    let count: Int
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var bar: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: bar / 2, style: .continuous)
                        .fill(palette.fill)
                        .frame(width: geo.size.width * (i == count - 1 ? 0.55 : (i % 2 == 0 ? 1 : 0.92)), height: bar)
                        .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: line)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading message")
    }
}

/// .file: a hairline box, radius 10, the file's glyph, name and size.
struct AttachmentRow: View {
    let file: Attachment
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            GlyphView(glyph: .file)
            VStack(alignment: .leading, spacing: 0) {
                Text(file.name).inboxFont(.row).foregroundStyle(palette.ink).lineLimit(2)
                Text(Self.size(file.byteCount)).inboxFont(.meta).foregroundStyle(palette.faint)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(file.name), \(Self.size(file.byteCount))")
    }

    /// "240 KB" (binary steps, as the mockup counts 240 × 1024 bytes).
    static func size(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.isAdaptive = true
        return f.string(fromByteCount: Int64(bytes))
    }
}

/// What the receipts' polling follows: a new conversation, or it coming into or out of view,
/// starts it again (or stops it).
private struct ReceiptFollowing: Equatable {
    let conversation: ConversationID
    let on: Bool
}
