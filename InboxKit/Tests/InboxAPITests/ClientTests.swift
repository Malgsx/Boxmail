import Foundation
import Testing
@testable import InboxAPI

@Suite struct ClientTests {
    @Test func infoAcceptsProtocolOne() async throws {
        let stub = StubTransport([.data(200, try Fixture.data("info.json"))])
        let info = try await client(stub).info()
        #expect(info.protocol == 1)
        let request = try #require(stub.recorded.first)
        #expect(request.url?.absoluteString == "https://route.tunnel.example/api/info")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-123")
    }

    @Test func infoRefusesOtherProtocols() async throws {
        let body = Data(#"{"version":"9.0","protocol":2,"remote":{"enabled":true,"url":"https://x.example"},"local":false}"#)
        let stub = StubTransport([.data(200, body)])
        await #expect {
            _ = try await client(stub).info()
        } throws: { error in
            if case InboxError.unsupportedProtocol(2) = error { return (error as? InboxError)?.isFinal == true }
            return false
        }
    }

    @Test func commandIsPostedWithBearer() async throws {
        let stub = StubTransport([.data(200, try Fixture.data("answer_action.json"))])
        let op = try await client(stub, base: "https://proxy.example/inbox/").submitMail(
            ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013"), scope: "alpha:g:l:INBOX", revision: 30, action: .archive)
        #expect(op == 3)
        let request = try #require(stub.recorded.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://proxy.example/inbox/api/command")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-123")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Origin") == nil)
        #expect(try JSONValue.parse(request.httpBody ?? Data()) == Fixture.json("command_submit_mail.json"))
    }

    @Test func faultIsThrown() async throws {
        let stub = StubTransport([.data(200, Data(#"{"fault":"Stale"}"#))])
        await #expect {
            _ = try await client(stub).directory()
        } throws: { ($0 as? InboxError)?.fault == .stale }
    }

    @Test func undoMailAcceptsQueuedCompensationAndImmediateUndo() async throws {
        let stub = StubTransport([
            .data(200, try Fixture.data("answer_action.json")),
            .data(200, try Fixture.data("answer_undone.json")),
        ])
        let c = client(stub)
        try await c.undoMail(3)
        try await c.undoMail(3)
        #expect(stub.recorded.count == 2)
        for request in stub.recorded {
            #expect(try JSONValue.parse(request.httpBody ?? Data()) == Fixture.json("command_undo_mail.json"))
        }
    }

    @Test func invalidOriginsAreRefusedBeforeSending() async throws {
        let denied = ["http://mail.example", "http://localhost:49790", "http://127.0.0.1",
                      "https://user:password@mail.example"]
        for base in denied {
            let stub = StubTransport([])
            let c = client(stub, base: base)
            await #expect {
                _ = try await c.info()
            } throws: { error in
                if case InboxError.invalidServiceURL = error { return true }
                return false
            }
            #expect(stub.recorded.isEmpty)
            #expect(await !c.isHealthy())
        }
    }

    @Test func explicitLoopbackHTTPIsDebugOnly() async throws {
        let stub = StubTransport([.data(200, try Fixture.data("info.json"))])
        let c = client(stub, base: "http://127.0.0.1:49790")
        #if DEBUG
        _ = try await c.info()
        #expect(stub.recorded.first?.url?.absoluteString == "http://127.0.0.1:49790/api/info")
        #else
        await #expect {
            _ = try await c.info()
        } throws: { error in
            if case InboxError.invalidServiceURL = error { return true }
            return false
        }
        #expect(stub.recorded.isEmpty)
        #endif
    }

    @Test func wrongAnswerKindIsAnError() async throws {
        let stub = StubTransport([.data(200, Data(#"{"answer":"Undone"}"#))])
        await #expect {
            _ = try await client(stub).directory()
        } throws: { error in
            if case InboxError.unexpectedAnswer("Directory", "Undone") = error { return true }
            return false
        }
    }

    @Test func networkErrorsAreWrapped() async throws {
        let stub = StubTransport([.fail(URLError(.notConnectedToInternet))])
        await #expect {
            _ = try await client(stub).directory()
        } throws: { error in
            if case InboxError.transport(let inner) = error { return (inner as? URLError)?.code == .notConnectedToInternet }
            return false
        }
    }

    @Test func tokenProviderFailureIsFinal() async throws {
        struct NoSession: Error {}
        let c = InboxClient(baseURL: URL(string: "https://x.example")!, transport: StubTransport([])) { throw NoSession() }
        await #expect {
            _ = try await c.directory()
        } throws: { ($0 as? InboxError)?.isFinal == true }
    }

    /// The doc's two-round-trip open: reader, Hydrate the message whose text is not here, reader.
    @Test func openConversationHydrates() async throws {
        let notFetched = try String(decoding: Fixture.data("answer_reader_with_bodies.json"), as: UTF8.self)
            .replacingOccurrences(of: #""text":"Here""#, with: #""text":{"NotFetched":{"parts_known":false}}"#)
        let stub = StubTransport([
            .data(200, Data(notFetched)),
            .data(200, try Fixture.data("answer_hydrated.json")),
            .data(200, try Fixture.data("answer_reader_with_bodies.json")),
        ])
        let key = ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013")
        let r = try await client(stub).openConversation(key)
        #expect(r.page.messages.first?.text == .here)
        let bodies = try stub.recorded.map { try JSONValue.parse($0.httpBody ?? Data()) }
        #expect(bodies.count == 3)
        #expect(bodies[1] == (try Fixture.json("command_hydrate.json")))
    }

    @Test func openConversationSkipsRefusedHydrate() async throws {
        let notFetched = try String(decoding: Fixture.data("answer_reader_with_bodies.json"), as: UTF8.self)
            .replacingOccurrences(of: #""text":"Here""#, with: #""text":{"NotFetched":{"parts_known":true}}"#)
        let stub = StubTransport([.data(200, Data(notFetched)), .data(200, Data(#"{"fault":"Offline"}"#))])
        let r = try await client(stub).openConversation(ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013"))
        #expect(r.page.messages.first?.text == .notFetched(partsKnown: true))
        #expect(stub.recorded.count == 2)
    }

    @Test func attachmentDownloadPrefixesBaseURL() async throws {
        let answer = Data(#"{"answer":{"Attachment":{"name":"report.pdf","mime":"application/pdf","detected":null,"bytes":5,"path":"/api/files/0123456789abcdef0123456789abcdef","saved_to":null}}}"#)
        let stub = StubTransport([.data(200, answer), .file(200, Data("%PDF-"))])
        let got = try await client(stub, base: "https://proxy.example/inbox").downloadAttachment(
            ConversationKey(account: "alpha", id: "alpha:g:t:1"), message: "alpha:g:m:1", part: "gpart:1")
        defer { try? FileManager.default.removeItem(at: got.location.deletingLastPathComponent()) }
        #expect(got.location.lastPathComponent == "report.pdf")
        #expect(try Data(contentsOf: got.location) == Data("%PDF-"))
        let download = stub.recorded[1]
        #expect(download.url?.absoluteString == "https://proxy.example/inbox/api/files/0123456789abcdef0123456789abcdef")
        #expect(download.httpMethod == "GET")
        #expect(download.value(forHTTPHeaderField: "Authorization") == "Bearer tok-123")
    }

    @Test func spentDownloadIsFileGone() async throws {
        let stub = StubTransport([.file(404, Data())])
        await #expect {
            _ = try await client(stub).download("/api/files/abc")
        } throws: { error in
            if case InboxError.fileGone = error { return true }
            return false
        }
    }

    @Test func onlyServiceFilePathsDownload() async throws {
        let c = client(StubTransport([]))
        for path in ["/Users/me/Library/attachment.pdf", "https://evil.example/api/files/x", "/api/files/../info", "/api/files/"] {
            await #expect {
                _ = try await c.download(path)
            } throws: { error in
                if case InboxError.notDownloadable = error { return true }
                return false
            }
        }
        #expect(try c.url(forServicePath: "/api/files/ab12").absoluteString == "https://route.tunnel.example/api/files/ab12")
    }

    @Test func attachBytesOverPracticalCeilingIsRefusedLocally() async throws {
        let stub = StubTransport([])
        let tooBig = Data(count: InboxLimits.maxAttachBytes + 1)
        await #expect {
            _ = try await client(stub).attachBytes(draft: "d", name: "big.bin", mime: "application/octet-stream", bytes: tooBig)
        } throws: { error in
            if case InboxError.requestTooLarge = error { return true }
            return false
        }
        #expect(stub.recorded.isEmpty)
        let ceiling: Int = InboxLimits.maxAttachBytes
        #expect(ceiling > 24_000_000)
        #expect(ceiling < 25_200_000)
        // The largest allowed payload, base64'd, still fits the frame with its envelope.
        let encoded: Int = (InboxLimits.maxAttachBytes + 2) / 3 * 4
        #expect(encoded + 1024 < InboxLimits.frameLimit)
    }

    @Test func healthNeedsNoToken() async throws {
        let stub = StubTransport([.data(200, Data(#"{"healthy":true}"#))])
        let c = InboxClient(baseURL: URL(string: "https://x.example")!, transport: stub) { throw CancellationError() }
        #expect(await c.isHealthy())
        #expect(stub.recorded.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }
}

@Suite struct EventStreamTests {
    let fast = ReconnectPolicy(initialDelay: 0.001, maxDelay: 0.002)
    let helloReady = Data("data: {\"type\":\"hello\",\"protocol\":1,\"version\":\"v\",\"local\":false,\"account_count\":1}\n\ndata: {\"type\":\"ready\"}\n\n")

    @Test func reconnectMeansRefreshThenUnauthorizedEnds() async throws {
        let stub = StubTransport([
            .stream(200, [try Fixture.data("events.sse")]),
            .stream(503, []),
            .stream(200, [helloReady]),
            .stream(401, []),
        ])
        var got: [ServiceEvent] = []
        var ending: (any Error)?
        do {
            for try await event in client(stub).events(policy: fast) { got.append(event) }
        } catch {
            ending = error
        }
        if case .unauthorized? = ending as? InboxError {} else { Issue.record("expected 401 to end the stream, got \(String(describing: ending))") }
        // 10 frames from the first connection, then its disconnect, the 503's disconnect, then the
        // next connection's hello and ready with the synthetic refresh, and its disconnect.
        let expectedCount = 16
        try #require(got.count == expectedCount)
        #expect(got[10] == .disconnected(retryIn: 0.001))
        #expect(got[11] == .disconnected(retryIn: 0.002))
        guard case .hello = got[12] else { Issue.record("hello after reconnect"); return }
        #expect(got[13] == .ready)
        #expect(got[14] == .refreshRequired(missed: 0))
        // The first connection's ready was not followed by a synthetic refresh.
        #expect(got[2] != .refreshRequired(missed: 0))
        let request = try #require(stub.recorded.first)
        #expect(request.url?.path == "/api/events")
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-123")
        #expect(stub.recorded.count == 4)
    }

    @Test func repeatedBadFramesAskForOneRefresh() async throws {
        var frames = helloReady
        for _ in 0..<20 { frames += Data("data: {\"type\":\"notice\",\"notice\":17}\n\n".utf8) }
        frames += Data("data: not json\n\n".utf8)
        frames += Data("data: {\"type\":\"brand_new\",\"x\":1}\n\n".utf8)
        let stub = StubTransport([.stream(200, [frames]), .stream(401, [])])
        var got: [ServiceEvent] = []
        do {
            for try await event in client(stub).events(policy: fast) { got.append(event) }
        } catch {}
        let refreshes = got.filter { if case .refreshRequired = $0 { return true } else { return false } }
        #expect(refreshes == [.refreshRequired(missed: 1)], "21 unreadable frames made \(refreshes.count) refreshes")
        #expect(got.contains { if case .unknown(type: "brand_new", _) = $0 { return true } else { return false } },
                "a type this client doesn't know is passed on, not refreshed for")
    }

    @Test func helloWithAnotherProtocolEndsTheStream() async throws {
        let stub = StubTransport([.stream(200, [Data("data: {\"type\":\"hello\",\"protocol\":2,\"version\":\"v\",\"local\":false,\"account_count\":0}\n\n")])])
        var count = 0
        await #expect {
            for try await _ in client(stub).events(policy: fast) { count += 1 }
        } throws: { error in
            if case InboxError.unsupportedProtocol(2) = error { return true }
            return false
        }
        #expect(count == 0)
        #expect(stub.recorded.count == 1)
    }

    @Test func cancellingStops() async throws {
        let stub = StubTransport(Array(repeating: .stream(200, [helloReady]), count: 1000))
        let c = client(stub)
        let task = Task {
            var n = 0
            for try await _ in c.events(policy: ReconnectPolicy(initialDelay: 0.01, maxDelay: 0.01)) {
                n += 1
                if n == 4 { break }
            }
            return n
        }
        #expect(try await task.value == 4)
    }
}
