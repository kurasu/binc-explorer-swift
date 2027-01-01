import Binc
import Foundation

// Values, references and changes in words

extension BincDocument {
    /// What a source is called: its name, or its id if it has none or if another one has the same
    public func name(ofSource id: Int) -> String {
        let name = sources.first { $0.id == id }?.name ?? ""
        let isUnique = sources.count { $0.name == name } == 1
        return isUnique && !name.isEmpty && !name.allSatisfy(\.isNumber) ? name : String(id)
    }

    /// The name of the node that is meant, and where it is. In this document, it is the name that the node has now.
    public func describe(_ reference: Reference) -> String {
        let target = (reference.source == 0 ? "" : name(ofSource: reference.source)) + "#\(reference.node)"
        let name = follow(reference).map(\.name) ?? ""
        let shown = name.isEmpty ? reference.name ?? "" : name
        return shown.isEmpty ? target : "\(shown) (\(target))"
    }

    /// The value of an attribute in one line, with its unit
    public func describe(_ attribute: Node.Attribute) -> String { describe(attribute.value, unit: attribute.unit, digits: attribute.digits) }

    public func describe(_ value: Value, unit: String? = nil, digits: Int = 0) -> String {
        let text = if case .reference(let reference) = value { describe(reference) } else { String(value.shown(digits: digits).prefix(500)) }
        let line = text.replacing(/\s*\n\s*/, with: " ")
        return if let unit, value.canHaveUnit { "\(line) \(Unit.shown(unit))" } else { line }
    }

    /// The name of a node, or its id if it has none
    public func describe(node id: Int) -> String {
        let name = (try? node(id))?.name ?? ""
        return name.isEmpty ? (id == 0 ? "the document" : "node \(id)") : "“\(name)”"
    }

    /// What an edit did. This document may not have the node any more.
    public func describe(_ edit: Edit) -> String {
        func attribute(_ name: String?) -> String { name ?? "an attribute without a name" }
        func commented(_ id: Int) -> String { comment(id).map { describe(node: $0.node.id) } ?? "a node" }
        switch edit {
        case .addNode(let id): return "Added \(describe(node: id))"
        case .removeNode(let id): return "Removed \(describe(node: id))"
        case .moveNode(let id): return "Moved \(describe(node: id))"
        case .setName(let id, let name): return name.isEmpty ? "Removed the name of node \(id)" : "Named node \(id) “\(name)”"
        case .changeName(let id): return "Changed the name of \(describe(node: id))"
        case .setType(let id, let type):
            return type.map { "Changed the type of \(describe(node: id)) to \($0)" } ?? "Removed the type of \(describe(node: id))"
        case .setAttribute(let id, let name): return "Set \(attribute(name)) of \(describe(node: id))"
        case .changePart(let id, let name): return "Changed a part of \(attribute(name)) of \(describe(node: id))"
        case .removeAttribute(let id, let name): return "Removed \(attribute(name)) from \(describe(node: id))"
        case .setUnit(let id, let name, let unit, let digits):
            let of = "the unit of \(attribute(name)) of \(describe(node: id))"
            let places = digits > 0 ? "\(digits) digit\(digits == 1 ? "" : "s") behind the point" : nil
            guard let unit else { return places.map { "Set \($0) of \(attribute(name)) of \(describe(node: id))" } ?? "Removed \(of)" }
            return "Set \(of) to \(Unit.shown(unit))" + (places.map { ", with \($0)" } ?? "")
        case .addTag(let id, let tag): return "Tagged \(describe(node: id)) as \(tag ?? "something without a name")"
        case .removeTag(let id, let tag): return "Removed the tag \(tag ?? "without a name") from \(describe(node: id))"
        case .addComment(let id, let text, let isAnswer):
            return "\(isAnswer ? "Answered a comment" : "Commented") on \(describe(node: id)): “\(text)”"
        case .setComment(let id, let text): return "Changed a comment on \(commented(id)) to “\(text)”"
        case .resolveComment(let id, let isResolved): return "\(isResolved ? "Resolved" : "Reopened") a comment on \(commented(id))"
        case .removeComment(let id, let isRemoved): return "\(isRemoved ? "Removed" : "Restored") a comment on \(commented(id))"
        case .setSource(let source): return source.name.isEmpty ? "Set a source" : "Set the source “\(source.name)”"
        case .define(let name): return "Defined the name \(name)"
        case .unknown(let number): return "Something from a later version (operation \(number))"
        }
    }

    /// One line about a change, without who and when
    public func describe(_ change: Change) -> String {
        let text: String
        switch change.kind {
        case .snapshot: text = change.message ?? "Version"
        case .checkpoint: text = "Checkpoint"
        case .transaction:
            if let message = change.message { text = message; break }
            // Names are defined on the way, which says little if something else has happened
            let edits = edits(of: change, limit: 20)
            let isDefinition = { (edit: Edit) in if case .define = edit { true } else { false } }
            guard let first = edits.first(where: { !isDefinition($0) }) ?? edits.first else { text = "Nothing"; break }
            let more = change.operationCount - (edits.firstIndex(of: first) ?? 0) - 1
            text = describe(first) + (more > 0 ? ", and \(more) more" : "")
        }
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 200 ? line.prefix(200) + "…" : line
    }
}
