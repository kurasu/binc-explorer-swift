import AppKit
import Binc
import ExplorerCore
import Observation

/// What a window shows: the document, the state of it that is on the screen, and what is selected. All parts of the window only read it, and
/// **every edit goes through `edit`.** It knows nothing about windows.
@MainActor @Observable
public final class Store {
    /// The document as it is now
    @ObservationIgnored public let document: BincDocument
    /// Counts up with every change of what is shown. Whoever reads `shown` is drawn again with it.
    public private(set) var revision = 0

    /// The nodes that are selected, in the order of the tree. There is always one.
    public private(set) var selection: [Int] = [0]
    /// Something that went wrong, until somebody closes it
    public var message: String?
    /// What is unusual about the file, such as that another program has it open
    public var notices: [String] = []

    /// An earlier state that is shown instead of the current one
    public private(set) var past: Past?
    public struct Past {
        public let change: BincDocument.Change
        let document: BincDocument
    }

    /// The nodes that were found, or `nil` while nobody searches
    public private(set) var found: [Int]? { didSet { foundSet = Set(found ?? []) } }
    @ObservationIgnored private var foundSet: Set<Int> = []
    func isFound(_ id: Int) -> Bool { foundSet.contains(id) }
    public private(set) var query = Query("")
    @ObservationIgnored private var search: Task<Void, Never>?

    /// Comments that were typed, but not sent, by node
    public var drafts: [Int: String] = [:]
    /// What people see as the author of comments
    @ObservationIgnored public var author = NSFullUserName()
    /// Tests replace this, so that no browser opens
    @ObservationIgnored public var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Shows a node of another document
    @ObservationIgnored public var openDocument: (URL, Int) -> Void = { _, _ in }
    /// What isn't made with SwiftUI has to be told
    enum Event { case document, selection, found }
    @ObservationIgnored var listeners: [(Event) -> Void] = []
    private func tell(_ event: Event) { for listener in listeners { listener(event) } }

    /// The text field with the cursor, if something in it isn't in the document yet
    @ObservationIgnored private var unfinished: (id: UUID, finish: () -> Void)?

    @ObservationIgnored private var sources: [Int: SourceState] = [:]
    @ObservationIgnored private var changes: (revision: Int, all: [BincDocument.Change])?

    public init(_ document: BincDocument) {
        self.document = document
        document.onChange = { [weak self] in self?.hasChanged() }
    }

    /// The state that is on the screen
    public var shown: BincDocument {
        _ = revision
        return past?.document ?? document
    }

    public var isEditable: Bool {
        _ = revision
        return past == nil && document.readOnlyReason == nil
    }

    public func node(_ id: Int) -> Node? { try? shown.node(id) }

    /// The node that the inspector shows
    public var selected: Node { selection.first.flatMap(node) ?? shown.root }
    public var selectedNodes: [Node] { selection.compactMap(node) }

    private func hasChanged() {
        revision += 1
        keepSelection()
        if !query.isEmpty { find() }
        tell(.document)
    }

    private func keepSelection() {
        let document = shown
        let left = selection.filter { (try? document.node($0)) != nil }
        if left != selection { selection = left.isEmpty ? [0] : left }
    }

    // MARK: Selecting

    public func select(_ ids: [Int]) {
        finishEditing()
        let ids = ids.filter { node($0) != nil }
        if ids.isEmpty || ids == selection { return }
        selection = ids
        tell(.selection)
    }

    public func select(_ node: Node) { select([node.id]) }

    // MARK: Editing

    /// Several edits that are one step for undo. If something fails, nothing has changed, and the window says why.
    @discardableResult
    public func edit<Result>(_ body: () throws -> Result) -> Result? {
        do {
            let result = try tryEdit(body)
            message = nil
            return result
        } catch {
            message = text(of: error)
            return nil
        }
    }

    /// The same for a field that shows the error by itself
    @discardableResult
    func tryEdit<Result>(_ body: () throws -> Result) throws -> Result {
        if past != nil { throw "This is an earlier state. Go back to now to edit." as TypingError }
        return try document.transaction { try body() }
    }

    public func undo() {
        finishEditing()
        attempt { try document.undo() }
    }

    public func redo() {
        finishEditing()
        attempt { try document.redo() }
    }

    public var canUndo: Bool { isEditable && document.canUndo }
    public var canRedo: Bool { isEditable && document.canRedo }

    func attempt(_ body: () throws -> Void) {
        do { try body() } catch { message = text(of: error) }
    }

    /// A field with the cursor has something that isn't in the document yet
    func isEditing(_ id: UUID, finish: @escaping () -> Void) { unfinished = (id, finish) }

    func hasFinished(_ id: UUID) { if unfinished?.id == id { unfinished = nil } }

    /// Take over what is in the text field with the cursor. Everything that needs the document as people see it does this first.
    public func finishEditing() {
        let finish = unfinished?.finish
        unfinished = nil
        finish?()
    }

    /// A new node next to the selected one, or in it
    @discardableResult
    public func addNode(inside: Bool, type: String? = nil) -> Node? {
        finishEditing()
        let target = selected
        let node = edit {
            if let type { return try target.addPrepared(type) }
            return try target.addNeighbour(inside: inside)
        }
        if let node { select(node) }
        return node
    }

    public func removeNodes(_ nodes: [Node]) {
        finishEditing()
        let nodes = Node.topmost(nodes)
        guard !nodes.isEmpty else {
            message = "The root of a document can't be removed."
            return
        }
        let ids = Set(nodes.map(\.id))
        func isRemoved(_ node: Node) -> Bool { ([node] + node.ancestors).contains { ids.contains($0.id) } }
        let wasSelected = selectedNodes.contains(where: isRemoved)
        let next = Node.neighbour(of: nodes)
        let isDone: Void? = edit { for node in nodes { try node.remove() } }
        if isDone != nil, wasSelected, let next { select(next) }
    }

    public func move(_ step: Step) {
        finishEditing()
        guard let node = selectedNodes.first, let position = node.position(after: step) else { return }
        edit { try node.move(to: position.parent, at: position.index) }
    }

    // MARK: Searching

    public func search(for text: String) {
        let query = Query(text)
        if query == self.query { return }
        self.query = query
        find(jumping: true)
    }

    private func find(jumping: Bool = false) {
        search?.cancel()
        guard !query.isEmpty else {
            found = nil
            tell(.found)
            return
        }
        let (query, document) = (query, shown)
        search = Task { [weak self] in
            // Somebody who types quickly only needs the last one
            try? await Task.sleep(for: .milliseconds(jumping ? 120 : 400))
            guard !Task.isCancelled, let result = await query.find(in: document), let self, !Task.isCancelled else { return }
            found = result
            tell(.found)
            if jumping, let first = result.first, !result.contains(selected.id) { select([first]) }
        }
    }

    /// Wait until the search is done, for tests
    func hasSearched() async { await search?.value }

    /// Go to the next or the previous one that was found
    public func findNext(_ step: Int) {
        guard let found, !found.isEmpty else { return }
        if let index = found.firstIndex(of: selected.id) {
            select([found[(index + step + found.count) % found.count]])
        } else {
            // The next one in the tree
            let all = Dictionary(uniqueKeysWithValues: shown.root.subtree.enumerated().map { ($1.id, $0) })
            let here = all[selected.id] ?? 0
            let next = step > 0 ? found.first { all[$0]! > here } ?? found[0] : found.last { all[$0]! < here } ?? found[found.count - 1]
            select([next])
        }
    }

    // MARK: History

    /// All transactions and versions, from the first one on, without checkpoints
    public var history: [BincDocument.Change] {
        _ = revision
        if let changes, changes.revision == revision { return changes.all }
        let all = document.history.filter { $0.kind != .checkpoint }
        changes = (revision, all)
        return all
    }

    /// Show the document as it was after a change, or as it is now
    public func show(_ change: BincDocument.Change?) {
        finishEditing()
        attempt {
            past = try change.map { Past(change: $0, document: try document.at($0.end)) }
            sources = [:]
            revision += 1
            keepSelection()
            if !query.isEmpty { find() }
            tell(.document)
        }
    }

    public func addSnapshot(_ message: String) {
        finishEditing()
        attempt { try document.addSnapshot(message.trimmingCharacters(in: .whitespacesAndNewlines), author: author) }
    }

    public enum Comparison: CaseIterable { case change, lastVersion, now }

    /// What is different between the state after a change and another one
    public func compare(_ change: BincDocument.Change, _ comparison: Comparison) -> [Difference] {
        do {
            let state = try past?.change == change ? past!.document : document.at(change.end)
            switch comparison {
            case .change: return differences(from: try document.at(change.start), to: state)
            case .now: return differences(from: state, to: document)
            case .lastVersion:
                let last = history.last { $0.kind == .snapshot && $0.end <= change.start }
                return differences(from: try document.at(last?.end ?? 0), to: state)
            }
        } catch {
            message = text(of: error)
            return []
        }
    }

    // MARK: Other documents

    public enum SourceState {
        case open(BincDocument)
        case missing
        /// It is outside of the folder of this document, so the user has to allow it
        case needsPermission(URL)
        /// It is on a server, which this program can't reach
        case onServer
    }

    public func source(_ id: Int) -> SourceState {
        let document = shown
        if let known = sources[id] { return known }
        guard let source = document.sources.first(where: { $0.id == id }) else { return .missing }
        let state: SourceState
        do {
            if Address(source.address)?.isBinc == true {
                state = .onServer
            } else {
                // Only a document with a file knows where the others are
                state = try self.document.openSource(source).map(SourceState.open) ?? .missing
            }
        } catch BincError.outsideFolder(let url) {
            state = .needsPermission(url)
        } catch {
            state = .missing
        }
        sources[id] = state
        return state
    }

    /// Open a source although it is outside of the folder
    public func allowSource(_ id: Int) {
        guard let source = document.sources.first(where: { $0.id == id }) else { return }
        attempt {
            sources[id] = try document.openSource(source, allowingOutside: true).map(SourceState.open) ?? .missing
            revision += 1
        }
    }

    /// Read other documents again, which somebody may have changed. Those that were allowed stay allowed.
    public func reloadSources() {
        guard !sources.isEmpty else { return }
        for (id, state) in sources {
            if case .open(let other) = state, let url = other.url, let new = try? BincDocument.openReadOnly(url, allowingDamage: true), new.id == other.id {
                sources[id] = .open(new)
            } else if case .needsPermission = state {
                continue
            } else {
                sources[id] = nil
            }
        }
        revision += 1
    }

    /// The node that a reference means, also in another document, if it can be found
    public func follow(_ reference: Reference) -> Node? {
        if reference.source == 0 { return shown.follow(reference) }
        guard case .open(let other) = source(reference.source) else { return nil }
        return try? other.node(reference.node)
    }

    /// Go to the node that a reference means
    public func go(to reference: Reference) {
        guard let node = follow(reference) else {
            message = "The node can't be found. It was removed, or its document can't be opened."
            return
        }
        if reference.source == 0 { select(node) } else if let url = node.document.url { openDocument(url, node.id) }
    }

    /// Make another file a source of this document. Returns its id.
    public func addSource(_ url: URL) -> Int? {
        guard let other = try? BincDocument.openReadOnly(url, allowingDamage: true) else {
            message = "\(url.lastPathComponent) can't be read."
            return nil
        }
        guard let id = other.id else {
            message = "\(url.lastPathComponent) has no id, so nothing can refer to it. Open it, and choose File > Allow References."
            return nil
        }
        if id == document.id {
            message = "This is the same document."
            return nil
        }
        let name = other.root.name.isEmpty ? url.deletingPathExtension().lastPathComponent : other.root.name
        let source = edit { try document.addSource(id, name: name, address: Self.address(of: url, from: document.url)) }
        guard let source else { return nil }
        // The user has just chosen it
        sources[source.id] = .open(other)
        return source.id
    }

    /// The path of a file from another one, as the address of a source
    static func address(of url: URL, from document: URL?) -> String {
        var path = url.resolvingSymlinksInPath().path
        if let document {
            let (a, b) = (document.resolvingSymlinksInPath().deletingLastPathComponent().pathComponents, url.resolvingSymlinksInPath().pathComponents)
            let common = zip(a, b).prefix { $0 == $1 }.count
            path = (Array(repeating: "..", count: a.count - common) + b[common...]).joined(separator: "/")
        }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        // Otherwise, the first part would be a scheme
        return encoded.prefix { $0 != "/" }.contains(":") ? "./" + encoded : encoded
    }

    func text(of error: any Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}
