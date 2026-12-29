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
    /// The account being renamed, kept apart from `renaming`: closing the alert clears that one,
    /// sometimes before Save runs.
    private let renameTarget = State<Account?>(initialValue: nil)
    private let renameFailed = State(initialValue: false)
    private let newestFirst = AppStorage(wrappedValue: MessageOrder.defaultValue, MessageOrder.key)
    private let asThread = AppStorage(wrappedValue: ThreadStyle.defaultValue, ThreadStyle.key)
    private let linkPreviews = AppStorage(wrappedValue: LinkPreviews.defaultValue, LinkPreviews.key)
    private let askBar = AppStorage(wrappedValue: AskBar.defaultValue, AskBar.key)
    private let defaultSender = AppStorage(wrappedValue: "", DefaultSender.key)

    init(session: AppSession) {
        self.session = session
    }

    /// Renames on the Mac, shows the new name at once, then reads the accounts again. A refusal is
    /// said in an alert, not only under the list.
    @MainActor
    private func save(_ name: String, for account: Account) async {
        renameTarget.wrappedValue = nil
        if let problem = await session.rename(account: account.id, to: name) {
            renameProblem.wrappedValue = problem
            renameFailed.wrappedValue = true
            return
        }
        renameProblem.wrappedValue = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let i = accounts.wrappedValue.firstIndex(where: { $0.id == account.id }) {
            accounts.wrappedValue[i].name = trimmed
        }
        let fresh = await session.accounts()
        if !fresh.isEmpty { accounts.wrappedValue = fresh }
    }

    private var macName: String {
        session.macName ?? session.macAddress?.host() ?? "Your server"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if session.phase == .mail && session.pairedMacs.count > 1 {
                        ForEach(session.pairedMacs) { mac in
                            MacRow(session: session, mac: mac)
                        }
                        if session.hasManualMacChoice {
                            Button("Choose automatically") {
                                Task { await session.useAutomaticMac() }
                            }
                            .font(.footnote)
                            .disabled(session.switchingToMac != nil)
                            .accessibilityIdentifier("settings-mac-automatic")
                        }
                        if let address = session.macAddress {
                            LabeledContent("Address", value: address.host() ?? address.absoluteString)
                        }
                        if let problem = session.failoverProblem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if session.phase == .mail || session.phase == .demo {
                        // On a backup Mac: "MacBook Air (backup; your Mac mini isn't answering)".
                        LabeledContent("Machine", value: session.pairedWith ?? macName)
                        if let address = session.macAddress {
                            LabeledContent("Address", value: address.host() ?? address.absoluteString)
                        }
                        if let problem = session.failoverProblem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("No machine connected.").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Paired with")
                } footer: {
                    if session.phase == .mail && session.pairedMacs.count > 1 {
                        Text("Tap a machine to make it your primary. The checkmark shows the current connection.")
                    }
                }
                if session.phase == .mail { MachineSettings(session: session) }
                if !accounts.wrappedValue.isEmpty {
                    Section {
                        ForEach(accounts.wrappedValue) { account in
                            if account.synthetic {
                                // Your Mac only renames real mail accounts.
                                LabeledContent {
                                    Text(account.address).foregroundStyle(.secondary).lineLimit(1)
                                } label: {
                                    Text(account.name)
                                }
                            } else {
                                Button {
                                    newName.wrappedValue = account.name
                                    renameTarget.wrappedValue = account
                                    renaming.wrappedValue = account
                                } label: {
                                    LabeledContent {
                                        Text(account.address).foregroundStyle(.secondary).lineLimit(1)
                                    } label: {
                                        Text(account.name).foregroundStyle(.primary)
                                    }
                                }
                                .accessibilityIdentifier("rename-\(account.id.rawValue)")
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
                if session.phase == .mail || session.phase == .demo {
                    Section {
                        NestedFolderSetting(service: session.service)
                    } header: { Text("IMAP folders") } footer: {
                        Text("Use Parent/Child in New folder or Ask. Missing parents are created automatically. Turning this off keeps existing folders on this Mac.")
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
                    guard let account = renameTarget.wrappedValue ?? renaming.wrappedValue else { return }
                    let name = newName.wrappedValue
                    Task { await save(name, for: account) }
                }
            } message: {
                Text("This is the name shown in the folders list and on conversations.")
            }
            .alert("Name not changed", isPresented: renameFailed.projectedValue) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(renameProblem.wrappedValue ?? "")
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

private struct MachineSettings: View {
    let session: AppSession

    var body: some View {
        Section {
            NavigationLink {
                ConnectMachine(session: session)
            } label: {
                Label("Connect a machine", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("settings-connect-machine")
            Picker(selection: Binding<String?>(
                get: { session.fallbackServerID },
                set: { session.setFallbackServer($0) }
            )) {
                Text("Automatic").tag(nil as String?)
                ForEach(session.fallbackCandidates) { machine in
                    Text(machine.name).tag(Optional(machine.id))
                }
            } label: {
                Label("Fallback", systemImage: "arrow.triangle.swap")
            }
            .disabled(session.fallbackCandidates.isEmpty || session.switchingToMac != nil)
            .accessibilityIdentifier("settings-fallback-machine")
        } header: {
            Text("Machines")
        } footer: {
            if session.fallbackCandidates.isEmpty {
                Text("Connect a second machine to choose a fallback.")
            } else {
                Text("If your primary machine goes offline, Box Mail tries your fallback first, then other available machines.")
            }
        }
    }
}

private struct ConnectMachine: View {
    let session: AppSession
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?
    @State private var address = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Picker("Machine", selection: $selected) {
                    Text("Choose…").tag(nil as String?)
                    ForEach(session.pairedMacs) { machine in
                        Text(machine.name).tag(Optional(machine.id))
                    }
                }
                .onChange(of: selected) { _, _ in
                    address = ""
                    message = nil
                }
                Button {
                    Task { await refresh() }
                } label: {
                    Label("Refresh machines", systemImage: "arrow.clockwise")
                }
            } footer: {
                Text("Only machines in your trusted Crypt network appear here.")
            }
            Section {
                TextField("Host or IP address (optional)", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("machine-address")
                Button("Connect") {
                    guard let selected else { return }
                    working = true
                    message = nil
                    Task {
                        let connected = await session.selectMac(selected, address: address)
                        working = false
                        if connected { dismiss() }
                        else { message = session.failoverProblem ?? "Couldn’t connect. Refresh the machine list and try again." }
                    }
                }
                .disabled(selected == nil)
                .accessibilityIdentifier("machine-connect")
            } footer: {
                Text("Leave the address blank to find the best route, or enter a direct address like 100.64.0.10:49741. Connecting makes this your primary machine.")
            }
            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
            Section("New machine") {
                Text("1. Run a compatible Crypt server on the new machine.")
                Text("2. Create an invitation on your current server. Join from the new machine using that invitation.")
                Text("3. Refresh machines above. Choose the new machine to connect, or return to Settings to set it as your fallback.")
                DisclosureGroup("Using the command line") {
                    Text("From the Box Mail project folder, run this on your current server:")
                    Text("python3 scripts/join-machine.py invite").font(.footnote.monospaced()).textSelection(.enabled)
                    Text("On the new machine, run this and paste the invitation within five minutes. Review the accounts before confirming.")
                    Text("python3 scripts/join-machine.py join").font(.footnote.monospaced()).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Connect a machine")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(working)
        .toolbar {
            if working { ToolbarItem(placement: .topBarTrailing) { ProgressView() } }
        }
        .task { await refresh() }
    }

    private func refresh() async {
        guard !working else { return }
        working = true
        defer { working = false }
        message = nil
        let refreshed = await session.refreshRoster()
        if !refreshed {
            message = "Couldn’t refresh. Showing saved machines."
        } else if session.pairedMacs.allSatisfy(\.isCurrent) {
            message = "No other machines found yet."
        }
        if !session.pairedMacs.contains(where: { $0.id == selected }) { selected = nil }
    }
}
/// A trusted machine.
private struct MacRow: View {
    let session: AppSession
    let mac: PairedMac

    private static func icon(for mac: PairedMac) -> String {
        let kind = (mac.kind ?? "").lowercased()
        let name = mac.name.lowercased()
        if kind == "portable" || kind == "laptop" { return "laptopcomputer" }
        if ["server", "linux", "vps", "headless"].contains(kind)
            || ["linux", "ubuntu", "debian", "vps", "server", "fly"].contains(where: { name.contains($0) }) {
            return "server.rack"
        }
        return "desktopcomputer"
    }

    private var status: String {
        if mac.isCurrent {
            if session.refused { return "Can't sign in" }
            if let standby = session.standby { return "Connected (\(standby))" }
            return "Connected"
        }
        let status = mac.isReachable ? "Available" : "Offline"
        if mac.isFallback { return "Fallback · " + status }
        return mac.isChosen ? "Primary · " + status : status
    }

    var body: some View {
        Button {
            Task { await session.selectMac(mac.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Self.icon(for: mac))
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mac.name).foregroundStyle(.primary)
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if session.switchingToMac == mac.id {
                    ProgressView()
                } else if mac.isCurrent {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(session.switchingToMac != nil)
        .accessibilityIdentifier("settings-mac-\(mac.id)")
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

private struct NestedFolderSetting: View {
    let service: any MailService
    @State private var enabled: Bool?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Toggle("Nested folders", isOn: Binding(get: { enabled ?? false }, set: { value in
            Task { await update(value) }
        }))
        .disabled(busy || enabled == nil)
        .task { await update(nil) }
        if failed {
            Button("Couldn’t sync with this Mac. Retry") { Task { await update(nil) } }
                .disabled(busy)
        }
    }

    private func update(_ value: Bool?) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            enabled = try await service.nestedFolders(enabled: value)
            failed = false
        } catch {
            failed = true
        }
    }
}
