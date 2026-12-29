import Foundation
import Testing
@testable import InboxUI

/// A thread reads like a text conversation whatever the mail was written as: links are their
/// words, never their addresses; a sender's footer is folded away; every message is a bubble.
/// Serialized: its long fixtures would otherwise crowd the suites that time things in milliseconds.
@Suite(.serialized) struct ChatBubbleTests {
    /// A click-counting address as transactional mail carries them: some 250 characters.
    static let track = "https://click-notification.bank.example/f/a/" + String(repeating: "JtcwvjRvhSVTbwp", count: 14)

    /// A credit alert as its sender wrote its plain text: link labels over several lines and
    /// said twice, click-counting addresses, "--" stuck to the first sentence, dividers, a
    /// survey, and a long legal footer.
    static let alert: String = {
        let u = track
        let legal = String(repeating: "The credit score provided is based on bureau data and may not be the same score model used by your lender or creditor. ", count: 40)
        return " Your Experian credit report has been updated.--\n[\n[Sign in to your account]\n[Sign in to your account]\n](\(u)1)\n[Sign in](\(u)2)\n[\n[Capital One | CreditWise]\n[Capital One | CreditWise]\n](\(u)3)\n[]\n[]\n     A lender reported a new account\n     [Check CreditWise](https://smart.link/abc123)\n\n      Heads up, Jordan—a lender reported that you opened a new account with them.\nVisit the Alerts section of CreditWise from Capital One to review\nthe recent change to your Experian® credit report.\nSign in soon—staying on top of your credit can help you defend\nyourself against potential fraud.\n[Check CreditWise](https://smart.link/abc123)\n      [CreditWise]\n[Download the CreditWise mobile app](\(u)4)\nfor convenient access to your account.\n ----------------------------------------\n\nWas this email relevant?\n\nNot at all\n\(u)5\n\nSlightly\n\(u)6\n\n----------------------------------------\n\nAbout this message\nAlerts are based on your TransUnion and Experian® credit reports\nand information we find on the dark web.\n Visit Capital One or\nSign in to your account\n\(u)7\n\nPrivacy\n\(u)8\n\nThis email was sent to jordan@x.example and contains information directly related to your CreditWise account. If you no longer want to receive these emails, unfortunately you’ll have to unenroll from CreditWise.\n\(u)9\n\nWhere does my CreditWise score come from?\n\(legal)\n\n© 2026 Capital One. Capital One is a federally registered service mark."
    }()

    static func message(_ body: MessageBody, me: Bool = false, from: String = "ana@x.example", at: Date = fixedNow, id: String = "m") -> Message {
        Message(id: MessageID(id), fromName: "Ana", fromAddress: from, isMe: me, toLine: "to me", date: at, preview: "", body: body)
    }

    static func links(_ text: String) -> [String] {
        ThreadStyle.display(text).runs.compactMap(\.link).map(\.absoluteString)
    }

    // MARK: The credit alert (the mail that fell out of its bubble)

    @Test func theCreditAlertIsACleanBubble() {
        let text = Self.alert
        #expect(text.count > 6_000)
        let bubble = ThreadStyle.bubble(text)
        // What's read: the words, each link once, nothing of the addresses or the brackets.
        #expect(bubble.visible == """
        Your Experian credit report has been updated.
        Sign in to your account
        Sign in
        Capital One | CreditWise

        A lender reported a new account
        Check CreditWise

        Heads up, Jordan—a lender reported that you opened a new account with them.
        Visit the Alerts section of CreditWise from Capital One to review the recent change to your Experian® credit report.
        Sign in soon—staying on top of your credit can help you defend yourself against potential fraud.
        Check CreditWise

        Download the CreditWise mobile app
        for convenient access to your account.
        """)
        for junk in ["http", "click-notification", "/f/a/", "[", "]", "--", "(", "JtcwvjRvhSVTbwp"] {
            #expect(!bubble.visible.contains(junk), "the bubble shows \(junk)")
        }
        // The links are live and go where the sender's did.
        let shown = ThreadStyle.display(bubble.text)
        let targets = shown.runs.compactMap(\.link).map(\.absoluteString)
        #expect(targets == [Self.track + "1", Self.track + "2", Self.track + "3", "https://smart.link/abc123",
                            "https://smart.link/abc123", Self.track + "4"])
        #expect(bubble.text.contains("[Sign in to your account](\(Self.track)1)\n[Sign in](\(Self.track)2)"))
        #expect(ThreadStyle.words(for: URL(string: Self.track + "1")!, in: bubble.text) == "Sign in to your account")
        // It's a bubble, whole (not cut short), with the footer one tap away.
        #expect(ThreadStyle.isBubble(Self.message(.text(text))))
        #expect(!bubble.excerpted)
        #expect(!ThreadStyle.isLong(Self.message(.text(text))))
        #expect(bubble.hasCuts)
        #expect(bubble.visible.count < 700)
        // No card for an address that counts clicks or redirects.
        #expect(LinkPreviews.links(in: text).isEmpty)
        #expect(bubble.links.isEmpty)
    }

    @Test func theCreditAlertInFullKeepsEverythingAndStaysClean() {
        let full = ThreadStyle.full(Self.alert)
        let read = ThreadStyle.visibleText(full)
        for kept in ["Your Experian credit report has been updated.", "Was this email relevant?", "Not at all", "About this message",
                     "This email was sent to jordan@x.example", "© 2026 Capital One."] {
            #expect(read.contains(kept), "the full message lost \(kept)")
        }
        #expect(full.contains("[Not at all](\(Self.track)5)"))
        #expect(full.contains("[Sign in to your account](\(Self.track)7)"))
        #expect(full.contains("[Privacy](\(Self.track)8)"))
        #expect(!read.contains("/f/a/"))
        #expect(!read.contains("updated.--"))
        #expect(!read.contains("----"))
    }

    // MARK: A person's mail (the one that already read well)

    /// A short note from a person, as its formatted version turns to text: a heading mark,
    /// bold, code, a numbered link.
    static let note = "Hi,\n\nNightmail is moving inbound email onto our own mail servers. Please update the `MX` record for\n**shop.example** by **Dec 29**:\n\nReplace\n\n`MX 10 old-inbound.mail.example`\n\nWith\n\n`MX 10 inbound.mx.mail.example`\n\nNo downtime — the old server stays active while you switch, and nothing else changes.\n\n[Open receiving domains][1]\n\n[1]: https://app.mail.example/domains"

    /// The same note with its sender's footer under a divider ("Sent because…", the mailing
    /// address): the bubble ends at the sign-off.
    @Test func aNotesFooterUnderADividerIsFoldedAway() {
        let mail = "Hi,\n\nPlease update the MX record for shop.example by Dec 29. No downtime, and nothing else changes.\n\nOpen receiving domains:\nhttps://mail.example/receiving\n\nReply if you need a hand.\n— Ryan\n\n----------\n\nSent because your workspace has a receiving domain pointed at the old inbound MX record.\n\nAcme Innovations, Inc.\n1 Main St #380\nSpringfield, IL 62701"
        let bubble = ThreadStyle.bubble(mail)
        #expect(bubble.visible == "Hi,\n\nPlease update the MX record for shop.example by Dec 29. No downtime, and nothing else changes.\n\nOpen receiving domains:\nmail.example/receiving\n\nReply if you need a hand.\n— Ryan")
        #expect(bubble.hasCuts && !bubble.excerpted)
        #expect(bubble.links.map(\.absoluteString) == ["https://mail.example/receiving"])
    }

    @Test func aPersonsNoteStaysAsItReads() {
        let plain = "Hi,\n\nQuick heads up: please point the MX record at inbound.mx.mail.example before Dec 29.\n\nNo downtime, nothing else changes. Details: https://docs.mail.example/mx\n\nThanks,\nRyan"
        let bubble = ThreadStyle.bubble(plain)
        #expect(bubble.text == plain)
        #expect(!bubble.hasCuts && !bubble.excerpted)
        #expect(bubble.visible.contains("Details: docs.mail.example/mx"))
        #expect(Self.links(bubble.text).contains("https://docs.mail.example/mx"))
        #expect(LinkPreviews.links(in: plain).map(\.absoluteString).contains("https://docs.mail.example/mx"))

        let made = ThreadStyle.bubble(Self.note)
        #expect(made.visible == """
        Hi,

        Nightmail is moving inbound email onto our own mail servers. Please update the MX record for
        shop.example by Dec 29:

        Replace

        MX 10 old-inbound.mail.example

        With

        MX 10 inbound.mx.mail.example

        No downtime — the old server stays active while you switch, and nothing else changes.

        Open receiving domains
        """)
        #expect(made.text.hasSuffix("[Open receiving domains](https://app.mail.example/domains)"))
        #expect(Self.links(made.text).contains("https://app.mail.example/domains"))
        #expect(!made.excerpted)
    }

    // MARK: Each shape of link

    @Test func markdownLinksAreTheirWords() {
        // On one line, with a space before the address, over several lines, said twice.
        #expect(ThreadStyle.tidy("[Sign in](https://shop.example/in)") == "[Sign in](https://shop.example/in)")
        #expect(ThreadStyle.tidy("[Sign in] (https://shop.example/in)") == "[Sign in](https://shop.example/in)")
        #expect(ThreadStyle.tidy("[\n[Sign in to your account]\n[Sign in to your account]\n](https://shop.example/in)") == "[Sign in to your account](https://shop.example/in)")
        #expect(ThreadStyle.tidy("[ **Read the\n post** ](https://shop.example/p \"Title\")") == "[Read the post](https://shop.example/p)")
        // An address with brackets of its own stays one link.
        #expect(ThreadStyle.tidy("[Wiki](https://w.example/A_(b))") == "[Wiki](https://w.example/A_%28b%29)")
        // Shown: the words, live; never the address.
        let shown = ThreadStyle.display(ThreadStyle.tidy("Please [Sign in](https://click.shop.example/ls/click?u=1) today."))
        #expect(String(shown.characters) == "Please Sign in today.")
        #expect(shown.runs.compactMap(\.link).map(\.absoluteString) == ["https://click.shop.example/ls/click?u=1"])
        #expect(ThreadStyle.visibleText("Please [Sign in](https://click.shop.example/ls/click?u=1) today.") == "Please Sign in today.")
        // Words that are the address: the address, shown short.
        #expect(ThreadStyle.tidy("[https://shop.example/cart](https://shop.example/cart)") == "https://shop.example/cart")
        // Not an address a bubble opens: never live.
        #expect(Self.links(ThreadStyle.tidy("[x](javascript:alert(1)) and [y](file:///etc/passwd)")).isEmpty)
        // Brackets that aren't links stay words.
        #expect(ThreadStyle.tidy("Updating by [Dec 29] — will confirm.") == "Updating by [Dec 29] — will confirm.")
    }

    @Test func picturesGoAndPictureLinksSayTheirAltText() {
        #expect(ThreadStyle.tidy("[![Shop the sale](https://img.example/a.png)](https://shop.example/sale)") == "[Shop the sale](https://shop.example/sale)")
        for alt in ["", "image", "logo", "Logo", "spacer", "icon", "pixel", "banner.png"] {
            #expect(ThreadStyle.tidy("Hello\n[![\(alt)](https://img.example/a.png)](https://shop.example/)\nthere") == "Hello\n\nthere", "alt \(alt)")
        }
        #expect(ThreadStyle.tidy("Hello ![spacer](https://img.example/s.gif) there") == "Hello there")
        #expect(ThreadStyle.tidy("![Our new shop front](https://img.example/s.jpg)\nCome by.") == "Come by.")
        #expect(ThreadStyle.tidy("![x](cid:part1.2@x.example)\nSee above") == "See above")
        // A picture's "[alt]" left on a line of its own, and empty brackets.
        #expect(ThreadStyle.tidy("[Acme]\n[Acme]\nYour order shipped.\n[]\n[\n]") == "Your order shipped.")
    }

    @Test func numberedLinksAreResolvedAndTheirListGoes() {
        let mail = "See [the doc][1] and [Pricing][pricing], or [Help].\n\nThanks\n\n[1]: https://docs.example/d/42\n[pricing]: <https://shop.example/pricing>\n[Help]: https://shop.example/help"
        #expect(ThreadStyle.own(mail) == "See [the doc](https://docs.example/d/42) and [Pricing](https://shop.example/pricing), or [Help](https://shop.example/help).\n\nThanks")
        #expect(ThreadStyle.visibleText(ThreadStyle.own(mail)) == "See the doc and Pricing, or Help.\n\nThanks")
        #expect(LinkPreviews.links(in: mail).map(\.absoluteString) == ["https://docs.example/d/42", "https://shop.example/pricing"])
        // A label over several lines, and a number with no address: the words alone.
        #expect(ThreadStyle.tidy("[ [Acme Logo]\n][1]\nHello\n\n[1]: https://shop.example/") == "[Acme Logo](https://shop.example/)\nHello")
        #expect(ThreadStyle.tidy("Call [the desk][7] today") == "Call the desk today")
        // A call to action at a message's end is what was written, not a signature.
        let cta = "Your export is ready.\n\n[Download it][1]\n\n[1]: https://files.example/export/9"
        #expect(ThreadStyle.own(cta) == "Your export is ready.\n\n[Download it](https://files.example/export/9)")
        #expect(!ThreadStyle.cuts("Your export is ready.") )
    }

    @Test func anAddressBesideItsWordsBecomesTheirLink() {
        let click = "https://click.shop.example/ls/click?upn=u001.abcdef"
        #expect(ThreadStyle.tidy("Sign in (\(click))") == "[Sign in](\(click))")
        #expect(ThreadStyle.tidy("Sign in <\(click)>") == "[Sign in](\(click))")
        #expect(ThreadStyle.tidy("Sign in ( \(click) ).") == "[Sign in](\(click)).")
        // Words with their address on the line under them.
        #expect(ThreadStyle.tidy("Not at all\n\(click)\n\nSlightly\n<\(click)2>") == "[Not at all](\(click))\n\n[Slightly](\(click)2)")
        #expect(ThreadStyle.tidy("View your order:\n\(click)") == "[View your order](\(click))")
        // A name and its (ordinary) address alone on a line.
        #expect(ThreadStyle.tidy("Website <https://shop.example/home>") == "[Website](https://shop.example/home)")
        // In a sentence the address is said after the words, as "link".
        #expect(ThreadStyle.visibleText(ThreadStyle.tidy("Read the terms (\(click)) before Friday.")) == "Read the terms link before Friday.")
        // An ordinary address a person wrote stays as written (and shows short).
        #expect(ThreadStyle.tidy("and the doc <https://docs.example/d/42>") == "and the doc https://docs.example/d/42")
        #expect(ThreadStyle.tidy("The doc (https://docs.example/d/42) is ready.") == "The doc (https://docs.example/d/42) is ready.")
        // A click-counting address with no words shows only where it's from.
        #expect(ThreadStyle.visibleText("Go: \(Self.track)") == "Go: click-notification.bank.example")
    }

    @Test func leftoversAreTakenOut() {
        #expect(ThreadStyle.tidy("Your report has been updated.--\nThanks!--") == "Your report has been updated.\nThanks!")
        #expect(ThreadStyle.tidy("One\n----\nTwo\n====\nThree\n____\nFour\n-=-=-=-=\nFive") == "One\n\nTwo\n\nThree\n\nFour\n\nFive")
        #expect(ThreadStyle.tidy("One\n[\nTwo\n]\nThree") == "One\n\nTwo\n\nThree")
        #expect(ThreadStyle.tidy("Hi\u{200B}\u{034F} there\u{00AD}&nbsp;friend &amp; co\u{00A0}!") == "Hi there friend & co !")
        #expect(ThreadStyle.tidy("One\n\n\n\n\nTwo   \n   \n\n  Three") == "One\n\nTwo\n\nThree")
        #expect(ThreadStyle.tidy("# Update your record\n## Why\n**Bold** and __bold__ and *soft* and `code`\n* one\n* two") == "Update your record\nWhy\nBold and bold and soft and code\n• one\n• two")
        #expect(ThreadStyle.tidy("View in browser\nHello there\n[View this email in your browser](https://shop.example/v/1)") == "Hello there")
        // Arithmetic and names with marks in them stay.
        #expect(ThreadStyle.tidy("2 * 3 * 4 = 24 and snake_case_name and A -- B") == "2 * 3 * 4 = 24 and snake_case_name and A -- B")
    }

    @Test func textWrappedAtAFixedWidthRunsOnAgain() {
        let wrapped = "Visit the Alerts section of CreditWise from Capital One to review\nthe recent change to your credit report. Sign in soon, staying on\ntop of your credit can help you defend yourself against potential\nfraud and keep your accounts in good standing for the year ahead.\n\nThanks"
        #expect(ThreadStyle.tidy(wrapped) == "Visit the Alerts section of CreditWise from Capital One to review the recent change to your credit report. Sign in soon, staying on top of your credit can help you defend yourself against potential fraud and keep your accounts in good standing for the year ahead.\n\nThanks")
        // Short lines a person broke themselves stay as they are.
        let list = "Milk\nEggs\nBread from the place on the corner\nCoffee"
        #expect(ThreadStyle.tidy(list) == list)
    }

    // MARK: Footers

    @Test func aSendersFooterIsFoldedAway() {
        let body = "Hi Jordan,\n\nYour order #1042 has shipped and should arrive on Friday.\n\n[Track your parcel](https://shop.example/track/1042)"
        let footers = [
            "Unsubscribe | Manage preferences\n© 2026 Acme Inc. All rights reserved.\n123 Main St, Suite 4, Springfield, IL 62701",
            "You are receiving this email because you signed up at shop.example.\n[Unsubscribe](https://shop.example/unsubscribe?u=1)",
            "Please do not reply to this email. This mailbox is not monitored.\nPrivacy Policy | Terms of Service\nCopyright 2026 Acme Inc.",
            "[Update your preferences](https://shop.example/preferences) or [unsubscribe](https://shop.example/optout)\n\nAcme Inc, PO Box 1234, Springfield, IL 62701",
            "This email was sent to jordan@x.example.\nTo unsubscribe click here: https://shop.example/unsubscribe/abc",
        ]
        for footer in footers {
            let mail = body + "\n\n" + footer
            let p = ThreadStyle.parts(mail)
            #expect(p.body == body, "footer: \(footer)")
            #expect(p.signature == footer)
            #expect(ThreadStyle.cuts(mail))                      // "···" offers the whole message
            #expect(ThreadStyle.bubble(mail).hasCuts)
            #expect(ThreadStyle.visibleText(ThreadStyle.own(mail)) == "Hi Jordan,\n\nYour order #1042 has shipped and should arrive on Friday.\n\nTrack your parcel")
            // The footer's links give no card; the full message still has every word.
            #expect(LinkPreviews.links(in: mail).map(\.absoluteString) == ["https://shop.example/track/1042"])
            #expect(ThreadStyle.visibleText(ThreadStyle.full(mail)).contains("Springfield") == footer.contains("Springfield"))
        }
        // A person's signature above the footer is cut with it.
        let signed = body + "\n\n--\nThe Acme team\n\nUnsubscribe | © 2026 Acme Inc."
        #expect(ThreadStyle.parts(signed).body == body)
        #expect(ThreadStyle.parts(signed).signature == "The Acme team\n\nUnsubscribe | © 2026 Acme Inc.")
    }

    /// Mail that only mentions what footers mention stays whole.
    @Test(arguments: [
        "Please review our privacy policy before Friday.",
        "Hi, can you send me the privacy policy and the terms of service for the new site? Thanks!",
        "Hi Ana,\n\nI went through the draft you sent on Monday and it reads well to me.\n\nAlso, can you look at the privacy policy page for the site?\n\nThanks,\nJo",
        "Hi Ana,\n\nI keep getting their newsletter even though I asked them to stop twice.\n\nCan you unsubscribe me from that list?\n\nThanks",
        "Unsubscribe",
        "© 2026 Acme Inc. All rights reserved.",
        "We moved! Come and see us at 123 Main St, Suite 4, Springfield, IL 62701 from Monday. Do not reply here, call instead.",
        "Hello team, the copyright notice is wrong on the new page and I think legal should know.\n\nPlease do not reply to all.",
    ]) func mailThatOnlyMentionsFooterWordsStaysWhole(_ mail: String) {
        #expect(ThreadStyle.parts(mail).body == mail)
        #expect(ThreadStyle.own(mail) == mail)
        #expect(!ThreadStyle.cuts(mail))
    }

    // MARK: Long messages

    @Test func aLongMessageIsABubbleCutShortAtAGoodPlace() {
        // Past the limit: still a bubble (it used to fall back to the full card), showing its
        // start, with "Show full message".
        let words = String(repeating: "word ", count: 400)
        #expect(ThreadStyle.isBubble(Self.message(.text(words))))
        #expect(ThreadStyle.isLong(Self.message(.text(words))))
        let simple = ThreadStyle.bubble(words)
        #expect(simple.excerpted && simple.hasCuts)
        #expect(simple.visible.count <= ThreadStyle.excerptLimit + 1)
        #expect(simple.visible.hasSuffix("word…"))

        // Paragraphs: it stops at a paragraph's end.
        let paragraph = String(repeating: "This sentence is part of a long newsletter. ", count: 6).trimmingCharacters(in: .whitespaces)
        let long = Array(repeating: paragraph, count: 12).joined(separator: "\n\n")
        let cut = ThreadStyle.bubble(long)
        #expect(cut.excerpted && cut.hasCuts)
        #expect(cut.text.hasSuffix("newsletter. …"))
        #expect(!cut.text.hasSuffix("newsletter. This sentence is part of a long newsletter. …") || cut.text.contains("\n\n"))
        #expect(cut.visible.count <= ThreadStyle.excerptLimit + 3)
        #expect(cut.visible.count >= ThreadStyle.excerptLimit / 2)

        // One paragraph: at a sentence's end.
        let one = String(repeating: "This sentence is part of a long newsletter. ", count: 60)
        #expect(ThreadStyle.bubble(one).text.hasSuffix("newsletter. …"))

        // A message at the limit is whole.
        let fits = String(repeating: "a", count: ThreadStyle.bubbleLimit)
        #expect(ThreadStyle.bubble(fits).text == fits)
        #expect(!ThreadStyle.bubble(fits).excerpted)
    }

    /// The cut never lands inside a link, wherever the limit falls: every "[" that's left opens
    /// a whole "[words](address)".
    @Test(arguments: [0, 1, 5, 12, 20, 29, 30, 31, 40, 300, 780, 795, 799, 800])
    func aCutNeverSplitsALink(_ lead: Int) {
        let link = "[Read the whole story on our site](https://click.news.example/ls/click?upn=u001.\(String(repeating: "Ab3", count: 60)))"
        let filler = String(repeating: "x", count: lead) + (lead > 0 ? " " : "")
        let text = filler + Array(repeating: "Some words here and " + link + " then more words.", count: 30).joined(separator: " ")
        let bubble = ThreadStyle.bubble(text)
        #expect(bubble.excerpted)
        let whole = try! NSRegularExpression(pattern: MailMarkup.link)
        let found = whole.numberOfMatches(in: bubble.text, range: NSRange(location: 0, length: (bubble.text as NSString).length))
        #expect(found == bubble.text.filter { $0 == "[" }.count)
        #expect(found == bubble.text.filter { $0 == "]" }.count)
        #expect(found == bubble.text.components(separatedBy: "](").count - 1)
        if lead < 600 { #expect(found >= 1) }
        #expect(!bubble.visible.contains("http") && !bubble.visible.contains("upn="))
        #expect(bubble.visible.count <= ThreadStyle.excerptLimit + 3)
        #expect(bubble.text.hasSuffix("…"))
        // Every link left goes to the whole address.
        #expect(Self.links(bubble.text).allSatisfy { $0.hasSuffix(String(repeating: "Ab3", count: 60)) })
    }

    @Test func excerptsKeepWholeLinksAtTheEdge() {
        // The limit falls inside the link's words: the link is left out whole.
        let link = "[A fairly long label for this link](https://shop.example/a/b)"
        let text = String(repeating: "a", count: 40) + " " + link + " tail"
        #expect(MailMarkup.excerpt(text, limit: 50) == String(repeating: "a", count: 40) + "…")
        // It fits: kept whole, the cut after it.
        #expect(MailMarkup.excerpt(text, limit: 76) == String(repeating: "a", count: 40) + " " + link + "…")
        #expect(MailMarkup.excerpt(text, limit: 500) == text)
    }

    // MARK: Cards

    @Test func noCardForAddressesThatCountClicks() {
        let tracking = [
            "https://click-notification.bank.example/f/a/abc", "https://click.shop.example/x", "https://clicks.shop.example/x",
            "https://links.shop.example/x", "https://link.shop.example/x", "https://track.shop.example/x",
            "https://tracking.shop.example/x", "https://email.shop.example/x", "https://trk.shop.example/x",
            "https://url.shop.example/x", "https://shop.example/f/a/abc", "https://u1.shop.example/ls/click?upn=1",
            "https://shop.example/unsubscribe/1", "https://shop.example/optout?u=1", "https://shop.example/email/preferences",
            "https://smart.link/abc",
        ]
        for address in tracking {
            #expect(LinkPreviews.isTracking(URL(string: address)!), "\(address)")
            #expect(LinkPreviews.links(in: "Look: \(address)").isEmpty)
            #expect(LinkPreviews.links(in: "[Look](\(address))").isEmpty)
        }
        for address in ["https://shop.example/item/1", "https://docs.example/d/42", "https://www.shop.example/cart", "https://linktree.example/x", "https://shop.example/track/1042",
                        "https://email.example/x", "https://click.example/x"] {
            #expect(!LinkPreviews.isTracking(URL(string: address)!), "\(address)")
        }
        // A name that only happens to be a domain is live in the words, but no card.
        #expect(LinkPreviews.links(in: "Point the MX record for shop.example at inbound.mx.mail.example today.").isEmpty)
        #expect(LinkPreviews.links(in: "Point it at example.com today.").isEmpty)
        // Written as a link (a path, or "www."): a card.
        #expect(LinkPreviews.links(in: "It's at example.com/sale and www.example.org").compactMap(\.host) == ["example.com", "www.example.org"])
        // A real page behind words gets its card; a click counter beside it doesn't.
        let mail = "[Read the post](https://blog.example/post/1) or [open the app](https://click.blog.example/ls/click?u=1)\nhttps://docs.example/d/42 https://third.example/x"
        #expect(LinkPreviews.links(in: mail).map(\.absoluteString) == ["https://blog.example/post/1", "https://docs.example/d/42"])
    }

    // MARK: Every message is a bubble

    @Test func everyMessageOfAThreadIsABubble() {
        // Text of any length fills a bubble; text that's coming or failed isn't text yet (its
        // bubble shows bars, or why with Try again: ThreadBubble).
        #expect(ThreadStyle.isBubble(Self.message(.text("Hi"))))
        #expect(ThreadStyle.isBubble(Self.message(.text(Self.alert))))
        #expect(ThreadStyle.isBubble(Self.message(.text(String(repeating: "word ", count: 5_000)))))
        #expect(!ThreadStyle.isBubble(Self.message(.loading(expectedLines: 4))))
        #expect(!ThreadStyle.isBubble(Self.message(.failed(reason: "Offline."))))
        #expect(!ThreadStyle.isLong(Self.message(.loading(expectedLines: 400))))
        // A loading bubble never has more than three bars.
        #expect(min(3, ConversationRules.loadingBars(400)) == 3)
        #expect(min(3, ConversationRules.loadingBars(nil)) >= 1)
    }

    @Test func bubblesOfOneSenderMomentsApartAreAGroup() {
        let t = fixedNow
        let thread = [
            Self.message(.text("One"), from: "ana@x.example", at: t, id: "1"),
            Self.message(.text("Two"), from: "ANA@x.example", at: t.addingTimeInterval(60), id: "2"),
            Self.message(.text("Three"), from: "ana@x.example", at: t.addingTimeInterval(120), id: "3"),
            Self.message(.text("Mine"), me: true, from: "me@x.example", at: t.addingTimeInterval(150), id: "4"),
            Self.message(.text("Mine too"), me: true, from: "me@x.example", at: t.addingTimeInterval(160), id: "5"),
            Self.message(.text("Bo"), from: "bo@x.example", at: t.addingTimeInterval(170), id: "6"),
            Self.message(.text("Ana, later"), from: "ana@x.example", at: t.addingTimeInterval(180), id: "7"),
            Self.message(.text("Ana, much later"), from: "ana@x.example", at: t.addingTimeInterval(180 + 3_600), id: "8"),
        ]
        let places = ThreadStyle.places(thread)
        // A group sits close together, the time under its last bubble.
        #expect(places.map(\.startsGroup) == [true, false, false, true, false, true, true, true])
        #expect(places.map(\.endsGroup) == [false, false, true, false, true, true, true, true])
        // The name shows when the one before was someone else's (as it always has), however
        // long ago: not again after a pause.
        #expect(places.map(\.showsName) == [true, false, false, true, false, true, true, false])
        #expect(ThreadStyle.places([]).isEmpty)
        #expect(ThreadStyle.places([thread[0]]) == [ThreadStyle.Place(startsGroup: true, endsGroup: true, showsName: true)])
    }

    // MARK: Mail arriving in an open thread

    @MainActor private func openThread(_ subject: String, bodyDelay: Duration = .zero) async -> (DemoMailService, InboxModel) {
        let s = DemoMailService(options: .init(scenario: .standard, latency: .zero, bodyDelay: bodyDelay))
        let m = InboxModel(service: s, clock: { gbClock() }, now: { fixedNow })
        await m.start()
        await m.open(m.rows.first { $0.subject == subject }!)
        return (s, m)
    }

    /// A message whose text isn't here yet opens as a loading bubble, and its words arrive by
    /// themselves (nothing to tap).
    @Test @MainActor func aMessageStillComingFillsItsBubbleByItself() async throws {
        let (_, m) = await openThread("Flaky sync test on CI", bodyDelay: .milliseconds(60))
        let c = try #require(m.conversation)
        #expect(c.state == .loaded)
        let last = try #require(c.conversation?.messages.last)
        #expect(last.body == .loading(expectedLines: 4))
        #expect(!ThreadStyle.isBubble(last))
        var came = false
        for _ in 0..<400 where !came {
            if case .text = c.conversation?.messages.last?.body { came = true } else { try? await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(came, "the newest message's text never arrived")
        let now = try #require(c.conversation?.messages.last)
        #expect(now.id == last.id)
        #expect(ThreadStyle.isBubble(now))
        guard case .text(let text) = now.body else { return }
        #expect(ThreadStyle.bubble(text).visible.hasPrefix("Pinned and removed the retry."))
    }

    /// Mail that arrives while its thread is open joins it at the bottom, text and all, with
    /// the thread's id and everything above it unchanged.
    @Test @MainActor func aMessageArrivingInAnOpenThreadJoinsIt() async throws {
        let (s, m) = await openThread("Lunch?")
        let c = try #require(m.conversation)
        let before = try #require(c.conversation?.messages)
        let (solo, arrived) = await s.arriveAlone(account: DemoData.work, subject: "Re: Lunch?", from: "Marcus Bell", text: "Ramen it is. I booked the corner table for one o'clock, see you all there.\n\n[Book a table](https://click.tables.example/ls/click?u=9)\n\nUnsubscribe | © 2026 Tables Inc.")
        await s.merge(solo, into: c.id)
        var joined = false
        for _ in 0..<400 where !joined {
            if c.conversation?.messages.count == before.count + 1 { joined = true } else { try? await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(joined, "the new message never joined the open thread")
        let after = try #require(c.conversation?.messages)
        #expect(after.dropLast().map(\.id) == before.map(\.id))
        let new = try #require(after.last)
        #expect(new.id == arrived)
        #expect(c.state == .loaded)
        guard case .text(let text) = new.body else {
            Issue.record("the new message came without its text")
            return
        }
        let bubble = ThreadStyle.bubble(text)
        #expect(bubble.visible == "Ramen it is. I booked the corner table for one o'clock, see you all there.\n\nBook a table")
        #expect(bubble.hasCuts && bubble.links.isEmpty)
        #expect(ThreadStyle.places(after).last?.endsGroup == true)
    }

    /// A link whose words hide where it goes asks first; one that shows its address opens.
    @Test @MainActor func aLinkBehindWordsSaysWhereItGoesFirst() async throws {
        let (_, m) = await openThread("Lunch?")
        let c = try #require(m.conversation)
        let hidden = URL(string: "https://click.bank.example/ls/click?u=1")!
        #expect(!c.wordsTapped(hidden, words: "Sign in"))
        #expect(c.pendingLink?.url == hidden)
        c.pendingLink = nil
        #expect(c.wordsTapped(URL(string: "https://shop.example/item/1")!, words: nil))
        #expect(c.pendingLink == nil)
    }

    @Test func fullViewStripsQuoteArrowsForSmoothReading() {
        let reply = """
        What's up.

        On Tue, 29 Dec 2026 18:41:58 -0500, Alex <alex@example.com> wrote:
        > Yellow
        >
        > --
        > Alex Vale
        """
        let full = ThreadStyle.full(reply)
        #expect(!full.contains("\n>"))
        #expect(full.contains("What's up."))
        #expect(full.contains("Yellow"))
        #expect(full.contains("Alex Vale"))
    }
}