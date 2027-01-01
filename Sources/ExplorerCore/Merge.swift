import Binc
import Foundation

/// What somebody typed into a text, carried past what others did to it since then. Both stay: nothing that anybody has typed gets lost, and
/// what one side has removed is gone.
public struct TextMerge {
    /// The text with both
    public let text: String
    /// What was typed, as edits of `theirs`, in bytes of UTF-8. The last one comes first, so that none of them moves the others.
    public let edits: [(range: Range<Int>, new: String)]
    private let mine: [Unicode.Scalar]
    /// Where each character of `mine` is in `text`, or `nil` if others have removed it
    private let places: [Int?]

    /// `base` is the text with which both have started
    public init(base: String, mine: String, theirs: String) {
        let (base, mine, theirs) = (Array(base.unicodeScalars), Array(mine.unicodeScalars), Array(theirs.unicodeScalars))
        let typed = changes(from: base, to: mine)
        let inMine = whereabouts(typed, base.count), inTheirs = whereabouts(changes(from: base, to: theirs), base.count)
        var baseOf = [Int?](repeating: nil, count: theirs.count)
        for (index, place) in inTheirs.enumerated() { if let place { baseOf[place] = index } }

        var inserted = typed.filter { !$0.new.isEmpty }.map { change -> (place: Int, mine: Range<Int>) in
            let start = change.old.lowerBound
            if start == 0 { return (0, change.new) }
            // Next to what was before it. If that is gone, then behind what others wrote there instead.
            return (inTheirs[start - 1].map { $0 + 1 } ?? inTheirs[start...].lazy.compactMap { $0 }.first ?? theirs.count, change.new)
        }[...]

        var result = String.UnicodeScalarView(), count = 0
        var places = [Int?](repeating: nil, count: mine.count)
        var edits: [(range: Range<Int>, new: String)] = []
        var bytes = 0
        // What stays between two edits
        var between = ""
        func edit(removing size: Int, _ new: String) {
            // Not one for each letter that two words have in common
            if let last = edits.last, between.unicodeScalars.count < 4 {
                edits[edits.count - 1] = (last.range.lowerBound..<bytes + size, last.new + between + new)
            } else {
                edits.append((bytes..<bytes + size, new))
            }
            between = ""
        }
        for place in 0...theirs.count {
            while let next = inserted.first, next.place == place {
                inserted.removeFirst()
                for index in next.mine { places[index] = count + index - next.mine.lowerBound }
                count += next.mine.count
                result.append(contentsOf: mine[next.mine])
                edit(removing: 0, String(String.UnicodeScalarView(mine[next.mine])))
            }
            if place == theirs.count { break }
            let scalar = theirs[place], size = String(scalar).utf8.count
            if let index = baseOf[place], inMine[index] == nil { edit(removing: size, "") } else {
                if let index = baseOf[place] { places[inMine[index]!] = count }
                result.append(scalar)
                between.unicodeScalars.append(scalar)
                count += 1
            }
            bytes += size
        }
        (text, self.edits, self.mine, self.places) = (String(result), edits.reversed(), mine, places)
    }

    /// Where a cursor in `mine` is in `text`. Both are in UTF-16, as in text fields.
    public func cursor(_ offset: Int) -> Int {
        var (index, rest) = (0, offset)
        while index < mine.count, rest > 0 { (index, rest) = (index + 1, rest - String(mine[index]).utf16.count) }
        // Behind the character that it was behind, if that is still there
        let place = places[..<index].last { $0 != nil }.map { $0! + 1 } ?? 0
        return text.unicodeScalars.prefix(place).reduce(0) { $0 + String($1).utf16.count }
    }

    /// The same for what is selected
    public func selection(_ range: NSRange) -> NSRange {
        let start = cursor(range.location)
        return NSRange(location: start, length: range.length == 0 ? 0 : max(0, cursor(NSMaxRange(range)) - start))
    }
}

/// What was replaced by what. Parts that are the same aren't in it.
typealias Replacement = (old: Range<Int>, new: Range<Int>)

/// Where each character from before is afterwards, or `nil` if it is gone
private func whereabouts(_ changes: [Replacement], _ count: Int) -> [Int?] {
    var result = [Int?](repeating: nil, count: count)
    var (old, new) = (0, 0)
    for change in changes + [(count..<count, 0..<0)] {
        while old < change.old.lowerBound {
            result[old] = new
            (old, new) = (old + 1, new + 1)
        }
        (old, new) = (change.old.upperBound, change.new.upperBound)
    }
    return result
}

func changes(from old: [Unicode.Scalar], to new: [Unicode.Scalar]) -> [Replacement] {
    // Line by line first, because comparing takes long if much is different
    let (a, b) = (old.split(after: "\n"), new.split(after: "\n"))
    return replacements(from: a.map { old[$0] }, to: b.map { new[$0] }).flatMap { lines -> [Replacement] in
        func range(_ lines: Range<Int>, _ all: [Range<Int>], _ count: Int) -> Range<Int> {
            let start = lines.lowerBound < all.count ? all[lines.lowerBound].lowerBound : count
            return start..<(lines.isEmpty ? start : all[lines.upperBound - 1].upperBound)
        }
        let (from, to) = (range(lines.old, a, old.count), range(lines.new, b, new.count))
        return replacements(from: Array(old[from]), to: Array(new[to])).map { change in
            (from.lowerBound + change.old.lowerBound..<from.lowerBound + change.old.upperBound,
             to.lowerBound + change.new.lowerBound..<to.lowerBound + change.new.upperBound)
        }
    }
}

extension [Unicode.Scalar] {
    /// The ranges of the lines, each with what ends it
    fileprivate func split(after end: Unicode.Scalar) -> [Range<Int>] {
        var result: [Range<Int>] = [], start = 0
        for (index, scalar) in enumerated() where scalar == end {
            result.append(start..<index + 1)
            start = index + 1
        }
        return start < count ? result + [start..<count] : result
    }
}

private func replacements<T: Hashable>(from old: [T], to new: [T]) -> [Replacement] {
    let start = zip(old, new).prefix { $0 == $1 }.count
    let end = zip(old[start...].reversed(), new[start...].reversed()).prefix { $0 == $1 }.count
    let (a, b) = (old[start..<old.count - end], new[start..<new.count - end])
    if a.isEmpty, b.isEmpty { return [] }
    // More than this is another text
    if a.isEmpty || b.isEmpty || a.count + b.count > 4000 { return [(a.indices, b.indices)] }
    let difference = Array(b).difference(from: Array(a))
    let removed = Set(difference.removals.map { if case .remove(let offset, _, _) = $0 { offset } else { 0 } })
    let inserted = Set(difference.insertions.map { if case .insert(let offset, _, _) = $0 { offset } else { 0 } })
    var result: [Replacement] = []
    var (i, j) = (0, 0)
    while i < a.count || j < b.count {
        let first = (i, j)
        while removed.contains(i) { i += 1 }
        while inserted.contains(j) { j += 1 }
        if (i, j) == first { (i, j) = (i + 1, j + 1) } else {
            result.append((start + first.0..<start + i, start + first.1..<start + j))
        }
    }
    return result
}

extension EditableText {
    /// Put in what somebody has made from `base`. What others did since then stays.
    public func take(_ new: String, from base: String) throws {
        for edit in TextMerge(base: base, mine: new, theirs: string).edits { try replace(edit.range, with: edit.new) }
    }
}

extension Node {
    /// Change the characters of a text or a string, and keep the formats of all that stay, and what others did to `base` since then. If
    /// nothing is left, the attribute is removed, unless `keepsEmpty` is set.
    public func setCharacters(of name: String, to new: String, from base: String? = nil, keepsEmpty: Bool = true) throws {
        try document.transaction {
            switch self[name] {
            case .text?, .string?: try text(name).take(new, from: base ?? text(name).string)
            // It isn't there, or something else
            default: try set(name, to: new)
            }
            if !keepsEmpty, text(name).string.isEmpty { self[name] = nil as Value? }
        }
    }
}
