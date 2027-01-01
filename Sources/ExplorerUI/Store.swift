import AppKit
import Binc
import BincSync
import ExplorerCore
import Observation

/// What a window shows: the document, the state of it that is on the screen, and what is selected. All parts of the window only read it, and
/// **every edit goes through `edit`.** It knows nothing about windows.
@MainActor @Observable
public final class Store {
    /// The document as it is now
    @ObservationIgnored public private(set) var document: BincDocument
    /// The connection, if the document is on a server
    @ObservationIgnored public let server: ServerDocument?
    @ObservationIgnored let services: Services
    /// Counts up when something about the connection has changed
    private var serverRevision = 0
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
    enum Event { case document, selection, found, people, status, moved, merged, replaced }
    @ObservationIgnored var listeners: [(Event) -> Void] = []
    private func tell(_ event: Event) { for listener in listeners { listener(event) } }

    /// The text field with the cursor, if something in it isn't in the document yet
    @ObservationIgnored private var unfinished: (id: UUID, finish: () -> Void)?

    @ObservationIgnored private var sources: [Int: SourceState] = [:]
    @ObservationIgnored private var changes: (revision: Int, all: [BincDocument.Change])?
    /// The sources that are on servers
    @ObservationIgnored private var sourcesOnServers: [Int: ServerDocument] = [:]
    /// A node to go to as soon as it is there
    @ObservationIgnored private var wanted: Int?
    /// For new nodes, the ids that they had first, by their current ones
    @ObservationIgnored private var firstIDs: [Int: Int] = [:]
    @ObservationIgnored private var preliminary: Set<Int> = []

    public init(_ document: BincDocument, services: Services = .shared) {
        (self.document, server, self.services) = (document, nil, services)
        document.onChange = { [weak self] in self?.hasChanged() }
    }

    public init(_ server: ServerDocument, services: Services = .shared) {
        (document, self.server, self.services) = (server.document, server, services)
        document.onChange = { [weak self] in self?.hasChanged() }
        server.onEvent = { [weak self] in self?.handle($0) }
        tellOthers()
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
        followIDs()
        keepSelection()
        if let wanted, node(wanted) != nil { go(to: wanted) }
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
        tellOthers()
    }

    /// Select a node that may not have been received yet
    public func go(to id: Int) {
        wanted = node(id) == nil ? id : nil
        select([id])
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

    /// Give a node the name that somebody has made from `base`, which others may have changed since then
    func setName(of node: Node, to name: String, from base: String) throws {
        // A whole name says more in the history, and nobody else changes a file
        try tryEdit { if server == nil { node.name = name } else { try node.nameText.take(name, from: base) } }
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

    /// The field with the cursor has taken over what others did
    func hasMerged() { tell(.merged) }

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
            tellOthers()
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

    /// Only for files. A server does this by itself.
    public var canRemoveHistory: Bool { server == nil && isEditable && !history.isEmpty }

    /// Go on with a document that has less history, and replace the file with it. **Nobody can undo this, so ask first.**
    public func use(_ compaction: Compaction) throws {
        finishEditing()
        if past != nil { show(nil) }
        guard server == nil, compaction.revision == document.revision else { throw "The document has changed in the meantime. Try again." as TypingError }
        guard let url = document.url else { return replace(with: compaction.document) }
        // This finds out whether another program has changed the file, and the file is the same as the document then
        try document.save()
        document.close()
        do {
            try compaction.document.save(to: url, overwriting: true)
            replace(with: compaction.document)
        } catch {
            // The file is still as it was
            if let same = try? BincDocument.open(url) { replace(with: same) }
            throw error
        }
    }

    /// The nodes have the same ids in the other one
    private func replace(with new: BincDocument) {
        document.onChange = nil
        document = new
        new.onChange = { [weak self] in self?.hasChanged() }
        sources = [:]
        tell(.replaced)
        hasChanged()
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
        case opening
        case missing
        /// It is somewhere else than this document, so the user has to allow it. This is where.
        case needsPermission(String)
        /// It is on a server, and can't be read there
        case failed(String)
    }

    public func source(_ id: Int) -> SourceState {
        let document = shown
        _ = serverRevision
        if let other = sourcesOnServers[id] { return state(of: other, document.sources.first { $0.id == id }) }
        if let known = sources[id] { return known }
        guard let source = document.sources.first(where: { $0.id == id }) else { return .missing }
        let state: SourceState
        if let address = serverAddress(of: source) {
            if let server, server.address.hasInFolder(address) {
                openSource(id, at: address)
                return .opening
            }
            state = .needsPermission(address.title)
        } else if server != nil {
            // A document from a server never leads to files here
            state = .missing
        } else {
            do {
                // Only a document with a file knows where the others are
                state = try self.document.openSource(source).map(SourceState.open) ?? .missing
            } catch BincError.outsideFolder(let url) {
                state = .needsPermission(url.path)
            } catch {
                state = .missing
            }
        }
        sources[id] = state
        return state
    }

    private func serverAddress(of source: BincDocument.Source) -> ServerAddress? {
        server.map { $0.address.source(source.address) } ?? ServerAddress(source.address)
    }

    /// Open a source although it is outside of the folder
    public func allowSource(_ id: Int) {
        guard let source = document.sources.first(where: { $0.id == id }) else { return }
        if let address = serverAddress(of: source) { return openSource(id, at: address) }
        attempt {
            sources[id] = try document.openSource(source, allowingOutside: true).map(SourceState.open) ?? .missing
            revision += 1
        }
    }

    private func openSource(_ id: Int, at address: ServerAddress) {
        sources[id] = .opening
        Task {
            let other = await services.sources.open(address)
            guard case .opening? = sources[id] else { return other.closeNow() }
            use(other, as: id)
        }
    }

    private func use(_ other: ServerDocument, as id: Int) {
        sourcesOnServers[id] = other
        let hasChanged = { [weak self] in
            guard let self else { return }
            serverRevision += 1
            tell(.document)
        }
        other.document.onChange = hasChanged
        other.onEvent = { _ in hasChanged() }
        serverRevision += 1
    }

    private func state(of other: ServerDocument, _ source: BincDocument.Source?) -> SourceState {
        if other.isReceived { return other.document.id == source?.documentID ? .open(other.document) : .missing }
        switch other.status {
        case .opening, .live: return .opening
        case .offline(let reason), .failed(let reason): return .failed(reason)
        case .loginNeeded: return .failed("it needs a login")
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
            } else if case .opening = state {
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
        if reference.source == 0 {
            select(node)
        } else if let other = sourcesOnServers[reference.source], let url = URL(string: other.address.description) {
            openDocument(url, node.id)
        } else if let url = node.document.url {
            openDocument(url, node.id)
        }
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

    /// Make a document on a server a source of this one
    func addSource(_ address: ServerAddress) async {
        let other = await services.sources.open(address)
        do {
            try await other.settle()
            guard let id = other.document.id else { throw "\(address.name) has no id, so nothing can refer to it." as TypingError }
            if id == document.id { throw "This is the same document." as TypingError }
            let name = other.document.root.name.isEmpty ? address.name.replacing(/\.binc$/, with: "") : other.document.root.name
            let source = edit { try document.addSource(id, name: name, address: server?.address.address(of: address) ?? address.description) }
            guard let source else { return other.closeNow() }
            sourcesOnServers[source.id]?.closeNow()
            use(other, as: source.id)
        } catch {
            message = text(of: error)
            other.closeNow()
        }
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

    // MARK: Servers

    /// What the connection is like
    var status: ServerDocument.Status? {
        _ = serverRevision
        return server?.status
    }

    /// The number of edits that the server doesn't have yet
    var unsent: Int {
        _ = (revision, serverRevision)
        return server?.unsent ?? 0
    }

    var people: [ServerDocument.Person] {
        _ = serverRevision
        return server?.people ?? []
    }

    /// Those who have selected a node
    func people(at id: Int) -> [ServerDocument.Person] { people.filter { $0.nodeIDs.contains(id) } }

    private func handle(_ event: ServerDocument.Event) {
        serverRevision += 1
        switch event {
        case .rejected(let reason): message = "A change was taken back: \(reason)."
        case .status: tell(.status)
        case .people: tell(.people)
        case .moved: tell(.moved)
        // Everything that can be edited looks different then
        case .right:
            revision += 1
            tell(.status)
        case .unclear, .notStored: break
        }
    }

    /// Something was done with the connection that it doesn't tell by itself
    func changeServer(_ change: (ServerDocument) -> Void) {
        guard let server else { return }
        change(server)
        serverRevision += 1
        tell(.status)
    }

    /// Show others what is selected here
    private func tellOthers() { server?.setPresence(author, selecting: past == nil ? selectedNodes : []) }

    /// New nodes get another id when the server has confirmed them
    private func followIDs() {
        if server == nil { return }
        for id in preliminary {
            let new = document.currentID(of: id)
            if new == id { continue }
            preliminary.remove(id)
            firstIDs[new] = id
        }
        selection = selection.map { document.currentID(of: $0) }
        let moved = drafts.keys.filter { document.currentID(of: $0) != $0 }
        for id in moved { drafts[document.currentID(of: id)] = drafts.removeValue(forKey: id) }
    }

    /// The same for a node as long as the window is open, so that a field with the cursor stays the same one
    func viewID(_ node: Node) -> Int {
        let id = node.id
        if isPreliminary(id) { preliminary.insert(id) }
        return firstIDs[id] ?? id
    }

    /// The window is closed
    func close() {
        for other in sourcesOnServers.values { other.closeNow() }
        sourcesOnServers = [:]
        document.onChange = nil
        server?.onEvent = nil
    }

    func text(of error: any Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Whether the server hasn't confirmed a node yet. Its id changes then.
func isPreliminary(_ id: Int) -> Bool { id >= 1 << 31 }
