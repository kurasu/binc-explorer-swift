import AppKit
import Binc
import ExplorerCore
import SwiftUI

/// The forms for types that applications share. A form shows and edits the same node as the list of all values, and leaves everything alone
/// that it doesn't know. **For another type,** add a case here.
enum FormType: String {
    case task = "binc.task"
    case person = "binc.person"
    case participant = "binc.participant"
    case event = "binc.event"
    case eventChange = "binc.event.change"
    case bookmark = "binc.bookmark"
    case folder = "binc.folder"

    var title: String {
        switch self {
        case .task: "Task"
        case .person: "Person"
        case .participant: "Participant"
        case .event: "Event"
        case .eventChange: "Different time"
        case .bookmark: "Bookmark"
        case .folder: "Folder"
        }
    }

    @MainActor @ViewBuilder func view(_ store: Store, _ node: Node) -> some View {
        switch self {
        case .task: TaskForm(store: store, node: node)
        case .person: PersonForm(store: store, node: node)
        case .participant: ParticipantForm(store: store, node: node)
        case .event: EventForm(store: store, node: node)
        case .eventChange: EventChangeForm(store: store, node: node)
        case .bookmark: BookmarkForm(store: store, node: node)
        case .folder: Row("Text") { TextValueField(store: store, node: node, name: "text", isLong: true) }
        }
    }
}

// MARK: Parts of the forms

/// What has no place in the form
private struct Others: View {
    let node: Node
    let known: Set<String>

    var body: some View {
        let count = node.children.count { !known.contains($0.type ?? "") }
        if count > 0 { Note(count == 1 ? "There is one other node in it, see the tree." : "There are \(count) other nodes in it, see the tree.") }
    }
}

/// The bookmarks in other things
private struct Links: View {
    let store: Store
    let node: Node

    var body: some View {
        Heading("Links") {
            if store.isEditable { Button("Add Link") { if let new = store.edit({ try node.addPrepared(Kind.bookmark) }) { store.select(new) } } }
        }
        StableNodes(store: store, nodes: node.children(Kind.bookmark)) { link in
            HStack {
                Button(link.title) { store.select(link) }.buttonStyle(.link).lineLimit(1)
                Spacer()
                OpenButton(store: store, address: Address(link["url", default: ""]))
                if store.isEditable { RemoveButton("Remove the link") { store.removeNodes([link]) } }
            }
        }
    }
}

private struct OpenButton: View {
    let store: Store
    let address: Address?
    @State private var isAsking = false

    var body: some View {
        if let address, address.opening != .never {
            Button("Open") { if address.isBinc { store.openDocument(address.url, 0) } else if address.opening == .directly { store.openURL(address.url) } else { isAsking = true } }.controlSize(.small)
                .help(address.url.absoluteString)
                .confirmationDialog("Another program opens it", isPresented: $isAsking) {
                    Button("Open") { store.openURL(address.url) }
                } message: { Text(address.url.absoluteString) }
        }
    }
}

private let replies = [("accepted", "Accepted"), ("declined", "Declined"), ("tentative", "Not certain")]

private struct Participants: View {
    let store: Store
    let node: Node

    var body: some View {
        Heading("Participants") {
            if store.isEditable { Button("Add Person") { if let new = store.edit({ try node.add(Kind.participant) }) { store.select(new) } } }
        }
        StableNodes(store: store, nodes: node.children(Kind.participant)) { participant in
            HStack {
                Button(name(of: participant, store)) { store.select(participant) }.buttonStyle(.link).lineLimit(1)
                Spacer()
                Choice(store, participant, "reply", none: "No answer", replies).controlSize(.small)
                if store.isEditable { RemoveButton("Remove") { store.removeNodes([participant]) } }
            }
        }
    }
}

/// What the person is called now, or what was written here
@MainActor private func name(of participant: Node, _ store: Store) -> String {
    let reference: Reference? = participant["person"]
    let person = reference.flatMap(store.follow)?.name ?? ""
    return person.isEmpty ? (participant.name.isEmpty ? reference?.name ?? "Somebody" : participant.name) : person
}

private struct ParticipantForm: View {
    let store: Store
    let node: Node

    var body: some View {
        Row("Person") {
            ReferenceEditor(store: store, node: node, name: "person", wanted: Kind.person) { reference in
                try node.set("person", to: reference)
                // It says who it is if the person can't be found
                if node.name.isEmpty, let name = reference.name { node.name = name }
            }
        }
        Row("Answer") { Choice(store, node, "reply", none: "No answer", replies) }
        Others(node: node, known: [])
    }
}

// MARK: Tasks and people

private struct TaskForm: View {
    let store: Store
    let node: Node

    var body: some View {
        let status = node.taskStatus
        Row("Status") {
            HStack {
                Choice(store: store, current: status, none: nil, options: TaskStatus.all) { new in store.edit { try node.setTaskStatus(new ?? TaskStatus.open) } }
                // It doesn't count for other states
                if status == TaskStatus.completed, let time = node.time("completed", .moment)?.date() {
                    Text(time.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                }
            }
        }
        Row("Due") { TimeField(store: store, node: node, name: "due", use: .planned) }
        Row("Start") { TimeField(store: store, node: node, name: "start", use: .planned) }
        Row("Responsible") { ReferenceEditor(store: store, node: node, name: "assignee", wanted: Kind.person) }
        Row("Text") { TextValueField(store: store, node: node, name: "text", isLong: true) }
        Participants(store: store, node: node)

        let tasks = node.tasksBelow
        let done = tasks.count { TaskStatus.isDone($0.node.taskStatus) }
        Heading(tasks.isEmpty ? "Smaller tasks" : "Smaller tasks, \(done) of \(tasks.count) done") {
            if store.isEditable { Button("Add Task") { if let new = store.edit({ try node.addPrepared(Kind.task) }) { store.select(new) } } }
        }
        // A project can have thousands
        ForEach(tasks.prefix(100), id: \.node.id) { depth, task in
            let isDone = TaskStatus.isDone(task.taskStatus)
            HStack(spacing: 6) {
                let (name, color) = symbol(of: task)
                Button(isDone ? "Open again" : "Done", systemImage: name) {
                    store.edit { try task.setTaskStatus(isDone ? TaskStatus.open : TaskStatus.completed) }
                }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color(nsColor: color))
                    .disabled(!store.isEditable || !TaskStatus.all.contains { $0.0 == task.taskStatus })
                Button(task.title) { store.select(task) }.buttonStyle(.plain).strikethrough(isDone).foregroundStyle(isDone ? .secondary : .primary).lineLimit(1)
            }.padding(.leading, CGFloat(min(depth, 8)) * 14)
        }
        if tasks.count > 100 { Note("and \(tasks.count - 100) more, see the tree") }
        Links(store: store, node: node)
        Others(node: node, known: [Kind.participant, Kind.task, Kind.bookmark])
    }
}

private struct PersonForm: View {
    let store: Store
    let node: Node
    private static let kinds = [("email", "Email"), ("phone", "Phone"), ("address", "Address"), ("url", "Web page")]

    var body: some View {
        Row("Photo") { ImageEditor(store: store, node: node, name: "photo", largest: 120) }
        Row("Organization") { TextValueField(store: store, node: node, name: "organization") }
        Row("Birthday") { TimeField(store: store, node: node, name: "birthday", use: .birthday) }
        Row("Text") { TextValueField(store: store, node: node, name: "text", isLong: true) }
        Heading("How to reach them") {
            if store.isEditable { Button("Add Contact") { store.edit { _ = try node.addPrepared(Kind.contact) } } }
        }
        StableNodes(store: store, nodes: node.children(Kind.contact)) { contact in
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Choice(store, contact, "kind", none: "No kind", Self.kinds).controlSize(.small)
                VStack(spacing: 3) {
                    TextValueField(store: store, node: contact, name: "value", isLong: contact["kind"] == "address")
                    TextValueField(store: store, node: contact, name: "label", prompt: "Label, such as work").controlSize(.small)
                }
                if store.isEditable { RemoveButton("Remove") { store.removeNodes([contact]) } }
            }
        }
        Links(store: store, node: node)
        Others(node: node, known: [Kind.contact, Kind.bookmark])
    }
}

// MARK: Bookmarks

private struct BookmarkForm: View {
    let store: Store
    let node: Node

    var body: some View {
        let text = node["url", default: ""]
        Row("Address") {
            TextValueField(store: store, node: node, name: "url", prompt: "https://example.com/page")
            if !text.isEmpty {
                if let address = Address(text) {
                    if address.opening == .never {
                        Note("Addresses of this kind are never opened, because they could run something or read files.")
                    } else {
                        HStack {
                            OpenButton(store: store, address: address)
                            if let host = address.host { Text("on \(host)").foregroundStyle(.secondary) }
                        }
                    }
                } else {
                    Note("This isn't a whole address.", isWarning: true)
                    if store.isEditable, let whole = Address.complete(text) {
                        Button("Use \(whole)") { store.edit { node["url"] = whole } }.buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        if let added = node.time("added", .moment)?.date() {
            Row("Added") { Text(added.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary) }
        } else if let other = node["added"] {
            Row("Added") { OtherValue(store: store, value: other) }
        }
        Row("Icon") { ImageEditor(store: store, node: node, name: "icon", largest: 48) }
        Row("Text") { TextValueField(store: store, node: node, name: "text", isLong: true) }
        Others(node: node, known: [])
    }
}

// MARK: Events

private let eventStatuses = [("confirmed", "Takes place"), ("tentative", "Not certain"), ("cancelled", "Cancelled")]

/// Hours don't fit to a day
private struct WrongDuration: View {
    let node: Node
    let event: Node

    var body: some View {
        let start = node.time("start", .planned) ?? event.time("start", .planned)
        if start?.kind == .day, node.time("duration", .duration)?.kind == .length {
            Note("It starts on a day, so the duration has to be in days, such as P2D.", isWarning: true)
        }
    }
}

private struct EventForm: View {
    let store: Store
    let node: Node

    var body: some View {
        let event = Event(node)
        Row("Start") {
            TimeField(store: store, node: node, name: "start", use: .planned, set: moveStart)
            if event == nil { Note("Without a start it isn't in any calendar.") }
        }
        Row("Duration") {
            TimeField(store: store, node: node, name: "duration", use: .duration)
            WrongDuration(node: node, event: node)
        }
        // A missing one is the same as `confirmed`
        Row("Status") { Choice(store, node, "status", none: "Takes place", Array(eventStatuses.dropFirst())) }
        Row("Location") { TextValueField(store: store, node: node, name: "location") }
        Repetition(store: store, node: node, event: event)
        Row("Text") { TextValueField(store: store, node: node, name: "text", isLong: true) }
        Participants(store: store, node: node)
        if let event { Times(store: store, event: event) }
        Links(store: store, node: node)
        Others(node: node, known: [Kind.participant, Kind.eventChange, Kind.bookmark])
    }

    /// What is different, and the rule, move along
    private func moveStart(_ start: Time?) throws {
        guard let start else { return try store.tryEdit { node["start"] = nil as Value? } }
        let move = Event.Move(node, to: start)
        if let days = move.daysThatStay {
            throw "The rule says \(days), which can't move to another day. Change the rule first." as TypingError
        }
        try store.tryEdit { try move.apply() }
    }
}

/// The rule for repeating, and its end
private struct Repetition: View {
    let store: Store
    let node: Node
    let event: Event?
    @State private var asked: Asked?
    @State private var text = ""
    @State private var error: String?

    private enum Asked { case day, count }
    @State private var isPlanning = false

    var body: some View {
        let rule = node["repeat", default: ""]
        let base = Event.ruleWithoutEnd(rule)
        let isUsual = Event.usualRules.contains { $0.0 == base }
        Row("Repeats") {
            let start = node.time("start", .planned)
            Choice(
                store: store, current: rule.isEmpty ? nil : isUsual ? base : "other", none: "Never",
                options: Event.usualRules + (rule.isEmpty || isUsual ? [] : [("other", "By another rule")]) + [("choose", "Another rule…")]
            ) { new in
                if new == "other" || new == "choose" { return isPlanning = true }
                store.edit { node["repeat"] = new.map { Event.rule($0, end: Event.end(of: rule)) } }
            }
            .popover(isPresented: $isPlanning, arrowEdge: .leading) {
                if let start {
                    RuleEditor(store: store, node: node, start: start, rule: rule) { isPlanning = false }
                } else { Note("The event needs a start first.", isWarning: true).padding() }
            }
            if !rule.isEmpty, !isUsual, let start, let plan = RulePlan(rule, start: start) { Note(plan.words + ".") }
        }
        if !rule.isEmpty {
            if event?.repetition != .unknown {
                Row("Until") {
                    Menu(describe(Event.end(of: rule))) {
                        Button("There is no end") { set(rule, end: nil) }
                        Button("On a day…") { ask(.day) }
                        Button("After some times…") { ask(.count) }
                    }.fixedSize().disabled(!store.isEditable)
                }
            }
            Row("Rule") {
                TextValueField(store: store, node: node, name: "repeat")
                if event?.repetition == .unknown {
                    Note("This rule can't be read here, or it doesn't fit to the start. So only the start is shown, and the times that are different.", isWarning: true)
                }
            }
            .popover(isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } })) {
                VStack(alignment: .leading) {
                    Text(asked == .day ? "The last day" : "How often it takes place").font(.headline)
                    TextField(asked == .day ? "2027-01-11" : "5", text: $text).textFieldStyle(.roundedBorder).onSubmit { finish(rule) }
                    if let error { Note(error, isWarning: true) }
                    Button("Set") { finish(rule) }.keyboardShortcut(.defaultAction)
                }.padding().frame(width: 240)
            }
        }
    }

    private func set(_ rule: String, end: String?) { store.edit { node["repeat"] = Event.rule(rule, end: end) } }
    private func ask(_ what: Asked) { (asked, text, error) = (what, "", nil) }

    private func finish(_ rule: String) {
        do {
            let text = text.trimmingCharacters(in: .whitespaces)
            if asked == .count {
                guard let count = Int(text), 1...999_999_999 ~= count else { throw "Write how often it takes place, such as 5" as TypingError }
                set(rule, end: "COUNT=\(count)")
            } else {
                guard let day = try? Time(text: text), day.kind == .day else { throw "Write the day as 2027-01-11" as TypingError }
                guard let start = node.time("start", .planned) else { throw "The event needs a start first" as TypingError }
                set(rule, end: try Event.end(of: rule, start: start, onDay: day))
            }
            asked = nil
        } catch { self.error = store.text(of: error) }
    }

    private func describe(_ end: String?) -> String {
        guard let end, let value = end.split(separator: "=").last else { return "There is no end" }
        if end.hasPrefix("COUNT=") { return value == "1" ? "Once" : "\(value) times" }
        let day = value.prefix(8)
        return day.count == 8 ? "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))" : String(value)
    }
}

/// The next times, where each can be changed, and those that are different
private struct Times: View {
    let store: Store
    let event: Event

    var body: some View {
        let changes = event.node.children(Kind.eventChange)
        if event.repetition != .none || !changes.isEmpty {
            let (next, areFirst) = event.nextTimes(6, from: Time.day(of: .now))
            Heading(next.isEmpty ? "It never takes place" : areFirst ? "The first times" : "The next times")
            if areFirst, !next.isEmpty { Note("There are none in the next year.") }
            ForEach(next, id: \.of) { time in
                HStack {
                    Text(time.shown(ownZone: TimeZone.current.identifier)).textSelection(.enabled)
                    if !time.changes.isEmpty { Note("different") }
                    Spacer()
                    if store.isEditable {
                        if event.repetition == .rule, time.of != event.node.time("start", .planned) {
                            Menu("Change", systemImage: "pencil") {
                                Button("Change Only This Time") { store.change(time, of: event) }
                                Button("Change This and All That Follow") { store.split(event, at: time) }
                            }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Change this time, or all from here on")
                        } else {
                            Button("Change only this time", systemImage: "pencil") { store.change(time, of: event) }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Change only this time")
                        }
                        RemoveButton("Cancel only this time") { store.edit { try event.change(for: time).set("status", to: "cancelled") } }
                    }
                }
            }
            if !changes.isEmpty {
                Heading("Times that are different")
                ForEach(changes.prefix(100)) { change in
                    let of: Time? = change["of"]
                    HStack {
                        Button(of?.shown ?? change.title) { store.select(change) }.buttonStyle(.link)
                        Spacer()
                        if !Event.hasEffect(change) { Note("without effect", isWarning: true) } else if change["status"] == "cancelled" { Note("cancelled") }
                        if store.isEditable { RemoveButton("As planned again") { store.removeNodes([change]) } }
                    }
                }
            }
        }
    }
}

extension Store {
    func change(_ time: ExplorerCore.Event.Occurrence, of event: ExplorerCore.Event) { if let change = edit({ try event.change(for: time) }) { select(change) } }

    /// The new event is the one to change then
    func split(_ event: ExplorerCore.Event, at time: ExplorerCore.Event.Occurrence) {
        finishEditing()
        guard let event = ExplorerCore.Event(event.node) else { return }
        if let new = edit({ try ExplorerCore.Event.Split(event, at: time).apply() }) { select(new) }
    }
}

private struct EventChangeForm: View {
    let store: Store
    let node: Node

    var body: some View {
        let event = node.parent ?? node
        Row("Event") { Button(event.title) { store.select(event) }.buttonStyle(.link) }
        Row("Planned for") {
            let of: Time? = node["of"]
            Text(of?.shown ?? "Unknown")
            if !Event.hasEffect(node) {
                Note("This has no effect, because the time that it changes isn't one like the start of the event.", isWarning: true)
            }
        }
        Row("Status") { Choice(store, node, "status", none: "As in the event", eventStatuses) }
        Row("Start") { TimeField(store: store, node: node, name: "start", use: .planned) }
        Row("Duration") {
            TimeField(store: store, node: node, name: "duration", use: .duration)
            WrongDuration(node: node, event: event)
        }
        ForEach([("Location", "location"), ("Text", "text")], id: \.1) { label, name in
            Row(label) {
                TextValueField(store: store, node: node, name: name, isLong: name == "text")
                let ofEvent = event[name, default: ""]
                let own: String? = node[name]
                if !ofEvent.isEmpty, own ?? "" == "" {
                    HStack {
                        // An empty text means that there is none this time
                        Note(own == nil ? "“\(ofEvent.prefix(60))”, as in the event." : "There is none this time.")
                        if store.isEditable {
                            Button(own == nil ? "None this time" : "As in the event") { store.edit { node[name] = own == nil ? "" : nil } }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
        }
        Note("What is empty is as in the event. Those who take part are added to those of the event.")
        Participants(store: store, node: node)
        Others(node: node, known: [Kind.participant])
    }
}
