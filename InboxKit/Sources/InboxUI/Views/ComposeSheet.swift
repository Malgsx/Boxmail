import ImageIO
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The reply sheet (.sheetband, .fld, .body, .tools): Cancel, the title, Send; To, From and
/// Subject over hairlines; the message; attach glyphs and "Draft saved" riding above the keyboard.
struct ComposeSheet: View {
    @Bindable var model: ComposeModel
    @Environment(\.palette) private var palette
    private let askingCancel: State<Bool>
    private let pickingFile = State(initialValue: false)
    private let pickingPhoto = State(initialValue: false)
    private let photo = State<PhotosPickerItem?>(initialValue: nil)
    @FocusState private var focus: ComposeFocus?

    init(model: ComposeModel) {
        self.model = model
        askingCancel = State(initialValue: false)
    }

    private var title: String {
        if model.draft.replyTo != nil { return Words.reply }
        if model.draft.subject.hasPrefix("Fwd:") { return Words.forward }
        return Words.newMessage
    }

    var body: some View {
        VStack(spacing: 0) {
            band
            field("To", focus: .to) {
                HStack(spacing: 8) {
                    AddressField(label: "To", model: model, text: \.toText)
                        .focused($focus, equals: .to)
                    if !model.showsCopies {
                        Button("Cc/Bcc") { model.showsCopies = true }
                            .inboxFont(.meta, weight: 500)
                            .foregroundStyle(palette.faint)
                            .buttonStyle(.plain)
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Add Cc and Bcc")
                            .accessibilityIdentifier("compose-show-copies")
                    }
                }
            }
            VStack(spacing: 0) {
                if model.showsCopies {
                    field("Cc", focus: .cc) {
                        AddressField(label: "Cc", model: model, text: \.ccText)
                            .focused($focus, equals: .cc)
                    }
                    VStack(spacing: 0) {
                        field("Bcc", focus: .bcc) {
                            AddressField(label: "Bcc", model: model, text: \.bccText)
                                .focused($focus, equals: .bcc)
                        }
                        afterRecipients
                            .overlay(alignment: .top) {
                                RecipientSuggestions(field: .bcc, model: model) { choose($0, in: .bcc) }
                            }
                    }
                    .overlay(alignment: .top) {
                        RecipientSuggestions(field: .cc, model: model) { choose($0, in: .cc) }
                    }
                } else {
                    afterRecipients
                }
            }
            .overlay(alignment: .top) {
                RecipientSuggestions(field: .to, model: model) { choose($0, in: .to) }
            }
        }
        .background(palette.page)
        .safeAreaInset(edge: .bottom, spacing: 0) { tools }
        .onChange(of: focus) { _, next in model.focusChanged(to: next) }
        .task { await model.loadReceiptOptions() }
        .task {
            // A reply starts in its empty message above the quote, keyboard up; a forward in To.
            focus = model.initialFocus
            try? await Task.sleep(for: .milliseconds(400))
            if focus == nil { focus = model.initialFocus }
        }
        .fileImporter(isPresented: pickingFile.projectedValue, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { await addFile(url) } }
        }
        .photosPicker(isPresented: pickingPhoto.projectedValue, selection: photo.projectedValue, matching: .any(of: [.images, .videos]))
        .onChange(of: photo.wrappedValue) { _, item in
            guard let item else { return }
            photo.wrappedValue = nil
            Task { await addPhoto(item) }
        }
        .confirmationDialog("", isPresented: askingCancel.projectedValue, titleVisibility: .hidden) {
            Button("Save draft") { Task { await model.putAway() } }
            Button("Discard draft", role: .destructive) { Task { await model.discard() } }
        }
    }

    private func choose(_ person: PersonSuggestion, in field: RecipientField) {
        model.chooseSuggestion(person, in: field)
        focus = field.focus
    }

    @ViewBuilder
    private var afterRecipients: some View {
        field("From") {
            let from = (Text(model.draft.fromName).foregroundStyle(palette.ink)
                        + Text(" \(model.draft.fromAddress)").foregroundStyle(palette.faint))
                .inboxFont(.row)
                .lineLimit(1)
            if model.otherSenders.isEmpty {
                from.accessibilityLabel("From \(model.draft.fromName), \(model.draft.fromAddress)")
            } else {
                // Several accounts can send: the line is a menu of them.
                Menu {
                    ForEach(model.otherSenders) { account in
                        Button {
                            Task { await model.changeSender(to: account.id) }
                        } label: {
                            if account.id == model.draft.accountID {
                                Label(account.address.isEmpty ? account.name : "\(account.name) · \(account.address)", systemImage: "checkmark")
                            } else {
                                Text(account.address.isEmpty ? account.name : "\(account.name) · \(account.address)")
                            }
                        }
                        .accessibilityIdentifier("from-\(account.id.rawValue)")
                    }
                } label: {
                    HStack(spacing: 6) {
                        from
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.faint)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("From \(model.draft.fromName), \(model.draft.fromAddress)")
                .accessibilityHint("Chooses the account this goes from")
                .accessibilityIdentifier("compose-from")
            }
        }
        field("Subject", focus: .subject) {
            TextField("", text: $model.subject)
                .inboxFont(.row)
                .focused($focus, equals: .subject)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .accessibilityLabel("Subject")
        }
        // Only when the Mac can ask the recipient's mail app for a read receipt.
        if model.canAskReceipt { receiptOption }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // What the person writes, first, with the cursor; the quote is under it, apart.
                TextEditor(text: $model.editableBody)
                    .inboxFont(.body)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .frame(minHeight: model.visualSignature == nil ? 120 : 92)
                    .focused($focus, equals: .body)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("compose-body")
                if let sig = model.visualSignature {
                    ComposeSignatureView(signature: sig) {
                        model.removeSignatureForThisDraft()
                    }
                }
                if !model.draft.attachments.isEmpty { files }
                if model.draft.quoted != nil {
                    Button {
                        model.showsQuoted.toggle()
                    } label: {
                        Text("···")
                            .font(.system(size: 15, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(palette.muted)
                            .frame(width: 34, height: 20)
                            .background(palette.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.showsQuoted ? "Hide quoted text" : "Show quoted text")
                    if model.showsQuoted {
                        // The quoted original, sent after the message as shown here. Editable,
                        // as upstream's composer lets it be.
                        TextEditor(text: $model.quoted)
                            .inboxFont(.body)
                            .foregroundStyle(palette.muted)
                            .scrollContentBackground(.hidden)
                            .scrollDisabled(true)
                            .padding(.leading, 12)
                            .overlay(alignment: .leading) { Rectangle().fill(palette.hairline).frame(width: 2) }
                            .accessibilityLabel("Quoted text")
                            .accessibilityIdentifier("compose-quote")
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: model.draft.accountID) { await model.refreshRichSignature() }
    }

    /// The files on the draft: a hairline-edged row each, its size, and a way to take it off.
    private var files: some View {
        VStack(spacing: 8) {
            ForEach(model.draft.attachments) { file in
                HStack(spacing: 10) {
                    GlyphView(glyph: .clip).foregroundStyle(palette.muted)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(file.name).inboxFont(.row).foregroundStyle(palette.ink).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                            .inboxFont(.meta).foregroundStyle(palette.faint)
                    }
                    Spacer(minLength: 0)
                    Button {
                        Task { await model.removeAttachment(file.id) }
                    } label: {
                        GlyphView(glyph: .close).foregroundStyle(palette.faint).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(file.name)")
                }
                .padding(.leading, 12)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            }
        }
        .padding(.horizontal, 5)
    }

    private func addFile(_ url: URL) async {
        let data: Data? = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }.value
        guard let data else {
            model.attachFailed("That file couldn't be read.")
            return
        }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        await model.attach(name: url.lastPathComponent, mime: mime, data: data)
    }

    private func addPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            model.attachFailed("That picture couldn't be read.")
            return
        }
        let type = item.supportedContentTypes.first
        let ext = type?.preferredFilenameExtension ?? "jpg"
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let kind = type?.conforms(to: .movie) == true ? "Video" : "Photo"
        await model.attach(name: "\(kind) \(stamp).\(ext)", mime: type?.preferredMIMEType ?? "image/jpeg", data: data)
    }

    private var band: some View {
        HStack(spacing: 0) {
            Button {
                if model.draft.isEmpty { Task { await model.putAway() } } else { askingCancel.wrappedValue = true }
            } label: {
                Text("Cancel")
                    .inboxFont(.row)
                    .foregroundStyle(palette.ink)
                    .frame(minWidth: 64, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(title)
                .inboxFont(.bandTitle, weight: 600)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Button {
                Task { await model.send() }
            } label: {
                Text(Words.send)
                    .inboxFont(.row, weight: 600)
                    .foregroundStyle(palette.isDark ? palette.ink : palette.page)
                    .padding(.horizontal, 15)
                    .frame(minWidth: 64, minHeight: 34)
                    .background(Capsule().fill(palette.isDark ? palette.raised : palette.ink))
                    .overlay(Capsule().strokeBorder(palette.isDark ? palette.hairline : .clear, lineWidth: 1))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canSend)
            .opacity(model.canSend ? 1 : 0.45)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }

    /// "Ask for a read receipt", starting as Settings says, with what it means under it.
    private var receiptOption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: $model.askReceipt) {
                Text(ReceiptWords.askToggle).inboxFont(.row).foregroundStyle(palette.ink)
            }
            .tint(palette.accent)
            .accessibilityIdentifier("compose-ask-receipt")
            Text(ReceiptWords.askHint)
                .inboxFont(.meta)
                .foregroundStyle(palette.faint)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 20)
        .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 20) }
    }

    /// .fld: a 58 pt faint label, 10 to the value, 11 above and below, a hairline under.
    private func field<V: View>(_ label: String, focus target: ComposeFocus? = nil, @ViewBuilder value: () -> V) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label)
                    .inboxFont(.row)
                    .foregroundStyle(palette.faint)
                    .frame(minWidth: 58, alignment: .leading)
                    .fixedSize()
                    .accessibilityHidden(true)
                value()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if let target { focus = target }
            }
            Hairline()
        }
        .padding(.horizontal, 20)
    }

    /// .tools: a hairline over the attach glyphs, "Draft saved" or what stopped the send.
    private var tools: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 2) {
                BandButton(glyph: .clip, label: "Attach a file") { pickingFile.wrappedValue = true }
                BandButton(glyph: .photo, label: "Attach a photo") { pickingPhoto.wrappedValue = true }
                if model.attaching { ProgressView().controlSize(.small).padding(.leading, 6) }
                Spacer(minLength: 8)
                if let error = model.error {
                    Text(error)
                        .inboxFont(.meta)
                        .foregroundStyle(palette.danger)
                        .multilineTextAlignment(.trailing)
                } else if let status = model.statusLine {
                    Text(status)
                        .inboxFont(.meta)
                        .foregroundStyle(palette.faint)
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 18)
            .frame(minHeight: 44)
        }
        .background(palette.page)
    }
}

/// Suggested recipients floating directly under the field being edited.
struct RecipientSuggestions: View {
    let field: RecipientField
    @Bindable var model: ComposeModel
    let choose: (PersonSuggestion) -> Void
    @Environment(\.palette) private var palette

    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        let items = model.suggestions(for: field)
        if !items.isEmpty {
            let rows = VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, person in
                    Button {
                        choose(person)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            if let name = person.displayName {
                                Text(name)
                                    .inboxFont(.row, weight: 500)
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text(person.address)
                                    .inboxFont(.meta)
                                    .foregroundStyle(palette.faint)
                                    .lineLimit(1)
                            } else {
                                Text(person.address)
                                    .inboxFont(.row)
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SuggestionRowStyle())
                    .accessibilityLabel(person.accessibilityLabel)
                    .accessibilityIdentifier("compose-suggestion-\(index)")
                    if index < items.count - 1 {
                        Hairline().padding(.leading, 14)
                    }
                }
            }

            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            .frame(maxHeight: 200)
            .clipShape(Self.shape)
            .glass(in: Self.shape, fallback: palette.raised)
            .overlay(Self.shape.strokeBorder(palette.hairline, lineWidth: 1))
            .shadow(color: palette.isDark ? .clear : palette.shadow.opacity(0.24), radius: 12, y: 6)
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
    }
}

private struct SuggestionRowStyle: ButtonStyle {
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? palette.selected : .clear)
    }
}

/// One address line (To, Cc, Bcc), a view of its own: a key typed redraws this field and
/// nothing else of the sheet.
struct AddressField: View {
    let label: String
    @Bindable var model: ComposeModel
    let text: ReferenceWritableKeyPath<ComposeModel, String>

    var body: some View {
        TextField("", text: Binding(get: { model[keyPath: text] }, set: { model[keyPath: text] = $0 }))
            .inboxFont(.row)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .autocorrectionDisabled()
            .accessibilityLabel(label)
            .accessibilityIdentifier("compose-\(label.lowercased())")
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.emailAddress)
            #endif
    }
}

/// Visual preview of the account's rich signature (logo + formatted text + clickable links) inside
/// the composer, matching what Crypt sends as the HTML alternative.
public struct ComposeSignatureView: View {
    public let signature: RichSignature
    public var onRemove: (() -> Void)?
    @Environment(\.palette) private var palette

    public init(signature: RichSignature, onRemove: (() -> Void)? = nil) {
        self.signature = signature
        self.onRemove = onRemove
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            content
            Spacer(minLength: 4)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.faint)
                        .frame(width: 24, height: 24)
                        .background(palette.fill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove signature from this message")
                .accessibilityIdentifier("compose-signature-remove")
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
        .accessibilityIdentifier("compose-rich-signature")
    }

    @ViewBuilder private var content: some View {
        switch signature.placement {
        case .leading:
            HStack(alignment: .center, spacing: 12) {
                logoView
                textBlock
            }
        case .above:
            VStack(alignment: .leading, spacing: 8) {
                logoView
                textBlock
            }
        case .below:
            VStack(alignment: .leading, spacing: 8) {
                textBlock
                logoView
            }
        }
    }

    @ViewBuilder private var logoView: some View {
        if let img = signature.image, let cg = Self.decodeImage(img.data) {
            let maxW: CGFloat = signature.placement == .leading ? 120 : 180
            let w = min(CGFloat(max(1, img.width)), maxW)
            let h = w * CGFloat(max(1, img.height)) / CGFloat(max(1, img.width))
            Image(decorative: cg, scale: 2.0)
                .resizable()
                .scaledToFit()
                .frame(width: w, height: h)
                .fixedSize()
                .accessibilityLabel(img.alt.isEmpty ? "Signature logo" : img.alt)
        }
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            let trimmed = signature.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Text(ThreadStyle.display(trimmed))
                    .font(.system(size: 14))
                    .foregroundStyle(palette.ink)
                    .tint(palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let validLinks = signature.links.compactMap { l -> (String, URL)? in
                guard let normalized = l.normalizedURL, let url = URL(string: normalized) else { return nil }
                let title = l.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return (title.isEmpty ? normalized : title, url)
            }
            if !validLinks.isEmpty {
                Text(Self.linksString(validLinks))
                    .font(.system(size: 14))
                    .tint(palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func linksString(_ links: [(String, URL)]) -> AttributedString {
        var out = AttributedString()
        for (idx, item) in links.enumerated() {
            if idx > 0 { out += AttributedString(" · ") }
            var piece = AttributedString(item.0)
            piece.link = item.1
            piece.underlineStyle = .single
            out += piece
        }
        return out
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}
