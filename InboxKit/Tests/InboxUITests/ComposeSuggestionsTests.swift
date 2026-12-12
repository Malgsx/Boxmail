import Foundation
import Testing
@testable import InboxUI

/// Controllable sleep for testing debounce and cancellation without real-time delays.
private actor SleepGate {
    struct Waiter {
        let id: UUID
        let duration: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var waiters: [Waiter] = []
    private(set) var requestedDurations: [Duration] = []
    private(set) var cancelledCount = 0

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                enqueue(Waiter(id: id, duration: duration, continuation: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func enqueue(_ waiter: Waiter) {
        requestedDurations.append(waiter.duration)
        waiters.append(waiter)
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            cancelledCount += 1
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    func pendingCount() -> Int { waiters.count }

    func releaseNext() {
        guard !waiters.isEmpty else { return }
        let waiter = waiters.removeFirst()
        waiter.continuation.resume()
    }
}

/// Service stub focused on `people(matching:account:limit:)`.
private actor PeopleStubService: MailService {
    struct Call: Sendable, Equatable {
        let query: String
        let account: AccountID?
        let limit: Int
    }

    private(set) var calls: [Call] = []
    private var handler: @Sendable (String, AccountID?, Int) async throws -> [PersonSuggestion]

    init(_ handler: @escaping @Sendable (String, AccountID?, Int) async throws -> [PersonSuggestion]) {
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (String, AccountID?, Int) async throws -> [PersonSuggestion]) {
        self.handler = handler
    }

    func people(matching query: String, account: AccountID?, limit: Int) async throws -> [PersonSuggestion] {
        calls.append(Call(query: query, account: account, limit: limit))
        return try await handler(query, account, limit)
    }

    func directory() async throws -> MailDirectory { throw MailError("unused") }
    func connection() async -> ConnectionState { ConnectionState(macName: nil, status: .notPaired) }
    func listPage(place: Place, tab: ListTab?, after cursor: PageCursor?, limit: Int) async throws -> ListPage { throw MailError("unused") }
    func conversation(_ id: ConversationID) async throws -> Conversation { throw MailError("unused") }
    func reloadBody(_ message: MessageID, in conversation: ConversationID) async throws -> MessageBody { throw MailError("unused") }
    func setRead(_ ids: [ConversationID], read: Bool) async throws {}
    func setStarred(_ id: ConversationID, starred: Bool) async throws {}
    func archive(_ id: ConversationID) async throws -> UndoToken { throw MailError("unused") }
    func trash(_ id: ConversationID) async throws -> UndoToken { throw MailError("unused") }
    func undo(_ token: UndoToken) async throws {}
    func search(_ query: String, limit: Int) async throws -> [ListRow] { [] }
    func newDraft(_ kind: DraftKind) async throws -> Draft { throw MailError("unused") }
    func draft(_ id: DraftID) async throws -> Draft { throw MailError("unused") }
    func saveDraft(_ draft: Draft) async throws -> Draft { draft }
    func discardDraft(_ id: DraftID) async throws {}
    func send(_ draft: Draft) async throws -> OutgoingHold { throw MailError("unused") }
    func undoSend(_ id: OutgoingID) async throws -> Draft { throw MailError("unused") }
    func changes() async -> AsyncStream<MailChange> { AsyncStream { $0.finish() } }
}

/// Latch for holding a specific async lookup so a newer lookup can overtake it.
private actor LookupLatch {
    private var continuation: CheckedContinuation<[PersonSuggestion], Never>?
    private var started = false

    func wait() async -> [PersonSuggestion] {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func hasStarted() -> Bool { started }

    func finish(with result: [PersonSuggestion]) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}

@MainActor
private func waitUntil(_ tries: Int = 200, _ check: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<tries {
        if await check() { return true }
        await Task.yield()
    }
    return await check()
}

private func blankDraft(from: String = "me@northwind.example") -> Draft {
    Draft(id: DraftID("d1"), accountID: AccountID("work"), fromName: "Me", fromAddress: from)
}

@Suite @MainActor struct ComposeSuggestionsTests {
    @Test func debounceCancelsPreviousLookupBeforeCallingService() async {
        let gate = SleepGate()
        let service = PeopleStubService { query, _, _ in
            [PersonSuggestion(name: "Malik Osei", address: "\(query)@example.com")]
        }
        let model = ComposeModel(
            draft: blankDraft(),
            service: service,
            parent: nil,
            saveDelay: .seconds(60),
            suggestionSleep: { try await gate.sleep($0) }
        )

        #expect(model.suggestionDelay == .milliseconds(150))

        model.toText = "m"
        #expect(await waitUntil { await gate.pendingCount() == 1 })
        #expect(await service.calls.isEmpty)

        model.toText = "ma"
        #expect(await waitUntil {
            let cancelled = await gate.cancelledCount
            let pending = await gate.pendingCount()
            return cancelled == 1 && pending == 1
        })
        #expect(await service.calls.isEmpty)

        await gate.releaseNext()
        #expect(await waitUntil { model.suggestions.count == 1 })

        let calls = await service.calls
        #expect(calls.count == 1)
        #expect(calls[0].query == "ma")
        #expect(calls[0].account == nil)
        #expect(await gate.requestedDurations == [.milliseconds(150), .milliseconds(150)])
        #expect(model.suggestionField == .to)
        #expect(model.suggestions == [PersonSuggestion(name: "Malik Osei", address: "ma@example.com")])
    }

    @Test func lateAnswerFromEarlierLookupIsIgnored() async {
        let slowFirst = LookupLatch()
        let maya = PersonSuggestion(name: "Maya Lin", address: "maya@example.com")
        let malik = PersonSuggestion(name: "Malik Osei", address: "malik@example.com")

        let service = PeopleStubService { query, _, _ in
            if query == "m" {
                return await slowFirst.wait()
            }
            return [maya]
        }
        let model = ComposeModel(draft: blankDraft(), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        model.toText = "m"
        #expect(await waitUntil { await slowFirst.hasStarted() })

        model.toText = "ma"
        #expect(await waitUntil { model.suggestions == [maya] })

        // First lookup completes late; it must not overwrite the newer result.
        await slowFirst.finish(with: [malik])
        await Task.yield()
        await Task.yield()

        #expect(model.suggestions == [maya])
        #expect(model.suggestionField == .to)
    }

    @Test func choosingSuggestionReplacesCurrentTokenAndKeepsEarlierRecipients() async {
        let malik = PersonSuggestion(name: "Malik Osei", address: "malik@example.com")
        let service = PeopleStubService { _, _, _ in [malik] }
        let model = ComposeModel(draft: blankDraft(), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        // Single token
        model.toText = "mal"
        #expect(await waitUntil { model.suggestions == [malik] })
        model.chooseSuggestion(malik)
        #expect(model.toText == "malik@example.com")
        #expect(model.suggestions.isEmpty)
        #expect(model.suggestionField == nil)
        #expect(model.hasRecipient)
        #expect(model.draft.to == ["malik@example.com"])

        // Multiple recipients with earlier display-name entry kept intact
        let maya = PersonSuggestion(name: "Maya Lin", address: "maya@example.com")
        await service.setHandler { _, _, _ in [maya] }
        model.toText = "Ana Duarte <ana@x.example>, may"
        #expect(await waitUntil { model.suggestions == [maya] })
        #expect(await service.calls.last?.query == "may")

        model.chooseSuggestion(maya)
        #expect(model.toText == "Ana Duarte <ana@x.example>, maya@example.com")
        #expect(model.suggestions.isEmpty)
        #expect(model.draft.to == ["Ana Duarte <ana@x.example>", "maya@example.com"])
    }

    @Test func leavesOutAlreadyAddedAddressesAndSenderAndCapsAtFive() async {
        let hits = [
            PersonSuggestion(name: "Me", address: "ME@northwind.example"),
            PersonSuggestion(name: "Ana Duarte", address: "ANA@x.example"),
            PersonSuggestion(name: "Bob Reyes", address: "bob@x.example"),
            PersonSuggestion(name: "Cara Kim", address: "cara@x.example"),
            PersonSuggestion(name: "One", address: "one@example.com"),
            PersonSuggestion(name: "One Dup", address: "ONE@example.com"),
            PersonSuggestion(name: "Two", address: "two@example.com"),
            PersonSuggestion(name: "Three", address: "three@example.com"),
            PersonSuggestion(name: "Four", address: "four@example.com"),
            PersonSuggestion(name: "Five", address: "five@example.com"),
            PersonSuggestion(name: "Six", address: "six@example.com"),
        ]
        let service = PeopleStubService { _, _, _ in hits }
        let model = ComposeModel(draft: blankDraft(from: "me@northwind.example"), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        model.ccText = "bob@x.example"
        model.bccText = "Cara <cara@x.example>"
        model.toText = "Ana Duarte <ana@x.example>, x"

        #expect(await waitUntil { model.suggestions.count == 5 })
        #expect(model.suggestions.map(\.address) == [
            "one@example.com",
            "two@example.com",
            "three@example.com",
            "four@example.com",
            "five@example.com",
        ])
    }

    @Test func failedLookupShowsNothingAndNeverSetsError() async {
        let malik = PersonSuggestion(name: "Malik Osei", address: "malik@example.com")
        let service = PeopleStubService { query, _, _ in
            if query == "mal" { return [malik] }
            throw MailError("The Mac isn't reachable.")
        }
        let model = ComposeModel(draft: blankDraft(), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        model.toText = "mal"
        #expect(await waitUntil { model.suggestions == [malik] })

        model.toText = "malx"
        #expect(await waitUntil { model.suggestions.isEmpty })
        #expect(model.suggestionField == nil)
        #expect(model.error == nil)
    }

    @Test func ccAndBccFieldsSuggestAndReplaceIndependently() async {
        let malik = PersonSuggestion(name: "Malik Osei", address: "malik@example.com")
        let samira = PersonSuggestion(name: "Samira Patel", address: "samira@example.com")
        let service = PeopleStubService { query, _, _ in
            query == "mal" ? [malik] : [samira]
        }
        let model = ComposeModel(draft: blankDraft(), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        model.toText = "ana@x.example"
        model.ccText = "bob@x.example, mal"
        #expect(await waitUntil { model.suggestionField == .cc && model.suggestions == [malik] })
        #expect(model.suggestions(for: .cc) == [malik])
        #expect(model.suggestions(for: .to).isEmpty)
        #expect(model.suggestions(for: .bcc).isEmpty)

        model.chooseSuggestion(malik, in: .cc)
        #expect(model.ccText == "bob@x.example, malik@example.com")
        #expect(model.toText == "ana@x.example")
        #expect(model.draft.cc == ["bob@x.example", "malik@example.com"])

        model.bccText = "sam"
        #expect(await waitUntil { model.suggestionField == .bcc && model.suggestions == [samira] })
        #expect(model.suggestions(for: .bcc) == [samira])
        #expect(model.suggestions(for: .cc).isEmpty)

        model.chooseSuggestion(samira, in: .bcc)
        #expect(model.bccText == "samira@example.com")
        #expect(model.draft.bcc == ["samira@example.com"])
        #expect(model.suggestions.isEmpty)
    }

    @Test func clearsOnEmptyTokenFocusLossAndCompleteMatchingAddress() async {
        let malik = PersonSuggestion(name: "Malik Osei", address: "malik@example.com")
        let service = PeopleStubService { _, _, _ in [malik] }
        let model = ComposeModel(draft: blankDraft(), service: service, parent: nil, saveDelay: .seconds(60), suggestionDelay: .zero)

        // Blank / trailing comma triggers no lookup.
        model.toText = "   "
        await Task.yield()
        #expect(await service.calls.isEmpty)
        #expect(model.suggestions.isEmpty)

        model.toText = "mal"
        #expect(await waitUntil { model.suggestions == [malik] })

        // Trailing comma clears immediately.
        model.toText = "mal, "
        #expect(model.suggestions.isEmpty)
        #expect(model.suggestionField == nil)

        // Losing focus clears suggestions.
        model.toText = "mal"
        #expect(await waitUntil { model.suggestions == [malik] })
        model.focusChanged(to: .body)
        #expect(model.suggestions.isEmpty)
        #expect(model.suggestionField == nil)

        // Complete address that matches a hit disappears.
        model.toText = "MALIK@example.com"
        await Task.yield()
        await Task.yield()
        #expect(model.suggestions.isEmpty)
        #expect(model.suggestionField == nil)
    }

    @Test func demoMailServiceReturnsConversationAndFixedPeople() async throws {
        let service = demo()
        let ana = try await service.people(matching: "ana", account: nil, limit: 5)
        #expect(ana.first?.name == "Ana Duarte")
        #expect(ana.first?.accessibilityLabel == "Ana Duarte, \(ana.first!.address)")

        // Diacritic folding matches Tomás Ortega.
        let tomas = try await service.people(matching: "tomas", account: nil, limit: 5)
        #expect(tomas.contains { $0.name == "Tomás Ortega" })

        // Fixed example.com people are available even in the empty scenario.
        let empty = demo(.empty)
        let mal = try await empty.people(matching: "mal", account: nil, limit: 5)
        #expect(mal.contains { $0.address == "malik@example.com" && $0.name == "Malik Osei" })

        // Unnamed suggestion uses address as accessibility label.
        #expect(PersonSuggestion(name: "", address: "x@example.com").accessibilityLabel == "x@example.com")
        #expect(PersonSuggestion(name: "x@example.com", address: "x@example.com").accessibilityLabel == "x@example.com")
    }
}