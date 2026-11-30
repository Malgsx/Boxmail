import Foundation
@testable import InboxUI

/// Wednesday 25 November 2026, 11:41 in London (the mockup's clock).
let london = TimeZone(identifier: "Europe/London")!
let fixedNow: Date = date(2026, 11, 25, 11, 41, london)

func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0, _ zone: TimeZone = london) -> Date {
    var c = DateComponents()
    c.year = y; c.month = m; c.day = d; c.hour = h; c.minute = min
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    return cal.date(from: c)!
}

func gbClock(_ cycle: MailClock.HourCycle = .twentyFour, now: Date = fixedNow) -> MailClock {
    MailClock(now: now, timeZone: london, locale: Locale(identifier: "en_GB"), hourCycle: cycle)
}

func row(_ id: String, _ date: Date, account: String = "a", unread: Bool = false) -> ListRow {
    ListRow(id: ConversationID(id), accountID: AccountID(account), accountLetter: "A", senders: "S", messageCount: 1,
            subject: id, preview: "", date: date, unread: unread)
}

func demo(_ scenario: DemoMailService.Scenario = .standard) -> DemoMailService {
    DemoMailService(options: .instant(scenario: scenario, now: { fixedNow }))
}

/// Waits (briefly) until a condition holds; for work the demo finishes on its own task.
func eventually(_ tries: Int = 200, _ check: () async -> Bool) async -> Bool {
    for _ in 0..<tries {
        if await check() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await check()
}
