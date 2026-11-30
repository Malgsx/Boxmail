import Foundation
import Testing
@testable import InboxAPI

/// Decodes the answers in api.md. Fixtures named *_doc.json are the doc's examples with only the
/// `[…]` and `, …]` elisions removed (their `"…":"…"` keys are kept, as unknown fields);
/// *_full.json, *_rows.json, answer_opened.json and answer_unknown.json are constructed from the
/// Rust types. The rest are verbatim.
@Suite struct AnswerDecodingTests {
    @Test func directoryAsDocumented() throws {
        guard case .directory(let d) = try Fixture.answer("answer_directory_doc.json") else { Issue.record("not Directory"); return }
        #expect(d.revision == 30)
        #expect(d.network == .unknown)
        #expect(d.accounts.count == 1)
        let a = try #require(d.accounts.first)
        #expect(a.id == "alpha")
        #expect(a.info.hue == 220)
        #expect(a.inventory.ofAbout == 5)
        #expect(a.rights.canSend && a.rights.remoteWrites)
        #expect(a.rights.mark == .remote)
        #expect(a.sync == .idle) // missing in the doc: defaulted
        #expect(a.extra["…"] == .string("…"))
        #expect(d.boxes.first?.id == "alpha:g:l:INBOX")
        #expect(d.boxes.first?.count == Count(total: 3, unread: 3))
        #expect(d.unified.first?.id == .inboxes)
        #expect(d.unified.first?.isUnified == true)
        #expect(d.inbox.unread == 4)
        #expect(d.providerInbox == nil)
    }

    @Test func directoryFromRustTypes() throws {
        guard case .directory(let d) = try Fixture.answer("answer_directory_full.json") else { Issue.record("not Directory"); return }
        #expect(d.network == .metered)
        #expect(d.failedSignIn?.fault == "consentDenied")
        #expect(d.repaired?["kind"] == .string("rebuilt"))
        #expect(d.accounts.map(\.id) == ["alpha", "beta", "gamma", "delta"])
        #expect(d.accounts[0].sync == .retry(cause: .rateLimited(seconds: 30), delay: 30.5))
        #expect(d.accounts[1].sync == .syncing(pages: 3))
        #expect(d.accounts[2].sync == .idle)
        if case .unknown(let name, _) = d.accounts[3].sync { #expect(name == "Hibernating") } else { Issue.record("unknown sync") }
        let a = d.accounts[0]
        #expect(a.trouble?.reason == "networkGone")
        #expect(a.inventory.eta?.messagesLeft == 37800)
        #expect(a.inventory.paused == "meteredNetwork")
        #expect(a.rights.star == .localOnly && a.rights.archive == .refused && a.rights.trash == .other("SomethingNew"))
        #expect(a.backfill == .partial)
        #expect(a.identities.first?.isDefault == true)
        #expect(a.sendLimit == 19088743)
        #expect(a.extra["write_rights"] != nil && a.extra["google_client"] == .string("Personal"))
        let label = d.boxes[0]
        #expect(label.parent == "alpha:g:l:Label_6" && label.leaf == "Inbox app" && label.depth == 1)
        #expect(label.color?.background == "#fb4c2f")
        #expect(label.provider?.total == 40)
        #expect(d.boxes(of: "alpha").count == 2)
    }

    @Test func viewAsDocumented() throws {
        guard case .view(let page) = try Fixture.answer("answer_view_doc.json") else { Issue.record("not View"); return }
        #expect(page.revision == 30 && page.rowsTotal == 3 && page.next == nil)
        #expect(page.clock?.offsetS == -18000 && page.clock?.fixedOffset == nil)
        let row = try #require(page.conversations.first)
        #expect(row.key == ConversationKey(account: "alpha", id: "alpha:g:t:1a2258345d000013"))
        #expect(row.facts.id == row.key.id) // facts.id is the conversation id
        #expect(row.facts.unread && row.facts.unreadCount == 1)
        #expect(row.facts.senderAddress == "beta@fixture-alias.invalid")
        #expect(row.people.first?.sender == true)
        #expect(row.mailboxes == ["alpha:g:l:INBOX", "alpha:g:l:UNREAD"])
        #expect(page.sections.first?.id == "important")
        #expect(page.tabs.first?.unread == 3)
        #expect(page.activeTab == "important")
    }

    @Test func viewRowKinds() throws {
        guard case .view(let page) = try Fixture.answer("answer_view_rows.json") else { Issue.record("not View"); return }
        #expect(page.rows.count == 6)
        #expect(page.clock?.fixedOffset == -18000 && page.clock?.hour12 == true)
        guard case .heading(let key, let label, let count) = page.rows[0] else { Issue.record("heading"); return }
        #expect(key == "h:Today" && label == "Today" && count == 2)
        guard case .stack(let stack) = page.rows[2] else { Issue.record("stack"); return }
        #expect(stack.archivable && stack.senders == ["GitHub"])
        guard case .member(let member, let stackID, let last) = page.rows[3] else { Issue.record("member"); return }
        #expect(member.key.id == "alpha:g:t:2" && stackID == "updates" && last)
        guard case .more(let section, let hidden) = page.rows[4] else { Issue.record("more"); return }
        #expect(section == "important" && hidden.total == 9)
        guard case .unknown(let name, let data) = page.rows[5] else { Issue.record("unknown row"); return }
        #expect(name == "Banner" && data?["text"] != nil)
        #expect(page.conversations.count == 2)
        #expect(page.next == "c:30:20")
        let q = ViewQuery(epoch: 2).next(after: page)
        #expect(q?.after == "c:30:20" && q?.epoch == 2)
    }

    @Test func textStateFragment() throws {
        struct Fragment: Decodable { let text: TextState; let content: ContentState }
        let f = try JSONDecoder().decode(Fragment.self, from: Fixture.data("reader_text_state.json"))
        #expect(f.text == .notFetched(partsKnown: false))
        #expect(f.content == .notLoaded)
    }

    @Test func hydrated() throws {
        #expect(try Fixture.answer("answer_hydrated.json") == .hydrated)
    }

    @Test func readerWithBodies() throws {
        guard case .readerWithBodies(let r) = try Fixture.answer("answer_reader_with_bodies.json") else { Issue.record("not ReaderWithBodies"); return }
        #expect(r.page.title == "Fixture letter 3" && r.page.revision == 37 && r.page.total == 1)
        let m = try #require(r.page.messages.first)
        #expect(m.text == .here)
        #expect(m.content == .loaded)
        #expect(m.id == MessageID("alpha:g:m:1a2258345d000013"))
        #expect(m.header.text == "Body of letter 3, sent by the stand-in.\r\n\r\n")
        #expect(m.header.from.address == "beta@fixture-alias.invalid")
        #expect(m.header.parts.first?.id == "gpart:" && m.header.parts.first?.cached == true)
        #expect(m.header.sizeEstimate == 385)
        #expect(m.header.attachments.isEmpty && m.header.fetchable)
        #expect(r.bodies.count == 1)
        #expect(r.bodies[0].message == m.id && r.bodies[0].html == nil)
        #expect(r.page.messagesNeedingHydrate.isEmpty)
    }

    @Test func action() throws {
        #expect(try Fixture.answer("answer_action.json") == .action(3))
    }

    @Test func undone() throws {
        #expect(try Fixture.answer("answer_undone.json") == .undone)
    }

    @Test func draftBegun() throws {
        guard case .draft(let d) = try Fixture.answer("answer_draft_begin.json") else { Issue.record("not Draft"); return }
        #expect(d.server == .local)
        #expect(d.id == "9fd59d86-5c8a-4cc6-8d0a-27dd5f834dd5" && d.account == "alpha" && d.revision == 1)
        #expect(d.mode == .new && d.from == "alpha@inbox-fixture.invalid")
        #expect(d.fields == DraftFields())
    }

    @Test func draftSaved() throws {
        guard case .draft(let d) = try Fixture.answer("answer_draft_saved.json") else { Issue.record("not Draft"); return }
        #expect(d.server == .pending && d.revision == 2)
        #expect(d.fields.to == ["beta@inbox-fixture.invalid"] && d.fields.subject == "From the phone")
    }

    @Test func submission() throws {
        guard case .submission(let o) = try Fixture.answer("answer_submission.json") else { Issue.record("not Submission"); return }
        #expect(o.id == 6 && o.state == "held" && o.isHeld)
        #expect(o.waiting?.reason == "held" && o.waiting?.nextTryMs == 1795925765427)
        #expect(o.draft.revision == 2 && o.draft.refs.isEmpty) // the doc elides the draft's tail
        #expect(o.mid.hasSuffix("@inbox-fixture.invalid"))
        #expect(o.failure == nil && o.progress == nil)
    }

    @Test func arrivals() throws {
        guard case .arrivals(let p) = try Fixture.answer("answer_arrivals.json") else { Issue.record("not Arrivals"); return }
        #expect(p.last == 18)
        let a = try #require(p.items.first)
        #expect(a.seq == 18 && a.message == "beta:g:m:1a225846d37001c6" && a.key.id == "beta:g:t:1a225846d37001c6")
        #expect(a.arrivedMs == 1795925765909 && a.dateMs == 1795925765431)
    }

    @Test func searchPage() throws {
        guard case .searchPage(let p) = try Fixture.answer("answer_search_page_doc.json") else { Issue.record("not SearchPage"); return }
        #expect(p.revision == 39 && p.top == 2 && p.total == 10 && !p.more && p.indexing == 0)
        let hit = try #require(p.hits.first)
        #expect(hit.row.facts.subject == "From the phone" && !hit.server)
        let match = try #require(hit.matches.addresses.first)
        #expect(match.ranges.first?.start == 12 && match.ranges.first?.end == 19)
        let range = try #require(match.ranges.first?.range(in: match.address))
        #expect(match.address[range] == "fixture")
    }

    @Test func attachment() throws {
        let f = try JSONDecoder().decode(AttachmentFile.self, from: Fixture.data("answer_attachment.json"))
        #expect(f.bytes == 1234 && f.path == "/api/files/<id>" && f.savedTo == nil)
        #expect(f.isServiceDownload)
    }

    @Test func opened() throws {
        guard case .opened(let o) = try Fixture.answer("answer_opened.json") else { Issue.record("not Opened"); return }
        #expect(o.undo == 12 && o.reader.failure == .offline && o.reader.focus == "alpha:g:m:1")
    }

    @Test func unknownAnswerIsKept() throws {
        guard case .unknown(let name, let data) = try Fixture.answer("answer_unknown.json") else { Issue.record("not unknown"); return }
        #expect(name == "Teleported" && data?["to"] == .string("mars"))
        #expect(try InboxClient.answer(from: Data(#"{"answer":"Brand New"}"#), head: .init(status: 200)) == .unknown(name: "Brand New", data: nil))
    }

    @Test func serviceInfo() throws {
        let info = try JSONDecoder().decode(ServiceInfo.self, from: Fixture.data("info.json"))
        #expect(info.protocol == 1 && !info.local && !info.remoteEnabled && info.remoteURL == nil)
        #expect(info.version == "0.1.0 · development")
    }

    @Test func helloFrame() throws {
        guard case .hello(let h) = try JSONDecoder().decode(ServiceEvent.self, from: Fixture.data("hello.json")) else {
            Issue.record("not hello"); return
        }
        #expect(h.protocol == 1 && h.accountCount == 2 && h.server == "s_4f2a9c1e0b7d6a33" && h.meshRevision == 14)
    }

    @Test func draftServerStates() throws {
        func s(_ json: String) throws -> DraftServer { try JSONDecoder().decode(DraftServer.self, from: Data(json)) }
        #expect(try s(#"{"Saved":{"revision":3,"at_ms":9}}"#) == .saved(revision: 3, atMs: 9))
        #expect(try s(#"{"Waiting":{"reason":"offline","next_try_ms":null}}"#) == .waiting(reason: "offline", nextTryMs: nil))
        #expect(try s(#"{"Off":{"why":"readOnly"}}"#) == .off(why: "readOnly"))
        #expect(try s(#"{"Conflict":{"remote_at_ms":5}}"#) == .conflict(remoteAtMs: 5))
        #expect(try s(#""DeletedElsewhere""#) == .deletedElsewhere)
        #expect(try s(#""SentElsewhere""#) == .sentElsewhere)
        #expect(try s(#""Saving""#) == .saving)
        #expect(try s(#""Teleporting""#) == .unknown(name: "Teleporting", data: nil))
    }

    @Test func idsDoNotMix() throws {
        // Distinct types: this would not compile — let m: MessageID = ConversationID("x")
        let c = ConversationID("alpha:g:t:1")
        let m = MessageID("alpha:g:m:1")
        #expect(c.rawValue != m.rawValue)
        #expect(try JSONEncoder().encode(m) == Data(#""alpha:g:m:1""#))
        #expect(try JSONDecoder().decode(OperationID.self, from: Data("3")) == 3)
    }
}
