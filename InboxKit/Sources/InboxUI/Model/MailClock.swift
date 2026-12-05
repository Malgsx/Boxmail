import Foundation

/// Every date the screens show comes from here, in one of style.md's named forms ("Dates and
/// times"): read in the person's zone with that instant's rules, English names and Latin digits
/// in the region's order, on the person's 12- or 24-hour clock.
public struct MailClock: Sendable {
    public enum HourCycle: Sendable, Hashable {
        /// Follow the system setting (Settings › General › Date & Time › 24-Hour Time).
        case system, twelve, twentyFour
    }

    public var now: Date
    public var timeZone: TimeZone
    /// The person's locale: gives the region's order and, under `.system`, the hour cycle.
    public var locale: Locale
    public var hourCycle: HourCycle

    public init(now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent, hourCycle: HourCycle = .system) {
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
        self.hourCycle = hourCycle
    }

    /// The clock as it stands for this device, now.
    public static var current: MailClock { MailClock() }

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        c.locale = locale
        c.firstWeekday = locale.calendar.firstWeekday
        return c
    }

    /// English names in the region's order: "en_" and the person's region.
    var english: Locale {
        let region = locale.region?.identifier ?? "US"
        return Locale(identifier: "en_\(region)")
    }

    public var uses12Hour: Bool {
        switch hourCycle {
        case .twelve: return true
        case .twentyFour: return false
        case .system:
            switch locale.hourCycle {
            case .oneToTwelve, .zeroToEleven: return true
            case .zeroToTwentyThree, .oneToTwentyFour: return false
            @unknown default: return false
            }
        }
    }

    private static let formatterCache = FormatterCache()

    private final class FormatterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [String: DateFormatter] = [:]
        private var templates: [String: String] = [:]

        func render(pattern: String, date: Date, locale: Locale, timeZone: TimeZone, calendar: Calendar) -> String {
            let key = "\(locale.identifier)|\(timeZone.identifier)|\(pattern)"
            return lock.withLock {
                if let cached = formatters[key] {
                    return cached.string(from: date)
                }
                let f = DateFormatter()
                f.locale = locale
                f.timeZone = timeZone
                f.calendar = calendar
                f.dateFormat = pattern
                f.amSymbol = "AM"
                f.pmSymbol = "PM"
                if formatters.count > 64 { formatters.removeAll() }
                formatters[key] = f
                return f.string(from: date)
            }
        }

        func template(_ t: String, locale: Locale) -> String {
            let key = "\(locale.identifier)|\(t)"
            return lock.withLock {
                if let cached = templates[key] { return cached }
                let resolved = DateFormatter.dateFormat(fromTemplate: t, options: 0, locale: locale) ?? t
                if templates.count > 64 { templates.removeAll() }
                templates[key] = resolved
                return resolved
            }
        }
    }

    private func render(_ pattern: String, _ date: Date) -> String {
        Self.formatterCache.render(pattern: pattern, date: date, locale: english, timeZone: timeZone, calendar: calendar)
    }

    private func template(_ t: String) -> String {
        Self.formatterCache.template(t, locale: english)
    }

    /// Days from `date`'s calendar day to today's (positive in the past).
    func daysAgo(_ date: Date) -> Int {
        let cal = calendar
        return cal.dateComponents([.day], from: cal.startOfDay(for: date), to: cal.startOfDay(for: now)).day ?? 0
    }

    private func sameYear(_ date: Date) -> Bool {
        calendar.component(.year, from: date) == calendar.component(.year, from: now)
    }

    // MARK: The named forms

    /// `time`: "9:41 AM", "21:41".
    public func time(_ date: Date) -> String {
        render(uses12Hour ? "h:mm a" : "HH:mm", date)
    }

    /// `list_date`: today's time, a weekday within the last six days, "25 Nov" this year,
    /// "25 Nov 2025" before (and for mail dated after today).
    public func listDate(_ date: Date) -> String {
        let ago = daysAgo(date)
        if ago == 0 { return time(date) }
        if ago > 0 && ago <= 6 { return render("EEE", date) }
        return dayMonth(date)
    }

    /// What a list row shows: rows under "Today" and "Yesterday" show their time
    /// (style.md: `time` for rows dated today and yesterday under their heading).
    public func rowDate(_ date: Date) -> String {
        let ago = daysAgo(date)
        if ago == 0 || ago == 1 { return time(date) }
        return listDate(date)
    }

    /// `day_month`: "25 Nov", with the year outside this year.
    public func dayMonth(_ date: Date) -> String {
        render(template(sameYear(date) ? "dMMM" : "dMMMy"), date)
    }

    /// `full_date`: "Tue 25 Nov, 14:05", with the year outside this year.
    public func fullDate(_ date: Date) -> String {
        "\(render("EEE", date)) \(dayMonth(date)), \(time(date))"
    }

    /// `month_heading`: "November", "November 2025".
    public func monthHeading(_ date: Date) -> String {
        render(sameYear(date) ? "LLLL" : template("MMMMy"), date)
    }

    /// The list's day heading (upstream `list::bucket`): "Today", "Yesterday", "Earlier this
    /// week" (from the region's first weekday), "Earlier this month", then months.
    public func dayHeading(_ date: Date) -> String {
        let cal = calendar
        let today = cal.startOfDay(for: now)
        guard let tomorrow = cal.date(byAdding: .day, value: 1, to: today),
              let yesterday = cal.date(byAdding: .day, value: -1, to: today) else { return monthHeading(date) }
        if date >= tomorrow { return monthHeading(date) }
        if date >= today { return "Today" }
        if date >= yesterday { return "Yesterday" }
        let weekday = cal.component(.weekday, from: now)
        let intoWeek = (weekday - cal.firstWeekday + 7) % 7
        if let weekStart = cal.date(byAdding: .day, value: -intoWeek, to: today), date >= weekStart {
            return "Earlier this week"
        }
        if let monthStart = cal.dateInterval(of: .month, for: now)?.start, date >= monthStart {
            return "Earlier this month"
        }
        return monthHeading(date)
    }

    /// Whether `date` falls on today's calendar day here.
    public func isToday(_ date: Date) -> Bool { daysAgo(date) == 0 }
}
