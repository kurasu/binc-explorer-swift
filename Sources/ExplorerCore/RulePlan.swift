import Binc
import Foundation

/// A rule as people choose it in a dialog, such as every last Friday of a month
public struct RulePlan: Equatable, Sendable {
    public enum Unit: CaseIterable, Sendable { case day, week, month, year }

    public enum Days: Equatable, Sendable {
        /// As the start
        case same
        /// Days of the month, where -1 is the last one
        case numbers(Set<Int>)
        /// Such as the last (-1) Friday
        case position(Int, Kind)
    }

    public enum Kind: Hashable, Sendable {
        /// Monday is 0
        case weekday(Int)
        case workday, weekendDay
    }

    public var unit = Unit.week
    public var interval = 1
    /// For weeks. None is the one of the start.
    public var weekdays: Set<Int> = []
    /// For months and years
    public var days = Days.same
    /// For years, from 1. `nil` is the one of the start.
    public var month: Int?
    /// The day with which a week starts
    private var firstWeekday = 0

    public init() {}

    /// `nil` if the rule can't be read, or if it says more than the dialog knows. How it ends doesn't matter.
    public init?(_ text: String, start: Time) {
        let text = Event.ruleWithoutEnd(text)
        guard let rule = Rule(text, start: start, zone: nil), let date = CalendarDay.date(start.dayNumber) else { return nil }
        interval = Int(rule.interval)
        firstWeekday = Int(rule.firstWeekday)
        unit = [.daily: .day, .weekly: .week, .monthly: .month, .yearly: .year][rule.frequency]!
        if unit == .week { weekdays = Set(rule.days.map { Int($0.day) }) }
        if unit == .month || unit == .year {
            let all = Set(rule.days.map { Int($0.day) })
            let kinds: [Set<Int>: Kind] = [[0, 1, 2, 3, 4]: .workday, [5, 6]: .weekendDay]
            if let day = rule.days.first, rule.days.count == 1, day.number != 0 {
                days = .position(Int(day.number), .weekday(Int(day.day)))
            } else if let position = rule.positions.first, rule.positions.count == 1, let kind = kinds[all] ?? (all.count == 1 ? .weekday(all.first!) : nil) {
                days = .position(Int(position), kind)
            } else if rule.monthDays != [Int64(date.day)] {
                days = .numbers(Set(rule.monthDays.map(Int.init)))
            }
            if unit == .year, rule.months.count == 1, rule.months != [date.month] || days != .same { month = rule.months.first }
        }
        // Whatever isn't in the plan would be lost
        guard let same = Rule(self.text(start: start), start: start, zone: nil), Self.means(same, rule, start) else { return nil }
    }

    /// Two rules can say the same in different ways, such as the last Friday
    private static func means(_ a: Rule, _ b: Rule, _ start: Time) -> Bool {
        if a == b { return true }
        func times(_ rule: Rule) -> [Int64] { Array(rule.times(start: start.onClock).prefix(60)) }
        return a.frequency == b.frequency && a.interval == b.interval && a.months == b.months && times(a) == times(b)
    }

    /// The rule, without an end
    public func text(start: Time) -> String {
        var parts = ["FREQ=" + [.day: "DAILY", .week: "WEEKLY", .month: "MONTHLY", .year: "YEARLY"][unit]!]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        func list(_ days: [Int]) -> String { days.map { Rule.weekdays[$0] }.joined(separator: ",") }
        if unit == .week, !weekdays.isEmpty { parts.append("BYDAY=" + list(weekdays.sorted())) }
        if unit == .week, firstWeekday != 0 { parts.append("WKST=" + list([firstWeekday])) }
        if unit == .month || unit == .year {
            // Without a month, the days of a rule for years would be those of all months
            if unit == .year, days != .same || month != nil { parts.append("BYMONTH=\(month ?? CalendarDay.date(start.dayNumber)?.month ?? 1)") }
            switch days {
            case .same: break
            case .numbers(let numbers):
                // Those from the end come last
                let sorted = numbers.sorted { ($0 < 0 ? 100 + $0 : $0) < ($1 < 0 ? 100 + $1 : $1) }
                if !numbers.isEmpty { parts.append("BYMONTHDAY=" + sorted.map(String.init).joined(separator: ",")) }
            case .position(let position, .weekday(let day)): parts.append("BYDAY=\(position)" + list([day]))
            case .position(let position, .workday): parts.append("BYDAY=\(list([0, 1, 2, 3, 4]));BYSETPOS=\(position)")
            case .position(let position, .weekendDay): parts.append("BYDAY=\(list([5, 6]));BYSETPOS=\(position)")
            }
        }
        return parts.joined(separator: ";")
    }

    /// The first times, and whether the start is one of the days that the rule means. Nobody has to wait for a rule without any time.
    public func times(_ count: Int, start: Time) -> (times: [Time], startsThere: Bool) {
        guard let rule = Rule(text(start: start), start: start, zone: nil) else { return ([], false) }
        let isMeant = rule.isMeant(start.onClock)
        return (rule.times(start: start.onClock).prefix(isMeant ? count : count + 1).compactMap(start.with(clock:)), isMeant)
    }

    // MARK: Words

    public static let weekdayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    public static let monthNames = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
    ]
    public static let positions = [(1, "first"), (2, "second"), (3, "third"), (4, "fourth"), (5, "fifth"), (-1, "last"), (-2, "second to last")]
    public static let kinds: [(Kind, String)] =
        weekdayNames.enumerated().map { (.weekday($0), $1) } + [(.workday, "day from Monday to Friday"), (.weekendDay, "day of a weekend")]

    /// Such as “Every month, on the last Friday”
    public var words: String {
        func list(_ words: [String]) -> String { words.count < 2 ? words.joined() : words.dropLast().joined(separator: ", ") + " and " + words.last! }
        let name = [.day: "day", .week: "week", .month: "month", .year: "year"][unit]!
        var text = interval == 1 ? "Every \(name)" : "Every \(interval) \(name)s"
        if unit == .week, !weekdays.isEmpty { text += ", on \(list(weekdays.sorted().map { Self.weekdayNames[$0] }))" }
        if unit == .month || unit == .year {
            switch days {
            case .same: break
            case .numbers(let numbers):
                let named = numbers.filter { $0 > 0 }.sorted().map(String.init)
                let fromEnd = numbers.filter { $0 < 0 }.sorted(by: >).map { $0 == -1 ? "the last day" : "the day \(-$0 - 1) before the last" }
                text += ", on " + list((named.isEmpty ? [] : ["day " + list(named)]) + fromEnd)
            case .position(let position, let kind):
                let which = Self.positions.first { $0.0 == position }?.1 ?? (position > 0 ? "\(position)." : "\(-position). to last")
                text += ", on the \(which) \(Self.kinds.first { $0.0 == kind }!.1)"
            }
            if unit == .year, let month { text += " in \(Self.monthNames[month - 1])" }
        }
        return text
    }
}
