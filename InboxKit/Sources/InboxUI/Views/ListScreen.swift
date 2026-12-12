import SwiftUI

/// All inboxes (or any place): the band, the tabs, day headings and two-line rows, New message.
struct ListScreen: View {
    @Bindable var model: InboxModel
    /// The ask box's request, when the Mac can take one (nil: no ask box).
    var ask: AskModel? = nil
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AskBar.key) private var askBarOn = AskBar.defaultValue
    /// The Ask field has the keyboard up.
    @State private var askEditing = false

    /// The ask box under the rows: with New message beside it, or while selecting, under the
    /// selection's actions (a request then goes with the selected rows).
    private var showsAskDock: Bool { ask != nil && askBarOn }
    /// The floating New message button, when the dock doesn't carry it (and not while selecting).
    private var floatsNewMessage: Bool { model.selection == nil && !showsAskDock }

    var body: some View {
        VStack(spacing: 0) {
            if let selection = model.selection {
                SelectionBand(model: model, count: selection.count)
            } else {
                band
                if model.place.hasTabs && !model.displayTabs.isEmpty { tabs }
            }
            StatusLines(model: model)
            content
        }
        .background(palette.page)
        // Rows filed into a folder travel into its tab over the list.
        .overlay { MoveFlightLayer(model: model) }
        // While the Ask field is being written in, a tap or a drag anywhere above it only puts the
        // keyboard away (as iPhone does), without opening the row under the finger; the words stay.
        .overlay {
            if askEditing {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { askEditing = false }
                    .gesture(DragGesture(minimumDistance: 6).onChanged { _ in askEditing = false })
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("ask-keyboard-dismiss")
            }
        }
        .onPreferenceChange(TabFramesKey.self) { model.tabFrames = $0 }
        .onPreferenceChange(MailboxFramesKey.self) { frames in
            if let strip = frames["strip"] { model.tabStripFrame = strip }
            if let folders = frames["folders"] { model.foldersFrame = folders }
        }
        .onAppear { model.reduceMotion = reduceMotion }
        .onChange(of: reduceMotion) { _, now in model.reduceMotion = now }
        .animation(Motion.rows(reduceMotion), value: model.selection != nil)
        .overlay(alignment: .bottomTrailing) {
            if floatsNewMessage {
                NewMessageButton { Task { await model.newMessage() } }
            }
        }
        .confirmationDialog(Words.sendFrom, isPresented: $model.choosingSender, titleVisibility: .visible) {
            ForEach(model.senders) { account in
                Button(account.address.isEmpty ? account.name : "\(account.name) · \(account.address)") {
                    Task { await model.newMessage(from: account.id) }
                }
                .accessibilityIdentifier("sender-\(account.id.rawValue)")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.conversation == nil && !model.searching {
                VStack(spacing: 0) {
                    SelectionFooter(model: model)
                    if showsAskDock, let ask {
                        // While selecting: no New message, and no fade over the actions above.
                        AskDock(model: ask, editing: $askEditing, selecting: model.selection != nil,
                                newMessage: { Task { await model.newMessage() } },
                                feedback: { ask.composeFeedback() })
                            .transition(.opacity)
                    }
                }
                .animation(Motion.rows(reduceMotion), value: showsAskDock)
            }
        }
        // Following the request lives with the list, not the dock: it carries on while a
        // conversation is open over the list, and stops when the mailbox goes away.
        .task(id: ask?.followKey) { await ask?.follow() }
        // The Ask window: the history as a conversation, over the list (which it keeps as the
        // screen's context for what's sent from it).
        .sheet(isPresented: Binding(get: { ask?.showingThread ?? false },
                                    set: { if !$0 { ask?.closeThread() } })) {
            if let ask {
                AskThreadSheet(model: ask, clock: model.clock).inboxTheme()
            }
        }
        // Feedback from the button (from the Ask window, the window presents it over itself).
        .sheet(item: Binding(get: { ask?.showingThread == true ? nil : ask?.feedbackComposer },
                             set: { if $0 == nil, ask?.showingThread != true { ask?.feedbackComposer = nil } })) { start in
            if let ask {
                FeedbackSheet(model: ask, start: start).inboxTheme()
            }
        }
        .accessibilityAction(.escape) { model.cancelSelection() }
    }

    private var bandPicture: AccountID? {
        let accounts = (model.directory?.accounts ?? []).map(\.id)
        let pictures = ProfilePictures.shared
        if let preferred = DefaultSender.current(), accounts.contains(preferred), pictures.image(for: preferred) != nil { return preferred }
        return accounts.first { pictures.image(for: $0) != nil }
    }

    /// .band: 48 tall, the folders glyph over the rows' dots, the place's name over the senders.
    private var band: some View {
        HStack(spacing: 0) {
            BandButton(glyph: .menu, label: Words.folders) { model.drawerOpen = true }
                .reportsFrame(MailboxFramesKey.self) { ["folders": $0] }
            Text(model.placeName)
                .inboxFont(.bandTitle, weight: 600)
                .lineLimit(1)
                .padding(.leading, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            BandButton(glyph: .search, label: "Search") { model.openSearch() }
            // The person's own picture, as Gmail and Hey show it: the default sender's, else the
            // first account that has one. It opens the folders and accounts.
            if let mine = bandPicture {
                Button { model.drawerOpen = true } label: {
                    ProfilePictureView(account: mine, side: 30)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Accounts")
                .accessibilityIdentifier("band-profile-picture")
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 48)
    }

    /// .tabs: 22 apart, 20 in; the current is stronger text only; counts quiet and true.
    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .firstTextBaseline, spacing: 22) {
                ForEach(model.displayTabs) { t in
                    Button {
                        Task { await model.select(tab: t.tab) }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(t.title)
                                .inboxFont(.tab, weight: t.isCurrent ? 600 : 500)
                                .foregroundStyle(t.isCurrent ? palette.ink : palette.faint)
                            // While moved rows are on their way in, the count waits for them and
                            // ticks up as each lands (no number while it would be none).
                            if let n = t.count, n - (model.arriving[t.tab] ?? 0) > 0 {
                                let shown = n - (model.arriving[t.tab] ?? 0)
                                Text(String(shown))
                                    .inboxFont(.tab, tabular: true)
                                    .foregroundStyle(palette.faint)
                                    .contentTransition(.numericText(value: Double(shown)))
                                    .animation(Motion.rows(reduceMotion), value: shown)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        // Each arrival: a small pulse (none with Reduce Motion).
                        .keyframeAnimator(initialValue: CGFloat(1), trigger: model.landings[t.tab] ?? 0) { view, scale in
                            view.scaleEffect(scale, anchor: .center)
                        } keyframes: { _ in
                            if reduceMotion {
                                LinearKeyframe(CGFloat(1), duration: 0.01)
                            } else {
                                SpringKeyframe(CGFloat(1.14), duration: 0.12, spring: .snappy)
                                SpringKeyframe(CGFloat(1), duration: 0.28, spring: .bouncy)
                            }
                        }
                        .reportsFrame(TabFramesKey.self) { [t.tab: $0] }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t.count.map { "\(t.title), \($0) unread" } ?? t.title)
                    .accessibilityAddTraits(t.isCurrent ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .reportsFrame(MailboxFramesKey.self) { ["strip": $0] }
    }

    @ViewBuilder private var content: some View {
        if model.rows.isEmpty {
            switch model.listState {
            case .loading:
                // Nothing in its place while the first page comes (style.md: no loading state).
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let why):
                EmptyLine(text: Words.couldntLoadList, detail: why, action: (Words.tryAgain, { Task { await model.reloadList() } }))
            case .loaded:
                EmptyLine(text: model.emptyLine)
            }
        } else {
            RowList(model: model, rows: model.rows, sections: model.sections, clearsNewMessage: floatsNewMessage)
        }
    }
}

struct SelectionBand: View {
    let model: InboxModel
    let count: Int
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Text(Words.selected(count))
                .inboxFont(.bandTitle, weight: 600)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("selection-count")
            Button(Words.cancel) { model.cancelSelection() }
                .inboxFont(.row, weight: 600)
                .frame(minHeight: 44)
                .accessibilityIdentifier("cancel-selection")
                .disabled(model.applyingSelection)
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 20)
        .frame(minHeight: 48)
    }
}

struct SelectionFooter: View {
    let model: InboxModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            if let selection = model.selection {
                HStack(spacing: 12) {
                    Button {
                        Task { await model.applySelection(.archive) }
                    } label: {
                        Label(Words.archive, systemImage: Glyph.archive.rawValue)
                    }
                    .accessibilityIdentifier("archive-selection")
                    let targets = model.selectionMoveTargets
                    if !targets.isEmpty {
                        Menu {
                            ForEach(targets) { label in
                                Button(label.name) { Task { await model.applySelection(.move(label)) } }
                            }
                        } label: {
                            Label(Words.move, systemImage: "folder")
                        }
                        .accessibilityIdentifier("move-selection")
                    }
                    if let spam = model.selectionSpamAction {
                        Button {
                            Task { await model.applySelection(.spam(spam)) }
                        } label: {
                            Label(spam ? Words.markSpam : Words.notSpam,
                                  systemImage: spam ? Glyph.spam.rawValue : Glyph.inbox.rawValue)
                                .labelStyle(.iconOnly)
                        }
                        .accessibilityLabel(spam ? Words.markSpam : Words.notSpam)
                        .accessibilityIdentifier(spam ? "spam-selection" : "not-spam-selection")
                    }
                    Button(role: .destructive) {
                        Task { await model.applySelection(.delete) }
                    } label: {
                        Label(Words.delete, systemImage: Glyph.trash.rawValue)
                            .foregroundStyle(palette.danger)
                    }
                    .accessibilityIdentifier("delete-selection")
                }
                .buttonStyle(ChipButtonStyle())
                .disabled(selection.isEmpty || model.applyingSelection)
                .opacity(selection.isEmpty || model.applyingSelection ? 0.5 : 1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(palette.page.ignoresSafeArea(edges: .bottom))
            }
            NoticeHost(center: model.notices)
        }
    }
}

/// The rows under their day headings, with swipe to mark done and paging at the end.
struct RowList: View {
    @Bindable var model: InboxModel
    let rows: [ListRow]
    let sections: [ListSection]
    var pages = true
    /// Room at the end for the floating New message button (not needed beside the ask box).
    var clearsNewMessage = true
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            ForEach(sections) { section in
                Text(section.title)
                    .inboxFont(.meta)
                    .foregroundStyle(palette.faint)
                    .padding(EdgeInsets(top: 12, leading: 20, bottom: 4, trailing: 20))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .plainRow(palette)
                ForEach(section.rows) { row in
                    rowView(row)
                }
            }
            if pages && model.nextCursor != nil {
                Color.clear.frame(height: 1)
                    .plainRow(palette)
                    .onAppear { Task { await model.loadMore() } }
            }
            // The New message button never covers the last row.
            if model.selection == nil && clearsNewMessage {
                Color.clear.frame(height: 72).plainRow(palette).accessibilityHidden(true)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.page)
        .environment(\.defaultMinListRowHeight, 0)
        .refreshable { await model.reloadList(keepingCount: true) }
        .onPreferenceChange(RowFramesKey.self) { frames in
            if pages { model.rowFrames.merge(frames) { $1 } }
        }
        // Rows leave and come back (archive, delete, move, Undo) with the list closing over them.
        .animation(Motion.rows(reduceMotion), value: rows.map(\.id))
    }

    @ViewBuilder private func rowView(_ row: ListRow) -> some View {
        let selected = model.selection?.contains(row.id) ?? false
        let selectable = model.canSelect(row)
        let line = Button {
            if model.selection != nil {
                model.toggleSelection(of: row)
            } else {
                Task { await model.open(row) }
            }
        } label: {
            ListRowView(row: row, date: model.clock.rowDate(row.date), showsAccount: model.showsAccountLetters,
                        selecting: model.selection != nil, selection: selectable ? selected : nil)
        }
        .buttonStyle(RowButtonStyle())
        .plainRow(palette)
        .onAppear {
            if pages { model.rowAppeared(row.id) }
            if pages, row.id == rows.last?.id { Task { await model.loadMore() } }
        }
        .onDisappear { if pages { model.rowDisappeared(row.id) } }
        .reportsFrame(RowFramesKey.self) { [row.id: $0] }
        // A draft's row has no actions of its own: it opens the composer, nothing else.
        if model.selection != nil {
            line
                .disabled(!selectable || model.applyingSelection)
                .opacity(selectable ? 1 : 0.65)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
        } else if row.draftID == nil {
            line
                // Swipe left: a red trash can next to the row; all the way deletes (to Trash,
                // with Undo). Swipe right marks read or unread. A read-only account offers the
                // same actions; the model answers with the notice and leaves the row.
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button {
                        Task { await model.trash(row.id, subject: row.subject) }
                    } label: {
                        Label(Words.delete, systemImage: Glyph.trash.rawValue)
                    }
                    .tint(.red)
                    Button {
                        Task { await model.archive(row.id, subject: row.subject) }
                    } label: {
                        Label(Words.done, systemImage: Glyph.archive.rawValue)
                    }
                    .tint(palette.muted)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        Task { await model.setRead(row.id, read: row.unread) }
                    } label: {
                        Label(row.unread ? Words.markRead : Words.markUnread,
                              systemImage: row.unread ? Glyph.envelopeOpen.rawValue : Glyph.allMail.rawValue)
                    }
                    .tint(palette.faint)
                }
                // A long press previews the conversation with the same actions under it.
                .contextMenu {
                    menu(row)
                } preview: {
                    ConversationPreview(row: row, service: model.service, clock: model.clock)
                }
                // VoiceOver's own list of actions, the swipe's and the menu's.
                .accessibilityActions {
                    Button(Words.open) { Task { await model.open(row) } }
                    if selectable {
                        Button(Words.select) { model.beginSelection(with: row) }
                    }
                    if model.canSend(from: row.accountID) {
                        Button(Words.reply) { Task { await model.reply(to: row.id) } }
                        Button(Words.replyAll) { Task { await model.replyAll(to: row.id) } }
                        Button(Words.forward) { Task { await model.forward(row.id) } }
                    }
                    Button(row.unread ? Words.markRead : Words.markUnread) { Task { await model.setRead(row.id, read: row.unread) } }
                    Button(row.starred ? Words.unstar : Words.star) { Task { await model.setStarred(row.id, starred: !row.starred) } }
                    Button(Words.markDone) { Task { await model.archive(row.id, subject: row.subject) } }
                    if let spam = model.spamAction(for: row) {
                        Button(spam ? Words.markSpam : Words.notSpam) {
                            Task { await model.setSpam(row.id, spam: spam, subject: row.subject) }
                        }
                    }
                    Button(Words.delete) { Task { await model.trash(row.id, subject: row.subject) } }
                }
        } else {
            line
        }
    }

    /// The long press's menu: Open, Reply when the account can send, then the changes the
    /// swipe offers. On a read-only account the changes are still offered; using one shows the
    /// notice and leaves the row, as the swipe does.
    @ViewBuilder private func menu(_ row: ListRow) -> some View {
        if model.canSelect(row) {
            Button {
                model.beginSelection(with: row)
            } label: {
                Label(Words.select, systemImage: "checkmark.circle")
            }
            .accessibilityIdentifier("select-conversation")
        }
        Button {
            Task { await model.open(row) }
        } label: {
            Label(Words.open, systemImage: Glyph.envelopeOpen.rawValue)
        }
        if model.canSend(from: row.accountID) {
            Button {
                Task { await model.reply(to: row.id) }
            } label: {
                Label(Words.reply, systemImage: Glyph.reply.rawValue)
            }
            Button {
                Task { await model.replyAll(to: row.id) }
            } label: {
                Label(Words.replyAll, systemImage: Glyph.replyAll.rawValue)
            }
            Button {
                Task { await model.forward(row.id) }
            } label: {
                Label(Words.forward, systemImage: Glyph.forward.rawValue)
            }
        }
        Button {
            Task { await model.setRead(row.id, read: row.unread) }
        } label: {
            Label(row.unread ? Words.markRead : Words.markUnread,
                  systemImage: row.unread ? Glyph.envelopeOpen.rawValue : Glyph.allMail.rawValue)
        }
        Button {
            Task { await model.setStarred(row.id, starred: !row.starred) }
        } label: {
            Label(row.starred ? Words.unstar : Words.star,
                  systemImage: row.starred ? Glyph.star.rawValue : Glyph.starFilled.rawValue)
        }
        Button {
            Task { await model.archive(row.id, subject: row.subject) }
        } label: {
            Label(Words.markDone, systemImage: Glyph.archive.rawValue)
        }
        let targets = model.canSelect(row) ? model.moveTargets(for: row.accountID) : []
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { label in
                    Button(label.name) { Task { await model.move(row.id, to: label, subject: row.subject) } }
                }
            } label: {
                Label(Words.moveTo, systemImage: "folder")
            }
            .accessibilityIdentifier("move-conversation")
        }
        let labels = model.canSelect(row) ? model.labelTargets(for: row.accountID) : []
        if !labels.isEmpty {
            LabelsMenu(labels: labels, applied: row.labelIDs) { label, applied in
                Task { await model.toggleLabel(row.id, label: label, currentlyApplied: applied) }
            }
            .accessibilityIdentifier("labels-conversation")
        }
        if let spam = model.spamAction(for: row) {
            SpamButton(spam: spam) { Task { await model.setSpam(row.id, spam: spam, subject: row.subject) } }
        }
        Button(role: .destructive) {
            Task { await model.trash(row.id, subject: row.subject) }
        } label: {
            Label(Words.delete, systemImage: Glyph.trash.rawValue)
        }
    }
}

/// "Labels": the account's labels, each with a check while the conversation has it. A tap puts
/// it on or takes it off; the conversation stays where it is (Move is the one that files it away).
struct LabelsMenu: View {
    let labels: [MailLabel]
    let applied: Set<LabelID>
    let toggle: (MailLabel, Bool) -> Void

    var body: some View {
        Menu {
            ForEach(labels) { label in
                let on = applied.contains(label.id)
                Button {
                    toggle(label, on)
                } label: {
                    if on {
                        Label(label.name, systemImage: "checkmark")
                    } else {
                        Text(label.name)
                    }
                }
                .accessibilityValue(on ? "On" : "Off")
                .accessibilityIdentifier("label-\(label.id.rawValue)")
            }
        } label: {
            Label(Words.labels, systemImage: "tag")
        }
    }
}

/// "Mark as spam", or in Spam "Not spam".
struct SpamButton: View {
    let spam: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(spam ? Words.markSpam : Words.notSpam, systemImage: spam ? Glyph.spam.rawValue : Glyph.inbox.rawValue)
        }
        .accessibilityIdentifier(spam ? "spam-conversation" : "not-spam-conversation")
    }
}

extension View {
    /// A List row with no insets, separators or fill of its own.
    func plainRow(_ palette: Palette) -> some View {
        self
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(palette.page)
    }
}

/// The offline line and accounts in trouble, one line each under the band.
struct StatusLines: View {
    let model: InboxModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let line = model.bandLine {
                Text(line)
                    .inboxFont(.meta)
                    .foregroundStyle(palette.muted)
            }
            ForEach(model.troubleLines, id: \.account.id) { item in
                Text("\(item.account.name) · \(item.text)")
                    .inboxFont(.meta, weight: item.needsPerson ? 500 : 400)
                    .foregroundStyle(item.needsPerson ? palette.danger : palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, (model.bandLine != nil || !model.troubleLines.isEmpty) ? 6 : 0)
        .accessibilityElement(children: .combine)
    }
}

/// An empty place: one quiet line on the pane's optical centre, nothing else.
struct EmptyLine: View {
    let text: String
    var detail: String?
    var action: (String, () -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Text(text)
                .inboxFont(.row)
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .inboxFont(.meta)
                    .foregroundStyle(palette.faint)
                    .multilineTextAlignment(.center)
            }
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(ChipButtonStyle())
            }
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A strong secondary action: the chip (fill, ink words), 44 tall.
struct ChipButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .inboxFont(.row, weight: 600)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .glass(in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                   fallback: configuration.isPressed ? palette.selected : palette.fill, interactive: true)
    }
}

/// The New message button's surface: interactive glass where the system has it; before that
/// the page's colour on ink in light, a raised surface with an edge in dark.
struct FabSurface: ViewModifier {
    @Environment(\.palette) private var palette
    static var usesGlass: Bool { if #available(iOS 26.0, macOS 26.0, *) { true } else { false } }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
                .background(Circle().fill(palette.isDark ? palette.raised : palette.ink))
                .overlay(Circle().strokeBorder(palette.isDark ? palette.hairline : .clear, lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 10, y: 8)
        }
    }
}

/// .fab: 54 round, 20 from the right, the page's colour on ink in light; in dark the primary
/// is a raised surface with an edge, never the brightest thing on screen.
struct NewMessageButton: View {
    let action: () -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 54

    var body: some View {
        Button(action: action) {
            GlyphView(glyph: .pen, size: 20)
                .foregroundStyle(FabSurface.usesGlass || palette.isDark ? palette.ink : palette.page)
                .frame(width: side, height: side)
                .modifier(FabSurface())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 20)
        .padding(.bottom, 2)
        .accessibilityLabel(Words.newMessage)
    }
}
