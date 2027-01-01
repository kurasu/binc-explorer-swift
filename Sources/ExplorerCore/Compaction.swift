import Binc
import Foundation

/// A document without its old history, and what is gone. Nothing has happened to the document itself yet.
public struct Compaction: @unchecked Sendable {
    public enum Limit: Hashable, Sendable {
        case everything
        /// Everything before a revision, such as the start of a version
        case revision(Int)
        case time(Date)
    }

    public let document: BincDocument
    /// The revision of the document from which it was made
    public let revision: Int
    /// The number of changes and versions that are gone, and of those that are left
    public let removed, kept: Int
    /// The names of the versions that are gone
    public let versions: [String]
    /// The number of bytes of the file
    public let oldSize, newSize: Int

    /// What applications write in place of the history
    private static let message = "Earlier history was removed"

    private static func changes(_ document: BincDocument) -> [BincDocument.Change] {
        let all = document.history.filter { $0.kind != .checkpoint }
        return Array(all.drop { $0.kind == .transaction && $0.author == nil && $0.message?.hasPrefix(message) == true })
    }

    /// Returns `nil` if there is nothing to remove. This takes a while for a large document, so it isn't on the main actor.
    @concurrent public static func make(_ data: Data, _ limit: Limit) async throws -> Compaction? {
        let old = try BincDocument(data: data)
        let result = switch limit {
        case .everything: try old.compacted()
        case .revision(let revision): try old.compacted(through: revision)
        case .time(let time): try old.compacted(before: time)
        }
        guard let result else { return nil }
        let (before, after) = (changes(old), changes(result))
        // The last ones are left
        let gone = before.dropLast(after.count)
        if gone.isEmpty { return nil }
        return Compaction(
            document: result, revision: old.revision, removed: gone.count, kept: after.count,
            versions: gone.filter { $0.kind == .snapshot }.map { $0.message ?? "Version" }, oldSize: data.count, newSize: result.data.count)
    }
}
