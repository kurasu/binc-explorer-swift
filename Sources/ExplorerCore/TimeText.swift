import Binc
import Foundation

/// A sentence about something that was typed
public struct TypingError: LocalizedError, Equatable, ExpressibleByStringInterpolation {
    public let message: String
    public init(_ message: String) { self.message = message }
    public init(stringLiteral value: String) { message = value }
    public var errorDescription: String? { message }
}

let millisecondsPerDay: Int64 = 86_400_000

extension Time {
    private static let examples: TypingError = "not a time, such as 2027-01-11, 2027-01-11T18:00[Europe/Berlin], --05-01 or PT1H30M"
    private static let noSuchDay: TypingError = "a day that doesn't exist, or not in the years 1 to 9999"
    private static let noSuchTime: TypingError = "a time that no clock shows"

    /// Read what `description` writes, as all tools of binc do. Seconds can be left out, there can be a space instead of the `T`, and a
    /// moment can have another offset than `Z`.
    public init(text: String) throws(TypingError) {
        var text = Substring(text)
        var zone = ""
        if text.hasSuffix("]") {
            guard let start = text.firstIndex(of: "[") else { throw Self.examples }
            zone = String(text[text.index(after: start)...].dropLast())
            text = text[..<start]
            if zone.isEmpty { throw Self.examples }
        }
        if text.hasPrefix("kind ") {
            let parts = text.dropFirst(5).split(separator: ": ", maxSplits: 1)
            guard parts.count == 2, let kind = UInt64(parts[0]), let value = Int64(parts[1]), !(1...6 ~= kind) else { throw Self.examples }
            self = try Self.make(Kind(rawValue: kind), value, zone)
            return
        }
        guard text.utf8.allSatisfy({ $0 < 128 }) else { throw Self.examples }
        if let separator = text.firstIndex(where: { $0 == "T" || $0 == " " }), !text[..<separator].contains("P") {
            let days = try Self.parseDay(text[..<separator])
            let (clock, offset) = try Self.splitOffset(text[text.index(after: separator)...])
            let value = days * millisecondsPerDay + (try Self.parseClock(clock))
            if let offset {
                guard zone.isEmpty else {
                    throw "a time with both an offset from UTC and a time zone: leave out the offset"
                }
                self = try Self.make(.moment, value - offset)
            } else {
                self = try Self.make(.clock, value, zone)
            }
            return
        }
        guard zone.isEmpty else { throw "a time zone without a time: write it as 2027-01-11T18:00[Europe/Berlin]" }
        if text.hasPrefix("--") {
            // 2000 has a 29 February
            self = try Self.make(.dayInEveryYear, try Self.parseDay("2000-" + text.dropFirst(2)))
        } else if text.hasPrefix("P") {
            self = try Self.parseLength(text.dropFirst(), sign: 1)
        } else if text.hasPrefix("-P") {
            self = try Self.parseLength(text.dropFirst(2), sign: -1)
        } else {
            self = try Self.make(.day, try Self.parseDay(text))
        }
    }

    private static func make(_ kind: Kind, _ value: Int64, _ zone: String = "") throws(TypingError) -> Time {
        guard let time = try? Time(kind: kind, value: value, zone: zone) else { throw noSuchDay }
        return time
    }

    /// A number with exactly so many digits
    static func digits(_ text: Substring, _ count: Int) -> Int? {
        text.utf8.count == count && text.utf8.allSatisfy { 48...57 ~= $0 } ? Int(text) : nil
    }

    private static func parseDay(_ text: Substring) throws(TypingError) -> Int64 {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = digits(parts[0], 4), let month = digits(parts[1], 2), let day = digits(parts[2], 2) else {
            throw examples
        }
        guard let number = CalendarDay.number(year, month, day) else { throw noSuchDay }
        return number
    }

    private static func parseClock(_ text: Substring) throws(TypingError) -> Int64 {
        let halves = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let parts = (halves.first ?? "").split(separator: ":", omittingEmptySubsequences: false).map { digits($0, 2) }
        guard parts.count == 3 || parts.count == 2 && halves.count == 1, !parts.contains(nil) else { throw examples }
        let numbers = parts.map { Int64($0!) } + (parts.count == 2 ? [0] : [])
        guard numbers[0] < 24, numbers[1] < 60, numbers[2] < 60 else { throw noSuchTime }
        guard let part = halves.count == 2 ? fraction(halves[1]) : 0 else { throw examples }
        return ((numbers[0] * 60 + numbers[1]) * 60 + numbers[2]) * 1000 + part
    }

    /// Parts of a second in milliseconds
    private static func fraction(_ text: Substring) -> Int64? {
        guard 1...3 ~= text.utf8.count, let number = digits(text, text.utf8.count) else { return nil }
        return Int64(number) * [100, 10, 1][text.utf8.count - 1]
    }

    private static func splitOffset(_ text: Substring) throws(TypingError) -> (Substring, Int64?) {
        if text.hasSuffix("Z") || text.hasSuffix("z") { return (text.dropLast(), 0) }
        guard let at = text.lastIndex(where: { $0 == "+" || $0 == "-" }) else { return (text, nil) }
        let parts = text[text.index(after: at)...].split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let hours = digits(parts[0], 2), let minutes = digits(parts[1], 2) else { throw examples }
        guard hours < 24, minutes < 60 else { throw noSuchTime }
        return (text[..<at], Int64(hours * 60 + minutes) * 60000 * (text[at] == "-" ? -1 : 1))
    }

    /// What comes after the `P`, such as `T1H30M` or `2D`
    private static func parseLength(_ text: Substring, sign: Int64) throws(TypingError) -> Time {
        func number(_ text: Substring, times: Int64) throws(TypingError) -> Int64 {
            guard !text.isEmpty, text.utf8.allSatisfy({ 48...57 ~= $0 }) else { throw examples }
            guard let number = Int64(text), case (let result, false) = number.multipliedReportingOverflow(by: times) else { throw "too long" }
            return result
        }
        func sum(_ a: Int64, _ b: Int64) throws(TypingError) -> Int64 {
            guard case (let result, false) = a.addingReportingOverflow(b) else { throw "too long" }
            return result
        }
        guard text.hasPrefix("T") else {
            if text.contains("T") { throw "a mix of days and hours: write PT26H instead of P1DT2H" }
            guard text.hasSuffix("D") || text.hasSuffix("W") else { throw examples }
            return try make(.lengthInDays, sign * number(text.dropLast(), times: text.hasSuffix("W") ? 7 : 1))
        }
        var rest = text.dropFirst()
        guard !rest.isEmpty else { throw examples }
        var total: Int64 = 0
        for (unit, length) in [("H", 3_600_000), ("M", 60000)] as [(Character, Int64)] {
            if let end = rest.firstIndex(of: unit) {
                total = try sum(total, number(rest[..<end], times: length))
                rest = rest[rest.index(after: end)...]
            }
        }
        if !rest.isEmpty {
            guard rest.hasSuffix("S") else { throw examples }
            let halves = rest.dropLast().split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            guard let whole = halves.first, let part = halves.count == 2 ? fraction(halves[1]) : 0 else { throw examples }
            total = try sum(sum(total, number(whole, times: 1000)), part)
        }
        return try make(.length, sign * total)
    }

    /// As people read it, such as `Mon 2027-01-11 18:00`
    public var shown: String {
        guard kind == .day || kind == .clock else { return description }
        let weekday = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][Int(CalendarDay.weekday(of: dayNumber))]
        var text = description.prefix { $0 != "[" }.replacing("T", with: " ")
        if text.hasSuffix(":00") { text.removeLast(3) }
        return "\(weekday) \(text)"
    }

    /// Milliseconds on the clock, where a day begins at midnight
    var onClock: Int64 { kind == .day ? value * millisecondsPerDay : value }

    /// The day of a day or of a time on the clock, since 1970
    var dayNumber: Int64 { kind == .day ? value : floorDivide(value, millisecondsPerDay) }

    /// The opposite of `onClock`, as a time of the same kind and in the same zone as this one
    func with(clock: Int64) -> Time? {
        try? Time(kind: kind, value: kind == .day ? floorDivide(clock, millisecondsPerDay) : clock, zone: zone)
    }
}

func floorDivide(_ a: Int64, _ b: Int64) -> Int64 { a >= 0 ? a / b : (a - b + 1) / b }
func floorRemainder(_ a: Int64, _ b: Int64) -> Int64 { a - floorDivide(a, b) * b }

/// Days as numbers since 1970
enum CalendarDay {
    static func isLeap(_ year: Int) -> Bool { year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) }

    static func count(_ year: Int, _ month: Int) -> Int {
        month == 2 ? (isLeap(year) ? 29 : 28) : [4, 6, 9, 11].contains(month) ? 30 : 31
    }

    static func number(_ year: Int, _ month: Int, _ day: Int) -> Int64? {
        guard 1...9999 ~= year, 1...12 ~= month, 1...count(year, month) ~= day else { return nil }
        return Time.day(year, month, day).value
    }

    static func date(_ number: Int64) -> (year: Int, month: Int, day: Int)? {
        guard let c = (try? Time(kind: .day, value: number))?.components else { return nil }
        return (c.year!, c.month!, c.day!)
    }

    /// Monday is 0. 1970 began on a Thursday.
    static func weekday(of number: Int64) -> Int64 { floorRemainder(number + 3, 7) }
}
