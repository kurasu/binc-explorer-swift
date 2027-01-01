import Binc
import Foundation

/// The differences between two states of a document, in words
public struct Difference: Identifiable, Equatable {
    public enum Kind { case added, removed, changed }

    public let id: Int
    /// The node. One that was removed isn't in the new state any more.
    public let node: Node.ID
    public let kind: Kind
    /// What it is about: the node, or its attribute or comment
    public let title: String
    public let old: String?
    public let new: String?
}

/// What is different, by node. What a new node has is not mentioned, only that it is new, and neither is what was below a removed one.
public func differences(from old: BincDocument, to new: BincDocument) -> [Difference] {
    var result: [Difference] = []
    func add(_ node: Int, _ kind: Difference.Kind, _ title: String, _ old: String? = nil, _ new: String? = nil) {
        result.append(Difference(id: result.count, node: node, kind: kind, title: title, old: old, new: new))
    }
    let before = old.root.subtree, after = new.root.subtree
    let known = Set(before.lazy.map(\.id)), stays = Set(after.lazy.map(\.id))
    var moved: Set<Int> = []
    for node in after where known.contains(node.id) {
        let earlier = Node(node.id, in: old)
        if earlier.parent?.id != node.parent?.id { moved.insert(node.id) }
        moved.formUnion(movedChildren(earlier.children.map(\.id), node.children.map(\.id)))
    }

    for node in before where !stays.contains(node.id) {
        if let parent = node.parent?.id, !stays.contains(parent) { continue }
        add(node.id, .removed, old.describe(node: node.id))
    }
    for node in after {
        let title = new.describe(node: node.id)
        guard known.contains(node.id) else {
            add(node.id, .added, title)
            continue
        }
        let earlier = Node(node.id, in: old)
        if moved.contains(node.id) { add(node.id, .changed, "\(title) moved") }
        if earlier.name != node.name { add(node.id, .changed, "Name of node \(node.id)", earlier.name, node.name) }
        if earlier.typeID != node.typeID { add(node.id, .changed, "\(title), type", earlier.typeName, node.typeName) }

        let (a, b) = (earlier.attributes, node.attributes)
        if a != b {
            let (first, second) = (Dictionary(uniqueKeysWithValues: a.map { ($0.id, $0) }), Dictionary(uniqueKeysWithValues: b.map { ($0.id, $0) }))
            for id in Set(first.keys).union(second.keys).sorted() where first[id]?.value != second[id]?.value || first[id]?.unit != second[id]?.unit || first[id]?.digits != second[id]?.digits {
                let name = second[id]?.name ?? first[id]?.name ?? "attribute \(id)"
                let texts = (first[id].map { old.describe($0) }, second[id].map { new.describe($0) })
                // Arrays and images are described by their size
                let isSame = texts.0 == texts.1
                add(node.id, .changed, "\(title), \(name)", isSame ? nil : texts.0, isSame ? "other contents" : texts.1)
            }
        }
        let tags = (earlier.tags, node.tags)
        for tag in tags.1.subtracting(tags.0).sorted() { add(node.id, .added, "\(title), tag \(tag)") }
        for tag in tags.0.subtracting(tags.1).sorted() { add(node.id, .removed, "\(title), tag \(tag)") }
    }

    let comments = (Dictionary(uniqueKeysWithValues: old.comments.map { ($0.id, $0) }), Dictionary(uniqueKeysWithValues: new.comments.map { ($0.id, $0) }))
    for id in Set(comments.0.keys).union(comments.1.keys).sorted() {
        let (a, b) = (comments.0[id], comments.1[id])
        guard let node = (b ?? a)?.node.id, known.contains(node), stays.contains(node) else { continue }
        let title = "Comment on \(new.describe(node: node))"
        switch (a, b) {
        case (nil, let b?): add(node, .added, title, nil, b.text)
        case (let a?, nil): add(node, .removed, title, a.text)
        case (let a?, let b?):
            if a.text != b.text { add(node, .changed, title, a.text, b.text) }
            if a.isResolved != b.isResolved { add(node, .changed, "\(title) \(b.isResolved ? "resolved" : "reopened")") }
        default: break
        }
    }
    return result
}

/// The fewest children that have to move to get from one order to the other. Those that are only in one of the states don't count.
func movedChildren(_ old: [Int], _ new: [Int]) -> [Int] {
    if old == new { return [] }
    let positions = Dictionary(uniqueKeysWithValues: zip(old, 0...))
    let common = new.compactMap { id in positions[id].map { (id: id, position: $0) } }
    // All but the longest increasing subsequence have moved. `ends` has the index of the last element of the best one of each length, and
    // `previous` the one before each element.
    var ends: [Int] = []
    var previous: [Int?] = []
    for (index, element) in common.enumerated() {
        var (low, high) = (0, ends.count)
        while low < high {
            let middle = (low + high) / 2
            if common[ends[middle]].position < element.position { low = middle + 1 } else { high = middle }
        }
        previous.append(low > 0 ? ends[low - 1] : nil)
        if low < ends.count { ends[low] = index } else { ends.append(index) }
    }
    var stays: Set<Int> = []
    var next = ends.last
    while let index = next {
        stays.insert(index)
        next = previous[index]
    }
    return common.indices.filter { !stays.contains($0) }.map { common[$0].id }
}

extension Node {
    /// A node by its id, which has to exist
    init(_ id: Int, in document: BincDocument) { self = try! document.node(id) }
}
