import Foundation

/// The address of a `binc.bookmark`: where it leads to, and whether it can be opened. It can be from somebody else, so **ask this before
/// anything opens an address from a document.** The rules are those of the crate `binc-conventions`.
public struct Address: Equatable {
    public enum Opening {
        /// When somebody clicks
        case directly
        /// The whole address has to be shown before, because any program can be behind it
        case afterAsking
        /// It could run something, or read files
        case never
    }

    /// What to open. It means the same as the text in the document, without what could hide something, such as line breaks.
    public let url: URL
    /// Where it leads to, which has to be shown. Letters that aren't ASCII are encoded, since many look like others.
    public let host: String?
    public let opening: Opening
    /// Whether it is a document of binc on a server, which browsers don't know
    public let isBinc: Bool

    private static let never: Set = ["javascript", "vbscript", "data", "blob", "file"]
    private static let web: Set = ["http", "https"]
    private static let binc: Set = ["binc", "bincs", "binc+tcp"]

    /// `nil` if it isn't a whole address, such as `example.com/soup`
    public init?(_ text: String) {
        // As browsers read it: what can't be seen doesn't count
        var scalars = Substring(text).unicodeScalars
        while let first = scalars.first, first.value <= 32 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 32 { scalars.removeLast() }
        var text = String(String.UnicodeScalarView(scalars.filter { !["\t", "\n", "\r"].contains($0) }))
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon].lowercased()
        guard let first = scheme.utf8.first, 97...122 ~= first,
            scheme.utf8.allSatisfy({ 97...122 ~= $0 || 48...57 ~= $0 || [43, 45, 46].contains($0) })
        else { return nil }
        let isWeb = Self.web.contains(scheme)
        // `example.com:8080` looks like an address with the scheme `example.com`
        let rest = text[text.index(after: colon)...]
        let port = rest.prefix { $0 != "/" }
        if scheme.contains(".") || scheme == "localhost", !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) { return nil }
        if isWeb {
            let end = rest.firstIndex { $0 == "?" || $0 == "#" } ?? rest.endIndex
            text = "\(scheme):" + rest[..<end].replacing("\\", with: "/") + rest[end...]
        }
        isBinc = Self.binc.contains(scheme)
        if Self.never.contains(scheme) {
            // Whatever is behind it is never used
            url = URL(string: "about:blank")!
            host = nil
            opening = .never
            return
        }
        guard let url = URL(string: text), url.scheme?.lowercased() == scheme else { return nil }
        let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        if isWeb || isBinc, host == nil { return nil }
        // A name that could look like another one, and wasn't encoded
        if let host, !host.utf8.allSatisfy({ $0 < 128 }) { return nil }
        self.url = url
        self.host = host
        opening = isWeb || isBinc ? .directly : .afterAsking
    }

    /// The whole address for what people type, such as `example.com/soup`. `nil` if it is whole already, or if it can't be one.
    public static func complete(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), Address(text) == nil else { return nil }
        let whole = "https://" + text.drop { $0 == "/" }
        guard let host = Address(whole)?.host, host.contains(".") || host.contains(":") || host == "localhost" else { return nil }
        return whole
    }
}
