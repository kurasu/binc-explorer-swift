import Binc
import Foundation

/// The types that applications share, see `docs/conventions` in binc-rs. What is unknown is as if it was missing, but stays in the
/// document.
public enum Kind {
    public static let task = "binc.task"
    public static let person = "binc.person"
    public static let contact = "binc.contact"
    public static let participant = "binc.participant"
    public static let event = "binc.event"
    public static let eventChange = "binc.event.change"
    public static let bookmark = "binc.bookmark"
    public static let folder = "binc.folder"

    /// Those that make sense anywhere in a document
    public static let common = [
        (folder, "Folder"), (task, "Task"), (event, "Event"), (person, "Person"), (bookmark, "Bookmark"),
    ]

    /// What only exists in other things is a part of them
    public static let all = [task, person, contact, participant, event, eventChange, bookmark, folder]
}

public enum TaskStatus {
    public static let all = [("needs-action", "Open"), ("in-process", "Started"), ("completed", "Done"), ("cancelled", "Cancelled")]
    public static let open = "needs-action"
    public static let completed = "completed"

    public static func isDone(_ status: String) -> Bool { status == completed || status == "cancelled" }
}

/// What a time in a field of a type is for
public enum TimeUse: Sendable {
    /// A day, or a time on the clock
    case planned
    /// A day, or one in every year
    case birthday
    /// How long an event takes
    case duration
    /// When something has happened
    case moment

    public func accepts(_ time: Time) -> Bool {
        switch self {
        case .planned: time.kind == .day || time.kind == .clock
        case .birthday: time.kind == .day || time.kind == .dayInEveryYear
        case .duration: (time.kind == .length || time.kind == .lengthInDays) && time.value > 0
        case .moment: time.kind == .moment
        }
    }

    public var examples: String {
        switch self {
        case .planned: "2027-01-11, or 2027-01-11 18:00"
        case .birthday: "1980-05-01, or --05-01"
        case .duration: "PT1H30M, or P2D"
        case .moment: "2027-01-11T17:00:00Z"
        }
    }

    /// Read what somebody typed into a field for this
    public func read(_ text: String) throws(TypingError) -> Time {
        let time: Time
        do throws(TypingError) { time = try Time(text: text) } catch { throw "This is \(error.message)" }
        guard accepts(time) else { throw "Write it as \(examples)" }
        return time
    }
}

extension Node {
    /// A time in a field, or `nil` if there is none, or one that doesn't fit there
    public func time(_ name: String, _ use: TimeUse) -> Time? {
        let time: Time? = self[name]
        return time.flatMap { use.accepts($0) ? $0 : nil }
    }

    /// The status of a task. Anything can be in it.
    public var taskStatus: String { self["status", default: TaskStatus.open] }

    /// Only the status and the time of its completion change
    public func setTaskStatus(_ status: String, now: Date = .now) throws {
        try document.transaction {
            self["status"] = status == TaskStatus.open ? nil : status
            self["completed"] = status == TaskStatus.completed ? Time.moment(now) : nil
        }
    }

    /// The smaller tasks of a task, with how deep they are. There can be groups without a type between them.
    public var tasksBelow: [(depth: Int, node: Node)] {
        var result: [(Int, Node)] = []
        // Not recursive, since it can be deeper than the stack
        var next = children.reversed().map { (0, $0) }
        while let (depth, node) = next.popLast() {
            let isTask = node.type == Kind.task
            if isTask { result.append((depth, node)) }
            next += node.children.reversed().map { (isTask ? depth + 1 : depth, $0) }
        }
        return result
    }

    /// Another node with the same type, name, tags and values, but without what is in it
    func copy(to parent: Node, at index: Int? = nil) throws -> Node {
        let new = try parent.add(type, name: name, at: index)
        for attribute in attributes {
            guard let name = attribute.name else { new[id: attribute.id] = attribute.value; continue }
            try new.set(name, to: attribute.value)
            if attribute.unit != nil || attribute.digits > 0 { try new.setUnit(of: name, to: attribute.unit, digits: attribute.digits) }
        }
        new.tags = tags
        return new
    }

    /// A copy with everything in it. What has a `uid` gets a new one, because it is something else now.
    func copyAll(to parent: Node) throws {
        // Not recursive, because it can be deeper than the stack
        var next = [(self, parent)]
        while let (node, parent) = next.popLast() {
            let new = try node.copy(to: parent)
            if node["uid"] != nil as Value? { try new.set("uid", to: UUID().uuidString.lowercased()) }
            next += node.children.reversed().map { ($0, new) }
        }
    }

    public func children(_ type: String) -> [Node] { children.filter { $0.type == type } }

    /// A new node with what its type needs. Only what can be exchanged with other programs has an id of its own.
    @discardableResult
    public func addPrepared(_ type: String?, at index: Int? = nil, name: String = "") throws -> Node {
        try document.transaction {
            let node = try add(type, name: name, at: index)
            switch type {
            case Kind.task, Kind.person, Kind.event: node["uid"] = UUID().uuidString.lowercased()
            case Kind.bookmark: node["added"] = Date.now
            case Kind.contact: node["kind"] = "email"
            default: break
            }
            return node
        }
    }

    /// What people know a node by: its name, or else what says most about it, in one line
    public var title: String {
        var text = name
        if text.isEmpty, id == 0 { return "Document" }
        if text.isEmpty {
            // The status or the place of a single time says less than when it is
            if type == Kind.eventChange, let of: Time = self["of"] { return of.shown }
            // Whatever else is known, such as a description, says less than the address
            if type == Kind.bookmark, let url: String = self["url"] { text = url }
        }
        if text.isEmpty {
            for attribute in attributes {
                switch attribute.value {
                case .string(let value) where !value.isEmpty: text = value
                case .text(let value) where !value.string.isEmpty: text = value.string
                default: continue
                }
                break
            }
        }
        let line = text.split(whereSeparator: \.isNewline).first { $0.contains { !$0.isWhitespace } }
        if let line { return String(line.prefix(200)) }
        return typeID == 0 ? "Node \(id)" : "(\(typeName))"
    }

    /// The name of the type, or its number if it has none. Empty without a type.
    public var typeName: String { type ?? (typeID == 0 ? "" : "Type \(typeID)") }

    /// The nodes above this one, up to the root
    public var ancestors: [Node] { Array(sequence(first: self, next: \.parent).dropFirst()) }
}

extension BincDocument {
    /// Whoever knows a type may add nodes of it to a document of this type
    private static let openType = "https://github.com/kurasu/binc#data"

    /// Whether a node of a type can be added without asking: the document has others already, or belongs to no other application
    public func mayAdd(_ type: String) -> Bool { self.type == nil || self.type == Self.openType || !nodes(type: type).isEmpty }
}
