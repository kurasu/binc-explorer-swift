import Binc
import Foundation

// Adding, moving and removing nodes. Every action is one transaction, so that undo takes it back as a whole.

/// Where a node goes. The index counts without the node itself, as in the file.
public struct Position: Equatable {
    public let parent: Node
    public let index: Int
}

/// One step for a node
public enum Step: CaseIterable {
    case up, down
    /// Into the node above it
    case into
    /// Out of its parent
    case out
}

extension Node {
    func contains(_ other: Node) -> Bool { other == self || other.ancestors.contains(self) }

    /// The position after one step, or `nil` if there is nowhere to go
    public func position(after step: Step) -> Position? {
        guard let parent else { return nil }
        let index = index
        switch step {
        case .up: return index > 0 ? Position(parent: parent, index: index - 1) : nil
        case .down: return index + 1 < parent.children.count ? Position(parent: parent, index: index + 1) : nil
        case .into:
            guard index > 0 else { return nil }
            let above = parent.children[index - 1]
            return Position(parent: above, index: above.children.count)
        case .out: return parent.parent.map { Position(parent: $0, index: parent.index + 1) }
        }
    }

    /// Without those that are below others of them, in the order of the tree
    public static func topmost(_ nodes: [Node]) -> [Node] {
        let ids = Set(nodes.map(\.id))
        let topmost = nodes.filter { node in node.id != 0 && !node.ancestors.contains { ids.contains($0.id) } }
        if topmost.count < 2 { return topmost }
        // Without looking at the whole tree
        let paths = topmost.map { node in (node, ([node] + node.ancestors).reversed().map(\.index)) }
        return paths.sorted { $0.1.lexicographicallyPrecedes($1.1) }.map(\.0)
    }

    /// Whether nodes can be moved here: none of them may contain this one
    public func canTake(_ nodes: [Node]) -> Bool { !nodes.isEmpty && !nodes.contains { $0.id == 0 || $0.contains(self) } }

    /// Move nodes here, before the child that has an index now, or behind all others
    public func take(_ nodes: [Node], before index: Int?) throws {
        try document.transaction {
            var target = index ?? children.count
            for node in Node.topmost(nodes) {
                // It doesn't count itself
                if node.parent == self, node.index < target { target -= 1 }
                try node.move(to: self, at: target)
                target += 1
            }
        }
    }

    /// A new node after this one, or as the last one in it. Most lists have nodes of only one type, so it gets that of its neighbour.
    public func addNeighbour(inside: Bool) throws -> Node {
        guard !inside, let parent else { return try addPrepared(children.last?.type) }
        return try parent.addPrepared(type, at: index + 1)
    }

    /// What is selected after nodes are removed, so that several can be removed one after the other
    public static func neighbour(of nodes: [Node]) -> Node? {
        let ids = Set(nodes.map(\.id))
        guard let last = topmost(nodes).last, let parent = last.parent else { return nil }
        let siblings = parent.children
        let index = last.index
        return siblings[(index + 1)...].first { !ids.contains($0.id) } ?? siblings[..<index].last { !ids.contains($0.id) } ?? parent
    }

    /// Add everything in an XML file: the elements are nodes, with their name as the type
    @discardableResult
    public func addXML(_ data: Data) throws -> Node? {
        let reader = XMLReader(self)
        try document.transaction {
            let parser = XMLParser(data: data)
            parser.delegate = reader
            // Nothing outside of the file is ever read
            parser.shouldResolveExternalEntities = false
            if !parser.parse() {
                throw reader.error ?? TypingError("Line \(parser.lineNumber) isn't valid XML: \(parser.parserError?.localizedDescription ?? "")")
            }
        }
        return reader.first
    }
}

private final class XMLReader: NSObject, XMLParserDelegate {
    var parents: [Node]
    var texts = [""]
    var first: Node?
    var error: (any Error)?

    init(_ target: Node) { parents = [target] }

    private func attempt(_ parser: XMLParser, _ body: () throws -> Void) {
        do { try body() } catch {
            self.error = error
            parser.abortParsing()
        }
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]
    ) {
        attempt(parser) {
            let node = try parents.last!.add(name)
            // The parser forgets their order
            for (key, value) in attributes.sorted(by: { $0.key < $1.key }) { try node.set(key, to: value) }
            first = first ?? node
            parents.append(node)
            texts.append("")
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) { texts[texts.count - 1] += text }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        attempt(parser) {
            let (node, text) = (parents.removeLast(), texts.removeLast().trimmingCharacters(in: .whitespacesAndNewlines))
            if !text.isEmpty { try node.set("text", to: text) }
        }
    }
}
