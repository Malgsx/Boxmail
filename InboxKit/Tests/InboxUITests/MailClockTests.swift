import Foundation
import Testing
@testable import InboxUI

@Suite struct MailClockTests {
    let clock = gbClock()

    @Test func timeFollowsTheHourCycle() {
        let morning = date(2026, 11, 25, 9, 41)
        let evening = date(2026, 11, 25, 21, 41)
        #expect(gbClock(.twentyFour).time(morning) == "09:41")
        #expect(gbClock(.twentyFour).time(evening) == "21:41")
        #expect(gbClock(.twelve).time(morning) == "9:41 AM")
        #expect(gbClock(.twelve).time(evening) == "9:41 PM")
    }

    @Test func systemHourCycleComesFromTheLocale() {
        #expect(MailClock(now: fixedNow, timeZone: london, locale: Locale(identifier: "en_US"), hourCycle: .system).uses12Hour)
        #expect(!MailClock(now: fixedNow, timeZone: london, locale: Locale(identifier: "en_GB"), hourCycle: .system).uses12Hour)
        #expect(!MailClock(now: fixedNow, timeZone: london, locale: Locale(identifier: "en_US@hours=h23"), hourCycle: .system).uses12Hour)
    }

    // style.md list_date: today's time, a weekday this week, "25 Nov" this year, with the year before.
    @Test func listDateToday() { #expect(clock.listDate(date(2026, 11, 25, 7, 35)) == "07:35") }
    @Test func listDateYesterdayIsItsWeekday() { #expect(clock.listDate(date(2026, 11, 24, 18, 12)) == "Tue") }
    @Test func listDateSixDaysAgoIsAWeekday() { #expect(clock.listDate(date(2026, 11, 19)) == "Thu") }
    @Test func listDateSevenDaysAgoIsTheDay() { #expect(clock.listDate(date(2026, 11, 18)) == "18 Nov") }
    @Test func listDateEarlierThisYear() { #expect(clock.listDate(date(2026, 3, 25)) == "25 Mar") }
    @Test func listDateLastYearHasTheYear() { #expect(clock.listDate(date(2025, 11, 25)) == "25 Nov 2025") }
    @Test func listDateAfterTodayIsTheDay() { #expect(clock.listDate(date(2026, 11, 26, 9, 0)) == "26 Nov") }

    @Test func listDateInTheRegionsOrder() {
        let us = MailClock(now: fixedNow, timeZone: london, locale: Locale(identifier: "en_US"), hourCycle: .twelve)
        #expect(us.listDate(date(2026, 3, 25)) == "Mar 25")
        #expect(us.listDate(date(2025, 11, 25)) == "Nov 25, 2025")
        #expect(us.listDate(date(2026, 11, 25, 14, 5)) == "2:05 PM")
    }

    @Test func rowsUnderTodayAndYesterdayShowTheirTime() {
        #expect(clock.rowDate(date(2026, 11, 24, 18, 12)) == "18:12")
        #expect(clock.rowDate(date(2026, 11, 23, 18, 12)) == "Mon")
    }

    @Test func fullDate() {
        #expect(clock.fullDate(date(2026, 11, 25, 14, 5)) == "Wed 25 Nov, 14:05")
        #expect(clock.fullDate(date(2025, 11, 25, 14, 5)) == "Tue 25 Nov 2025, 14:05")
        #expect(gbClock(.twelve).fullDate(date(2026, 11, 25, 14, 5)) == "Wed 25 Nov, 2:05 PM")
    }

    @Test func monthHeading() {
        #expect(clock.monthHeading(date(2026, 10, 3)) == "October")
        #expect(clock.monthHeading(date(2025, 11, 3)) == "November 2025")
    }

    @Test func dayHeadings() {
        #expect(clock.dayHeading(date(2026, 11, 25, 0, 30)) == "Today")
        #expect(clock.dayHeading(date(2026, 11, 24, 23, 59)) == "Yesterday")
        // en_GB weeks begin on Monday the 23rd.
        #expect(clock.dayHeading(date(2026, 11, 23, 8, 0)) == "Earlier this week")
        #expect(clock.dayHeading(date(2026, 11, 22, 8, 0)) == "Earlier this month")
        #expect(clock.dayHeading(date(2026, 11, 1, 8, 0)) == "Earlier this month")
        #expect(clock.dayHeading(date(2026, 10, 31, 8, 0)) == "October")
        #expect(clock.dayHeading(date(2025, 12, 31, 8, 0)) == "December 2025")
        #expect(clock.dayHeading(date(2026, 11, 26, 8, 0)) == "November")
    }

    @Test func weekStartsOnTheRegionsFirstDay() {
        // en_US weeks begin on Sunday the 22nd.
        let us = MailClock(now: fixedNow, timeZone: london, locale: Locale(identifier: "en_US"), hourCycle: .twelve)
        #expect(us.dayHeading(date(2026, 11, 22, 8, 0)) == "Earlier this week")
    }

    @Test func eachInstantReadWithItsOwnZoneRules() {
        // New York left daylight saving on 1 Nov 2026: 14:00 UTC is 10:00 before, 09:00 after.
        let ny = TimeZone(identifier: "America/New_York")!
        let c = MailClock(now: date(2026, 11, 2, 12, 0, ny), timeZone: ny, locale: Locale(identifier: "en_US"), hourCycle: .twentyFour)
        let utc = TimeZone(identifier: "UTC")!
        #expect(c.fullDate(date(2026, 10, 31, 14, 0, utc)) == "Sat Oct 31, 10:00")
        #expect(c.time(date(2026, 11, 2, 14, 0, utc)) == "09:00")
    }

    @Test func midnightInThePersonsZone() {
        // 23:30 in London on the 24th is "Yesterday" there, though it's the 25th in Tokyo.
        let tokyo = MailClock(now: fixedNow, timeZone: TimeZone(identifier: "Asia/Tokyo")!, locale: Locale(identifier: "en_GB"), hourCycle: .twentyFour)
        let late = date(2026, 11, 24, 23, 30)
        #expect(gbClock().dayHeading(late) == "Yesterday")
        #expect(tokyo.dayHeading(late) == "Today")
    }
}
