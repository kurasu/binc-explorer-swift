import Binc
import Foundation

/// When a `binc.event` takes place, as in `docs/conventions/event.md` of binc-rs. This is a copy, so read it again after an edit.
public struct Event {
    public enum Repetition { case none, rule, unknown }

    /// One time at which an event takes place
    public struct Occurrence: Equatable {
        /// When it would be without any change. A new change for this time gets it as `of`.
        public let of: Time
        /// When it is, as a clock shows it: if it skips the time, this is the one that it shows instead.
        public let start: Time
        /// `nil` if it has no end. For days, it is the last one, which belongs to it.
        public let end: Time?
        /// The start in UTC. `nil` for days and without a time zone, or if that is not known here.
        public let moment: Time?
        /// The nodes that change this time. The last one wins.
        public let changes: [Node]

        /// From when until when, with the time zone if it isn't the one of whoever looks at it
        public func shown(ownZone: String?) -> String {
            var text = start.shown
            if let end, end != start {
                let isSameDay = end.dayNumber == start.dayNumber
                let time = end.shown
                // Only the time if it ends on the same day
                text += isSameDay && time.contains(":") ? "–" + (time.split(separator: " ").last ?? "") : " – " + time
            }
            if let zone = start.zone, zone != ownZone { text += " (\(zone))" }
            return text
        }
    }

    private struct Start {
        let time: Time
        let zone: TimeZone?

        init(_ time: Time) {
            self.time = time
            zone = time.zone.flatMap(TimeZone.init(identifier:))
        }

        /// `nil` if it isn't a planned time
        init?(_ node: Node) {
            guard let time = node.time("start", .planned) else { return nil }
            self.init(time)
        }
    }

    /// What it is for something that starts on a day, and for a time on the clock
    private struct Durations {
        var forDays, forClock: Time?

        init(_ node: Node) {
            guard let time = node.time("duration", .duration) else { return }
            forClock = time
            if time.kind == .lengthInDays { forDays = time }
        }

        subscript(start: Start) -> Time? { start.time.kind == .day ? forDays : forClock }
    }

    private struct Change {
        let node: Node
        let start: Start?
        let durations: Durations
        let isCancelled: Bool?
    }

    public let node: Node
    public let repetition: Repetition
    private let start: Start
    private let durations: Durations
    private let rule: Rule?
    /// By the time that they change, each in the order of the nodes
    private let changes: [Int64: [Change]]

    /// `nil` if it isn't an event, or if it has no start and so isn't in any calendar
    public init?(_ node: Node) {
        guard node.type == Kind.event, let start = Start(node) else { return nil }
        self.node = node
        self.start = start
        durations = Durations(node)
        let text = node["repeat", default: ""]
        rule = Rule(text, start: start.time, zone: start.zone)
        repetition = text.isEmpty ? .none : rule == nil ? .unknown : .rule
        var changes: [Int64: [Change]] = [:]
        for node in node.children where node.type == Kind.eventChange {
            // The time zone doesn't count
            guard let of: Time = node["of"], of.kind == start.time.kind else { continue }
            let status = node["status", default: ""]
            let change = Change(
                node: node, start: Start(node), durations: Durations(node), isCancelled: status.isEmpty ? nil : status == "cancelled")
            changes[of.onClock, default: []].append(change)
        }
        self.changes = changes
    }

    /// All times at which it takes place, in the order that they had before any change, without those that are cancelled.
    /// **There can be no end.**
    public func times() -> AnyIterator<Occurrence> {
        let planned = planned(from: .min)
        var changed = changes.keys.sorted()[...]
        var next = planned.next()
        return AnyIterator {
            while true {
                let of: Int64
                if let first = changed.first, first <= next ?? .max {
                    of = first
                    changed.removeFirst()
                    if next == first { next = planned.next() }
                } else if let time = next {
                    of = time
                    next = planned.next()
                } else {
                    return nil
                }
                if let occurrence = occurrence(of) { return occurrence }
            }
        }
    }

    /// The times of the rule, on the clock. The start is always there.
    private func planned(from: Int64) -> AnyIterator<Int64> {
        rule?.times(start: start.time.onClock, from: from) ?? AnyIterator([start.time.onClock].makeIterator())
    }

    /// The next times from a day on. If there are none in the next year, these are the first ones, and `areFirst` is true.
    public func nextTimes(_ count: Int, from today: Time) -> (times: [Occurrence], areFirst: Bool) {
        let first = today.onClock
        let last = first + 370 * millisecondsPerDay
        // Those that have started before, and what a time zone can change
        let length = durations[start].map { $0.kind == .lengthInDays ? $0.value.multipliedReportingOverflow(by: millisecondsPerDay).partialValue : $0.value }
        let margin = min(max(length ?? 0, millisecondsPerDay), 370 * millisecondsPerDay) + 2 * millisecondsPerDay
        func isVisible(_ time: Occurrence) -> Bool {
            let end = time.end ?? time.start
            // The last day belongs to it
            return (end.kind == .day ? end.value >= today.value : end.onClock >= first) && time.start.onClock <= last
        }
        // Those with changes can have come from anywhere
        var found = changes.keys.compactMap(occurrence).filter(isVisible)
        let changed = found.count
        for of in planned(from: first - margin) where changes[of] == nil {
            if of > last || found.count == changed + count { break }
            if let time = occurrence(of), isVisible(time) { found.append(time) }
        }
        found.sort { $0.start.onClock < $1.start.onClock }
        return found.isEmpty ? (Array(times().prefix(count)), true) : (Array(found.prefix(count)), false)
    }

    /// `nil` if it is cancelled
    private func occurrence(_ of: Int64) -> Occurrence? {
        let changes = self.changes[of] ?? []
        if changes.reversed().lazy.compactMap(\.isCancelled).first == true { return nil }
        guard let planned = self.start.time.with(clock: of) else { return nil }
        let moved = changes.reversed().lazy.compactMap(\.start).first
        let start = moved ?? self.start
        let time = moved?.time.onClock ?? of
        let duration = changes.reversed().lazy.compactMap { $0.durations[start] }.first ?? durations[start]

        let moment = start.zone.flatMap { ExplorerCore.moment(ofClock: time, in: $0) }
        // What the clock shows then, or the time itself if nobody knows when that is
        func shown(_ moment: Int64?, _ time: Int64) -> Int64 {
            if let moment, let zone = start.zone { clock(ofMoment: moment, in: zone) } else { time }
        }
        func sum(_ a: Int64, _ b: Int64) -> Int64? {
            let (result, overflow) = a.addingReportingOverflow(b)
            return overflow ? nil : result
        }
        var end: Int64?
        if let duration, duration.kind == .lengthInDays {
            let (length, overflow) = duration.value.multipliedReportingOverflow(by: millisecondsPerDay)
            if !overflow, let clock = sum(time, length) {
                end = shown(start.zone.flatMap { ExplorerCore.moment(ofClock: clock, in: $0) }, clock)
            }
        } else if let duration {
            if let clock = sum(time, duration.value) { end = shown(moment.flatMap { sum($0, duration.value) }, clock) }
        } else if start.time.kind == .day {
            end = time + millisecondsPerDay
        }
        if start.time.kind == .day { end = end.map { $0 - millisecondsPerDay } }
        guard let first = start.time.with(clock: shown(moment, time)) else { return nil }
        return Occurrence(
            of: planned, start: first, end: end.flatMap { start.time.with(clock: $0) },
            moment: moment.flatMap { try? Time(kind: .moment, value: $0) }, changes: changes.map(\.node))
    }

    // MARK: Changing events, so that all applications write the same

    /// The usual rules, without how long they apply
    public static let usualRules = [
        ("FREQ=DAILY", "Every day"), ("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", "Monday to Friday"), ("FREQ=WEEKLY", "Every week"),
        ("FREQ=WEEKLY;INTERVAL=2", "Every two weeks"), ("FREQ=MONTHLY", "Every month"), ("FREQ=YEARLY", "Every year"),
    ]

    /// More times than anybody plans one by one
    private static let mostTimes = 100_000

    public static func ruleWithoutEnd(_ rule: String) -> String { Rule.withoutEnd(rule) }
    /// How a rule ends, such as `COUNT=5`
    public static func end(of rule: String) -> String? { Rule.end(of: rule) }
    /// The same rule with another end, or without one
    public static func rule(_ rule: String, end: String?) -> String { Rule.with(end: end, rule) }

    /// The end of a rule after which nothing happens after a day
    public static func end(of rule: String, start: Time, onDay day: Time) throws(TypingError) -> String {
        guard let times = times(start, withoutEnd(rule)) else { throw "This rule can't be read here" }
        var last: Int64?
        for (index, time) in times.enumerated() {
            if time >= day.onClock + millisecondsPerDay || index == mostTimes { break }
            last = time
        }
        guard let last, let last = start.with(clock: last) else { throw "The first time is after that day" }
        guard let until = until(last) else { throw "Nobody knows the time zone \(start.zone ?? "")" }
        return until
    }

    private static func withoutEnd(_ rule: String) -> String { Rule.withoutEnd(rule) }

    private static func times(_ start: Time, _ rule: String) -> AnyIterator<Int64>? {
        if rule.isEmpty { return AnyIterator([start.onClock].makeIterator()) }
        return Rule(rule, start: start, zone: start.zone.flatMap(TimeZone.init(identifier:)))?.times(start: start.onClock)
    }

    /// `UNTIL` in the form that belongs to the start, so that this is the last time. `nil` if nobody knows the time zone.
    private static func until(_ last: Time) -> String? {
        func digits(_ time: Time) -> String {
            // Fractions of a second have no place in it
            let text = time.description.prefix { !"[Z.".contains($0) }
            return text.filter { $0 != "-" && $0 != ":" }
        }
        guard last.kind == .clock, let zone = last.zone else { return "UNTIL=" + digits(last) }
        guard let known = TimeZone(identifier: zone), let moment = moment(ofClock: last.value, in: known),
            let time = try? Time(kind: .moment, value: moment)
        else { return nil }
        return "UNTIL=\(digits(time))Z"
    }

    /// Another start for an event, with what has to move along: the times that are different, and the weekdays and the end of the rule.
    /// Otherwise the changes would mean other times, or none. **Never set a start without this.**
    public struct Move {
        let node: Node
        let start: Time
        private var changes: [(Node, Time)] = []
        private(set) var rule: String?
        /// The parts of the rule that still mean the same days as before, although the start is on another one, such as `BYDAY=2TU` for
        /// each month. Then only the start would move to that day.
        public private(set) var daysThatStay: String?

        public init(_ node: Node, to start: Time) {
            self.node = node
            self.start = start
            guard let old = node.time("start", .planned) else { return }
            let difference = start.onClock - old.onClock
            for change in node.children where change.type == Kind.eventChange {
                // One of another kind had no effect before
                guard let of: Time = change["of"], of.kind == old.kind, let new = start.with(clock: of.onClock + difference) else { continue }
                changes.append((change, new))
            }
            let oldRule = node["repeat", default: ""]
            var rule = oldRule
            if let moved = Rule.move(oldRule, start: old, days: start.dayNumber - old.dayNumber) {
                rule = moved
            } else {
                daysThatStay = Rule.days(of: oldRule).joined(separator: ";")
            }
            // One that can't be read stays as it is
            if Rule.end(of: oldRule)?.hasPrefix("UNTIL=") == true, let times = Event.times(old, oldRule) {
                let times = Array(times.prefix(mostTimes))
                if times.count < mostTimes, let last = times.last, let last = start.with(clock: last + difference), let end = until(last) {
                    rule = Rule.with(end: end, rule)
                }
            }
            if rule != oldRule { self.rule = rule }
        }

        public func apply() throws {
            try node.document.transaction {
                try node.set("start", to: start)
                for (change, of) in changes { try change.set("of", to: of) }
                if let rule { try node.set("repeat", to: rule) }
            }
        }
    }

    /// This time and all that follow as an event of their own, so that they can be changed. The rule of the first one ends before that.
    /// Together, both take place when the event did before, and nothing links them. `Split` in `binc-conventions` does the same.
    public struct Split {
        private let node: Node
        private let start: Time
        private let rules: (before: String, after: String)
        private let moving: [Node]

        /// Throws an error that says why it isn't possible
        public init(_ event: Event, at time: Occurrence) throws(TypingError) {
            node = event.node
            let rule = node["repeat", default: ""]
            guard event.repetition == .rule else { throw "This event has no rule that can be read here" }
            if time.of.onClock == event.start.time.onClock { throw "This is the first time, so change the event itself" }
            if node.parent == nil { throw "The document itself is this event, so there is no place for another one" }
            var (count, last) = (0, event.start.time.onClock)
            let of = time.of.onClock
            for planned in event.planned(from: .min) {
                if planned == of { break }
                if planned > of || count == mostTimes { throw "This time isn't one of the rule" }
                (count, last) = (count + 1, planned)
            }
            guard let start = event.start.time.with(clock: of) else { throw "This isn't a time" }
            self.start = start
            // Nobody can write UNTIL without knowing the time zone. It also isn't exact if the start has parts of a second, or if a whole
            // day was skipped there.
            var before = "COUNT=\(count)"
            if let until = event.start.time.with(clock: last).flatMap(until),
                let times = Event.times(event.start.time, Rule.with(end: until, rule)), times.prefix(count + 1).reduce(0, { count, _ in count + 1 }) == count
            { before = until }
            var end = Rule.end(of: rule)
            // The first ones don't count any more
            if let all = end.flatMap({ $0.hasPrefix("COUNT=") ? Int($0.dropFirst(6)) : nil }) { end = "COUNT=\(all - count)" }
            rules = (Rule.with(end: before, rule), Rule.with(end: end, rule))
            moving = event.changes.filter { $0.key >= of }.values.joined().map(\.node)
        }

        /// Returns the new event, right after the old one. It gets a copy of everything that says how the event is, and of those who take part
        /// and the links. Tasks and whatever else is in the event stay there, because there is only one of each.
        @discardableResult
        public func apply() throws -> Node {
            try node.document.transaction {
                let new = try node.copy(to: node.parent!, at: node.index + 1)
                try new.set("uid", to: UUID().uuidString.lowercased())
                try new.set("start", to: start)
                try new.set("repeat", to: rules.after)
                try node.set("repeat", to: rules.before)
                let moving = Set(moving)
                for child in node.children {
                    if moving.contains(child) { try child.move(to: new) } else if [Kind.participant, Kind.bookmark].contains(child.type) { try child.copyAll(to: new) }
                }
                return new
            }
        }
    }

    /// The node that changes a single time, which is made if there is none
    public func change(for occurrence: Occurrence) throws -> Node {
        if let last = occurrence.changes.last { return last }
        return try node.add(Kind.eventChange, attributes: ["of": occurrence.of])
    }

    /// Whether a change has an effect: it needs an `of` like the start
    public static func hasEffect(_ change: Node) -> Bool {
        guard let of: Time = change["of"], let start: Time = change.parent?["start"] else { return false }
        return of.kind == start.kind
    }
}
