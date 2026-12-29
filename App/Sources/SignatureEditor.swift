import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import WebKit
import InboxUI

struct SignatureEditor: View {
    let account: Account
    let service: any MailService

    @Environment(\.dismiss) private var dismiss
    @State private var draft = RichSignature()
    @State private var original = RichSignature()
    @State private var needsMigration = false
    @State private var loaded = false
    @State private var loadError: String?
    @State private var saving = false
    @State private var saveError: String?
    @State private var confirmingClear = false
    @State private var editingLink: SignatureLink?
    @State private var picked: PhotosPickerItem?
    @State private var importingFile = false
    @State private var preparing = false
    @State private var imageError: String?
    @State private var rawImageData: Data?
    @State private var size = 120

    private var hasChanges: Bool { needsMigration || draft != original }
    private var invalidLogoLink: Bool {
        guard let url = draft.image?.linkURL, !url.isEmpty else { return false }
        return normalizedLink(url) == nil
    }

    var body: some View {
        Form {
            if loaded {
                editor
            } else if let loadError {
                Text(loadError)
                Button("Try again") { Task { await load() } }
            } else {
                ProgressView("Loading signature…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(saving || preparing)
        .navigationTitle(account.address.isEmpty ? account.name : account.address)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Save") { Task { await save() } }
                        .disabled(!loaded || preparing || !hasChanges || invalidLogoLink)
                }
            }
        }
        .task { if !loaded { await load() } }
        .sheet(item: $editingLink) { link in
            SignatureLinkEditor(link: link, isNew: !draft.links.contains { $0.id == link.id }) { updated in
                if let index = draft.links.firstIndex(where: { $0.id == updated.id }) {
                    draft.links[index] = updated
                } else {
                    draft.links.append(updated)
                }
            }
        }
        .alert("Couldn’t save signature", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    @ViewBuilder private var editor: some View {
        if !draft.isEmpty {
            Section("Preview") {
                SignaturePreview(signature: normalizedDraft)
            }
        }
        Section {
            TextEditor(text: $draft.text)
                .frame(minHeight: 110)
                .accessibilityIdentifier("signature-text")
        } header: {
            Text("Signature text")
        } footer: {
            Text(verbatim: "Type your signature. You can also write inline links like [Website](https://example.com) or add them below.")
        }
        Section("Hyperlinks") {
            ForEach(draft.links) { link in
                Button { editingLink = link } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(link.label.isEmpty ? link.url : link.label).bold().foregroundStyle(.primary)
                        Text(link.url).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { draft.links.remove(atOffsets: $0) }
            Button { editingLink = SignatureLink() } label: {
                Label("Add hyperlink", systemImage: "link.badge.plus")
            }
        }
        imageSection
        Section {
            if !draft.isEmpty || !original.isEmpty {
                Button("Clear signature", role: .destructive) { confirmingClear = true }
                    .confirmationDialog("Clear this signature on your paired Mac?", isPresented: $confirmingClear,
                                        titleVisibility: .visible) {
                        Button("Clear signature", role: .destructive) {
                            Task { await save(clear: true) }
                        }
                    }
            }
        } footer: {
            Text("Signatures are saved on your paired Mac. Switching to another Mac uses that Mac’s signature.")
        }
    }

    private var imageSection: some View {
        let photosTitle = draft.image == nil ? "Choose from Photos" : "Replace from Photos"
        return Section {
            if let image = draft.image {
                HStack(spacing: 12) {
                    if let thumbnail = UIImage(data: image.data) {
                        Image(uiImage: thumbnail).resizable().scaledToFit()
                            .frame(width: 64, height: 54)
                            .accessibilityLabel(image.alt.isEmpty ? "Logo" : image.alt)
                    } else {
                        Text("Can’t display this image.").foregroundStyle(.red)
                    }
                    Text("\(image.width) × \(image.height) pt · \(ByteCountFormatter.string(fromByteCount: Int64(image.data.count), countStyle: .file))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Picker("Size", selection: Binding(get: { size }, set: resize)) {
                    Text("Small").tag(80)
                    Text("Medium").tag(120)
                    Text("Large").tag(160)
                }
                .pickerStyle(.segmented)
                Picker("Position", selection: $draft.placement) {
                    Text("Above").tag(SignatureImagePlacement.above)
                    Text("Beside").tag(SignatureImagePlacement.leading)
                    Text("Below").tag(SignatureImagePlacement.below)
                }
                .pickerStyle(.segmented)
                LabeledContent("Link logo to") {
                    TextField("https://example.com", text: Binding(
                        get: { draft.image?.linkURL ?? "" },
                        set: { draft.image?.linkURL = $0.isEmpty ? nil : $0 }
                    ))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
                }
                if invalidLogoLink {
                    Text("Enter a website or mailto: link, or leave the field blank.")
                        .font(.footnote).foregroundStyle(.red)
                }
                LabeledContent("Alt text") {
                    TextField("Describe the image", text: Binding(
                        get: { draft.image?.alt ?? "" }, set: { draft.image?.alt = $0 }
                    ), axis: .vertical).multilineTextAlignment(.trailing)
                }
            }
            PhotosPicker(selection: $picked, matching: .images) {
                Label(photosTitle, systemImage: "photo")
            }
            Button { importingFile = true } label: {
                Label(draft.image == nil ? "Choose from Files" : "Replace from Files", systemImage: "folder")
            }
            if preparing { ProgressView("Preparing image…") }
            if let imageError { Text(imageError).font(.footnote).foregroundStyle(.red) }
            if draft.image != nil {
                Button("Remove image", role: .destructive) {
                    draft.image = nil
                    rawImageData = nil
                    imageError = nil
                    size = 120
                }
            }
        } header: {
            Text("Logo / image")
        } footer: {
            Text("Attached inline so recipients see it without blocked images (PNG or JPEG, auto-sized under 256 KB).")
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            prepare(width: size) { try await item.loadTransferable(type: Data.self) }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.png, .jpeg, .gif, .heic, .image]) { result in
            prepare(width: size) {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: url)
            }
        }
    }

    private func resize(_ width: Int) {
        guard var image = draft.image else { return }
        if let rawImageData {
            prepare(width: width) { rawImageData }
        } else {
            image.height = max(1, Int((Double(image.height) * Double(width) / Double(max(1, image.width))).rounded()))
            image.width = width
            draft.image = image
            size = width
        }
    }

    private func prepare(width: Int, read: @escaping @Sendable () async throws -> Data?) {
        preparing = true
        imageError = nil
        Task {
            defer { preparing = false }
            do {
                let (raw, image) = try await Task.detached(priority: .userInitiated) {
                    guard let raw = try await read(),
                          let image = SignatureImage.prepare(from: raw, maxDisplayWidth: width) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return (raw, image)
                }.value
                rawImageData = raw
                size = width
                var replacement = image
                replacement.alt = draft.image?.alt ?? ""
                replacement.linkURL = draft.image?.linkURL
                draft.image = replacement
            } catch {
                imageError = "Couldn’t open or resize this image. Try another file, such as a PNG or JPEG."
            }
        }
    }

    private func load() async {
        loadError = nil
        // A missing remote signature can invalidate the cache during the fetch.
        let local = Signature.rich(for: account.id) ?? RichSignature(text: Signature.text(for: account.id))
        do {
            let remote = try await service.signature(for: account.id)
            draft = remote ?? local
            original = draft
            // The live service also returns legacy phone-only text until its first save.
            needsMigration = !draft.isEmpty && (remote == nil || Signature.legacy(for: account.id) == draft)
            if let width = draft.image?.width {
                size = width < 100 ? 80 : width <= 140 ? 120 : 160
            }
            loaded = true
        } catch {
            loadError = "Couldn’t load your signature. \(error.localizedDescription)"
        }
    }

    private var normalizedDraft: RichSignature {
        var value = draft
        if let link = value.image?.linkURL { value.image?.linkURL = normalizedLink(link) }
        return value
    }

    private func save(clear: Bool = false) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let value = normalizedDraft
        do {
            try await service.saveSignature(clear || value.isEmpty ? nil : value, for: account.id)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

private func normalizedLink(_ input: String) -> String? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = SignatureLink(url: value).normalizedURL { return url }
    let host = value.prefix { !"/?#".contains($0) }
    guard host.contains("."), !host.contains(":"), !host.contains("@"),
          !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
    return SignatureLink(url: "https://" + value).normalizedURL
}

private struct SignatureLinkEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var link: SignatureLink
    let isNew: Bool
    let save: (SignatureLink) -> Void

    var body: some View {
        let url = normalizedLink(link.url)
        let label = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
        NavigationStack {
            Form {
                Section {
                    TextField("Label", text: $link.label, prompt: Text("LinkedIn or Website"))
                    TextField("URL", text: $link.url, prompt: Text("https://example.com"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    if !link.url.isEmpty && url == nil {
                        Text("Enter a website or mailto: link.").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(isNew ? "Add hyperlink" : "Edit hyperlink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let url else { return }
                        save(SignatureLink(id: link.id, label: label, url: url))
                        dismiss()
                    }
                    .disabled(label.isEmpty || url == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SignaturePreview: View {
    let signature: RichSignature
    @State private var height: CGFloat = 44

    var body: some View {
        SignatureWebView(signature: signature, height: $height)
            .frame(height: height)
    }
}

private struct SignatureWebView: UIViewRepresentable {
    let signature: RichSignature
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        guard context.coordinator.rendered != signature else { return }
        context.coordinator.rendered = signature
        web.loadHTMLString(SignatureBuilder.previewHTML(for: signature), baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var rendered: RichSignature?
        let height: Binding<CGFloat>

        init(height: Binding<CGFloat>) { self.height = height }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Measure the body, which can shrink below the previous viewport height.
            webView.evaluateJavaScript("document.body.offsetHeight + 16") { [weak self] value, _ in
                if let points = value as? NSNumber {
                    self?.height.wrappedValue = CGFloat(points.doubleValue)
                }
            }
        }
    }
}
