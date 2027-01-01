import Binc
import ExplorerCore
import SwiftUI

/// Asks for a rule such as every last Friday of a month, and shows when that is
struct RuleEditor: View {
    let store: Store
    let node: Node
    let start: Time
    let rule: String
    let close: () -> Void
    @State private var plan: RulePlan
    @State private var movesStart = true
    private let isKnown: Bool

    init(store: Store, node: Node, start: Time, rule: String, close: @escaping () -> Void) {
        (self.store, self.node, self.start, self.rule, self.close) = (store, node, start, rule, close)
        let known = RulePlan(rule, start: start)
        isKnown = known != nil || rule.isEmpty
        var first = RulePlan()
        first.unit = .month
        first.days = .position(-1, .weekday(4))
        _plan = State(initialValue: known ?? first)
    }

    private enum DayChoice { case same, numbers, position }

    private var dayChoice: Binding<DayChoice> {
        Binding {
            switch plan.days {
            case .same: .same
            case .numbers: .numbers
            case .position: .position
            }
        } set: { new in
            switch new {
            case .same: plan.days = .same
            case .numbers: plan.days = .numbers([-1])
            case .position: plan.days = .position(-1, .weekday(4))
            }
        }
    }

    var body: some View {
        let (times, startsThere) = plan.times(5, start: start)
        let hasChanges = !node.children(Kind.eventChange).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            if !isKnown { Note("The rule that is there now says something that can’t be shown here. This one replaces it.", isWarning: true) }
            HStack {
                Text("Every")
                TextField("", value: $plan.interval, format: .number).textFieldStyle(.roundedBorder).frame(width: 44).multilineTextAlignment(.trailing).labelsHidden()
                    .onChange(of: plan.interval) { plan.interval = min(max(plan.interval, 1), 999) }
                Stepper("", value: $plan.interval, in: 1...999).labelsHidden()
                Picker("", selection: $plan.unit) {
                    let isOne = plan.interval == 1
                    ForEach([(RulePlan.Unit.day, "day"), (.week, "week"), (.month, "month"), (.year, "year")], id: \.0) { Text(isOne ? $1 : $1 + "s").tag($0) }
                }.labelsHidden().fixedSize()
            }
            switch plan.unit {
            case .day: EmptyView()
            case .week: Cells(values: Array(0..<7), columns: 7, name: { String(RulePlan.weekdayNames[$0].prefix(2)) }, help: { RulePlan.weekdayNames[$0] }, chosen: $plan.weekdays)
            case .month, .year: daysOfMonth
            }
            Divider()
            Text(plan.words).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
            if !isComplete { Note("Choose at least one day.", isWarning: true) } else {
                if !startsThere, times.count > 1, !hasChanges {
                    Toggle("Start on \(times[1].shown), and not on \(start.shown)", isOn: $movesStart)
                } else if !startsThere {
                    Note(times.count < 2 ? "There is no such day. Only the start takes place." : "The start isn’t one of these days, but it takes place as well.", isWarning: true)
                }
                ForEach(times.dropFirst(!startsThere && movesStart && !hasChanges && times.count > 1 ? 1 : 0).prefix(5), id: \.self) { Text($0.shown).foregroundStyle(.secondary) }
                if Event.end(of: rule) != nil { Note("It ends as before.") }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Set") { set(first: !startsThere && movesStart && !hasChanges && times.count > 1 ? times[1] : nil) }.keyboardShortcut(.defaultAction).disabled(!isComplete)
            }
        }.padding().frame(width: 330)
    }

    private var isComplete: Bool { plan.days != .numbers([]) || plan.unit == .day || plan.unit == .week }

    @ViewBuilder private var daysOfMonth: some View {
        if plan.unit == .year {
            Picker("In", selection: $plan.month) {
                Text("the month of the start").tag(Int?.none)
                ForEach(1...12, id: \.self) { Text(RulePlan.monthNames[$0 - 1]).tag(Optional($0)) }
            }
        }
        Picker("On", selection: dayChoice) {
            Text("the day of the start").tag(DayChoice.same)
            Text("days of the month").tag(DayChoice.numbers)
            Text("a weekday, such as the last Friday").tag(DayChoice.position)
        }
        switch plan.days {
        case .same: EmptyView()
        case .numbers(let numbers):
            Cells(values: Array(1...31) + [-1], columns: 7, name: { $0 == -1 ? "Last" : "\($0)" }, help: { $0 == -1 ? "The last day of the month" : "Day \($0)" },
                chosen: Binding(get: { numbers }, set: { plan.days = .numbers($0) }))
        case .position(let position, let kind):
            HStack {
                Picker("", selection: Binding(get: { position }, set: { plan.days = .position($0, kind) })) {
                    ForEach(RulePlan.positions, id: \.0) { Text($1).tag($0) }
                    // A rule can have others
                    if !RulePlan.positions.contains(where: { $0.0 == position }) { Text("\(position).").tag(position) }
                }
                Picker("", selection: Binding(get: { kind }, set: { plan.days = .position(position, $0) })) { ForEach(RulePlan.kinds, id: \.0) { Text($1).tag($0) } }
            }.labelsHidden()
        }
    }

    private func set(first: Time?) {
        store.edit {
            if let first {
                // The new rule is for this start already, so it must not move along
                node["repeat"] = nil as Value?
                try Event.Move(node, to: first).apply()
            }
            try node.set("repeat", to: Event.rule(plan.text(start: first ?? start), end: Event.end(of: rule)))
        }
        close()
    }
}

/// Small buttons next to each other, of which several can be on
private struct Cells: View {
    let values: [Int]
    let columns: Int
    let name: (Int) -> String
    let help: (Int) -> String
    @Binding var chosen: Set<Int>

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: columns), spacing: 3) {
            ForEach(values, id: \.self) { value in
                let isOn = chosen.contains(value)
                Button { if isOn { chosen.remove(value) } else { chosen.insert(value) } } label: {
                    Text(name(value)).font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 22)
                        .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quinary), in: .rect(cornerRadius: 5)).contentShape(.rect)
                }.buttonStyle(.plain).help(help(value)).accessibilityLabel(help(value)).accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}
