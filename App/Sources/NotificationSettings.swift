import SwiftUI
import UIKit
import InboxPush
import InboxUI

/// Settings › Notifications: the switch, previews, each account's choice, and VIPs. The choices
/// are kept on the Mac with this iPhone's registration, where the notifier applies them.
struct NotificationsSection: View {
    let accounts: [Account]
    private var coordinator: NotificationCoordinator { NotificationCoordinator.shared }
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            if coordinator.isDemo {
                Text("Not available in the demo.").foregroundStyle(.secondary)
            } else if !coordinator.available {
                Text("Available once this iPhone is connected to your Mac.").foregroundStyle(.secondary)
            } else {
                Toggle("Allow Notifications", isOn: Binding(get: { coordinator.on }, set: { on in Task { await coordinator.setEnabled(on) } }))
                if coordinator.denied {
                    Button("Turn On in iPhone Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                }
                if coordinator.on {
                    Toggle("Show Previews", isOn: Binding(get: { coordinator.prefs.previews }, set: { v in coordinator.update { $0.previews = v } }))
                    ForEach(accounts) { account in
                        NavigationLink {
                            AccountNotificationsView(account: account)
                        } label: {
                            LabeledContent(account.name, value: summary(account))
                        }
                    }
                    NavigationLink {
                        VIPListView()
                    } label: {
                        LabeledContent("VIPs", value: coordinator.prefs.vip.isEmpty ? "None" : "\(coordinator.prefs.vip.count)")
                    }
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            if let problem = coordinator.problem {
                Text(problem)
            } else if coordinator.available && coordinator.on {
                Text(coordinator.prefs.previews
                     ? "Alerts show the sender and subject, which pass through Apple's push service on the way here. Turn off Show Previews to say only \"New message\"."
                     : "Alerts say only \"New message\" and the account; no sender or subject leaves your Mac.")
            } else if coordinator.denied {
                Text("Notifications for Box Mail are off in iPhone Settings.")
            }
        }
    }

    private func summary(_ account: Account) -> String {
        let a = coordinator.prefs.account(account.id.rawValue)
        return a.enabled ? a.alerts.title : "Off"
    }
}

/// One account: on or off, and which mail alerts.
private struct AccountNotificationsView: View {
    let account: Account
    private var coordinator: NotificationCoordinator { NotificationCoordinator.shared }

    private var current: PushPreferences.Account { coordinator.prefs.account(account.id.rawValue) }

    private func set(_ change: (inout PushPreferences.Account) -> Void) {
        var a = current
        change(&a)
        coordinator.update { $0.set(a, for: account.id.rawValue) }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Notifications", isOn: Binding(get: { current.enabled }, set: { v in set { $0.enabled = v } }))
            } footer: {
                Text(account.address)
            }
            if current.enabled {
                Section("Alert Me About") {
                    ForEach(PushPreferences.Alerts.allCases, id: \.self) { choice in
                        Button {
                            set { $0.alerts = choice }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.title).foregroundStyle(.primary)
                                    Text(choice.detail).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if current.alerts == choice {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .accessibilityAddTraits(current.alerts == choice ? .isSelected : [])
                    }
                }
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Senders that always alert, whatever their account's choice.
private struct VIPListView: View {
    private var coordinator: NotificationCoordinator { NotificationCoordinator.shared }
    private let newAddress = State(initialValue: "")
    private let note = State<String?>(initialValue: nil)

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("name@example.com", text: newAddress.projectedValue)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(!PushPreferences.looksLikeAddress(PushPreferences.normalized(newAddress.wrappedValue)))
                }
            } footer: {
                Text(note.wrappedValue ?? "Mail from these senders always alerts, unless notifications or their account are off. In a conversation, More › Notify Me About This Sender adds its sender.")
            }
            if !coordinator.prefs.vip.isEmpty {
                Section("VIPs") {
                    ForEach(coordinator.prefs.vip, id: \.self) { address in
                        Text(address)
                    }
                    .onDelete { offsets in
                        let gone = offsets.map { coordinator.prefs.vip[$0] }
                        coordinator.update { p in gone.forEach { p.removeVIP($0) } }
                    }
                }
            }
        }
        .navigationTitle("VIPs")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        let address = PushPreferences.normalized(newAddress.wrappedValue)
        if coordinator.prefs.isVIP(address) {
            note.wrappedValue = "That sender is already in your VIP list."
            return
        }
        let before = coordinator.prefs.vip.count
        coordinator.update { $0.addVIP(address) }
        if coordinator.prefs.vip.count == before {
            note.wrappedValue = "The VIP list is full."
            return
        }
        note.wrappedValue = nil
        newAddress.wrappedValue = ""
    }
}
