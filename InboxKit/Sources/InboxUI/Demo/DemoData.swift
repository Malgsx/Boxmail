import Foundation

/// The mockups' synthetic mail, dated relative to "now" so it reads as the mockup does at any
/// hour: the mockup's 11:41 is now, its 11:26 fifteen minutes ago.
struct DemoConversation: Sendable {
    enum Split: Sendable { case important, other }
    var id: ConversationID
    var account: AccountID
    var subject: String
    /// The row's who: "Ana, me".
    var senders: String
    var messages: [Message]
    var split: Split
    var labels: Set<LabelID> = []
    var inInbox = true
    var starred = false
    var trashed = false
    var spam = false
    var hasDraft = false
    /// Bodies the demo "fetches" a moment after the conversation opens.
    var pending: [MessageID: MessageBody] = [:]
    /// Bodies that fail on first load, then load on Try again.
    var failsOnce: [MessageID: MessageBody] = [:]

    var date: Date { messages.last?.date ?? .distantPast }
    var unread: Bool { messages.contains(where: \.unread) }
    var preview: String { messages.last?.preview ?? "" }
    var hasAttachment: Bool { messages.contains { !$0.attachments.isEmpty } }
}

enum DemoData {
    static let work = AccountID("work")
    static let personal = AccountID("personal")
    static let family = AccountID("family")
    static let clients = LabelID("work/clients")
    static let receipts = LabelID("work/receipts")
    static let travel = LabelID("work/travel")

    /// Synthetic, as the demo's mail is: New message writes from Work without asking.
    static func accounts() -> [Account] {
        [
            Account(id: work, name: "Work", address: "jordan@northwind.example", kind: .google,
                    labels: [MailLabel(id: clients, name: "Clients"), MailLabel(id: receipts, name: "Receipts"), MailLabel(id: travel, name: "Travel")],
                    synthetic: true),
            Account(id: personal, name: "Personal", address: "jordan@postbox.example", kind: .imap, readOnly: true, synthetic: true),
            Account(id: family, name: "Family", address: "jordan@cloudbox.example", kind: .imap, synthetic: true),
        ]
    }

    /// A stable made-up address: "sasha@cloudbox.example".
    static func address(_ name: String) -> String {
        let first = name.split(separator: " ").first.map { $0.lowercased() } ?? "hello"
        let clean = first.filter { $0.isLetter && $0.isASCII }
        let domains = ["cloudbox", "fastpost", "mailhaven"]
        let pick = name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 997 } % domains.count
        return "\(clean.isEmpty ? "hello" : clean)@\(domains[pick]).example"
    }

    /// The mockup's 11:41 is `now`; "hh:mm" today is that many minutes earlier, `days` before.
    static func at(_ hhmm: String, daysAgo days: Int = 0, now: Date) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        let minutes = (11 * 60 + 41) - (parts[0] * 60 + parts[1])
        return now.addingTimeInterval(-Double(minutes) * 60 - Double(days) * 86_400)
    }

    /// Mail for the link-card screens: a link to a page above a signature that has no "--"
    /// line (as formatted mail turns to text), and a message that is that signature alone.
    static func linkSamples(now: Date) -> [DemoConversation] {
        let signature = "Riley Stone\nBusiness Analyst\n555-010-0199 <tel:555-010-0199> |\nriley@northwind.example\n<mailto:riley@northwind.example>\n <http://www.social.example/in/rileystone/>"
        func one(_ id: String, _ subject: String, _ text: String, minutes: TimeInterval) -> DemoConversation {
            let cid = ConversationID(id)
            let message = Message(id: MessageID(id + ".1"), fromName: "Riley Stone", fromAddress: "riley@northwind.example",
                                  toLine: "to me", date: now.addingTimeInterval(-minutes * 60), unread: true,
                                  preview: text.split(separator: "\n").first.map(String.init) ?? text, body: .text(text))
            return DemoConversation(id: cid, account: work, subject: subject, senders: "Riley Stone", messages: [message], split: .important)
        }
        return [
            one("link1", "The tablet for the team", "This is the one I'd order for the team, have a look:\nhttps://www.apple.com/ipad-air/\n\n" + signature, minutes: 2),
            one("link2", "hi", signature, minutes: 4),
        ]
    }

    static let technology = LabelID("work/technology")

    /// Mail for the ask box: three Linear notification threads in Work (6, 5 and 3 messages,
    /// 14 in all), for "move my Linear emails to Technology".
    static func linearSamples(now: Date) -> [DemoConversation] {
        func thread(_ id: String, _ subject: String, count: Int, minutes: TimeInterval) -> DemoConversation {
            let cid = ConversationID(id)
            let messages = (1...count).map { i in
                let text = "\(subject)\n\nUpdate \(i) of \(count) from the team's tracker."
                return Message(id: MessageID("\(id).\(i)"), fromName: "Linear", fromAddress: "updates@linear.example",
                               toLine: "to me", date: now.addingTimeInterval(-(minutes + Double(count - i) * 7) * 60),
                               unread: i == count, preview: "Update \(i) of \(count) from the team's tracker.", body: .text(text))
            }
            return DemoConversation(id: cid, account: work, subject: subject, senders: "Linear", messages: messages, split: .important)
        }
        return [
            thread("linear1", "ENG-412 Sync stalls on large folders", count: 6, minutes: 1),
            thread("linear2", "Weekly update: Mobile", count: 5, minutes: 3),
            thread("linear3", "ENG-398 Prompt bar spacing", count: 3, minutes: 5),
        ]
    }

    /// Mail the person sent, for read receipts: one for each thing the Mac can say about it
    /// beyond the standard demo's (opened, not opened yet, may be automatic).
    static func receiptSamples(now: Date) -> [DemoConversation] {
        func sent(_ id: String, _ subject: String, to people: [(String, String)], minutes: TimeInterval, text: String) -> DemoConversation {
            let cid = ConversationID(id)
            var m = Message(id: MessageID(id + ".1"), fromName: "Jordan Lee", fromAddress: "jordan@northwind.example", isMe: true,
                            toLine: "to " + people.map { $0.0.split(separator: " ").first.map(String.init) ?? $0.0 }.joined(separator: ", "),
                            date: now.addingTimeInterval(-minutes * 60), preview: text, body: .text(text))
            m.recipients = people.map { MessageRecipient(name: $0.0, address: $0.1) }
            return DemoConversation(id: cid, account: work, subject: subject, senders: "me", messages: [m], split: .important)
        }
        return [
            sent("rcpt1", "Venue for the offsite", to: [("Ana Duarte", "ana@cloudbox.example"), ("Bob Reyes", "bob@fastpost.example"),
                                                        ("Cleo Hart", "cleo@nowhere.example")],
                 minutes: 30, text: "Two options for the venue. Which do you prefer?"),
            sent("rcpt2", "Signed contract", to: [("Priya Raman", "priya@mailhaven.example")], minutes: 50,
                 text: "Here's the signed copy for your records."),
            sent("rcpt3", "Holiday cover", to: [("Bob Reyes", "bob@fastpost.example")], minutes: 70,
                 text: "Could you cover the support rota on the 22nd?"),
            sent("rcpt4", "Old address", to: [("Lena Fischer", "lena@retired.example")], minutes: 90,
                 text: "Sending this to your old address just in case."),
            sent("rcpt5", "Agenda for Monday", to: [("Marcus Bell", "marcus@cloudbox.example")], minutes: 110,
                 text: "Agenda attached in the doc. Shout if anything's missing."),
        ]
    }

    static func conversations(now: Date) -> [DemoConversation] {
        var out: [DemoConversation] = []
        var n = 0
        func id() -> ConversationID { n += 1; return ConversationID("c\(n)") }
        func msg(_ cid: ConversationID, _ i: Int, from: String, me: Bool = false, to: String = "to me", date: Date,
                 unread: Bool = false, text: String, files: [Attachment] = []) -> Message {
            let preview = text.split(separator: "\n").first.map(String.init) ?? text
            return Message(id: MessageID("\(cid.rawValue).\(i)"), fromName: me ? "Jordan Lee" : from,
                           fromAddress: me ? "jordan@cloudbox.example" : address(from), isMe: me, toLine: to,
                           date: date, unread: unread, preview: preview, body: .text(text), attachments: files)
        }
        func single(_ who: String, _ subject: String, _ text: String, _ acct: AccountID, _ date: Date, unread: Bool,
                    split: DemoConversation.Split = .important, labels: Set<LabelID> = [], starred: Bool = false,
                    files: [Attachment] = []) {
            let cid = id()
            out.append(DemoConversation(id: cid, account: acct, subject: subject, senders: who,
                                        messages: [msg(cid, 1, from: who, date: date, unread: unread, text: text, files: files)],
                                        split: split, labels: labels, starred: starred))
        }

        // Today, as the mockup lists it. Parcelpath's notice is HTML only: its text is the HTML's words.
        single("Parcelpath", "Shipped: your Pinecone Books order", HTMLText.plain(fromHTML: DemoHTML.parcelpath),
               personal, at("11:26", now: now), unread: false)
        out[out.count - 1].messages[0].html = MessageHTML(source: DemoHTML.parcelpath)
        out[out.count - 1].messages[0].preview = "Your Pinecone Books order has shipped. It should arrive Friday."
        single("Sasha Ellis", "Sunday afternoon",
               "Mum says she can take Pip on Sunday afternoon if we want to go to the cinema.\n\nLet me know by Friday and I'll tell her.",
               family, at("11:17", now: now), unread: false)
        single("Harbor Coffee Co.", "Order 75707 confirmed",
               "Thanks for your order. Ready for pickup at 11:30.\n\nOne oat flat white, one cardamom bun.",
               personal, at("11:03", now: now), unread: true)
        single("Marcus Bell", "Lunch?",
               "Thai place or the new ramen counter? I can do 12:30.",
               work, at("10:59", now: now), unread: true)
        single("Priya Raman", "Q1 planning doc, your section",
               "Hi Jordan, I've started the Q1 planning doc and left you a few questions.\n\nMostly about the sync work: what's in, what's out, and who reviews it. No rush before Wednesday.",
               work, at("10:23", now: now), unread: true,
               files: [Attachment(id: "a-q1", name: "Q1 planning.pdf", byteCount: 1_250_000)])

        do {
            let cid = id()
            var c = DemoConversation(id: cid, account: work, subject: "Flaky sync test on CI", senders: "Marcus, Tomás", messages: [
                msg(cid, 1, from: "Tomás Ortega", to: "to me, Marcus", date: at("17:20", daysAgo: 1, now: now),
                    text: "The sync test failed again on main. Third time this week, always the same assertion."),
                msg(cid, 2, from: "Marcus Bell", to: "to Tomás, me", date: at("08:12", now: now),
                    text: "I think it's the retry. It hides the real failure and then times out."),
                msg(cid, 3, from: "Marcus Bell", to: "to Tomás, me", date: at("09:05", now: now), unread: true,
                    text: "Pinned and removed the retry. Twelve green runs in a row.\n\nI'll leave it overnight and merge in the morning if it holds."),
            ], split: .important)
            // The newest body arrives a moment after opening: the loading bars.
            c.pending[c.messages[2].id] = c.messages[2].body
            c.messages[2].body = .loading(expectedLines: 4)
            out.append(c)
        }
        do {
            let cid = id()
            var c = DemoConversation(id: cid, account: personal, subject: "Saturday?", senders: "Ana, me", messages: [
                msg(cid, 1, from: "Ana Duarte", date: at("19:02", daysAgo: 2, now: now), text: "Walk on Saturday? The coast path if the weather holds."),
                msg(cid, 2, from: "", me: true, to: "to Ana", date: at("20:15", daysAgo: 2, now: now), text: "Yes please. 9 at the car park?"),
                msg(cid, 3, from: "Ana Duarte", date: at("07:50", now: now), text: "9 works. I'll bring coffee."),
                msg(cid, 4, from: "Ana Duarte", date: at("08:35", now: now), unread: true,
                    text: "Actually the forecast says rain until 10, so maybe 10:30.\n\nSame place."),
            ], split: .important)
            // A body that fails once: "Couldn't load this message." with Try again.
            c.failsOnce[c.messages[2].id] = c.messages[2].body
            c.messages[2].body = .failed(reason: "Gmail didn't answer in time.")
            c.hasDraft = true
            out.append(c)
        }
        do {
            let cid = id()
            out.append(DemoConversation(id: cid, account: family, subject: "Pip's party on Saturday", senders: "Sasha, me", messages: [
                msg(cid, 1, from: "Sasha Ellis", date: at("18:30", daysAgo: 5, now: now),
                    text: "Are we still on for Saturday? I can bring the cake if you sort the games."),
                msg(cid, 2, from: "", me: true, to: "to Sasha", date: at("19:05", daysAgo: 5, now: now),
                    text: "Yes! Could we come a bit early to help set up?"),
                msg(cid, 3, from: "Sasha Ellis", date: at("07:35", now: now), unread: true,
                    text: "Perfect. The party starts at 4 so that's plenty of time. Come round the side gate, the front door sticks.\n\nI've attached the map for the others. Could you forward it to Ana?",
                    files: [Attachment(id: "a-map", name: "party-map.pdf", byteCount: 240 * 1024)]),
            ], split: .important))
        }
        do {
            let cid = id()
            out.append(DemoConversation(id: cid, account: work, subject: "New empty states for the notebook view", senders: "Hana, me", messages: [
                msg(cid, 1, from: "Hana Kim", date: at("16:10", daysAgo: 1, now: now),
                    text: "First pass at the empty states is in the file. Page 3 has the sync one.",
                    files: [Attachment(id: "a-empty", name: "empty-states.fig", byteCount: 3_400_000)]),
                msg(cid, 2, from: "", me: true, to: "to Hana", date: at("17:02", daysAgo: 1, now: now),
                    text: "These are much better. On page 3, \"Waiting for your first sync\" might read as stuck. What about \"Nothing here yet\"?"),
                msg(cid, 3, from: "Hana Kim", date: at("06:35", now: now),
                    text: "Good call. Updated in the same file, and I matched the spacing."),
            ], split: .important, starred: true))
        }

        // Yesterday.
        single("Tomás Ortega", "Offsite dates", "Either week works for me. Leaning towards the 14th.",
               work, at("18:12", daysAgo: 1, now: now), unread: false)
        do {
            let cid = id()
            out.append(DemoConversation(id: cid, account: personal, subject: "Keys for the weekend", senders: "Lena Fischer", messages: [
                msg(cid, 1, from: "Lena Fischer", date: at("09:10", daysAgo: 1, now: now), text: "Are you still OK to water the plants?"),
                msg(cid, 2, from: "Lena Fischer", date: at("16:40", daysAgo: 1, now: now), text: "I'll leave them with the neighbour at number 9."),
            ], split: .important))
        }

        // Older Important mail, read, so the list scrolls and pages.
        let people = ["Ana Duarte", "Marcus Bell", "Priya Raman", "Hana Kim", "Tomás Ortega", "Lena Fischer", "Sasha Ellis", "Omar Haddad", "Mei Chen", "Felix Wagner"]
        let topics = [
            ("Design review notes", "Notes from today's review are in the doc. Two open questions at the end."),
            ("Book club in December", "We're doing the short one this time. Bring snacks."),
            ("Invoice 2231", "Attached is the invoice for November. Thanks again."),
            ("Re: the bike", "It's yours if you still want it. Tyres need air."),
            ("Standup moved", "Tomorrow's standup is at 10:15 instead, the room is booked."),
            ("Photos from the weekend", "Finally sorted them. The good ones are in the shared album."),
            ("Contract draft", "Here's the draft. Section 4 is the one to read closely."),
            ("Recipe you asked for", "It's the lemon one. Don't skip the zest."),
            ("Quarterly numbers", "Up a little on last quarter. Details in the sheet."),
            ("Moving the piano", "Saturday at 2 works. Three people should do it."),
            ("Release checklist", "Checklist updated for 0.9. Signing is the slow step."),
            ("School pickup", "Can you do Thursday? I've got a late meeting."),
        ]
        let accts = [work, personal, family]
        for i in 0..<44 {
            let who = people[i % people.count]
            let t = topics[i % topics.count]
            let days = 2 + i * 2 + (i % 3)
            single(who, t.0, t.1, accts[i % 3], at("14:\(String(format: "%02d", (i * 7) % 60))", daysAgo: days, now: now), unread: false,
                   labels: i % 5 == 0 ? [clients] : [])
        }

        // Other: twelve unread, some read.
        let news = [
            ("Northwind Weekly", "This week in Northwind", "Three things we shipped, and one we didn't."),
            ("Fieldnotes", "Notes from the field: autumn issue", "Long reads for short evenings."),
            ("City Library", "Your holds are ready", "Two items are waiting at the front desk."),
            ("Trailhead Outfitters", "Winter layers are here", "Members get early access this weekend."),
            ("The Morning Brief", "Tuesday's brief", "Markets, weather and a crossword."),
            ("Pinecone Books", "New in paperback", "Six we think you'll like."),
            ("Railway Updates", "Engineering works this weekend", "Replacement buses between two stations."),
            ("Studio Yoga", "December timetable", "Two new evening classes."),
            ("Open Source Digest", "Issue 214", "Releases, talks and a few good threads."),
            ("Harbor Coffee Co.", "Your rewards", "You're two coffees from a free one."),
            ("Gallery North", "Opening night invitation", "Join us for the winter show."),
            ("Fernhill Market", "This week's veg box", "Squash, kale and the last of the apples."),
            ("Travelwise", "Fares to Lisbon dropped", "Prices for your saved trip changed."),
            ("Northwind Weekly", "Last week in Northwind", "What changed and what's next."),
            ("Pinecone Books", "Your wishlist", "One book on it is on offer."),
        ]
        for (i, item) in news.enumerated() {
            single(item.0, item.1, item.2, i % 2 == 0 ? work : personal,
                   now.addingTimeInterval(-Double(i) * 3 * 3600 - 1800), unread: i < 12, split: .other)
            if i == 0 {
                // The designed newsletter: HTML with a remote picture, its own logo and links,
                // beside the plain-text part its sender wrote.
                out[out.count - 1].messages[0].body = .text(DemoHTML.newsletterText)
                out[out.count - 1].messages[0].html = MessageHTML(source: DemoHTML.newsletter, inlineImages: [DemoHTML.logo])
                out[out.count - 1].messages[0].preview = item.2
            }
        }

        // Receipts and Travel (Work's labels, pinned as tabs).
        let receiptMail = [("Railpass", "Your e-ticket", "Your ticket for Friday is attached."),
                        ("Cloud Storage", "Receipt for November", "Thanks for your payment of 4.99."),
                        ("Taxi Co", "Your ride on Tuesday", "Trip total 18.40."),
                        ("Office Supplies Ltd", "Order dispatched", "Your order is on its way.")]
        for (i, r) in receiptMail.enumerated() {
            single(r.0, r.1, r.2, work, now.addingTimeInterval(-Double(i + 1) * 86_400 * 3), unread: false,
                   split: .other, labels: [receipts])
        }
        let trips = [("Skyway Air", "Booking confirmed: LIS", "Your flight on 14 Dec is confirmed."),
                     ("Harbour Hotel", "Your stay in Lisbon", "Check-in from 3 PM."),
                     ("Railpass", "Seat reservation", "Coach C, seat 42.")]
        for (i, t) in trips.enumerated() {
            single(t.0, t.1, t.2, work, now.addingTimeInterval(-Double(i + 1) * 86_400 * 5), unread: false,
                   split: .other, labels: [travel])
        }
        // A conversation in Spam and one in Trash so those places aren't only empty lines.
        single("Prize Desk", "You've won", "Claim your prize now.", personal, now.addingTimeInterval(-86_400 * 2), unread: false)
        out[out.count - 1].spam = true
        out[out.count - 1].inInbox = false
        single("Old Newsletter", "Final issue", "Thanks for reading all these years.", work, now.addingTimeInterval(-86_400 * 9), unread: false, split: .other)
        out[out.count - 1].trashed = true
        out[out.count - 1].inInbox = false
        return out
    }
}
