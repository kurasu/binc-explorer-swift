import Binc
import Foundation
import Testing

@testable import ExplorerCore

/// The folder with the repositories
let repositories = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../..").standardized
let examples = repositories.appending(path: "binc-rs/docs/conventions/examples")

func example(_ name: String) throws -> BincDocument {
    try BincDocument(data: Data(contentsOf: examples.appending(path: "\(name).binc")))
}

struct Failure: Error {}

struct TimeTests {
    @Test func texts() throws {
        for (text, kind, value, shown) in [
            ("2027-01-11T17:00:00Z", Time.Kind.moment, 1_799_686_800_000, "2027-01-11T17:00:00Z"),
            ("2027-01-11 18:00+01:00", .moment, 1_799_686_800_000, "2027-01-11T17:00:00Z"),
            ("1969-12-31T23:59:59.999Z", .moment, -1, "1969-12-31T23:59:59.999Z"),
            ("1970-01-01T00:00:01.5Z", .moment, 1500, "1970-01-01T00:00:01.5Z"),
            ("2027-01-11T18:00[Europe/Berlin]", .clock, 1_799_690_400_000, "2027-01-11T18:00:00[Europe/Berlin]"),
            ("2027-01-11 18:00", .clock, 1_799_690_400_000, "2027-01-11T18:00:00"),
            ("2027-03-20", .day, 20897, "2027-03-20"), ("0001-01-01", .day, -719_162, "0001-01-01"),
            ("--05-01", .dayInEveryYear, 11078, "--05-01"), ("--02-29", .dayInEveryYear, 11016, "--02-29"),
            ("PT1H30M", .length, 5_400_000, "PT1H30M"), ("-PT0.25S", .length, -250, "-PT0.25S"), ("PT90M", .length, 5_400_000, "PT1H30M"),
            ("P2D", .lengthInDays, 2, "P2D"), ("P2W", .lengthInDays, 14, "P14D"), ("kind 9: 5", Time.Kind(rawValue: 9), 5, "kind 9: 5"),
        ] {
            let time = try Time(text: text)
            #expect(time.kind == kind && time.value == Int64(value) && time.description == shown, "\(text): \(time)")
            #expect(try Time(text: time.description) == time)
        }
        for text in [
            "", "x", "2027-02-29", "2027-13-01", "2027-1-1", "0000-01-01", "2027-01-11T24:00", "2027-01-11T18", "2027-01-11T18:00.5",
            "2027-01-11[Europe/Berlin]", "2027-01-11T18:00[]", "2027-01-11T18:00Z[Europe/Berlin]", "--02-30", "P", "PT", "P1DT2H", "PT1X",
            "P99999999999999999999D", "PT9223372036854775807H", "kind 2: 5", "２027-01-11", "2027-01-11T18:00:00.1234Z",
        ] { #expect(throws: TypingError.self, "\(text)") { try Time(text: text) } }
    }

    @Test func forPeople() throws {
        #expect(try Time(text: "2027-01-11").shown == "Mon 2027-01-11")
        #expect(try Time(text: "2026-03-28T19:00[Europe/Berlin]").shown == "Sat 2026-03-28 19:00")
        #expect(try Time(text: "2026-03-29T19:00:05").shown == "Sun 2026-03-29 19:00:05")
        #expect(throws: TypingError.self) { try TimeUse.duration.read("PT0S") }
        #expect(throws: TypingError.self) { try TimeUse.planned.read("--05-01") }
    }
}

struct EventTests {
    /// Compare the times of all events with a list in JSON
    private func compare(_ document: BincDocument, _ expected: [[String: Any]]) throws -> Int {
        var count = 0
        for event in expected {
            let node = try document.node(event["node"] as! Int)
            let times = event["times"] as? [[String: Any]] ?? []
            guard let read = Event(node) else {
                #expect(times.isEmpty, "\(node)")
                continue
            }
            let found = Array(read.times().prefix(max(times.count, 1)))
            let texts = found.map { [$0.start.description, $0.end?.description, $0.moment?.description] }
            let wanted = times.map { [$0["start"] as? String, ($0["end"] ?? $0["last"]) as? String, $0["moment"] as? String] }
            #expect(texts == wanted, "\(node) \(node["repeat", default: ""])")
            count += 1
        }
        return count
    }

    private func events(_ json: Data) throws -> [[String: Any]] {
        (try JSONSerialization.jsonObject(with: json) as! [String: Any])["events"] as! [[String: Any]]
    }

    @Test(arguments: ["events", "repeating"]) func examples(name: String) throws {
        let json = try Data(contentsOf: ExplorerTests.examples.appending(path: "\(name).json"))
        #expect(try compare(example(name), events(json)) > 10)
    }

    /// Random events, which the test `python_finds_the_same` in binc-rs has left in a folder: `BINC_EVENTS=../binc-rs/target/tmp`
    nonisolated static let random: [URL] = {
        guard let folder = ProcessInfo.processInfo.environment["BINC_EVENTS"] else { return [] }
        let files = try? FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)
        return files!.filter { $0.lastPathComponent.hasPrefix("random-") && $0.pathExtension == "binc" }
    }()

    @Test(arguments: random) func sameAsPython(file: URL) throws {
        let python = Process()
        python.executableURL = URL(filePath: "/usr/bin/env")
        python.arguments = ["python3", repositories.appending(path: "binc-rs/conformance/reference/conventions.py").path, "show", file.path]
        let output = Pipe()
        python.standardOutput = output
        try python.run()
        let json = output.fileHandleForReading.readDataToEndOfFile()
        #expect(try compare(BincDocument(data: Data(contentsOf: file)), events(json)) > 100)
    }

    private func event(_ start: String, _ rule: String) throws -> Node {
        let node = try BincDocument().root.add(Kind.event, attributes: ["start": Time(text: start)])
        if !rule.isEmpty { node["repeat"] = rule }
        return node
    }

    private func move(_ start: String, _ rule: String, _ new: String) throws -> (rule: String, stays: String?) {
        let node = try event(start, rule)
        let move = Event.Move(node, to: try Time(text: new))
        try move.apply()
        return (node["repeat", default: ""], move.daysThatStay)
    }

    @Test func endOfARule() throws {
        func end(_ start: String, _ day: String) throws -> String {
            try Event.end(of: "FREQ=DAILY;COUNT=2", start: Time(text: start), onDay: Time(text: day))
        }
        #expect(try end("2027-03-01", "2027-03-20") == "UNTIL=20270320")
        #expect(try end("2027-03-01T10:00", "2027-03-20") == "UNTIL=20270320T100000")
        // Before and after summer time begins
        #expect(try end("2027-03-01T10:00[Europe/Berlin]", "2027-03-20") == "UNTIL=20270320T090000Z")
        #expect(try end("2027-03-01T10:00[Europe/Berlin]", "2027-03-30") == "UNTIL=20270330T080000Z")
        #expect(throws: TypingError.self) { try end("2027-03-01T10:00[Europe/Berlin]", "2027-02-28") }
        #expect(throws: TypingError.self) { try end("2027-03-01T10:00[Example/Nowhere]", "2027-03-20") }
        #expect(Event.rule("FREQ=DAILY;COUNT=2;BYDAY=MO", end: "COUNT=5") == "FREQ=DAILY;BYDAY=MO;COUNT=5")
        #expect(Event.end(of: "FREQ=DAILY;COUNT=2") == "COUNT=2" && Event.end(of: "FREQ=DAILY") == nil)
    }

    @Test func weekdaysMoveAlong() throws {
        let weekly = "FREQ=WEEKLY;BYDAY=MO,WE;COUNT=4", split = "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU"
        for (rule, new, expected) in [
            (weekly, "2027-03-02T10:00", "FREQ=WEEKLY;BYDAY=TU,TH;COUNT=4"), (weekly, "2027-02-28T10:00", "FREQ=WEEKLY;BYDAY=SU,TU;COUNT=4"),
            (weekly, "2027-03-01T12:00", weekly), (weekly, "2027-03-08T10:00", weekly),
            // The last time is on Friday, 12 March
            ("FREQ=WEEKLY;BYDAY=MO,FR;UNTIL=20270313T100000", "2027-03-02T09:00", "FREQ=WEEKLY;BYDAY=TU,SA;UNTIL=20270313T090000"),
            (split, "2027-03-02T10:00", "FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,MO;WKST=TU"),
            ("FREQ=HOURLY;UNTIL=20270405", "2027-03-29", "FREQ=HOURLY;UNTIL=20270405"),
        ] { #expect(try move("2027-03-01T10:00", rule, new).rule == expected) }
        for (rule, days) in [("FREQ=MONTHLY;BYDAY=1MO", "BYDAY=1MO"), ("FREQ=WEEKLY;BYMONTH=3,4;BYDAY=MO;COUNT=9", "BYMONTH=3,4;BYDAY=MO")] {
            #expect(try move("2027-03-01", rule, "2027-03-02") == (rule, days))
            #expect(try move("2027-03-01", rule, "2027-03-01T10:00") == (rule, nil))
        }
        #expect(try move("2027-03-01", "FREQ=MONTHLY", "2027-03-02").stays == nil)
    }

    /// Also if weeks are left out, have positions, or begin on another day, and if the start isn't one of the weekdays
    @Test func allWeekdaysMoveByTheSame() throws {
        for frequency in ["DAILY", "WEEKLY"] {
            for interval in 1...3 {
                for days in ["MO", "SU", "MO,WE", "TU,SA,SU", "FR,MO", "MO,TU,WE,TH,FR"] {
                    for other in ["", ";WKST=SU", ";WKST=TH", ";BYSETPOS=1", ";BYSETPOS=2,-1;WKST=WE"] {
                        let rule = "FREQ=\(frequency);INTERVAL=\(interval);BYDAY=\(days)\(other)"
                        for first in 1...7 {
                            let start = Time.day(2027, 3, first)
                            let before = Rule(rule, start: start, zone: nil)!.times(start: start.onClock).prefix(12).map { $0 / millisecondsPerDay }
                            for by in stride(from: Int64(-8), through: 8, by: 3) {
                                let new = try Time(kind: .day, value: start.value + by)
                                let moved = try #require(Rule.move(rule, start: start, days: by))
                                let after = Rule(moved, start: new, zone: nil)!.times(start: new.onClock).prefix(12).map { $0 / millisecondsPerDay - by }
                                #expect(Array(after) == Array(before), "\(rule) to \(moved)")
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func singleTimes() throws {
        let node = try event("2027-03-22T10:00[Europe/Berlin]", "FREQ=WEEKLY;UNTIL=20270405T080000Z")
        let times = Array(Event(node)!.times())
        #expect(times.count == 3)
        let change = try Event(node)!.change(for: times[1])
        change["status"] = "cancelled"
        #expect(Event.hasEffect(change) && Array(Event(node)!.times()).count == 2)
        // The change moves along, over the beginning of summer time
        try Event.Move(node, to: Time(text: "2027-03-23T09:30[America/New_York]")).apply()
        #expect(Event(node)!.times().map(\.of.description) == ["2027-03-23T09:30:00[America/New_York]", "2027-04-06T09:30:00[America/New_York]"])
        let next = Event(node)!.nextTimes(6, from: .day(2027, 3, 24))
        #expect(next.times.map(\.start.shown) == ["Tue 2027-04-06 09:30"] && !next.areFirst)
        #expect(Event(node)!.nextTimes(6, from: .day(2029, 1, 1)).areFirst)
        // One that was moved to now from much later
        let late = try #require(Array(Event(node)!.times()).last)
        try Event(node)!.change(for: late)["start"] = Time.day(2027, 3, 25)
        #expect(Event(node)!.nextTimes(6, from: .day(2027, 3, 24)).times.map(\.start.shown) == ["Thu 2027-03-25"])
        #expect(Event(try event("2020-01-01", "FREQ=DAILY"))!.nextTimes(2, from: .day(2027, 3, 24)).times.map(\.start.description)
            == ["2027-03-24", "2027-03-25"])
    }

    /// Both parts together take place when the event did before
    @Test func splitting() throws {
        func times(_ node: Node) throws -> [String] { try #require(Event(node)).times().prefix(40).map { "\($0.of) \($0.start)" } }
        for (start, rule) in [
            ("2027-03-22T10:00[Europe/Berlin]", "FREQ=WEEKLY;COUNT=9"), ("2027-03-22T10:00[Europe/Berlin]", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;UNTIL=20270605T080000Z"),
            ("2027-01-31", "FREQ=MONTHLY;COUNT=8"), ("2027-01-30T10:00", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1,1;UNTIL=20271205T100000"),
            // The start isn't one of the days
            ("2027-09-02T18:00", "FREQ=WEEKLY;BYDAY=TU;COUNT=8"), ("2024-02-29", "FREQ=YEARLY;COUNT=7"), ("2027-01-29", "FREQ=MONTHLY;INTERVAL=3;BYDAY=-1FR;COUNT=8"),
        ] {
            for index in 1..<7 {
                let node = try event(start, rule)
                let all = Array(Event(node)!.times())
                // One before, one after, and the one at which it is split. And one that is no time of the rule.
                for changed in [0, index, 6] { try Event(node)!.change(for: all[changed])["start"] = Time.day(2030, 1, changed + 1) }
                let later = all[index].of.onClock + (all[0].of.kind == .day ? millisecondsPerDay : 60_000)
                let extra = try node.add(Kind.eventChange, attributes: ["of": #require(all[index].of.with(clock: later))])
                let before = try times(node)
                let new = try Event.Split(Event(node)!, at: Array(Event(node)!.times())[index]).apply()
                #expect(try times(node) + times(new) == before, "\(start) \(rule) \(index)")
                #expect(try times(node).count == index && extra.parent == new && node.document.root.children.map(\.id) == [node.id, new.id])
                try node.document.undo()
                #expect(try times(node) == before && !new.exists)
            }
        }

        // What goes along
        let node = try event("2027-03-22T10:00", "FREQ=DAILY")
        node.name = "Planning"
        node.tags = ["important"]
        for (name, value) in [("uid", "a"), ("location", "Room 1"), ("com.example.color", "red")] { node[name] = value }
        try node.set("com.example.cost", to: 5, unit: "EUR")
        try node.add(Kind.participant, name: "Tom", attributes: ["reply": "accepted", "uid": "tom"]).add("com.example.note", name: "vegetarian")
        try node.add(Kind.task, name: "Print the plan", attributes: ["uid": "b"])
        let wrong = try node.add(Kind.eventChange, attributes: ["of": Time.day(2027, 3, 29)])
        let new = try Event.Split(Event(node)!, at: Array(Event(node)!.times().prefix(4))[3]).apply()
        #expect(node["repeat"] == "FREQ=DAILY;UNTIL=20270324T100000" && new["repeat"] == "FREQ=DAILY" && new["start", default: Time.day(2027, 1, 1)].description == "2027-03-25T10:00:00")
        #expect(new.name == "Planning" && new.tags == ["important"] && new["location"] == "Room 1" && new["com.example.color"] == "red" && new.unit(of: "com.example.cost") == "EUR")
        #expect(new["uid", default: ""].count == 36 && node["uid"] == "a")
        #expect(new.children.map(\.name) == ["Tom"] && new.children[0]["reply"] == "accepted" && new.children[0].children.map(\.name) == ["vegetarian"] && new.children[0]["uid", default: ""].count == 36 && node.children.count == 3 && wrong.parent == node)

        #expect(throws: TypingError.self) { try Event.Split(Event(node)!, at: Event(node)!.times().next()!) }
        let extra = try node.add(Kind.eventChange, attributes: ["of": Time(text: "2027-03-23T11:00")])
        let time = try #require(Event(node)!.times().first { $0.changes == [extra] })
        #expect(throws: TypingError("This time isn't one of the rule")) { try Event.Split(Event(node)!, at: time) }
        #expect(extra.parent == node)

        // The same as in `binc-conventions`. Only the number says it if UNTIL can't. Samoa had no 30 December 2011.
        for (start, rule, index, before, after) in [
            ("2027-03-22T10:00[Europe/Berlin]", "FREQ=WEEKLY;COUNT=5", 2, "FREQ=WEEKLY;UNTIL=20270329T080000Z", "FREQ=WEEKLY;COUNT=3"),
            ("2027-03-22T10:00[Europe/Berlin]", "FREQ=WEEKLY;UNTIL=20271231T120000Z", 2, "FREQ=WEEKLY;UNTIL=20270329T080000Z", "FREQ=WEEKLY;UNTIL=20271231T120000Z"),
            ("2027-01-05", "FREQ=MONTHLY;COUNT=3;BYMONTHDAY=31", 2, "FREQ=MONTHLY;BYMONTHDAY=31;UNTIL=20270131", "FREQ=MONTHLY;BYMONTHDAY=31;COUNT=1"),
            ("2027-03-22T10:00[Example/Nowhere]", "FREQ=WEEKLY", 2, "FREQ=WEEKLY;COUNT=2", "FREQ=WEEKLY"), ("2027-03-22T10:00:00.500", "FREQ=WEEKLY", 2, "FREQ=WEEKLY;COUNT=2", "FREQ=WEEKLY"),
            ("2011-12-29T10:00[Pacific/Apia]", "FREQ=DAILY", 2, "FREQ=DAILY;COUNT=2", "FREQ=DAILY"),
        ] {
            let node = try event(start, rule)
            let new = try Event.Split(Event(node)!, at: Array(Event(node)!.times().prefix(index + 1))[index]).apply()
            #expect(node["repeat"] == before && new["repeat"] == after, "\(start) \(rule)")
        }
    }

    @Test func plansForRules() throws {
        let friday = Time.day(2027, 1, 29)
        for (rule, words) in [
            ("FREQ=DAILY", "Every day"), ("FREQ=DAILY;INTERVAL=3", "Every 3 days"), ("FREQ=WEEKLY;BYDAY=MO,WE", "Every week, on Monday and Wednesday"),
            ("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;WKST=SU", "Every 2 weeks, on Monday and Sunday"), ("FREQ=MONTHLY;BYDAY=-1FR", "Every month, on the last Friday"),
            ("FREQ=MONTHLY;INTERVAL=2;BYDAY=2TU", "Every 2 months, on the second Tuesday"), ("FREQ=MONTHLY;BYMONTHDAY=1,15,-1", "Every month, on day 1 and 15 and the last day"),
            ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", "Every month, on the last day from Monday to Friday"), ("FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", "Every year, on the last Sunday in March"),
            ("FREQ=MONTHLY", "Every month"), ("FREQ=YEARLY", "Every year"), ("FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=24", "Every year, on day 24 in December"),
        ] {
            let plan = try #require(RulePlan(rule + ";COUNT=4", start: friday), "\(rule)")
            #expect(plan.words == words)
            // The weekday of the start is said as well
            #expect(plan.text(start: friday) == rule)
        }
        #expect(RulePlan("FREQ=WEEKLY", start: friday)?.text(start: friday) == "FREQ=WEEKLY;BYDAY=FR")
        #expect(RulePlan("FREQ=MONTHLY;BYDAY=FR;BYSETPOS=-1", start: friday)?.text(start: friday) == "FREQ=MONTHLY;BYDAY=-1FR")
        for rule in [
            "FREQ=HOURLY", "every full moon", "FREQ=MONTHLY;BYDAY=FR;BYMONTHDAY=13", "FREQ=MONTHLY;BYDAY=1MO,3MO", "FREQ=WEEKLY;BYMONTH=3;BYDAY=MO", "FREQ=YEARLY;BYDAY=20MO",
            "FREQ=DAILY;BYDAY=MO", "FREQ=YEARLY;BYMONTH=1,7;BYMONTHDAY=1", "FREQ=MONTHLY;BYDAY=MO,TU;BYSETPOS=1", "FREQ=MONTHLY;BYDAY=FR", "FREQ=YEARLY;BYMONTH=3;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=1,2",
        ] { #expect(RulePlan(rule, start: friday) == nil, "\(rule)") }
        var plan = RulePlan()
        (plan.unit, plan.days) = (.month, .position(-1, .weekday(4)))
        #expect(plan.times(3, start: friday).times == [friday, .day(2027, 2, 26), .day(2027, 3, 26)] && plan.times(3, start: friday).startsThere)
        let other = plan.times(2, start: .day(2027, 1, 5))
        #expect(!other.startsThere && other.times == [.day(2027, 1, 5), friday, .day(2027, 2, 26)])
        (plan.unit, plan.month, plan.days) = (.year, 2, .numbers([30]))
        #expect(plan.times(3, start: friday).times == [friday])
    }

    @Test func asText() throws {
        let node = try event("2026-03-28T19:00[Europe/Berlin]", "")
        func shown(_ duration: String, _ zone: String?) throws -> String {
            node["duration"] = try Time(text: duration)
            return Event(node)!.times().next()!.shown(ownZone: zone)
        }
        #expect(try shown("PT1H30M", nil) == "Sat 2026-03-28 19:00–20:30 (Europe/Berlin)")
        #expect(try shown("PT8H", "Europe/Berlin") == "Sat 2026-03-28 19:00 – Sun 2026-03-29 04:00")
        node["start"] = Time.day(2026, 6, 12)
        #expect(try shown("P3D", nil) == "Fri 2026-06-12 – Sun 2026-06-14" && shown("P1D", nil) == "Fri 2026-06-12")
    }
}

struct AddressTests {
    @Test func whatCanBeOpened() {
        for (text, opening) in [
            ("https://example.com/soup?a=1&b=2#salt", Address.Opening.directly), ("HTTP://example.com", .directly), ("http://[::1]:8080/", .directly),
            ("binc://localhost/plan.binc", .directly), ("bincs://example.com/a/b.binc", .directly), ("mailto:walter@example.com", .afterAsking),
            ("tel:5550100", .afterAsking), ("ssh://example.com", .afterAsking), ("javascript:alert(1)", .never), (" JavaScript:alert(1)", .never),
            ("java\nscript:alert(1)", .never), ("\u{1}javascript:alert(1)", .never), ("data:text/html,hello", .never), ("file:///etc/hosts", .never),
            ("vbscript:x", .never), ("blob:https://example.com/1", .never), ("java\r\nscript:alert(1)", .never),
        ] { #expect(Address(text)?.opening == opening, "\(text)") }
        for text in [
            "", "soup", "example.com/soup", "example.com:8080/soup", "localhost:3000", "/soup", "//example.com/soup", "https://", "binc:plan",
        ] { #expect(Address(text) == nil, "\(text)") }
    }

    /// The title and the start of an address can say anything
    @Test func whereItLeadsTo() {
        #expect(Address("https://example.com@example.net/")?.host == "example.net")
        #expect(Address("https:\\\\example.net\\soup")?.host == "example.net")
        #expect(Address("https://bücher.example/")?.host == "xn--bcher-kva.example")
        #expect(Address("mailto:walter@example.com")?.host == nil)
        #expect(Address("https://exam\nple.com/a\tb")?.url.absoluteString == "https://example.com/ab")
    }

    @Test func completing() {
        for (text, whole) in [
            ("example.com/soup", "https://example.com/soup"), (" example.com:8080 ", "https://example.com:8080"),
            ("//example.com/a", "https://example.com/a"), ("localhost:3000", "https://localhost:3000"),
        ] { #expect(Address.complete(text) == whole) }
        for text in ["", "soup", "leek soup.", "https://example.com", "javascript:alert(1)"] { #expect(Address.complete(text) == nil, "\(text)") }
    }
}

struct EditTests {
    let d = BincDocument()

    @Test func typedValues() throws {
        for (type, text, value) in [
            (ValueType.string, " a ", Value.string(" a ")), (.bool, "true", .bool(true)), (.u8, " 255", .uint8(255)), (.i24, "-8388608", .int24(Int24(exactly: -8388608 as Int32)!)),
            (.f64, "1e3", .double(1000)), (.time, "P2D", .time(.days(2))), (.u64, "18446744073709551615", .uint64(.max)),
        ] { #expect(try type.read(text) == value) }
        for (type, text) in [
            (ValueType.u8, "256"), (.u8, "-1"), (.i64, "+5"), (.u24, "16777216"), (.bool, "yes"), (.f64, "0x10"), (.f64, ""), (.time, "soon"), (.image, "a"),
        ] { #expect(throws: TypingError.self, "\(text)") { try type.read(text) } }
    }

    @Test func exactNumbers() throws {
        for (text, digits, value) in [("20", 2, 2000), ("19.99", 2, 1999), (" -0.5 ", 2, -50), ("0", 1, 0), ("-3", 3, -3000), ("007.5", 1, 75)] as [(String, Int, Int64)] {
            #expect(try ValueType.i64.read(text, digits: digits) == .int64(value))
        }
        for text in ["19.999", "", ".5", "5.", "1.2.3", "--1", "+1", "1e2", "٣", "92233720368547758.08"] {
            #expect(throws: TypingError.self, "\(text)") { try ValueType.i64.read(text, digits: 2) }
        }
        #expect(throws: TypingError.self) { try ValueType.u8.read("3", digits: 2) }
        #expect(ValueType.digits(for: "20") == 2 && ValueType.digits(for: "1.2345 ") == 4)
        for (value, digits, shown) in [(Value.int64(1999), 2, "19.99"), (.int8(-5), 2, "-0.05"), (.uint8(0), 1, "0.0"), (.int64(5), 0, "5"), (.double(1.5), 2, "1.5")] {
            #expect(value.shown(digits: digits) == shown)
        }
        let node = try d.root.add("item", name: "Rug")
        try node.set("price", to: Decimal(string: "19.99")!, unit: "EUR")
        #expect(d.describe(node.attributes[0]) == "19.99 EUR" && Query("19.99").matches(node))
        #expect(d.describe(try #require(d.history.last)) == "Set price of “Rug”, and 1 more")
        try node.setKeepingUnit("price", to: ValueType.i64.read("20", digits: node.digits(of: "price")))
        let copy = try node.copy(to: d.root)
        #expect(copy["price"] as Decimal? == 20 && copy.unit(of: "price") == "EUR" && copy.digits(of: "price") == 2)
        node["list"] = try NDArray([1999, 50], of: .int32)
        try node.setUnit(of: "list", to: "EUR", digits: 2)
        let table = ArrayTable(try #require(node["list"]), digits: node.digits(of: "list"))
        try table.set(1, 0, to: "7.5", in: node, "list")
        let new = ArrayTable(try #require(node["list"]), digits: 2)
        #expect(new.elements(rows: 0..<2, columns: 0..<1).map { $0.map(new.text) } == [["19.99"], ["7.50"]])
        #expect(node.unit(of: "list") == "EUR" && node.digits(of: "list") == 2)
        try node.setUnit(of: "price", to: nil, digits: 0)
        #expect(d.describe(try #require(d.history.last)) == "Removed the unit of price of “Rug”")
    }

    @Test func unitsAndTexts() throws {
        let node = try d.root.add(name: "A")
        try node.set("weight", to: 80, unit: "kg")
        try node.setKeepingUnit("weight", to: .double(81.5))
        #expect(node.unit(of: "weight") == "kg" && d.describe(node["weight"]!, unit: "kg") == "81.5 kg" && Unit.shown("Cel") == "°C")
        node["text"] = "The " + FormattedText("quick", ["strong": true]) + " fox é"
        try node.setCharacters(of: "text", to: "The quicker fox é")
        try node.setCharacters(of: "text", to: "The quicker fox è")
        #expect(node.text("text").string == "The quicker fox è")
        #expect(node.text("text").runs.map(\.text) == ["The ", "quicker", " fox è"])
        try node.setCharacters(of: "text", to: "")
        #expect(node.text("text").string == "")
    }

    @Test func merging() throws {
        for (base, mine, theirs, both) in [
            ("one two", "one three two", "one two four", "one three two four"), ("one two", "two", "one two!", "two!"), ("", "a", "b", "ab"),
            ("one two", "one two", "x", "x"), ("one two", "one 2", "one two", "one 2"), ("abc", "", "abXc", "X"), ("old", "old one", "new", "new one"),
            ("a\nb\nc\n", "a\nb1\nc\n", "A\nb\nc\nd", "A\nb1\nc\nd"), ("é👩‍👩‍👧", "é👩‍👩‍👧!", "è👩‍👩‍👧", "è👩‍👩‍👧!"), ("a b c", "a c", "a b c d", "a c d"),
        ] {
            let merge = TextMerge(base: base, mine: mine, theirs: theirs)
            #expect(merge.text == both)
            let node = try d.root.add(name: theirs, attributes: ["text": theirs])
            try node.nameText.take(mine, from: base)
            try node.setCharacters(of: "text", to: mine, from: base)
            #expect(node.name == both && node["text"] == both)
        }
        // The cursor stays where it was between the letters
        let merge = TextMerge(base: "one two", mine: "one thr two", theirs: "👍 one two")
        #expect(merge.text == "👍 one thr two" && merge.cursor(7) == 10 && merge.cursor(0) == 0 && merge.selection(NSRange(location: 4, length: 3)) == NSRange(location: 7, length: 3))
        #expect(TextMerge(base: "one two", mine: "one two", theirs: "two").cursor(3) == 0)
        // An empty text is none, but not if others have just written something
        let node = try d.root.add(name: "A", attributes: ["text": "abc"])
        try node.setCharacters(of: "text", to: "", from: "ab", keepsEmpty: false)
        #expect(node["text"] == "c")
        try node.setCharacters(of: "text", to: "", keepsEmpty: false)
        #expect(node["text"] == nil)
    }

    /// Whatever two people do, what both have typed is there, and the edits lead to the same text
    @Test func mergingAnything() throws {
        var random = SystemRandomNumberGenerator()
        func edited(_ text: [Character], _ new: String) -> [Character] {
            var text = text
            for character in new {
                let place = Int.random(in: 0...text.count, using: &random)
                if Bool.random(using: &random) { text.removeSubrange(place..<min(text.count, place + Int.random(in: 0...3, using: &random))) }
                text.insert(character, at: min(place, text.count))
            }
            return text
        }
        let node = try d.root.add(name: "A")
        for _ in 0..<2000 {
            let base = (0..<Int.random(in: 0...12, using: &random)).map { _ in "ab é\n".randomElement(using: &random)! }
            let (mine, theirs) = (String(edited(base, "XYZ")), String(edited(base, "123")))
            let merge = TextMerge(base: String(base), mine: mine, theirs: theirs)
            #expect((mine + theirs).filter { "XYZ123".contains($0) && !merge.text.contains($0) } == "", "\(base), \(mine), \(theirs)")
            node.name = theirs
            try node.nameText.take(mine, from: String(base))
            #expect(node.name == merge.text, "\(base), \(mine), \(theirs)")
            for offset in 0...mine.utf16.count { #expect(0...merge.text.utf16.count ~= merge.cursor(offset)) }
            #expect(TextMerge(base: String(base), mine: mine, theirs: String(base)).text == mine)
            #expect(TextMerge(base: String(base), mine: String(base), theirs: theirs).edits.isEmpty)
        }
    }

    @Test func moving() throws {
        let nodes = try ["A", "B", "C", "D"].map { try d.root.add(name: $0) }
        func names() -> String { d.root.subtree.dropFirst().map(\.name).joined() }
        try d.root.take([nodes[1], nodes[0]], before: 3)
        #expect(names() == "CABD")
        try nodes[2].take([nodes[3]], before: nil)
        #expect(names() == "CDAB" && nodes[3].parent == nodes[2])
        #expect(!nodes[3].canTake([nodes[2]]) && nodes[0].canTake([nodes[2]]) && !d.root.canTake([d.root]))
        #expect(Node.topmost([nodes[3], nodes[1], nodes[2]]) == [nodes[2], nodes[1]])
        #expect(nodes[3].position(after: .out) == Position(parent: d.root, index: 1) && nodes[3].position(after: .into) == nil)
        #expect(nodes[0].position(after: .into) == Position(parent: nodes[2], index: 1) && nodes[2].position(after: .up) == nil)
        #expect(Node.neighbour(of: [nodes[0]]) == nodes[1] && Node.neighbour(of: [nodes[1]]) == nodes[0])
        #expect(Node.neighbour(of: [nodes[0], nodes[1]]) == nodes[2] && Node.neighbour(of: [nodes[3]]) == nodes[2])
    }

    @Test func tasks() throws {
        let tasks = try example("tasks")
        let all = tasks.root.tasksBelow
        #expect(all.count == 15 && all.map(\.depth).max() == 2)
        let task = try d.root.addPrepared(Kind.task)
        #expect(UUID(uuidString: task["uid", default: ""]) != nil && task.title == task["uid", default: ""])
        try task.setTaskStatus(TaskStatus.completed, now: Date(timeIntervalSince1970: 1))
        #expect(task.time("completed", .moment)?.description == "1970-01-01T00:00:01Z")
        try task.setTaskStatus(TaskStatus.open)
        #expect(task["status"] == nil && task["completed"] == nil && task.taskStatus == "needs-action")
        #expect(tasks.mayAdd(Kind.person) && d.mayAdd(Kind.person))
        d.type = "com.example.plan"
        #expect(d.mayAdd(Kind.task) && !d.mayAdd(Kind.person))
    }

    @Test func xml() throws {
        let xml = Data("<?xml version='1.0'?><shop b='2' a='1'><item>Milk &amp; <b>x</b> more</item><item/></shop>".utf8)
        try d.root.addXML(xml)
        let shop = d.root.children[0]
        #expect(shop.type == "shop" && shop["a"] == "1" && shop.children.count == 2 && shop.children[0]["text"] == "Milk &  more")
        #expect(throws: (any Error).self) { try d.root.addXML(Data("<a><b></a>".utf8)) }
        #expect(d.root.children.count == 1 && d.history.count == 1)
    }

    @Test func words() throws {
        let people = BincDocument()
        let ann = try people.root.add(name: "Ann")
        try people.assignID()
        try d.addSource(people.id!, name: "People")
        let node = try d.root.add("item", name: "Milk")
        #expect(d.describe(d.history.last!) == "Added “Milk”, and 1 more")
        node["n"] = 5
        #expect(d.describe(d.history.last!) == "Set n of “Milk”")
        #expect(try d.describe(d.reference(to: ann)) == "Ann (People#1)" && d.describe(d.reference(to: node)) == "Milk (#1)")
        #expect(d.describe(Reference(node: 9)) == "#9" && d.describe(Reference(node: 9, source: 4)) == "4#9")
        try d.addSnapshot("One")
        #expect(d.describe(d.history.last!) == "One")
    }

    @Test func comparing() throws {
        let nodes = try ["A", "B", "C", "D"].map { try d.root.add("x", name: $0) }
        nodes[0]["n"] = 1
        nodes[0]["a"] = try NDArray([1, 2], of: .uint8)
        let comment = try nodes[1].addComment("Why?")
        let old = try d.at(d.revision)
        #expect(differences(from: old, to: d) == [])
        try nodes[3].move(to: d.root, at: 0)
        try nodes[0].set("n", to: 2, unit: "kg")
        try nodes[0].array("a").update(at: [0], with: [9])
        nodes[0].tags = ["t"]
        try nodes[2].remove()
        nodes[1].name = "B2"
        try comment.resolve()
        let new = try d.root.add(name: "E")
        try new.add(name: "F")
        let found = differences(from: old, to: d).map { "\($0.kind) \($0.title)" + ($0.new.map { ": \($0)" } ?? "") }
        #expect(found == [
            "removed “C”", "changed “D” moved", "changed “A”, n: 2 kg", "changed “A”, a: other contents", "added “A”, tag t",
            "changed Name of node 2: B2", "added “E”", "added “F”", "changed Comment on “B2” resolved",
        ])
        #expect(movedChildren([1, 2, 3, 4], [2, 3, 4, 1]) == [1] && movedChildren([1, 2], [2, 3]) == [])
    }

    @Test func removingHistory() async throws {
        #expect(try await Compaction.make(d.data, .everything) == nil)
        let day = 86400.0
        for index in 0..<4 {
            try d.transaction("Change \(index)", time: Date(timeIntervalSince1970: Double(index) * day)) { d.root.name = "Name \(index)" }
            if index.isMultiple(of: 2) { try d.addSnapshot("Version \(index)", time: Date(timeIntervalSince1970: Double(index) * day)) }
        }
        let all = try #require(await Compaction.make(d.data, .everything))
        #expect(all.removed == 6 && all.kept == 0 && all.versions == ["Version 0", "Version 2"] && all.document.root.name == "Name 3")
        let second = try #require(d.history.last { $0.kind == .snapshot })
        let some = try #require(await Compaction.make(d.data, .revision(second.start)))
        #expect(some.removed == 4 && some.kept == 2 && some.versions == ["Version 0"] && some.document.history.contains { $0.message == "Version 2" })
        #expect(try await Compaction.make(d.data, .revision(0)) == nil)
        #expect(try await Compaction.make(d.data, .time(Date(timeIntervalSince1970: 1.5 * day)))?.removed == 3)
        #expect(try await Compaction.make(some.document.data, .everything)?.removed == 2)
        #expect(try await Compaction.make(all.document.data, .everything) == nil)
    }

    @MainActor @Test func searching() async throws {
        let d = BincDocument()
        let milk = try d.root.add("item", name: "Fresh Milk", attributes: ["amount": 25, "shop": "Bäcker"], tags: ["urgent"])
        try milk.addComment("Oat instead?")
        for (text, count) in [("milk", 1), ("ILK fre", 1), ("25 urgent", 1), ("BÄCK", 1), ("oat", 1), ("item", 1), ("bread", 0), ("", 0), ("milk bread", 0)] {
            #expect(await Query(text).find(in: d)?.count == count, "\(text)")
        }
        let example = try example("tasks")
        #expect(await Query("cake").find(in: example) == [9])
    }

    @Test func arrays() throws {
        func shown(_ table: ArrayTable, _ rows: Range<Int>, _ columns: Range<Int>) -> [[String]] { table.elements(rows: rows, columns: columns).map { $0.map(table.short) } }
        #expect(shown(ArrayTable(try NDArray([[1, 2], [3, 4]], of: .int16)), 0..<9, 1..<9) == [["2"], ["4"]])
        #expect(shown(ArrayTable(try NDArray([1.5, 2], of: .float16)), 0..<9, 0..<9) == [["1.5"], ["2.0"]])
        #expect(shown(ArrayTable(try NDArray([1.0 / 3, 1.23456789012e-30], of: .double)), 0..<2, 0..<1) == [["0.333333"], ["1.23457e-30"]])
        let empty = ArrayTable(NDArray(.uint8, shape: [0, 4]))
        #expect(shown(empty, 0..<9, 0..<9) == [] && empty.rows == 0 && empty.columns == 4 && ArrayTable(NDArray(.uint8, shape: [0, 4, 4])).rows == 0)

        // Much larger than the memory
        let d = BincDocument()
        d.root["data"] = NDArray(.float, shape: [2, 1 << 25, 1 << 20])
        var table = ArrayTable(try #require(d.root["data"]), layer: [1])
        #expect(table.rows == 1 << 25 && table.columns == 1 << 20 && !table.canMove)
        try table.set(table.rows - 1, 7, to: "2.5", in: d.root, "data")
        table = ArrayTable(try #require(d.root["data"]), layer: [5])
        #expect(table.layer == [1] && shown(table, table.rows - 2..<table.rows, 6..<8) == [["0.0", "0.0"], ["0.0", "2.5"]])
        #expect(ArrayTable(table.array).element(table.rows - 1, 7)?.description == "0.0")
        #expect(throws: TypingError.self) { try table.insert(at: 0, isRow: true, in: d.root, "data") }

        for (type, good, bad) in [
            (NDArray.ElementType.bool, "true", "2"), (.uint8, "255", "256"), (.int8, "-128", "-129"), (.uint16, "65535", "-1"), (.int16, "-32768", "1.5"), (.uint24, "16777215", "16777216"),
            (.int24, "-8388608", "8388608"), (.uint32, "4294967295", "x"), (.int32, "-5", ""), (.uint64, "18446744073709551615", "1e3"), (.int64, "-9223372036854775808", "9223372036854775808"),
            (.float16, "-1.5", "70000"), (.float, "1e-10", "a"), (.double, "0.1", "1,5"),
        ] {
            d.root["table"] = NDArray(type, shape: [2, 3])
            let table = ArrayTable(try #require(d.root["table"]))
            try table.set(1, 2, to: good, in: d.root, "table")
            #expect(throws: TypingError.self, "\(type)") { try table.set(0, 0, to: bad, in: d.root, "table") }
            let new = ArrayTable(try #require(d.root["table"]))
            #expect(new.element(1, 2)?.description == good && new.element(0, 0)?.description == ArrayTable(NDArray(type, shape: [1])).element(0, 0)?.description, "\(type)")
        }

        // Rows and columns
        d.root["table"] = try NDArray([[1, 2], [3, 4]], of: .int8)
        func now() throws -> ArrayTable { ArrayTable(try #require(d.root["table"])) }
        let old = try now()
        try old.insert(at: 1, isRow: true, in: d.root, "table")
        #expect(throws: TypingError.self) { try old.set(1, 0, to: "9", in: d.root, "table") }
        try now().insert(at: 2, isRow: false, in: d.root, "table")
        #expect(try shown(now(), 0..<9, 0..<9) == [["1", "2", "0"], ["0", "0", "0"], ["3", "4", "0"]])
        try now().remove(at: 0, isRow: false, in: d.root, "table")
        try now().remove(at: 1, isRow: true, in: d.root, "table")
        #expect(try shown(now(), 0..<9, 0..<9) == [["2", "0"], ["4", "0"]])

        let picture = try NDArray([[[1], [2], [3]], [[4], [5], [6]]], of: .uint8)
        let small = picture.pixels(largest: 2)
        #expect(small?.width == 2 && small?.height == 1 && small?.rgba == Data([1, 1, 1, 255, 3, 3, 3, 255]))
        #expect(NDArray(.uint8, shape: [4, 4, 2]).pixels(largest: 2) == nil)
        #expect(throws: TypingError("The file is a PDF. It has to be a PNG, JPEG, GIF or WebP image.")) { try readImage(Data("%PDF-1".utf8)) }
    }
}
