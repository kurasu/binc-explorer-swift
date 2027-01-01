import AppKit
import Binc
import BincSync
import ExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// One window with a document
@MainActor
public final class WindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    public let store: Store
    let state = WindowState()
    let tree: TreeController
    private(set) lazy var columns = ColumnsController(store)
    private let middle = NSViewController()
    private let area = NSView()
    private let split = NSSplitViewController()
    private var inspectorItem: NSSplitViewItem!
    private let files: NSHostingController<FilesView>
    private let searchItem = NSSearchToolbarItem(itemIdentifier: .init("search"))
    private lazy var views = NSSegmentedControl(
        images: [NSImage(systemSymbolName: "list.bullet.indent", accessibilityDescription: "Tree")!, NSImage(systemSymbolName: "rectangle.split.3x1", accessibilityDescription: "Columns")!],
        trackingMode: .selectOne, target: self, action: #selector(chooseView))

    public init(_ store: Store) {
        self.store = store
        tree = TreeController(store)
        files = NSHostingController(rootView: FilesView(url: nil, recent: [], services: store.services, open: { _ in }))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        window.minSize = NSSize(width: 640, height: 400)
        window.tabbingIdentifier = "document"
        window.delegate = self
        window.toolbarStyle = .unified
        shouldCascadeWindows = true

        let notices = NSHostingView(rootView: NoticesView(store: store, state: state))
        notices.sizingOptions = []
        let height = notices.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        notices.rootView.setHeight = { [weak height] in height?.constant = $0 }
        let stack = NSStackView(views: [notices, area])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        area.setContentHuggingPriority(.defaultLow, for: .vertical)
        for view in [notices, area] { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        middle.view = NSView()
        fill(middle.view, with: stack, isBelowToolbar: true)
        middle.addChild(tree)
        fill(area, with: tree.view)

        files.sizingOptions = []
        let sidebar = NSSplitViewItem(sidebarWithViewController: files)
        sidebar.minimumThickness = 160
        sidebar.isCollapsed = true
        let inspector = NSHostingController(rootView: InspectorView(store: store, state: state))
        inspector.sizingOptions = []
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspector)
        inspectorItem.minimumThickness = 320
        inspectorItem.maximumThickness = 640
        let content = NSSplitViewItem(viewController: middle)
        content.minimumThickness = 260
        split.splitViewItems = [sidebar, content, inspectorItem]
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.center()
        split.splitView.autosaveName = "window"
        window.setFrameAutosaveName("")

        views.selectedSegment = 0
        searchItem.searchField.delegate = self
        searchItem.searchField.sendsSearchStringImmediately = true
        searchItem.searchField.target = self
        searchItem.searchField.action = #selector(search)
        let toolbar = NSToolbar(identifier: "window")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.initialFirstResponder = tree.outline

        store.listeners.append { [weak self] event in self?.follow(event) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func fill(_ outer: NSView, with inner: NSView, isBelowToolbar: Bool = false) {
        inner.translatesAutoresizingMaskIntoConstraints = false
        outer.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: outer.leadingAnchor), inner.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
            inner.topAnchor.constraint(equalTo: isBelowToolbar ? outer.safeAreaLayoutGuide.topAnchor : outer.topAnchor),
            inner.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
        ])
    }

    private var isInColumns: Bool { columns.isViewLoaded && columns.view.superview != nil }

    private func follow(_ event: Store.Event) {
        switch event {
        case .document, .found:
            if isInColumns { columns.refresh() } else { tree.refresh() }
        case .selection:
            if isInColumns { columns.showSelection() } else { tree.showSelection() }
        case .people: if !isInColumns { tree.refresh() }
        case .status, .moved, .replaced: break
        // Undo in the field would take back what others did. That of the document takes back what was typed.
        case .merged: DispatchQueue.main.async { [weak self] in self?.typing?.removeAllActions() }
        }
        window?.toolbar?.validateVisibleItems()
    }

    /// Shows the files around the document
    func showFiles(of url: URL?, _ address: ServerAddress? = nil, open: @escaping (URL) -> Void) {
        files.rootView = FilesView(
            url: url, address: address, recent: NSDocumentController.shared.recentDocumentURLs, services: store.services, window: { [weak self] in self?.window },
            open: open)
    }

    public override func windowTitle(forDocumentDisplayName name: String) -> String { (document as? ExplorerDocument)?.title ?? name }

    func showSidebar() { split.splitViewItems[0].animator().isCollapsed = false }

    public func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
        if let server = store.server { state.encode(server.address.description as NSString, forKey: ServerWindows.key) }
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        store.reloadSources()
        if !split.splitViewItems[0].isCollapsed { store.services.lookAgain() }
    }

    /// Fields in the inspector and in sheets have their own undo while somebody types
    private var typing: UndoManager? { ((window?.attachedSheet ?? window)?.firstResponder as? NSTextView)?.undoManager }

    // MARK: Commands

    @objc func undoEdit(_ sender: Any?) { if let typing, typing.canUndo { typing.undo() } else { store.undo() } }
    @objc func redoEdit(_ sender: Any?) { if let typing, typing.canRedo { typing.redo() } else { store.redo() } }
    @objc func addNodeAfter(_ sender: Any?) { startNaming(store.addNode(inside: false)) }
    @objc func addNodeInside(_ sender: Any?) { startNaming(store.addNode(inside: true)) }

    @objc func addTypedNode(_ sender: Any?) {
        guard let type = (sender as? NSMenuItem)?.representedObject as? String else { return }
        startNaming(store.addNode(inside: true, type: type))
    }

    /// A new node needs a name
    private func startNaming(_ node: Node?) { if node != nil { renameNode(nil) } }

    @objc func renameNode(_ sender: Any?) {
        if isInColumns { state.tab = .node } else { tree.rename() }
    }

    @objc func removeNodes(_ sender: Any?) { store.removeNodes(store.selectedNodes) }
    @objc func moveNode(_ sender: Any?) { store.move([Step.up, .down, .into, .out][(sender as? NSMenuItem)?.tag ?? 0]) }

    @objc func writeComment(_ sender: Any?) {
        state.tab = .comments
        inspectorItem.isCollapsed = false
    }

    @objc func showTab(_ sender: Any?) {
        state.tab = Tab(rawValue: (sender as? NSMenuItem)?.tag ?? 0)!
        inspectorItem.isCollapsed = false
    }

    @objc func addSnapshot(_ sender: Any?) {
        store.finishEditing()
        state.isNaming = true
    }

    @objc func removeHistory(_ sender: Any?) {
        store.finishEditing()
        state.isRemovingHistory = true
    }

    @objc func showNow(_ sender: Any?) { store.show(nil) }
    @objc func expandAll(_ sender: Any?) { tree.expandAll(true) }
    @objc func collapseAll(_ sender: Any?) { tree.expandAll(false) }

    @objc func find(_ sender: Any?) { searchItem.beginSearchInteraction() }
    @objc func findNext(_ sender: Any?) { store.findNext((sender as? NSMenuItem)?.tag ?? 1) }
    @objc private func search(_ sender: NSSearchField) { store.search(for: sender.stringValue) }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline) else { return false }
        store.findNext(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
        return true
    }

    @objc func showAs(_ sender: Any?) { show(columns: (sender as? NSMenuItem)?.tag == 1) }
    @objc private func chooseView(_ sender: Any?) { show(columns: views.selectedSegment == 1) }

    func show(columns wantsColumns: Bool) {
        views.selectedSegment = wantsColumns ? 1 : 0
        if wantsColumns == isInColumns { return }
        store.finishEditing()
        let (old, new): (NSViewController, NSViewController) = wantsColumns ? (tree, columns) : (columns, tree)
        old.view.removeFromSuperview()
        if new.parent == nil { middle.addChild(new) }
        fill(area, with: new.view)
        if wantsColumns { columns.refresh() } else { tree.refresh() }
        window?.makeFirstResponder(wantsColumns ? columns.browser : tree.outline)
    }

    @objc func importXML(_ sender: Any?) {
        store.finishEditing()
        guard let url = chooseFile(message: "The elements of the XML file become nodes in “\(store.selected.title)”.") else { return }
        let target = store.selected
        if let new = store.edit({ try target.addXML(Data(contentsOf: url)) }) { store.select(new ?? target) }
    }

    /// Others need an id of the document to refer to it
    @objc func allowReferences(_ sender: Any?) { store.edit { try store.document.assignID() } }

    // MARK: Servers

    private func open(_ address: ServerAddress) { store.openDocument(URL(string: address.description)!, 0) }

    /// Also without a document
    @objc func openAddress(_ sender: Any?) {
        Task {
            guard let address = await store.services.askForAddress("Open a server, or a document on one", "Open", window) else { return }
            if address.isDocument { return open(address) }
            store.services.add(place: address)
            showSidebar()
        }
    }

    @objc func newOnServer(_ sender: Any?) {
        Task {
            let folder = store.server?.address.withoutTrash.folder
            if let new = await store.services.put(BincDocument(), in: folder, name: "New.binc", isNew: true, window) { open(new) }
        }
    }

    @objc func putOnServer(_ sender: Any?) {
        store.finishEditing()
        Task {
            guard let copy = store.edit({ try store.server?.makeCopy() ?? store.document }) else { return }
            let name = store.server.map { title(of: $0.address) + " copy" } ?? store.document.url?.deletingPathExtension().lastPathComponent ?? store.document.root.title
            let folder = store.server?.address.withoutTrash.folder
            if let new = await store.services.put(copy, in: folder, name: name + ".binc", isNew: false, window) { open(new) }
        }
    }

    @objc func moveOnServer(_ sender: Any?) {
        store.finishEditing()
        guard let server = store.server else { return }
        Task { await store.services.move(.init(server), window) }
    }

    @objc func deleteOnServer(_ sender: Any?) {
        store.finishEditing()
        guard let server = store.server else { return }
        Task { await store.services.delete(.init(server), window) }
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(moveOnServer):
            item.title = store.server.map { $0.isInTrash || $0.isGone } == true ? "Put Back…" : "Rename or Move on Server…"
            return store.server?.isReceived == true
        case #selector(deleteOnServer):
            item.title = store.server?.isInTrash == true ? "Remove for Good…" : "Put into the Trash…"
            return store.server?.isReceived == true && store.server?.isGone == false
        case #selector(undoEdit): return typing?.canUndo == true || store.canUndo
        case #selector(redoEdit): return typing?.canRedo == true || store.canRedo
        case #selector(addNodeAfter), #selector(addNodeInside), #selector(addTypedNode), #selector(importXML), #selector(writeComment): return store.isEditable
        case #selector(renameNode): return store.isEditable
        case #selector(removeNodes): return store.isEditable && store.selection != [0]
        case #selector(moveNode): return store.isEditable && store.selected.position(after: [Step.up, .down, .into, .out][item.tag]) != nil
        case #selector(allowReferences):
            item.state = store.document.id == nil ? .off : .on
            return store.isEditable && store.document.id == nil
        case #selector(addSnapshot): return store.isEditable
        case #selector(removeHistory): return store.canRemoveHistory
        case #selector(showNow): return store.past != nil
        case #selector(findNext): return !(store.found ?? []).isEmpty
        case #selector(showAs): item.state = (item.tag == 1) == isInColumns ? .on : .off
        case #selector(expandAll), #selector(collapseAll): return !isInColumns
        case #selector(showTab): item.state = state.tab.rawValue == item.tag && !inspectorItem.isCollapsed ? .on : .off
        default: break
        }
        return true
    }

    // MARK: The toolbar

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .init("add"), .init("view"), .flexibleSpace, .init("people"), .init("search"), .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        switch identifier.rawValue {
        case "search": return searchItem
        case "people":
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "People"
            let view = NSHostingView(rootView: PeopleView(store: store))
            view.sizingOptions = [.intrinsicContentSize]
            item.view = view
            item.isBordered = false
            return item
        case "add":
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Add"
            item.toolTip = "Add a node after the selected one"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add")
            item.target = self
            item.action = #selector(addNodeAfter)
            let menu = NSMenu()
            menu.items = [NodeMenu.item("Node After", #selector(addNodeAfter)), NodeMenu.item("Node Inside", #selector(addNodeInside)), .separator()] + NodeMenu.types()
            item.menu = menu
            return item
        case "view":
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "View"
            item.toolTip = "As tree or as columns"
            item.view = views
            return item
        default: return nil
        }
    }
}
