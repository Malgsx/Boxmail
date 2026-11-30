import SwiftUI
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
    private let renaming = State<Account?>(initialValue: nil)
    private let newName = State(initialValue: "")
    private let renameProblem = State<String?>(initialValue: nil)
    private let newestFirst = AppStorage(wrappedValue: MessageOrder.defaultValue, MessageOrder.key)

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
                        LabeledContent("Mac", value: macName)
                        if let address = session.macAddress {
                            LabeledContent("Address", value: address.host() ?? address.absoluteString)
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
                }
                NotificationsSection(accounts: accounts.wrappedValue)
                Section("This iPhone") {
                    LabeledContent("Name", value: session.deviceName)
                    Toggle(MessageOrder.title, isOn: newestFirst.projectedValue)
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
            .task { accounts.wrappedValue = await session.accounts() }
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
                    Task {
                        await session.forgetThisMac()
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
