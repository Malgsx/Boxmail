import SwiftUI
import PhotosUI
import InboxUI
import InboxLive

/// Settings, from the drawer: which Mac this iPhone is paired with, the iPhone's name, Sign out
/// (and Forget this Mac, for a Mac that's gone), and Acknowledgements.
struct SettingsSheet: View {
    let session: AppSession
    @Environment(\.dismiss) private var dismiss
    private let confirmingSignOut = State(initialValue: false)
    private let confirmingForget = State(initialValue: false)
    private let working = State(initialValue: false)
    private let accounts = State(initialValue: [Account]())
    private let accountsLoadFailed = State(initialValue: false)
    private let renaming = State<Account?>(initialValue: nil)
    private let newName = State(initialValue: "")
    private let renameProblem = State<String?>(initialValue: nil)
    private let newestFirst = AppStorage(wrappedValue: MessageOrder.defaultValue, MessageOrder.key)
    private let asThread = AppStorage(wrappedValue: ThreadStyle.defaultValue, ThreadStyle.key)
    private let linkPreviews = AppStorage(wrappedValue: LinkPreviews.defaultValue, LinkPreviews.key)
    private let askBar = AppStorage(wrappedValue: AskBar.defaultValue, AskBar.key)
    private let defaultSender = AppStorage(wrappedValue: "", DefaultSender.key)

    init(session: AppSession) {
        self.session = session
    }

    private var macName: String {
        session.macName ?? session.macAddress?.host() ?? "Your Mac"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Paired with") {
                    if session.phase == .mail || session.phase == .demo {
                        // On a backup Mac: "MacBook Air (backup; your Mac mini isn't answering)".
                        LabeledContent("Mac", value: session.pairedWith ?? macName)
                        if let address = session.macAddress {
                            LabeledContent("Address", value: address.host() ?? address.absoluteString)
                        }
                        if let problem = session.failoverProblem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No Mac yet.").foregroundStyle(.secondary)
                    }
                }
                if !accounts.wrappedValue.isEmpty {
                    Section {
                        ForEach(accounts.wrappedValue) { account in
                            Button {
                                newName.wrappedValue = account.name
                                renaming.wrappedValue = account
                            } label: {
                                LabeledContent {
                                    Text(account.address).foregroundStyle(.secondary).lineLimit(1)
                                } label: {
                                    Text(account.name).foregroundStyle(.primary)
                                }
                            }
                        }
                    } header: {
                        Text("Accounts")
                    } footer: {
                        Text(renameProblem.wrappedValue ?? "Tap an account to change its name.")
                    }
                } else if accountsLoadFailed.wrappedValue && (session.phase == .mail || session.phase == .demo) {
                    Section("Accounts") {
                        Text("Couldn't load accounts from your Mac.").foregroundStyle(.secondary)
                    }
                }
                if session.phase == .mail {
                    NavigationLink("Gmail & Google Workspace") {
                        GoogleAccessView(session: session)
                    }
                }
                NotificationsSection(accounts: accounts.wrappedValue)
                if BoxMailApp.feedbackOn(session) {
                    // Also here: the dock's button goes with the Ask bar, which can be off.
                    Section {
                        Button {
                            dismiss()
                            Task { @MainActor in
                                // After this sheet has gone: one sheet at a time.
                                try? await Task.sleep(for: .milliseconds(600))
                                NotificationCoordinator.shared.opener.open(.feedback)
                            }
                        } label: {
                            Label(Words.feedbackButton, systemImage: "exclamationmark.bubble")
                        }
                        .accessibilityIdentifier("settings-feedback")
                    } footer: {
                        Text("Goes to OpenCode on your Mac, where you approve any change.")
                    }
                }
                Section("This iPhone") {
                    LabeledContent("Name", value: session.deviceName)
                    Toggle(ThreadStyle.title, isOn: asThread.projectedValue)
                    Toggle(LinkPreviews.title, isOn: linkPreviews.projectedValue)
                        .disabled(!asThread.wrappedValue)
                    Toggle(MessageOrder.title, isOn: newestFirst.projectedValue)
                        .disabled(asThread.wrappedValue)
                    Toggle(AskBar.title, isOn: askBar.projectedValue)
                        .accessibilityIdentifier("ask-bar-setting")
                    if let receipts = session.receipts {
                        ReceiptSettingRow(source: receipts)
                    }
                    let senders = accounts.wrappedValue.filter { $0.canSend && !$0.synthetic }
                    if senders.count > 1 {
                        let validSelection = Binding<String>(
                            get: { senders.contains(where: { $0.id.rawValue == defaultSender.wrappedValue }) ? defaultSender.wrappedValue : "" },
                            set: { defaultSender.wrappedValue = $0 }
                        )
                        Picker(DefaultSender.title, selection: validSelection) {
                            Text(DefaultSender.ask).tag("")
                            ForEach(senders) { account in
                                Text(account.address.isEmpty ? account.name : account.address).tag(account.id.rawValue)
                            }
                        }
                        .accessibilityIdentifier("default-sender")
                    }
                }
                let owned = accounts.wrappedValue.filter { !$0.synthetic }
                if !owned.isEmpty {
                    Section {
                        ForEach(owned) { account in ProfilePictureRow(account: account) }
                    } header: {
                        Text(ProfilePictures.title)
                    } footer: {
                        Text("Shown in this app in place of the account's letter. It stays on this iPhone; people you write to don't see it.")
                    }
                }
                let signers = accounts.wrappedValue.filter { $0.canSend && !$0.synthetic }
                if !signers.isEmpty {
                    Section {
                        ForEach(signers) { account in
                            NavigationLink(account.address.isEmpty ? account.name : account.address) {
                                SignatureEditor(account: account)
                            }
                            .accessibilityIdentifier("signature-\(account.id.rawValue)")
                        }
                    } header: {
                        Text(Signature.title)
                    } footer: {
                        Text("Added under what you write in new messages, replies and forwards from that account.")
                    }
                }
                if let notice = session.notice {
                    Section {
                        Text(notice).foregroundStyle(.secondary)
                    }
                }
                if session.phase == .mail {
                    Section {
                        Button("Sign out", role: .destructive) { confirmingSignOut.wrappedValue = true }
                            .disabled(working.wrappedValue)
                        Button("Forget this Mac", role: .destructive) { confirmingForget.wrappedValue = true }
                            .disabled(working.wrappedValue)
                    } footer: {
                        Text("Signing out also removes this iPhone from your Macs. Forgetting only clears it here, for a Mac you can't reach.")
                    }
                }
                Section {
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                do {
                    accounts.wrappedValue = try await session.service.directory().accounts
                    accountsLoadFailed.wrappedValue = false
                } catch {
                    accountsLoadFailed.wrappedValue = true
                }
            }
            .alert("Account name", isPresented: Binding(get: { renaming.wrappedValue != nil }, set: { if !$0 { renaming.wrappedValue = nil } })) {
                TextField("Name", text: newName.projectedValue)
                Button("Cancel", role: .cancel) { renaming.wrappedValue = nil }
                Button("Save") {
                    guard let account = renaming.wrappedValue else { return }
                    let name = newName.wrappedValue
                    Task {
                        renameProblem.wrappedValue = await session.rename(account: account.id, to: name)
                        accounts.wrappedValue = await session.accounts()
                    }
                }
            } message: {
                Text("This is the name shown in the folders list and on conversations.")
            }
            .confirmationDialog("Sign out of \(macName)?", isPresented: confirmingSignOut.projectedValue, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    working.wrappedValue = true
                    Task {
                        let said = await session.signOut()
                        working.wrappedValue = false
                        if said == nil { dismiss() }
                    }
                }
            } message: {
                Text("You'll need a new code from your Mac to connect again.")
            }
            .confirmationDialog("Forget \(macName) on this iPhone?", isPresented: confirmingForget.projectedValue, titleVisibility: .visible) {
                Button("Forget this Mac", role: .destructive) {
                    working.wrappedValue = true
                    Task {
                        await session.forgetThisMac()
                        working.wrappedValue = false
                        dismiss()
                    }
                }
            } message: {
                Text("Your Mac will still list this iPhone until you remove it there.")
            }
        }
    }
}

private struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                Text(Acknowledgements.statement)
                Link(destination: Acknowledgements.source) {
                    Label("Crypt on GitHub", systemImage: "arrow.up.right.square")
                }
            }
            Section(Acknowledgements.licenseName) {
                Text(Acknowledgements.cryptLicenseNotice ?? Acknowledgements.noticePending)
                    .font(.footnote)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One account's signature: plain lines, kept on this iPhone.
struct SignatureEditor: View {
    let account: Account
    private let text: AppStorage<String>

    init(account: Account) {
        self.account = account
        text = AppStorage(wrappedValue: "", Signature.key(account.id))
    }

    var body: some View {
        Form {
            Section {
                TextEditor(text: text.projectedValue)
                    .frame(minHeight: 160)
                    .accessibilityIdentifier("signature-text")
            } footer: {
                Text("Leave it empty for no signature.")
            }
        }
        .navigationTitle(account.address.isEmpty ? account.name : account.address)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One account's picture: choose one from Photos, or take it off.
struct ProfilePictureRow: View {
    let account: Account
    private let picked = State<PhotosPickerItem?>(initialValue: nil)
    private let problem = State(initialValue: false)

    var body: some View {
        let has = ProfilePictures.shared.image(for: account.id) != nil
        HStack(spacing: 12) {
            if has {
                ProfilePictureView(account: account.id, side: 36)
            } else {
                Image(systemName: "person.crop.circle").font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(account.address.isEmpty ? account.name : account.address).lineLimit(1)
                if problem.wrappedValue {
                    Text("That picture couldn't be used.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            PhotosPicker(has ? "Change" : "Choose", selection: picked.projectedValue, matching: .images)
                .accessibilityIdentifier("profile-picture-\(account.id.rawValue)")
        }
        .swipeActions(edge: .trailing) {
            if has {
                Button("Remove", role: .destructive) { ProfilePictures.shared.remove(for: account.id) }
            }
        }
        .onChange(of: picked.wrappedValue) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                problem.wrappedValue = !(data.map { ProfilePictures.shared.set($0, for: account.id) } ?? false)
                picked.wrappedValue = nil
            }
        }
    }
}


/// Read capabilities from the paired service. Gmail over IMAP and Google OAuth
/// may have the same address but very different mailbox and sending rights.
private struct GoogleAccessView: View {
    let session: AppSession
    @State private var accounts: [Account] = []
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                if loading {
                    ProgressView("Checking your Mac…")
                } else if failed {
                    Text("Couldn’t check access on your Mac.")
                } else if accounts.isEmpty {
                    Text("No Google accounts connected.")
                }
                ForEach(accounts) { account in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(account.address).font(.headline)
                        LabeledContent("Connection", value: account.kind == .google ? "Google" : "IMAP")
                        LabeledContent("Mailbox", value: account.readOnly ? "Read only" : "Read and write")
                        LabeledContent("Sending", value: account.canSend ? "Available" : "Unavailable")
                    }
                }
                Button("Check again") { Task { await refresh() } }.disabled(loading)
            } header: { Text("On your paired Mac") }
            Section("Connect on your Mac") {
                Text("Add a Google account on your Mac. Sign in with Google and allow Box Mail to read and manage your mail. Then check access here.")
                Text("If you already use IMAP, signing in with Google is a separate connection. Your Workspace administrator may need to allow access.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Google access")
        .task { await refresh() }
    }

    private func refresh() async {
        loading = true
        defer { loading = false }
        do {
            accounts = try await session.service.directory().accounts.filter {
                !$0.synthetic && ($0.kind == .google || $0.address.lowercased().hasSuffix("@gmail.com")
                    || $0.address.lowercased().hasSuffix("@googlemail.com"))
            }
            failed = false
        } catch {
            accounts = []
            failed = true
        }
    }
}
