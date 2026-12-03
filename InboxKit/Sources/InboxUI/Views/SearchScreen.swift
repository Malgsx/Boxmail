import SwiftUI

/// Search: the band holds the field; results are the list's own rows under their days.
struct SearchScreen: View {
    @Bindable var model: InboxModel
    @Environment(\.palette) private var palette
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let selection = model.selection {
                SelectionBand(model: model, count: selection.count)
            } else {
                searchBand
            }
            if let results = model.searchResults {
                if results.isEmpty {
                    EmptyLine(text: Words.nothingMatches(model.searchQuery))
                } else {
                    RowList(model: model, rows: results, sections: ListRules.sections(results, clock: model.clock), pages: false)
                }
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.page)
        .safeAreaInset(edge: .bottom, spacing: 0) { SelectionFooter(model: model) }
        .onAppear { focused = true }
        .onChange(of: model.selection != nil) { _, selecting in
            if selecting { focused = false }
        }
        .accessibilityAction(.escape) {
            if model.selection == nil { model.closeSearch() }
            else { model.cancelSelection() }
        }
    }

    private var searchBand: some View {
        HStack(spacing: 4) {
            BandButton(glyph: .back, label: "Close search") { model.closeSearch() }
            TextField("Search", text: $model.searchQuery)
                .inboxFont(.row)
                .focused($focused)
                .submitLabel(.search)
                .onChange(of: model.searchQuery) { model.searchChanged() }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(palette.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
        }
        .padding(.leading, 6)
        .padding(.trailing, 16)
        .frame(minHeight: 48)
    }
}
