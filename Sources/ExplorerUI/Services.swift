import AppKit
import Binc
import BincSync
import ExplorerCore
import Observation

/// Something to ask in a dialog
struct Question: Equatable {
    var title: String
    var text: String
    var button: String
    /// What is in the text field at first, if there is one
    var field: String?
    var isDestructive = false
}

/// What all windows share: the servers, who is logged in there, and what was opened last
@MainActor @Observable
public final class Services {
    public static let shared = Services()

    @ObservationIgnored public let servers: Servers
    /// For documents that are only read, because another one refers to them. Nothing of them is stored.
    @ObservationIgnored let sources: Servers
    @ObservationIgnored let logins: Logins
    @ObservationIgnored private let defaults: UserDefaults

    /// Folders on servers that the sidebar shows
    private(set) var places: [ServerAddress] { didSet { defaults.set(places.map(\.description), forKey: "places") } }
    /// The last documents on servers
    private(set) var recent: [ServerAddress] { didSet { defaults.set(recent.map(\.description), forKey: "recent") } }
    /// Counts up when folders have to be read again
    private(set) var changes = 0

    /// Where somebody is logging in, in the browser
    private(set) var loggingIn: ServerAddress?
    /// Why it didn't work, by server
    private(set) var loginProblems: [ServerAddress: String] = [:]
    @ObservationIgnored private var login: Task<Void, Never>?

    /// Tests replace these, so that nothing opens
    @ObservationIgnored var openBrowser: @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored var ask: (Question, NSWindow?) async -> String? = askInDialog

    init(folder: URL = Servers.defaultFolder, logins: Logins = Logins(.keychain(service: "io.github.kurasu.binc-explorer")), defaults: UserDefaults = .standard) {
        (self.logins, self.defaults) = (logins, defaults)
        servers = Servers(folder: folder, tokens: logins)
        sources = Servers(tokens: logins)
        func read(_ key: String) -> [ServerAddress] { (defaults.stringArray(forKey: key) ?? []).compactMap { ServerAddress($0) } }
        (places, recent) = (read("places"), read("recent"))
    }

    // MARK: Places

    func add(place: ServerAddress) { if !places.contains(place) { places.append(place) } }
    func remove(place: ServerAddress) { places.removeAll { $0 == place } }

    func wasOpened(_ address: ServerAddress) {
        // The trash isn't a place to come back to
        if !address.isInTrash { recent = Array(([address] + recent.filter { $0 != address }).prefix(10)) }
        add(place: address.server)
    }

    /// The old address leads to the new one, or to the trash
    func wasMoved(_ old: ServerAddress, to new: ServerAddress) {
        recent = recent.compactMap { $0 != old ? $0 : new.isInTrash ? nil : new }
        lookAgain()
    }

    func lookAgain() { changes += 1 }

    // MARK: Logging in

    /// The user has seen the names of both the server and the provider, and wants to go on
    func logIn(to server: ServerAddress, _ info: LoginInfo) {
        cancelLogin()
        let server = server.server
        (loggingIn, loginProblems[server]) = (server, nil)
        login = Task {
            do {
                _ = try await logins.logIn(to: server, info, open: openBrowser)
                if Task.isCancelled { return }
                loginsChanged()
                // The browser is in front now
                NSApp.activate()
            } catch {
                if Task.isCancelled { return }
                loginProblems[server] = error.localizedDescription
            }
            loggingIn = nil
        }
    }

    func cancelLogin() {
        login?.cancel()
        loggingIn = nil
    }

    func logOut(from server: ServerAddress) async throws {
        try await logins.logOut(from: server)
        loginsChanged()
    }

    private func loginsChanged() {
        servers.loginsChanged()
        sources.loginsChanged()
        lookAgain()
    }

    static func question(_ server: ServerAddress, _ info: LoginInfo) -> String {
        "\(server.host) wants you to log in at \(info.issuer). Only go on if you know both."
    }

    // MARK: Moving, deleting and creating

    /// Something on a server that is going to be renamed, deleted or put back
    @MainActor struct Target {
        var address: ServerAddress
        /// So that nothing happens to another document that has the address by then
        var id: UUID?
        /// If it is open. Then it can also be put back if the server doesn't have it any more.
        var document: ServerDocument?

        init(_ address: ServerAddress) { self.address = address }
        init(_ document: ServerDocument) { (address, id, self.document) = (document.address, document.id, document) }

        var name: String { address.withoutTrash.name }
        var canRestore: Bool { address.isInTrash || document?.isGone == true }
    }

    /// Ask where something should go, and move it there. What isn't possible is said in the dialog, which stays.
    func move(_ target: Target, _ window: NSWindow?) async {
        let old = target.address.withoutTrash
        var question = Question(
            title: target.canRestore ? "Put “\(target.name)” back" : "Rename or move “\(target.name)”",
            text: "The folder and the name on the server. Folders that aren’t there are made. Whoever has it open keeps it open, and the old address still leads to it.",
            button: target.canRestore ? "Put Back" : "Move", field: "/" + old.path)
        await ask(&question, window) { [self] typed in
            let new = try old.destination(typed)
            if new == target.address, !target.canRestore { return }
            if let document = target.document, document.isGone { try await document.restore(to: new) } else {
                try await servers.move(target.address, to: new, id: target.id)
            }
            wasMoved(target.address, to: new)
        }
    }

    func delete(_ target: Target, _ window: NSWindow?) async {
        var question = Question(title: "", text: "", button: "", isDestructive: true)
        if target.address.path == Trash.folder {
            question.title = "Empty the trash of \(target.address.host)?"
            question.text = "Everything in it is removed for good. Nobody can undo this."
            question.button = "Empty the Trash"
        } else if target.address.isInTrash {
            question.title = "Remove “\(target.name)” for good?"
            question.text = "Nobody can undo this."
            question.button = "Remove for Good"
        } else {
            question.title = "Put “\(target.name)” into the trash?"
            question.text = "It stays in the trash of the server, where everybody can open it and put it back."
            question.button = "Put into the Trash"
        }
        await ask(&question, window) { [self] _ in
            // Afterwards, nobody can tell what was in the trash
            let removed = !target.address.isInTrash ? [] : target.address.path != Trash.folder ? [target.address]
                : [target.address] + ((try? await servers.deleted(on: target.address.server)) ?? []).map(\.address)
            try await servers.delete(target.address, id: target.id)
            lookAgain()
            await removeCopies(of: removed)
        }
    }

    // MARK: Stored copies

    /// How long a copy stays here that nobody opens
    static let timeForCopies: TimeInterval = 90 * 86400
    /// What was removed for good from here while a window had it. Its copy goes with the window.
    @ObservationIgnored private var removed: Set<ServerAddress> = []

    /// The library never removes a copy with changes that were not sent, or one that is open in any program
    func removeOldCopies(now: Date = .now) async {
        for copy in await servers.storedDocuments() where copy.unsent == 0 && copy.lastUsed.addingTimeInterval(Self.timeForCopies) < now {
            _ = try? await servers.removeStored(copy.address)
        }
    }

    /// Something in the trash was removed for good. If it was never opened there, then its copy still has the address from before that.
    private func removeCopies(of places: [ServerAddress]) async {
        if places.isEmpty { return }
        let places = Set(places + places.filter { $0.path != Trash.folder }.map(\.withoutTrash))
        for copy in await servers.storedDocuments() {
            // It can be in a folder that was removed
            let isRemoved = places.contains { $0.server == copy.address.server && ($0.path == copy.address.path || copy.address.path.hasPrefix($0.path + "/")) }
            if isRemoved { await removeCopy(of: copy.address) }
        }
    }

    private func removeCopy(of address: ServerAddress) async {
        // By now, another document can have the same address. Without an answer, the copy stays until it is old.
        do { if try await servers.list(address.folder).contains(where: { $0.name == address.name }) { return } } catch ServerError.notFound {} catch { return }
        if (try? await servers.removeStored(address)) == false { removed.insert(address) }
    }

    func wasClosed(_ address: ServerAddress) async {
        // The copy moves to the trash a little later than the document
        let both = [address, address.withoutTrash]
        if removed.isDisjoint(with: both) { return }
        removed.subtract(both)
        await removeCopies(of: [address])
    }

    /// Put a document on a server. Returns its address, or `nil` if the user doesn't want to.
    func put(_ document: BincDocument, in folder: ServerAddress?, name: String, isNew: Bool, _ window: NSWindow?) async -> ServerAddress? {
        let start = folder ?? places.first ?? ServerAddress(host: "localhost")
        var question = Question(
            title: isNew ? "New document on a server" : "Put a copy on a server",
            text: isNew ? "The address of the document. Folders that aren’t there are made."
                : "The address of the copy. Folders that aren’t there are made. The file on this computer stays as it is.",
            button: isNew ? "Create" : "Put There", field: start.appending(name).title)
        var result: ServerAddress?
        await ask(&question, window) { [self] typed in
            guard var address = ServerAddress(typed.trimmingCharacters(in: .whitespaces)) else { throw "This is not the address of a server. It has to look like binc://nas.local/plans.binc." as TypingError }
            if address.path.isEmpty || address.path.hasSuffix("/") { throw "The document needs a name." as TypingError }
            if !address.isDocument { address.path += ".binc" }
            try await servers.create(document, at: address)
            result = address
            lookAgain()
        }
        return result
    }

    /// Ask for an address of a server, or of a document there
    func askForAddress(_ title: String, _ button: String, _ window: NSWindow?, start: String = "bincs://") async -> ServerAddress? {
        var question = Question(
            title: title, text: "Such as bincs://example.com or binc://nas.local/plans/garden.binc. With bincs, nobody on the way can read it.",
            button: button, field: start)
        var result: ServerAddress?
        await ask(&question, window) { typed in
            var text = typed.trimmingCharacters(in: .whitespaces)
            if !text.contains("://") { text = "bincs://" + text }
            while text.hasSuffix("/"), !text.hasSuffix("://") { text.removeLast() }
            guard let address = ServerAddress(text) else { throw "This is not the address of a server." as TypingError }
            result = address
        }
        return result
    }

    /// Ask until it works, or until the user gives up
    private func ask(_ question: inout Question, _ window: NSWindow?, _ act: (String) async throws -> Void) async {
        let text = question.text
        while let answer = await ask(question, window) {
            do { return try await act(answer) } catch {
                question.text = error.localizedDescription + (question.field == nil ? "" : "\n\n" + text)
                if question.field != nil { question.field = answer } else { question.button = "Try Again" }
            }
        }
    }
}

@MainActor
private func askInDialog(_ question: Question, _ window: NSWindow?) async -> String? {
    let alert = NSAlert()
    alert.messageText = question.title
    alert.informativeText = question.text
    let button = alert.addButton(withTitle: question.button)
    button.hasDestructiveAction = question.isDestructive
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    var field: NSTextField?
    if let text = question.field {
        let new = NSTextField(string: text)
        new.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        new.cell?.isScrollable = true
        alert.accessoryView = new
        alert.window.initialFirstResponder = new
        field = new
    }
    let answer = if let window, window.isVisible, window.attachedSheet == nil { await alert.beginSheetModal(for: window) } else { alert.runModal() }
    return answer == .alertFirstButtonReturn ? field?.stringValue ?? "" : nil
}
