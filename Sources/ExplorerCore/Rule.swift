import Binc
import Foundation

/// A rule for repeating, as in iCalendar (RFC 5545, section 3.3.10). This knows the parts that calendars use for days, but not
/// BYWEEKNO, BYYEARDAY, and those for hours and less. It is the same as in the crate `binc-conventions`.
struct Rule: Equatable {
    enum Frequency { case daily, weekly, monthly, yearly }

    /// On the clock, or in UTC with a zone
    struct Until: Equatable {
        let time: Int64
        let zone: TimeZone?

        func isBefore(_ clock: Int64) -> Bool {
            guard let zone, abs(clock - time) <= 2 * millisecondsPerDay else { return clock > time }
            return moment(ofClock: clock, in: zone).map { $0 > time } ?? true
        }
    }

    struct Weekday: Equatable {
        /// 2 for the second one, or -1 for the last. 0 is all of them.
        let number: Int64
        /// Monday is 0
        let day: Int64
    }

    static let weekdays = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
    /// If there is no other time for so long, there is none at all
    static let daysWithout: Int64 = 100 * 366

    private(set) var frequency = Frequency.daily
    private(set) var interval: Int64 = 1
    private(set) var count: Int?
    private(set) var until: Until?
    private(set) var months: Set<Int> = []
    private(set) var monthDays: [Int64] = []
    private(set) var days: [Weekday] = []
    private(set) var positions: [Int64] = []
    private(set) var firstWeekday: Int64 = 0

    /// `nil` if it is unknown. `start` is a day or a time on the clock, and `zone` its time zone, if that is known.
    init?(_ text: String, start: Time, zone: TimeZone?) {
        var frequency: Frequency?
        var seen: Set<Substring> = []
        for part in text.split(separator: ";", omittingEmptySubsequences: false) {
            guard let equals = part.firstIndex(of: "=") else { return nil }
            let (name, value) = (part[..<equals], part[part.index(after: equals)...])
            guard seen.insert(name).inserted else { return nil }
            switch name {
            case "FREQ":
                frequency = ["DAILY": .daily, "WEEKLY": .weekly, "MONTHLY": .monthly, "YEARLY": .yearly][value]
                if frequency == nil { return nil }
            case "INTERVAL":
                guard let number = Self.positive(value) else { return nil }
                interval = number
            case "COUNT":
                guard let number = Self.positive(value) else { return nil }
                count = Int(number)
            case "UNTIL":
                guard let until = Self.parseUntil(value, start, zone) else { return nil }
                self.until = until
            case "BYMONTH":
                for month in value.split(separator: ",", omittingEmptySubsequences: false) {
                    guard let month = Self.positive(month), month <= 12 else { return nil }
                    months.insert(Int(month))
                }
            case "BYMONTHDAY":
                guard let numbers = Self.numbers(value, 31) else { return nil }
                monthDays = numbers
            case "BYSETPOS":
                guard let numbers = Self.numbers(value, 366) else { return nil }
                positions = numbers
            case "BYDAY":
                for day in value.split(separator: ",", omittingEmptySubsequences: false) {
                    guard let day = Self.weekday(day) else { return nil }
                    days.append(day)
                }
            case "WKST":
                guard value.utf8.count == 2, let day = Self.weekday(value) else { return nil }
                firstWeekday = day.day
            default: return nil
            }
        }
        guard let frequency, let date = CalendarDay.date(start.dayNumber) else { return nil }
        self.frequency = frequency
        let isShort = frequency == .daily || frequency == .weekly
        if isShort && days.contains(where: { $0.number != 0 }) || count != nil && until != nil { return nil }

        // What it doesn't say is as in the start
        switch frequency {
        case .weekly where days.isEmpty: days = [Weekday(number: 0, day: CalendarDay.weekday(of: start.dayNumber))]
        case .monthly where days.isEmpty && monthDays.isEmpty: monthDays = [Int64(date.day)]
        case .yearly where days.isEmpty && monthDays.isEmpty:
            monthDays = [Int64(date.day)]
            if months.isEmpty { months = [date.month] }
        default: break
        }
    }

    /// Numbers with commas. Their size must be between 1 and `largest`.
    private static func numbers(_ text: Substring, _ largest: Int64) -> [Int64]? {
        var result: [Int64] = []
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            let digits = part.hasPrefix("+") || part.hasPrefix("-") ? part.dropFirst() : part
            guard 1...9 ~= digits.utf8.count, digits.utf8.allSatisfy({ 48...57 ~= $0 }), let number = Int64(part),
                1...largest ~= abs(number)
            else { return nil }
            result.append(number)
        }
        return result
    }

    private static func positive(_ text: Substring) -> Int64? {
        text.utf8.allSatisfy { 48...57 ~= $0 } ? numbers(text, .max)?.first : nil
    }

    private static func weekday(_ text: Substring) -> Weekday? {
        guard let day = weekdays.firstIndex(of: String(text.suffix(2))) else { return nil }
        let number = text.dropLast(2)
        if number.isEmpty { return Weekday(number: 0, day: Int64(day)) }
        guard let numbers = numbers(number, 53), numbers.count == 1 else { return nil }
        return Weekday(number: numbers[0], day: Int64(day))
    }

    /// The form depends on the start: a day, a time on the clock, or a time in UTC if there is a time zone
    private static func parseUntil(_ text: Substring, _ start: Time, _ zone: TimeZone?) -> Until? {
        let parts = text.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false)
        guard let date = Time.digits(parts[0], 8), let day = CalendarDay.number(date / 10000, date / 100 % 100, date % 100),
            (start.kind == .day) == (parts.count == 1)
        else { return nil }
        guard parts.count == 2 else { return Until(time: day * millisecondsPerDay, zone: zone) }
        var clock = parts[1]
        if start.zone != nil {
            guard clock.hasSuffix("Z") else { return nil }
            clock = clock.dropLast()
        }
        guard let number = Time.digits(clock, 6) else { return nil }
        let (hours, minutes, seconds) = (number / 10000, number / 100 % 100, number % 100)
        guard hours < 24, minutes < 60, seconds < 60 else { return nil }
        return Until(time: day * millisecondsPerDay + Int64((hours * 60 + minutes) * 60 + seconds) * 1000, zone: zone)
    }

    // MARK: The days of a period

    private func hasMonthDay(_ day: Int, of count: Int) -> Bool {
        monthDays.isEmpty || monthDays.contains { $0 == day || $0 == day - count - 1 }
    }

    /// The days of a month that the rule means
    private func days(in year: Int, _ month: Int, first: Int64, firstOfYear: Int64) -> [Int64] {
        guard months.isEmpty || months.contains(month) else { return [] }
        let count = CalendarDay.count(year, month)
        let isInYear = frequency == .yearly && months.isEmpty
        return (1...count).compactMap { day in
            guard hasMonthDay(day, of: count) else { return nil }
            let number = first + Int64(day) - 1
            if days.isEmpty { return number }
            // Such as the second Tuesday, or the last one, of the month or of the year
            let index = isInYear ? number - firstOfYear : Int64(day) - 1
            let all = Int64(isInYear ? (CalendarDay.isLeap(year) ? 366 : 365) : count)
            let weekday = CalendarDay.weekday(of: number)
            let isMeant = days.contains { wanted in
                wanted.day == weekday
                    && (wanted.number == 0 || wanted.number == index / 7 + 1 || -wanted.number == (all - 1 - index) / 7 + 1)
            }
            return isMeant ? number : nil
        }
    }

    /// Whether a rule for days or weeks means a day. `nil` if there is no such day.
    private func isDay(_ number: Int64) -> Bool? {
        let weekday = CalendarDay.weekday(of: number)
        if !days.isEmpty, !days.contains(where: { $0.day == weekday }) { return false }
        if months.isEmpty, monthDays.isEmpty { return true }
        guard let date = CalendarDay.date(number) else { return nil }
        return (months.isEmpty || months.contains(date.month)) && hasMonthDay(date.day, of: CalendarDay.count(date.year, date.month))
    }

    /// The first day of a period and those in it that the rule means. `nil` if there is none after the year 9999.
    private func period(_ index: Int64, from start: Int64) -> (first: Int64, days: [Int64])? {
        guard case (let next, false) = index.multipliedReportingOverflow(by: interval), next < 4_000_000 else { return nil }
        var found: [Int64]
        let first: Int64
        switch frequency {
        case .daily:
            first = start + next
            guard let isDay = isDay(first) else { return nil }
            found = isDay ? [first] : []
        case .weekly:
            first = start + next * 7 - floorRemainder(CalendarDay.weekday(of: start) - firstWeekday, 7)
            // The first week can begin before the year 1, and the last one end after 9999
            found = (first..<first + 7).filter { isDay($0) ?? false }
        case .monthly:
            guard let date = CalendarDay.date(start) else { return nil }
            let month = date.year * 12 + date.month - 1 + Int(next)
            guard let day = CalendarDay.number(month / 12, month % 12 + 1, 1) else { return nil }
            first = day
            found = days(in: month / 12, month % 12 + 1, first: day, firstOfYear: 0)
        case .yearly:
            guard let date = CalendarDay.date(start), let day = CalendarDay.number(date.year + Int(next), 1, 1) else { return nil }
            first = day
            found = []
            var month = day
            for number in 1...12 {
                found += days(in: date.year + Int(next), number, first: month, firstOfYear: day)
                month += Int64(CalendarDay.count(date.year + Int(next), number))
            }
        }
        if !positions.isEmpty {
            let count = Int64(found.count)
            found = found.enumerated().filter { index, _ in
                positions.contains { $0 == Int64(index) + 1 || $0 == Int64(index) - count }
            }.map(\.element)
        }
        return CalendarDay.date(max(first, start)) == nil ? nil : (first, found)
    }

    /// The start, and then all other times from `from` on, in order, in milliseconds on the clock. **There can be no end.** It stops at
    /// the latest when a time would be after `until`.
    func times(start: Int64, from: Int64 = .min, until: Int64 = .max) -> AnyIterator<Int64> {
        let day = floorDivide(start, millisecondsPerDay)
        let clock = floorRemainder(start, millisecondsPerDay)
        let fromDay = from == .min ? day : floorDivide(from, millisecondsPerDay)
        let untilDay = until == .max ? Int64.max : floorDivide(until, millisecondsPerDay)
        var next: Int64 = 0
        // With COUNT, the times from before have to be counted
        if count == nil {
            // The longest that each can be, so that this is never too late
            let length: Int64 = switch frequency {
            case .daily: 1
            case .weekly: 7
            case .monthly: 31
            case .yearly: 366
            }
            next = max(0, max(0, fromDay - day) / length / interval - 1)
        }
        var lastDay = max(day, fromDay)
        var counted = 0
        var found: ArraySlice<Int64> = []
        var isDone = false
        return AnyIterator {
            if counted == 0 {
                counted = 1
                return start
            }
            while !isDone, counted < self.count ?? .max {
                guard let nextDay = found.popFirst() else {
                    let period = self.period(next, from: day)
                    next += 1
                    if let period, period.first <= untilDay, period.first <= lastDay + Self.daysWithout {
                        found = period.days[...]
                        continue
                    }
                    break
                }
                let time = nextDay * millisecondsPerDay + clock
                if time <= start { continue }
                if time > until || self.until?.isBefore(time) == true { break }
                counted += 1
                lastDay = max(lastDay, nextDay)
                if time >= from { return time }
            }
            isDone = true
            return nil
        }
    }

    /// Whether the start is one of the days that the rule means. It takes place anyway.
    func isMeant(_ start: Int64) -> Bool {
        let day = floorDivide(start, millisecondsPerDay)
        return period(0, from: day)?.days.contains(day) ?? false
    }

    // MARK: Changing one

    /// The parts that say on which days it repeats, such as `BYDAY=MO`. Without them, it is as in the start.
    static func days(of text: String) -> [Substring] { text.split(separator: ";").filter { $0.hasPrefix("BY") } }

    /// The rule for a start that is some days later, where every time is later by the same. `nil` if no rule says that, such as for the
    /// day after each second Tuesday of a month, or if this one can't be read.
    static func move(_ text: String, start: Time, days: Int64) -> String? {
        if days == 0 || self.days(of: text).isEmpty { return text }
        guard let rule = Rule(text, start: start, zone: nil), rule.frequency == .daily || rule.frequency == .weekly,
            rule.months.isEmpty, rule.monthDays.isEmpty
        else { return nil }
        let days = floorRemainder(days, 7)
        func name(_ day: Int64) -> String { weekdays[Int((day + days) % 7)] }
        var parts = text.split(separator: ";", omittingEmptySubsequences: false).map { part in
            part.hasPrefix("BYDAY=") ? "BYDAY=" + rule.days.map { name($0.day) }.joined(separator: ",") : String(part)
        }
        // Some days could get into another week than the others. That only matters if weeks are left out or have positions.
        func isInNext(_ day: Int64) -> Bool { floorRemainder(day - rule.firstWeekday, 7) + days >= 7 }
        let withStart = isInNext(CalendarDay.weekday(of: start.dayNumber))
        let isSplit = rule.days.contains { isInNext($0.day) != withStart }
        if rule.frequency == .weekly, rule.interval > 1 || !rule.positions.isEmpty, isSplit {
            parts.removeAll { $0.hasPrefix("WKST=") }
            // Weeks begin on Monday if nothing else is said
            let first = name(rule.firstWeekday)
            if first != weekdays[0] { parts.append("WKST=\(first)") }
        }
        return parts.joined(separator: ";")
    }

    /// A rule without `COUNT` and `UNTIL`
    public static func withoutEnd(_ rule: String) -> String {
        rule.split(separator: ";", omittingEmptySubsequences: false).filter { !isEnd($0) }.joined(separator: ";")
    }

    private static func isEnd(_ part: Substring) -> Bool { part.hasPrefix("COUNT=") || part.hasPrefix("UNTIL=") }

    /// How a rule ends, such as `COUNT=5`
    static func end(of rule: String) -> String? { rule.split(separator: ";").first(where: isEnd).map(String.init) }

    /// The same rule with another end, or without one
    static func with(end: String?, _ rule: String) -> String { withoutEnd(rule) + (end.map { ";" + $0 } ?? "") }
}

/// The moment when a clock shows a time, in milliseconds since 1970
func moment(ofClock clock: Int64, in zone: TimeZone) -> Int64? {
    guard let time = try? Time(kind: .clock, value: clock), let date = time.date(in: zone) else { return nil }
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

/// What a clock shows at a moment, both in milliseconds
func clock(ofMoment moment: Int64, in zone: TimeZone) -> Int64 {
    moment + Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(moment) / 1000))) * 1000
}
