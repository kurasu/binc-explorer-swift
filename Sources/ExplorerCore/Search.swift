import Binc
import Foundation

/// The words that somebody looks for. Each of them has to occur, also inside of others, and in any order. Upper and lower case are the
/// same.
public struct Query: Equatable, Sendable {
    private let words: [[UInt8]]

    public init(_ text: String) { words = text.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf8) } }

    public var isEmpty: Bool { words.isEmpty }

    /// Whether all words are in some texts together
    public func matches(_ texts: [String]) -> Bool {
        words.allSatisfy { word in texts.contains { Self.contains($0, word) } }
    }

    private static func contains(_ text: String, _ word: [UInt8]) -> Bool {
        var text = text
        // Lower case can have another length outside of ASCII
        if !text.utf8.allSatisfy({ $0 < 128 }) { text = text.lowercased() }
        return text.withUTF8 { text in
            guard text.count >= word.count else { return false }
            return (0...text.count - word.count).contains { start in
                for index in 0..<word.count {
                    let byte = text[start + index]
                    if (65...90 ~= byte ? byte | 32 : byte) != word[index] { return false }
                }
                return true
            }
        }
    }

    /// Whether all words are in the name, type, tags, attributes or comments of a node together
    public func matches(_ node: Node, comments: [Int: [String]] = [:]) -> Bool {
        var texts = [node.name, node.type ?? ""] + node.tags
        for attribute in node.attributes {
            switch attribute.value {
            case .string(let text): texts.append(text)
            case .bool, .data, .image, .array: break
            default: texts.append(attribute.value.shown(digits: attribute.digits))
            }
        }
        return matches(texts + (comments[node.id] ?? []))
    }

    /// The nodes that match, in the order of the tree. **This gives others a turn** every few milliseconds, so that nobody has to wait for
    /// it, and returns `nil` if it was cancelled. Cancel it when the document changes.
    @MainActor
    public func find(in document: BincDocument) async -> [Int]? {
        if isEmpty { return [] }
        let comments = Dictionary(grouping: document.comments) { $0.node.id }.mapValues { $0.map(\.text) }
        var found: [Int] = []
        let clock = ContinuousClock()
        var start = clock.now
        for (index, node) in document.root.subtree.enumerated() {
            if matches(node, comments: comments) { found.append(node.id) }
            if index % 64 == 63, clock.now - start > .milliseconds(6) {
                // Yielding alone would let nobody else do anything but tasks
                try? await Task.sleep(for: .microseconds(100))
                if Task.isCancelled { return nil }
                start = clock.now
            }
        }
        return Task.isCancelled ? nil : found
    }
}
