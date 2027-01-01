import AppKit
import Binc
import BincSync
import ExplorerCore
import Synchronization

/// A document with its file. The library reads and writes the file, because it only adds to it and keeps it locked, and `NSDocument` has the
/// panels, the list of recent files, and the question about changes that aren't saved. A document on a server has no file, and is never saved,
/// because the server gets every change at once.
@objc(ExplorerDocument)
public final class ExplorerDocument: NSDocument {
    /// Also in `Info.plist`
    nonisolated static let typeName = "io.github.kurasu.binc"

    /// The document, once the main thread has it
    public private(set) lazy var store = connected(server.map { Store($0, services: services) } ?? Store(takeRead()?.document ?? BincDocument(), services: services))
    public private(set) var server: ServerDocument?
    private(set) lazy var services = Services.shared
    private var saved: (revision: Int, hash: Data)?

    /// What a thread has read. The main thread takes it over, because a large file would block the window.
    private struct Read: @unchecked Sendable {
        let document: BincDocument
        let notices: [String]
    }
    private nonisolated let pending = Mutex<Read?>(nil)
    private var notices: [String] = []

    private func takeRead() -> Read? {
        let read = pending.withLock { pending in
            defer { pending = nil }
            return pending
        }
        notices = read?.notices ?? []
        return read
    }

    // Swift warns about this, but AppKit does it: without it, every file that is opened would crash the program
    public nonisolated override init() { super.init() }

    convenience init(_ server: ServerDocument, _ services: Services) {
        self.init()
        (self.server, self.services) = (server, services)
        fileType = Self.typeName
    }

    // Undo is in the document
    public nonisolated override var hasUndoManager: Bool {
        get { false }
        set {}
    }

    public nonisolated override class func canConcurrentlyReadDocuments(ofType type: String) -> Bool { true }
    public nonisolated override class var autosavesInPlace: Bool { false }
    public nonisolated override class var readableTypes: [String] { [typeName] }
    public nonisolated override class var writableTypes: [String] { [typeName] }
    public nonisolated override class func isNativeType(_ type: String) -> Bool { type == typeName }
    public override func writableTypes(for operation: NSDocument.SaveOperationType) -> [String] { [Self.typeName] }
    public override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? { "binc" }

    private func connected(_ store: Store) -> Store {
        store.notices = notices
        saved = (store.document.revision, store.document.hash)
        store.listeners.append { [weak self] event in
            guard let self else { return }
            switch event {
            case .document where server == nil: updateChanges()
            case .document, .status: showStatus()
            case .moved: wasMoved()
            case .replaced where fileURL != nil: isSaved()
            default: break
            }
        }
        store.openDocument = { url, node in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let document = document as? ExplorerDocument { document.store.go(to: node) } else if let error { NSApp.presentError(error) }
            }
        }
        address = server?.address
        return store
    }

    // MARK: Servers

    /// Where it was the last time that somebody looked
    private var address: ServerAddress?

    private func wasMoved() {
        guard let new = server?.address, let old = address else { return }
        address = new
        services.wasMoved(old, to: new)
        for controller in windowControllers {
            controller.synchronizeWindowTitleWithDocumentName()
            controller.window?.invalidateRestorableState()
        }
        showStatus()
        showFiles()
    }

    /// What the window is called
    var title: String { server.map { ExplorerUI.title(of: $0.address) } ?? displayName }

    /// Below the name of the document in the window
    private func showStatus() {
        guard let server else { return }
        let count = server.unsent
        let unsent = count == 0 ? "" : count == 1 ? " — 1 change not sent" : " — \(count) changes not sent"
        let status =
            switch server.status {
            case .live: count == 0 ? "" : " — sending…"
            case .opening: " — connecting…"
            case .offline: " — offline" + unsent
            case .failed, .loginNeeded: " — not connected" + unsent
            }
        let folder = server.address.withoutTrash.folder.title
        for controller in windowControllers { controller.window?.subtitle = folder + status }
    }

    /// Changes that are nowhere else would be gone
    var losesChanges: Bool { server.map { $0.unsent > 0 && $0.storageProblem != nil } ?? false }

    static func askToLose(_ names: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Close \(names.map { "“\($0)”" }.joined(separator: ", ")) without the last changes?"
        alert.informativeText = "They were not sent to the server, and they can’t be stored on this computer. They are lost if you close now."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Close and Lose Changes").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    public override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if server != nil, [#selector(save(_:)), #selector(saveAs(_:))].contains(item.action) { return false }
        return super.validateUserInterfaceItem(item)
    }

    /// Undo can lead back to what is in the file
    private func updateChanges() {
        let document = store.document
        let isSaved = document.revision == saved?.revision && document.hash == saved?.hash
        if isSaved == isDocumentEdited { updateChangeCount(isSaved ? .changeCleared : .changeDone) }
    }

    private func isSaved() {
        saved = (store.document.revision, store.document.hash)
        // Or the next time, it would say that another program has changed the file
        if let path = store.document.url?.path { fileModificationDate = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date }
        updateChangeCount(.changeCleared)
    }

    // MARK: Opening, which other threads do. Nothing that AppKit calls for it may belong to the main thread.

    public nonisolated override func read(from url: URL, ofType typeName: String) throws {
        let read = try Self.open(url)
        pending.withLock { $0 = read }
    }

    /// Whatever can be shown is opened, and a notice says what is unusual about it
    private nonisolated static func open(_ url: URL) throws -> Read {
        var notices: [String] = []
        let document: BincDocument
        do {
            document = try BincDocument.open(url, allowingDamage: true)
        } catch BincError.inUse {
            document = try BincDocument.openReadOnly(url, allowingDamage: true)
            notices.append("Another program has this document open, so it can only be read here.")
        } catch let error as POSIXError where error.code == .EACCES || error.code == .EPERM || error.code == .EROFS {
            document = try BincDocument.openReadOnly(url, allowingDamage: true)
            notices.append("You may not change this file, so the document can only be read here.")
        }
        if let problem = document.problem, problem.isNewer {
            notices.append("This file isn’t damaged, but it can’t be shown completely: \(problem).")
        } else if let problem = document.problem {
            notices.append("The file is damaged. This is everything before the damage: \(problem)")
        } else if !document.isComplete {
            notices.append("A newer program has edited this document. Something may be missing here, so it can only be read.")
        } else if document.isTorn {
            notices.append("A program was interrupted while it saved this document. The last change was incomplete, and is left out.")
        }
        return Read(document: document, notices: notices)
    }

    // MARK: Saving

    public override func save(
        to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType, completionHandler: @escaping ((any Error)?) -> Void
    ) {
        do {
            store.finishEditing()
            if operation == .saveToOperation {
                // With what the server doesn't have yet
                try (server?.makeCopy() ?? store.document).data.write(to: url, options: .atomic)
            } else {
                if operation == .saveOperation, store.document.url != nil { try store.document.save() } else {
                    // The panel has asked about a file that exists already
                    try store.document.save(to: url, overwriting: true)
                }
                fileURL = store.document.url
                fileType = typeName
                isSaved()
                showFiles()
            }
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    public override func canClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        store.finishEditing()
        if losesChanges, !Self.askToLose([title]) {
            // How AppKit wants to hear it
            typealias Answer = @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            guard let selector, let method = (delegate as AnyObject).method(for: selector) else { return }
            return unsafeBitCast(method, to: Answer.self)(delegate as AnyObject, selector, self, false, contextInfo)
        }
        super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
    }

    public override func close() {
        super.close()
        store.close()
        if let server { (NSDocumentController.shared as? DocumentController)?.close(server, services) } else { store.document.close() }
    }

    /// Nobody has done anything with it
    var isUnused: Bool { fileURL == nil && server == nil && store.document.history.isEmpty }

    // MARK: The window

    public override func makeWindowControllers() {
        let controller = WindowController(store)
        addWindowController(controller)
        // There is no file from which it could be opened again, so the window remembers the address
        if server != nil { controller.window?.restorationClass = ServerWindows.self }
        showStatus()
        showFiles()
    }

    private func showFiles() {
        for case let controller as WindowController in windowControllers {
            controller.showFiles(of: fileURL, server?.address) { url in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in if let error { NSApp.presentError(error) } }
            }
        }
    }
}

/// The name of a document on a server for people
func title(of address: ServerAddress) -> String { address.withoutTrash.name.replacing(/\.binc$/, with: "") }

/// Knows what a binc document is, also if the program has no `Info.plist`
@MainActor
final class DocumentController: NSDocumentController {
    nonisolated override var defaultType: String? { ExplorerDocument.typeName }
    nonisolated override var documentClassNames: [String] { ["ExplorerDocument"] }
    nonisolated override func documentClass(forType typeName: String) -> AnyClass? { ExplorerDocument.self }
    nonisolated override func displayName(forType typeName: String) -> String? { "Binc document" }
    nonisolated override func typeForContents(of url: URL) throws -> String { ExplorerDocument.typeName }

    override func beginOpenPanel(_ panel: NSOpenPanel, forTypes types: [String]?, completionHandler: @escaping (Int) -> Void) {
        // Files can have any name, and one that isn't a document says so
        super.beginOpenPanel(panel, forTypes: nil, completionHandler: completionHandler)
    }

    /// Tests replace them
    lazy var services = Services.shared

    /// Documents on servers whose last changes are being sent
    private var closing: [ServerAddress: Task<Void, Never>] = [:]

    func close(_ server: ServerDocument, _ services: Services) {
        let address = server.address
        closing[address] = Task {
            await server.close()
            await services.wasClosed(address)
            closing[address] = nil
        }
    }

    /// Until the last changes of a document were sent
    func waitUntilClosed(_ address: ServerAddress) async { await closing[address]?.value }

    /// Open a document on a server, or show the window that has it. If it doesn't exist, the window says so.
    @discardableResult
    func open(_ address: ServerAddress, _ services: Services? = nil, display: Bool = true) async -> ExplorerDocument {
        let services = services ?? self.services
        func shown() -> ExplorerDocument? {
            let document = documents.lazy.compactMap { $0 as? ExplorerDocument }.first { $0.server?.address == address }
            if display { document?.showWindows() }
            return document
        }
        if let document = shown() { return document }
        await waitUntilClosed(address)
        let unused = documents.compactMap { $0 as? ExplorerDocument }.filter(\.isUnused)
        let server = await services.servers.open(address)
        // Somebody has clicked twice
        if let document = shown() {
            server.closeNow()
            return document
        }
        let document = ExplorerDocument(server, services)
        addDocument(document)
        document.makeWindowControllers()
        if display {
            document.showWindows()
            for other in unused { other.close() }
        }
        services.wasOpened(address)
        return document
    }

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        if let address = ServerAddress(url.absoluteString) {
            Task {
                if address.isDocument { return completionHandler(await open(address, display: display), false, nil) }
                // A folder is something to look at in the sidebar
                services.add(place: address)
                if documents.isEmpty { newDocument(nil) }
                (documents.first { $0 === currentDocument } ?? documents.first)?.windowControllers.forEach { ($0 as? WindowController)?.showSidebar() }
                completionHandler(nil, false, nil)
            }
            return
        }
        let unused = documents.compactMap { $0 as? ExplorerDocument }.filter(\.isUnused)
        super.openDocument(withContentsOf: url, display: display) { document, wasOpen, error in
            // The empty window from the start isn't needed any more
            if document != nil { for other in unused where other !== document { other.close() } }
            completionHandler(document, wasOpen, error)
        }
    }
}

/// Opens the documents on servers again that had a window when the program ended. AppKit does this for files, and brings the windows back to
/// their places.
final class ServerWindows: NSObject, NSWindowRestoration {
    static let key = "address"

    static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, (any Error)?) -> Void) {
        let text = state.decodeObject(of: NSString.self, forKey: key) as String?
        guard let address = text.flatMap({ ServerAddress($0) }), address.isDocument, let documents = NSDocumentController.shared as? DocumentController else {
            return completionHandler(nil, nil)
        }
        Task { completionHandler(await documents.open(address, display: false).windowControllers.first?.window, nil) }
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public func applicationWillFinishLaunching(_ notification: Notification) {
        // The first one that is made is the shared one
        _ = DocumentController()
        NSApp.mainMenu = mainMenu()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            // After the windows that come back
            try? await Task.sleep(for: .seconds(20))
            await Services.shared.removeOldCopies()
        }
    }

    /// Files, and addresses that others open
    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in if let error { NSApp.presentError(error) } }
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? ExplorerDocument }.filter(\.losesChanges)
        return documents.isEmpty || ExplorerDocument.askToLose(documents.map(\.title)) ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        for case let document as ExplorerDocument in NSDocumentController.shared.documents { document.store.finishEditing() }
        Services.shared.servers.closeNow()
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

@MainActor
public func runExplorer() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
