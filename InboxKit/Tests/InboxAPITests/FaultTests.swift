import Foundation
import Testing
@testable import InboxAPI

@Suite struct FaultTests {
    @Test func plainKinds() throws {
        let names = ["Busy", "Offline", "AuthRequired", "Certificate", "ServerRefused", "Credentials", "ReadOnly",
                     "Stale", "Invalid", "Storage", "Full", "Closed"]
        let expected: [Fault] = [.busy, .offline, .authRequired, .certificate, .serverRefused, .credentials, .readOnly,
                                 .stale, .invalid, .storage, .full, .closed]
        for (name, fault) in zip(names, expected) {
            let decoded = try JSONDecoder().decode(Fault.self, from: Data("\"\(name)\""))
            #expect(decoded == fault)
            #expect(try JSONEncoder().encode(fault) == Data("\"\(name)\""))
        }
    }

    @Test func rateLimited() throws {
        let f = try JSONDecoder().decode(Fault.self, from: Fixture.data("fault_rate_limited.json"))
        #expect(f == .rateLimited(seconds: 30))
        #expect(f.retryAfter == 30 && f.isTransient)
    }

    @Test func provider() throws {
        let f = try JSONDecoder().decode(Fault.self, from: Fixture.data("fault_provider.json"))
        guard case .provider(let p) = f else { Issue.record("not Provider"); return }
        #expect(p.kind == .invalidRequest && p.status == 400 && p.reason == "pendingMailActions" && p.domain == "client")
        #expect(p.retryAfter == nil)
        #expect(f.code == "pendingMailActions")
    }

    @Test func unknownKinds() throws {
        #expect(try JSONDecoder().decode(Fault.self, from: Data(#""Melted""#)) == .unknown(name: "Melted", data: nil))
        let p = try JSONDecoder().decode(Fault.self, from: Data(#"{"Provider":{"kind":"Quantum","status":null,"reason":"r","domain":"d","retry_after":2}}"#))
        guard case .provider(let failure) = p else { Issue.record("not Provider"); return }
        #expect(failure.kind == .unknown("Quantum"))
    }

    /// A fault is HTTP 200 with {"fault":…}: it must be thrown, not returned.
    @Test func faultBodyThrows() throws {
        #expect {
            try InboxClient.answer(from: Fixture.data("response_fault_invalid.json"), head: .init(status: 200))
        } throws: { ($0 as? InboxError)?.fault == .invalid }
        #expect {
            try InboxClient.answer(from: Data(#"{"fault":{"RateLimited":30}}"#), head: .init(status: 200))
        } throws: { ($0 as? InboxError)?.fault == .rateLimited(seconds: 30) }
    }

    @Test func statusCodes() {
        func error(_ status: Int, _ body: String = "") -> InboxError? {
            do { _ = try InboxClient.answer(from: Data(body), head: .init(status: status)); return nil } catch { return error as? InboxError }
        }
        if case .unauthorized = error(401) {} else { Issue.record("401") }
        if case .forbidden(let why) = error(403, #"{"error":"use the app's own window"}"#) { #expect(why == "use the app's own window") } else { Issue.record("403") }
        if case .unavailable = error(503) {} else { Issue.record("503") }
        if case .httpStatus(413, _) = error(413) {} else { Issue.record("413") }
        if case .httpStatus(400, _) = error(400) {} else { Issue.record("400") }
        if case .malformedResponse = error(200, "{}") {} else { Issue.record("neither answer nor fault") }
        #expect(error(401)?.isFinal == true)
        #expect(error(503)?.isFinal == false)
    }
}
