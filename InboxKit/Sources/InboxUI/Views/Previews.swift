#if DEBUG
import SwiftUI

// Previews for every screen in light and dark. PreviewProvider rather than #Preview, so this
// builds where Xcode's preview macros aren't installed.

@MainActor
private func demoModel(_ scenario: DemoMailService.Scenario = .standard) -> InboxModel {
    InboxModel(service: DemoMailService(options: .init(scenario: scenario, latency: .zero, bodyDelay: .seconds(2))))
}

private struct Both<Content: View>: View {
    let content: () -> Content
    var body: some View {
        content().inboxTheme().preferredColorScheme(.light).previewDisplayName("Light")
        content().inboxTheme().preferredColorScheme(.dark).previewDisplayName("Dark")
    }
}

struct ConnectScreen_Previews: PreviewProvider {
    static var previews: some View {
        Both { ConnectScreen { _ in nil } }
    }
}

struct InboxList_Previews: PreviewProvider {
    static var previews: some View {
        Both { InboxRootView(service: DemoMailService(options: .init(latency: .zero))) }
    }
}

struct Conversation_Previews: PreviewProvider {
    struct Host: View {
        let modelState: State<InboxModel>
        var model: InboxModel { modelState.wrappedValue }
        init() { modelState = State(initialValue: demoModel()) }
        var body: some View {
            MailboxView(model: model, onSettings: {})
                .task {
                    await model.start()
                    if let row = model.rows.first(where: { $0.subject == "Pip's party on Saturday" }) { await model.open(row) }
                }
        }
    }
    static var previews: some View { Both { Host() } }
}

struct LoadingAndFailedBodies_Previews: PreviewProvider {
    struct Host: View {
        let modelState: State<InboxModel>
        var model: InboxModel { modelState.wrappedValue }
        let subject: String
        init(subject: String) {
            modelState = State(initialValue: demoModel())
            self.subject = subject
        }
        var body: some View {
            MailboxView(model: model, onSettings: {})
                .task {
                    await model.start()
                    if let row = model.rows.first(where: { $0.subject == subject }) { await model.open(row) }
                }
        }
    }
    static var previews: some View {
        Both { Host(subject: "Flaky sync test on CI") }
        Both { Host(subject: "Saturday?") }
    }
}

struct Folders_Previews: PreviewProvider {
    struct Host: View {
        let modelState: State<InboxModel>
        var model: InboxModel { modelState.wrappedValue }
        init() { modelState = State(initialValue: demoModel()) }
        var body: some View {
            MailboxView(model: model, onSettings: {})
                .task { await model.start(); model.drawerOpen = true }
        }
    }
    static var previews: some View { Both { Host() } }
}

struct Reply_Previews: PreviewProvider {
    struct Host: View {
        let modelState: State<InboxModel>
        var model: InboxModel { modelState.wrappedValue }
        init() { modelState = State(initialValue: demoModel()) }
        var body: some View {
            Group {
                if let compose = model.compose { ComposeSheet(model: compose) } else { Color.clear }
            }
            .task {
                await model.start()
                if let row = model.rows.first(where: { $0.subject == "Pip's party on Saturday" }) {
                    await model.reply(to: row.id)
                    model.compose?.body = "Side gate, got it. We'll be there by 3:30 with balloons, and I've sent Ana the map"
                    await model.compose?.saveNow()
                }
            }
        }
    }
    static var previews: some View { Both { Host() } }
}

struct Undo_Previews: PreviewProvider {
    struct Host: View {
        let modelState: State<InboxModel>
        var model: InboxModel { modelState.wrappedValue }
        init() { modelState = State(initialValue: demoModel()) }
        var body: some View {
            MailboxView(model: model, onSettings: {})
                .task {
                    await model.start()
                    if let row = model.rows.first(where: { $0.subject == "Lunch?" }) {
                        await model.archive(row.id, subject: row.subject)
                    }
                }
        }
    }
    static var previews: some View { Both { Host() } }
}

struct States_Previews: PreviewProvider {
    static var previews: some View {
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .empty, latency: .zero))) }
            .previewDisplayName("Empty")
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .firstSync, latency: .zero))) }
            .previewDisplayName("First sync")
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .offline, latency: .zero))) }
            .previewDisplayName("Offline")
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .signInNeeded, latency: .zero))) }
            .previewDisplayName("Sign in again")
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .listFails, latency: .zero))) }
            .previewDisplayName("Failed load")
        Both { InboxRootView(service: DemoMailService(options: .init(scenario: .notPaired, latency: .zero))) }
            .previewDisplayName("Not paired")
    }
}

struct LargeType_Previews: PreviewProvider {
    static var previews: some View {
        InboxRootView(service: DemoMailService(options: .init(latency: .zero)))
            .environment(\.dynamicTypeSize, .accessibility3)
            .previewDisplayName("Accessibility 3")
    }
}
#endif
