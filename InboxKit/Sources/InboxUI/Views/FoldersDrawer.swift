import SwiftUI

/// The drawer over the list from the left (.drawer, 316 wide, raised, a hairline edge): places,
/// accounts, the open account's labels, then the Mac's name and state, and Settings. It appears
/// without motion and closes on the scrim, Escape or a choice.
struct FoldersDrawer: View {
    @Bindable var model: InboxModel
    let onSettings: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 316
    /// The row being dragged to a new place, while it is.
    @State private var dragging: DrawerDrag?
    /// Bumped when a pin changes (PinnedLabels lives in UserDefaults, outside observation).
    @State private var pinsRevision = 0
    /// The name being asked for: a new folder or label, or a new name for one.
    @State private var naming: LabelNaming?
    @State private var typedName = ""
    /// The folder or label whose deleting waits on the person's yes.
    @State private var deleting: LabelNaming?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                let side = min(width, geo.size.width - 48)
                palette.scrim
                    .ignoresSafeArea()
                    .opacity(model.drawerOpen ? 1 : 0)
                    .onTapGesture { model.drawerOpen = false }
                    .accessibilityHidden(true)
                panel
                    .frame(width: side)
                    .background { drawerSurface.ignoresSafeArea() }
                    .shadow(color: .black.opacity(palette.isDark || !model.drawerOpen ? 0 : 0.12), radius: 25, x: 20)
                    .offset(x: model.drawerOpen ? 0 : -(side + 60))
            }
        }
        .accessibilityAddTraits(model.drawerOpen ? .isModal : [])
        .accessibilityAction(.escape) { model.drawerOpen = false }
        // A drag let go anywhere but on a row of its group still ends.
        .onDrop(of: [.text], delegate: EndDrop(dragging: $dragging))
        .onChange(of: model.drawerOpen) { _, open in if !open { dragging = nil } }
        .modifier(LabelAlerts(model: model, naming: $naming, typedName: $typedName, deleting: $deleting))
    }

    private func askName(_ asked: LabelNaming) {
        typedName = asked.label?.name ?? ""
        naming = asked
    }

    private var places: [PlaceEntry] { model.drawerOrder.places(model.directory?.places ?? []) }
    private var accounts: [Account] { model.drawerOrder.accounts(model.directory?.accounts ?? []) }

    /// Moves the dragged (or VoiceOver-moved) row onto another's place, with the rows between
    /// making room.
    private func reorder(_ change: () -> Void) {
        withAnimation(Motion.rows(reduceMotion)) { change() }
        // A row being dragged has left its place: its new slot shows faintly under the finger.
        if dragging != nil { dragging?.moved = true }
    }

    private func movePlace(_ id: String, to target: String) {
        reorder { model.drawerOrder.move(id, to: target, in: .places, current: places.map(\.place.orderID)) }
    }

    private func moveAccount(_ id: String, to target: String) {
        reorder { model.drawerOrder.move(id, to: target, in: .accounts, current: accounts.map(\.id.rawValue)) }
    }

    private func moveLabel(_ id: String, to target: String, account: Account) {
        let labels = model.drawerOrder.labels(account.labels, of: account.id)
        reorder { model.drawerOrder.moveLabel(LabelID(id), to: LabelID(target), labels: labels, of: account.id) }
    }

    /// The drawer's surface: glass where the system has it, else the raised fill and its edge.
    @ViewBuilder private var drawerSurface: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: Rectangle())
        } else {
            palette.raised.overlay(alignment: .trailing) { Rectangle().fill(palette.hairline).frame(width: 1) }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    let placeIDs = places.map(\.place.orderID)
                    ForEach(places) { entry in
                        DrawerRow(isCurrent: model.place == entry.place, count: entry.count.flatMap { $0 > 0 ? $0 : nil }) {
                            GlyphView(glyph: Self.glyph(entry.place))
                        } title: {
                            Text(entry.name)
                        } action: {
                            Task { await model.select(place: entry.place) }
                        }
                        .drawerReorder(group: "places", id: entry.place.orderID, siblings: placeIDs, title: entry.name,
                                       dragging: $dragging, move: movePlace)
                    }
                    heading("Accounts")
                    let accountIDs = accounts.map(\.id.rawValue)
                    ForEach(accounts) { account in
                        DrawerRow(isCurrent: model.place == .inbox(account.id), count: nil) {
                            AccountChip(letter: account.letter, large: true, account: account.id)
                        } title: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(account.name)
                                Text(([account.kind.displayName] + (account.readOnly ? [Words.readOnly] : [])).joined(separator: " · "))
                                    .inboxFont(.meta)
                                    .foregroundStyle(palette.faint)
                            }
                        } action: {
                            Task { await model.select(place: .inbox(account.id)) }
                        }
                        .drawerReorder(group: "accounts", id: account.id.rawValue, siblings: accountIDs, title: account.name,
                                       dragging: $dragging, move: moveAccount)
                    }
                    if let account = labelsAccount, !account.labels.isEmpty || account.canCreateLabels {
                        let section = FoldedFolders.section(account.id)
                        let sectionFolded = model.folded.contains(section)
                        foldHeading(account.name, folded: sectionFolded) { model.toggleFolded(section) }
                        if !sectionFolded {
                            let ordered = model.drawerOrder.labels(account.labels, of: account.id)
                            let parents = DrawerOrder.parents(ordered)
                            let rows = FolderTree.rows(ordered, collapsed: model.folded.ids)
                            ForEach(rows) { row in
                                let parent = parents[row.label.id]
                                // Folders move among the folders beside them (the same parent).
                                let siblings = ordered.filter { parents[$0.id] == parent }.map(\.id.rawValue)
                                folderRow(row, account: account.id)
                                    .drawerReorder(group: "folders:\(account.id.rawValue):\(parent?.rawValue ?? "")", id: row.label.id.rawValue,
                                                   siblings: siblings, title: row.title, identifies: false, dragging: $dragging) { id, target in
                                        moveLabel(id, to: target, account: account)
                                    }
                                    .contextMenu { folderMenu(row.label, account: account) }
                            }
                            if account.canCreateLabels { newLabelRow(account) }
                        }
                    }
                }
                .padding(.top, 8)
            }
            foot
        }
        .padding(.horizontal, 10)
    }

    /// The account whose labels show: the one open, else the first that has labels, else the
    /// first where one can be made.
    private var labelsAccount: Account? {
        let accounts = self.accounts
        switch model.place {
        case .inbox(let a), .label(let a, _): return accounts.first { $0.id == a }
        default: return accounts.first { !$0.labels.isEmpty } ?? accounts.first(where: \.canCreateLabels)
        }
    }

    /// "New folder" (IMAP) or "New label" (Gmail), quiet under the account's folders.
    private func newLabelRow(_ account: Account) -> some View {
        Button {
            askName(LabelNaming(account: account, label: nil))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                Text(Words.newLabel(account.kind))
                    .inboxFont(.row)
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.faint)
            .padding(.leading, 44)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Words.newLabel(account.kind))
        .accessibilityIdentifier("drawer-new-label-\(account.id.rawValue)")
    }

    /// A folder's long press: Rename and Delete, where the account allows them.
    @ViewBuilder private func folderMenu(_ label: MailLabel, account: Account) -> some View {
        if account.canEditLabels {
            Button {
                askName(LabelNaming(account: account, label: label))
            } label: {
                Label(Words.rename, systemImage: "pencil")
            }
            .accessibilityIdentifier("drawer-rename-\(label.id.rawValue)")
            Button(role: .destructive) {
                deleting = LabelNaming(account: account, label: label)
            } label: {
                Label(Words.delete, systemImage: Glyph.trash.rawValue)
            }
            .accessibilityIdentifier("drawer-delete-\(label.id.rawValue)")
        }
    }

    /// A folder: indented by its depth; one with folders inside has a chevron that folds them.
    private func folderRow(_ row: FolderTree.Row, account: AccountID) -> some View {
        let place = Place.label(account, row.label.id)
        let current = model.place == place
        let pinned = pinsRevision >= 0 && PinnedLabels.contains(row.label.id)
        return HStack(spacing: 0) {
            Button {
                Task { await model.select(place: place) }
            } label: {
                Text(row.title)
                    .inboxFont(.row, weight: current ? 600 : 400)
                    .foregroundStyle(current ? palette.ink : palette.muted)
                    .lineLimit(1)
                    .padding(.leading, 44 + CGFloat(min(row.label.depth, 4)) * 16)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(current ? [.isSelected] : [])
            .accessibilityIdentifier("drawer-row-\(row.label.id.rawValue)")
            // Shown at the top of the inbox as a tab: the pin says so, and a tap on it changes it.
            Button {
                togglePin(row.label.id)
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(pinned ? palette.muted : palette.faint.opacity(0.55))
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(pinned ? PinnedLabels.unpin : PinnedLabels.pin): \(row.title)")
            .accessibilityIdentifier("drawer-pin-\(row.label.id.rawValue)")
            if row.hasChildren {
                Button {
                    model.toggleFolded(row.label.id.rawValue)
                } label: {
                    Image(systemName: row.collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.faint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.collapsed ? "Show folders in \(row.title)" : "Hide folders in \(row.title)")
            }
        }
        .background(current ? palette.fill : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    /// Pins the folder as a tab at the top of the inbox, or takes it off. (This was the long
    /// press menu; the long press now lifts the row to be moved.)
    private func togglePin(_ label: LabelID) {
        PinnedLabels.toggle(label)
        pinsRevision += 1
        Task { await model.reloadList(keepingCount: true) }
    }

    /// A section's heading that folds the whole section.
    private func foldHeading(_ text: String, folded: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text(text).inboxFont(.meta).foregroundStyle(palette.faint)
                Image(systemName: folded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.faint)
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 16, leading: 10, bottom: 4, trailing: 10))
            .frame(minHeight: 44, alignment: .bottomLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(folded ? "\(text), folders hidden" : "\(text), folders shown")
        .accessibilityAddTraits(.isHeader)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .inboxFont(.meta)
            .foregroundStyle(palette.faint)
            .padding(EdgeInsets(top: 16, leading: 10, bottom: 4, trailing: 10))
            .accessibilityAddTraits(.isHeader)
    }

    /// .dfoot: a hairline, the Mac's name and state, accounts in trouble, Settings.
    private var foot: some View {
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.macLine.name)
                    .inboxFont(.meta, weight: 500)
                    .foregroundStyle(palette.muted)
                Text(model.macLine.state)
                    .inboxFont(.meta)
                    .foregroundStyle(palette.faint)
                ForEach(model.troubleLines, id: \.account.id) { item in
                    Text("\(item.account.name) · \(item.text)")
                        .inboxFont(.meta, weight: item.needsPerson ? 500 : 400)
                        .foregroundStyle(item.needsPerson ? palette.danger : palette.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 10, bottom: 6, trailing: 10))
            .accessibilityElement(children: .combine)
            DrawerRow(isCurrent: false, count: nil) {
                GlyphView(glyph: .settings)
            } title: {
                Text("Settings")
            } action: {
                model.drawerOpen = false
                onSettings()
            }
            .padding(.bottom, 8)
        }
    }

    static func glyph(_ place: Place) -> Glyph {
        switch place {
        case .allInboxes, .inbox: .inbox
        case .starred: .star
        case .drafts: .draft
        case .sent: .sent
        case .allMail, .label: .allMail
        case .spam: .spam
        case .trash: .trash
        }
    }
}

/// The drawer's questions: a folder or label's name (new, or renamed), and whether to delete one.
private struct LabelAlerts: ViewModifier {
    let model: InboxModel
    @Binding var naming: LabelNaming?
    @Binding var typedName: String
    @Binding var deleting: LabelNaming?

    func body(content: Content) -> some View {
        content
            .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
                   presenting: naming) { asked in
                nameField(asked)
                Button(Words.cancel, role: .cancel) { naming = nil }
                Button(asked.label == nil ? Words.create : Words.rename) { confirmName(asked) }
                    .disabled(typedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("label-name-confirm")
            }
            .alert(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { asked in
                Button(Words.cancel, role: .cancel) { deleting = nil }
                Button(Words.delete, role: .destructive) { confirmDelete(asked) }
                    .accessibilityIdentifier("label-delete-confirm")
            } message: { asked in
                Text(Words.deleteLabelLine(asked.account.kind))
            }
    }

    private var deleteTitle: String {
        guard let label = deleting?.label else { return "" }
        return Words.deleteLabelTitle(label.name)
    }

    @ViewBuilder private func nameField(_ asked: LabelNaming) -> some View {
        let field = TextField(Words.labelName(asked.account.kind), text: $typedName)
            .accessibilityIdentifier("label-name-field")
        #if os(iOS)
        field.textInputAutocapitalization(.words)
        #else
        field
        #endif
    }

    private func confirmName(_ asked: LabelNaming) {
        let name = typedName
        naming = nil
        Task {
            if let label = asked.label {
                await model.renameLabel(account: asked.account.id, label: label, to: name)
            } else {
                await model.createLabel(account: asked.account.id, name: name)
            }
        }
    }

    private func confirmDelete(_ asked: LabelNaming) {
        deleting = nil
        guard let label = asked.label else { return }
        Task { await model.deleteLabel(account: asked.account.id, label: label) }
    }
}

/// A folder or label being named (new, or renamed) or deleted.
struct LabelNaming: Identifiable, Equatable {
    var account: Account
    /// Nil: a new one.
    var label: MailLabel?
    var id: String { "\(account.id.rawValue)|\(label?.id.rawValue ?? "+")" }

    var title: String {
        label.map { Words.renameLabel($0.name) } ?? Words.newLabel(account.kind)
    }
}

/// .dr: 40 tall in the mockup, 44 here for the touch target; 12 between glyph and name; the
/// current one on the fill at 600; its count quiet at the right.
struct DrawerRow<Leading: View, Title: View>: View {
    let isCurrent: Bool
    let count: Int?
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let title: () -> Title
    let action: () -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var glyphColumn: CGFloat = 22

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading().frame(width: glyphColumn)
                title()
                    .inboxFont(.row, weight: isCurrent ? 600 : 400)
                    .foregroundStyle(palette.ink)
                Spacer(minLength: 0)
                if let count {
                    Text(String(count))
                        .inboxFont(.meta, tabular: true)
                        .foregroundStyle(palette.faint)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(isCurrent ? palette.fill : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isSelected, .isButton] : [.isButton])
    }
}

/// The row being dragged: its group and its id.
struct DrawerDrag: Equatable {
    var group: String
    var id: String
    /// It has left its place (until then the lift shows the row as it is).
    var moved = false
}

extension View {
    /// A drawer row that a long press lifts and a drag moves within its group (the rows it passes
    /// make room), with VoiceOver's Move up and Move down doing the same a step at a time. A tap
    /// still does what the row does; the long press menu, where the row has one, still opens.
    func drawerReorder(group: String, id: String, siblings: [String], title: String, identifies: Bool = true,
                       dragging: Binding<DrawerDrag?>, move: @escaping (String, String) -> Void) -> some View {
        modifier(DrawerReorder(group: group, id: id, siblings: siblings, title: title, identifies: identifies, dragging: dragging, move: move))
    }
}

private struct DrawerReorder: ViewModifier {
    let group: String
    let id: String
    let siblings: [String]
    let title: String
    /// Names the row for UI tests (off where the row holds several controls: it names its own).
    let identifies: Bool
    @Binding var dragging: DrawerDrag?
    let move: (String, String) -> Void

    private var isDragged: Bool { dragging?.group == group && dragging?.id == id && dragging?.moved == true }

    func body(content: Content) -> some View {
        if identifies {
            reorderable(content).accessibilityIdentifier("drawer-row-\(id)")
        } else {
            reorderable(content)
        }
    }

    private func reorderable(_ content: Content) -> some View {
        content
            // Its place stays marked while it's held elsewhere.
            .opacity(isDragged ? 0.3 : 1)
            // The system lifts the row itself, on a platter shaped like the row's highlight.
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onDrag {
                dragging = DrawerDrag(group: group, id: id)
                return NSItemProvider(object: "\(group)\n\(id)" as NSString)
            }
            .onDrop(of: [.text], delegate: RowDrop(group: group, id: id, dragging: $dragging, move: move))
            .accessibilityActions {
                if let above = DrawerOrder.neighbour(of: id, in: siblings, by: -1) {
                    Button(Words.moveUp) { move(id, above) }
                }
                if let below = DrawerOrder.neighbour(of: id, in: siblings, by: 1) {
                    Button(Words.moveDown) { move(id, below) }
                }
            }
    }
}

/// A row the dragged one passes over: if they share a group, the dragged one takes its place.
private struct RowDrop: DropDelegate {
    let group: String
    let id: String
    @Binding var dragging: DrawerDrag?
    let move: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool { dragging?.group == group }

    func dropEntered(info: DropInfo) {
        guard let d = dragging, d.group == group, d.id != id else { return }
        move(d.id, id)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: dragging?.group == group ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// Anywhere else in the drawer: the drag ends, the rows stay where they were last moved to.
private struct EndDrop: DropDelegate {
    @Binding var dragging: DrawerDrag?

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
