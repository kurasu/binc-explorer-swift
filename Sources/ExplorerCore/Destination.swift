import BincSync
import Foundation

extension ServerAddress {
    /// Where something goes that is here now: an address, or a path that begins at the folder where it is, or with a slash at the top one.
    /// A slash at the end means that it keeps its name.
    public func destination(_ typed: String) throws -> ServerAddress {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        var result = self
        if typed.contains("://") {
            guard let address = ServerAddress(typed) else { throw "\(typed) is not an address of a server" as TypingError }
            result = address
        } else {
            result.path = typed.hasPrefix("/") ? typed : "\(folder.path)/\(typed)"
        }
        if result.path.isEmpty || result.path.hasSuffix("/") { result.path += name }
        var parts: [Substring] = []
        for part in result.path.split(separator: "/") where part != "." {
            if part != ".." { parts.append(part) } else if parts.popLast() == nil { throw "This is outside of the server" as TypingError }
        }
        result.path = parts.joined(separator: "/")
        return result
    }

    /// Whether this is a document and not a folder. Only the name says so.
    public var isDocument: Bool { path.lowercased().hasSuffix(".binc") }

    /// The address of the source of a document here. A document from a server never leads to a file on this computer.
    public func source(_ address: String) -> ServerAddress? {
        if address.contains("://") { return ServerAddress(address) }
        // `file:` or anything else with a scheme
        guard !address.isEmpty, !address.prefix(while: { $0 != "/" }).contains(":"), let path = address.removingPercentEncoding else { return nil }
        return try? destination(path)
    }

    /// The shortest address by which a document here can find another one
    public func address(of other: ServerAddress) -> String {
        guard other.server == server else { return other.description }
        let (from, to) = (folder.path.split(separator: "/"), other.path.split(separator: "/"))
        let common = zip(from, to.dropLast()).prefix { $0 == $1 }.count
        let parts = Array(repeating: "..", count: from.count - common) + to[common...].map(String.init)
        let path = parts.joined(separator: "/")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return encoded.prefix { $0 != "/" }.contains(":") ? "./" + encoded : encoded
    }

    /// Whether something is in the folder of this document, or below it
    public func hasInFolder(_ other: ServerAddress) -> Bool {
        other.server == server && (folder.path.isEmpty || other.path.hasPrefix(folder.path + "/")) && other.isInTrash == isInTrash
    }
}
