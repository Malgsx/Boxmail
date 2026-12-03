import SwiftUI

/// The drawer over the list from the left (.drawer, 316 wide, raised, a hairline edge): places,
/// accounts, the open account's labels, then the Mac's name and state, and Settings. It appears
/// without motion and closes on the scrim, Escape or a choice.
struct FoldersDrawer: View {
    @Bindable var model: InboxModel
    let onSettings: () -> Void
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 316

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
                    ForEach(model.directory?.places ?? []) { entry in
                        DrawerRow(isCurrent: model.place == entry.place, count: entry.count.flatMap { $0 > 0 ? $0 : nil }) {
                            GlyphView(glyph: Self.glyph(entry.place))
                        } title: {
                            Text(entry.name)
                        } action: {
                            Task { await model.select(place: entry.place) }
                        }
                    }
                    heading("Accounts")
                    ForEach(model.directory?.accounts ?? []) { account in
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
                    }
                    if let account = labelsAccount, !account.labels.isEmpty {
                        let section = FoldedFolders.section(account.id)
                        let sectionFolded = model.folded.contains(section)
                        foldHeading(account.name, folded: sectionFolded) { model.toggleFolded(section) }
                        if !sectionFolded {
                            ForEach(FolderTree.rows(account.labels, collapsed: model.folded.ids)) { row in
                                folderRow(row, account: account.id)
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
        let accounts = model.directory?.accounts ?? []
        switch model.place {
        case .inbox(let a), .label(let a, _): return accounts.first { $0.id == a }
        default: return accounts.first { !$0.labels.isEmpty }
        }
    }

    /// A folder: indented by its depth; one with folders inside has a chevron that folds them.
    private func folderRow(_ row: FolderTree.Row, account: AccountID) -> some View {
        let place = Place.label(account, row.label.id)
        let current = model.place == place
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
        // A long press pins the folder as a tab at the top of the inbox, or takes it off.
        .contextMenu {
            let pinned = PinnedLabels.contains(row.label.id)
            Button {
                PinnedLabels.toggle(row.label.id)
                Task { await model.reloadList(keepingCount: true) }
            } label: {
                Label(pinned ? PinnedLabels.unpin : PinnedLabels.pin, systemImage: pinned ? "pin.slash" : "pin")
            }
        }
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
