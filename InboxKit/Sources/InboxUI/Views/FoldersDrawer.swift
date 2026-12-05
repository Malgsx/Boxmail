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
                    if let account = labelsAccount, !account.labels.isEmpty {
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

                            }
                        }
                    }
                }
                .padding(.top, 8)
            }
            foot
        }
        .padding(.horizontal, 10)
    }

    /// The account whose labels show: the one open, else the first that has labels.
    private var labelsAccount: Account? {
        let accounts = self.accounts
        switch model.place {
        case .inbox(let a), .label(let a, _): return accounts.first { $0.id == a }
        default: return accounts.first { !$0.labels.isEmpty }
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
