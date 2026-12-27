import AppKit
import Binc
import ExplorerCore
import Synchronization

/// A document with its file. The library reads and writes the file, because it only adds to it and keeps it locked, and `NSDocument` has the
/// panels, the list of recent files, and the question about changes that aren't saved.
@objc(ExplorerDocument)
public final class ExplorerDocument: NSDocument {
    /// Also in `Info.plist`
    nonisolated static let typeName = "io.github.kurasu.binc"

    /// The document, once the main thread has it
    public private(set) lazy var store = connected(Store(takeRead()?.document ?? BincDocument()))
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
        store.listeners.append { [weak self] event in if event == .document { self?.updateChanges() } }
        store.openDocument = { url, node in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
                if let document = document as? ExplorerDocument { document.store.select([node]) } else if let error { NSApp.presentError(error) }
            }
        }
        return store
    }

    /// Undo can lead back to what is in the file
    private func updateChanges() {
        let document = store.document
        let isSaved = document.revision == saved?.revision && document.hash == saved?.hash
        if isSaved == isDocumentEdited { updateChangeCount(isSaved ? .changeCleared : .changeDone) }
    }

    private func isSaved() {
        saved = (store.document.revision, store.document.hash)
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
        if let problem = document.problem {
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
                try store.document.data.write(to: url, options: .atomic)
            } else {
                if operation == .saveOperation, store.document.url != nil { try store.document.save() } else {
                    // The panel has asked about a file that exists already
                    try store.document.save(to: url, overwriting: true)
                }
                fileURL = store.document.url
                fileType = typeName
                // Or the next time, it would say that another program has changed the file
                fileModificationDate = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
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
        super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
    }

    public override func close() {
        super.close()
        store.document.close()
    }

    /// Nobody has done anything with it
    var isUnused: Bool { fileURL == nil && store.document.history.isEmpty }

    // MARK: The window

    public override func makeWindowControllers() {
        addWindowController(WindowController(store))
        showFiles()
    }

    private func showFiles() {
        for case let controller as WindowController in windowControllers {
            controller.showFiles(of: fileURL) { url in
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in if let error { NSApp.presentError(error) } }
            }
        }
    }
}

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

    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        let unused = documents.compactMap { $0 as? ExplorerDocument }.filter(\.isUnused)
        super.openDocument(withContentsOf: url, display: display) { document, wasOpen, error in
            // The empty window from the start isn't needed any more
            if document != nil { for other in unused where other !== document { other.close() } }
            completionHandler(document, wasOpen, error)
        }
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public func applicationWillFinishLaunching(_ notification: Notification) {
        // The first one that is made is the shared one
        _ = DocumentController()
        NSApp.mainMenu = mainMenu()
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
