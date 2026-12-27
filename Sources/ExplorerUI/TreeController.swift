import AppKit
import Binc
import ExplorerCore

/// The tree of a document. Only the rows on the screen have views, so that a large document isn't slower than a small one.
@MainActor
final class TreeController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    let store: Store
    let outline = TreeView()
    private let scroll = NSScrollView()

    /// The outline view needs objects, and they have to stay the same
    private var items: [Int: TreeItem] = [:]
    /// What the outline view knows about each node, to tell it only what has changed
    private var childIDs: [Int: [Int]] = [:]
    private var isUpdating = false

    static let nodeType = NSPasteboard.PasteboardType("binc.explorer.node")

    init(_ store: Store) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        for (name, title, width) in [("name", "Name", 280), ("type", "Type", 110), ("values", "Values", 320)] as [(String, String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(name))
            column.title = title
            column.width = width
            column.minWidth = 60
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.style = .fullWidth
        outline.usesAlternatingRowBackgroundColors = true
        outline.rowHeight = 24
        outline.allowsMultipleSelection = true
        outline.autosaveName = "tree"
        outline.autosaveTableColumns = true
        outline.dataSource = self
        outline.delegate = self
        outline.registerForDraggedTypes([Self.nodeType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.controller = self
        outline.setAccessibilityLabel("Nodes")
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        outline.reloadData()
        outline.expandItem(item(0))
        // A small document is easier to understand at once
        if store.shown.root.subtree.prefix(41).count <= 40 { outline.expandItem(item(0), expandChildren: true) }
        showSelection()
    }

    private func item(_ id: Int) -> TreeItem {
        if let item = items[id] { return item }
        let item = TreeItem(id)
        items[id] = item
        return item
    }

    private func node(_ item: Any?) -> Node? { (item as? TreeItem).flatMap { store.node($0.id) } }
    private func node(at row: Int) -> Node? { row >= 0 ? node(outline.item(atRow: row)) : nil }

    // MARK: Following the store

    /// Show the document as it is now
    func refresh() {
        guard isViewLoaded else { return }
        isUpdating = true
        for (id, old) in childIDs {
            guard let node = store.node(id) else {
                childIDs[id] = nil
                items[id] = nil
                continue
            }
            let new = node.children.map(\.id)
            if new != old {
                childIDs[id] = new
                outline.reloadItem(item(id), reloadChildren: true)
                // What gets into an empty document should be visible
                if id == 0, old.isEmpty { outline.expandItem(item(0)) }
            }
        }
        // Also whether they can be expanded. What isn't visible asks for all of this later.
        let rows = Range(outline.rows(in: outline.visibleRect)) ?? 0..<0
        for item in rows.map(outline.item(atRow:)) { outline.reloadItem(item) }
        isUpdating = false
        showSelection()
    }

    /// Select what is selected in the store, and scroll there if it has changed
    func showSelection() {
        guard isViewLoaded else { return }
        isUpdating = true
        defer { isUpdating = false }
        var rows = IndexSet()
        for node in store.selectedNodes {
            for parent in node.ancestors.reversed() where !outline.isItemExpanded(item(parent.id)) { outline.expandItem(item(parent.id)) }
        }
        for id in store.selection {
            let row = outline.row(forItem: item(id))
            if row >= 0 { rows.insert(row) }
        }
        if rows != outline.selectedRowIndexes {
            outline.selectRowIndexes(rows, byExtendingSelection: false)
            if let row = rows.first { outline.scrollRowToVisible(row) }
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if isUpdating { return }
        let ids = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? TreeItem)?.id }
        store.select(ids)
        // Something is always selected
        if ids.isEmpty { showSelection() }
    }

    // MARK: The rows

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = node(item) else { return item == nil ? 1 : 0 }
        let ids = node.children.map(\.id)
        childIDs[node.id] = ids
        return ids.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let id = (item as? TreeItem)?.id else { return self.item(0) }
        return self.item(childIDs[id]![index])
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { node(item).map { !$0.children.isEmpty } ?? false }

    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let column, let node = node(item) else { return nil }
        let cell = outline.makeView(withIdentifier: column.identifier, owner: nil) as? TreeCell ?? TreeCell(column.identifier, self)
        switch column.identifier.rawValue {
        case "name":
            let (name, color) = symbol(of: node)
            cell.imageView?.image = image(ofSymbol: name)
            cell.imageView?.contentTintColor = color
            let isDone = node.type == Kind.task && TaskStatus.isDone(node.taskStatus)
            let style: [NSAttributedString.Key: Any] = [
                .foregroundColor: node.name.isEmpty || isDone ? NSColor.secondaryLabelColor : .labelColor,
                .strikethroughStyle: isDone ? 1 : 0, .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            ]
            cell.textField?.attributedStringValue = NSAttributedString(string: node.title, attributes: style)
            cell.show(tags: node.tags.sorted(), comments: node.comments.count { !$0.isResolved })
            cell.isFound = store.isFound(node.id)
        case "type": cell.textField?.stringValue = node.typeName
        default: cell.textField?.stringValue = summary(of: node)
        }
        return cell
    }

    /// The first values in one line
    private func summary(of node: Node) -> String {
        node.attributes.prefix(6).map { attribute in
            let text = store.shown.describe(attribute.value, unit: attribute.unit)
            return "\(attribute.name ?? "\(attribute.id)"): \(text.count > 60 ? text.prefix(60) + "…" : text)"
        }.joined(separator: "   ")
    }

    // MARK: Renaming

    func rename() {
        guard store.isEditable, let id = store.selection.first else { return }
        let row = outline.row(forItem: item(id))
        guard row >= 0 else { return }
        outline.scrollRowToVisible(row)
        guard let field = (outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? TreeCell)?.textField else { return }
        // The title can be something else than the name
        field.stringValue = store.node(id)?.name ?? ""
        field.textColor = .labelColor
        field.isEditable = true
        field.tag = id
        view.window?.makeFirstResponder(field)
        let editor = UUID()
        store.isEditing(editor) { [weak self] in self?.view.window?.makeFirstResponder(self?.outline) }
        renaming = editor
    }

    private var renaming: UUID?
    private var isCancelled = false

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation) else { return false }
        isCancelled = true
        view.window?.makeFirstResponder(outline)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let renaming else { return }
        self.renaming = nil
        store.hasFinished(renaming)
        field.isEditable = false
        let name = field.stringValue
        if !isCancelled, let node = store.node(field.tag), node.name != name { store.edit { node.name = name } }
        isCancelled = false
        refresh()
        // Return ends the editing, and the keys belong to the tree again
        if notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue { view.window?.makeFirstResponder(outline) }
    }

    // MARK: Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard store.isEditable, let id = (item as? TreeItem)?.id, id != 0 else { return nil }
        let writer = NSPasteboardItem()
        writer.setString("\(id)", forType: Self.nodeType)
        return writer
    }

    private func dragged(_ info: any NSDraggingInfo) -> [Node] {
        // Nodes of another window are in another document
        guard info.draggingSource as? NSOutlineView === outline else { return [] }
        return (info.draggingPasteboard.pasteboardItems ?? []).compactMap { $0.string(forType: Self.nodeType).flatMap(Int.init).flatMap(store.node) }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard store.isEditable, let target = node(proposedItem) else { return [] }
        return target.canTake(dragged(info)) ? .move : []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let target = node(item) else { return false }
        return drop(dragged(info), on: target, at: index)
    }

    func drop(_ nodes: [Node], on target: Node, at index: Int) -> Bool {
        guard target.canTake(nodes) else { return false }
        return store.edit { try target.take(nodes, before: index == NSOutlineViewDropOnItemIndex ? nil : index) } != nil
    }

    // MARK: The menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // It is about what was clicked, which isn't always selected
        if outline.clickedRow >= 0, !outline.selectedRowIndexes.contains(outline.clickedRow), let node = node(at: outline.clickedRow) { store.select(node) }
        menu.removeAllItems()
        for item in NodeMenu.items(isContext: true) { menu.addItem(item) }
    }

    func expandAll(_ isExpanded: Bool) {
        isUpdating = true
        if isExpanded {
            outline.expandItem(item(0), expandChildren: true)
        } else {
            for child in store.shown.root.children { outline.collapseItem(item(child.id), collapseChildren: true) }
        }
        isUpdating = false
        if !isExpanded, let top = ([store.selected] + store.selected.ancestors).dropLast().last { store.select(top) }
        showSelection()
    }

    /// What is in the first column, for tests
    var titles: [String] {
        (0..<outline.numberOfRows).compactMap { (outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? TreeCell)?.textField?.stringValue }
    }
}

final class TreeItem: NSObject {
    let id: Int
    init(_ id: Int) { self.id = id }
}

/// The keys that only mean something while the tree has them
final class TreeView: NSOutlineView {
    weak var controller: TreeController?

    override func keyDown(with event: NSEvent) {
        guard let controller else { return super.keyDown(with: event) }
        if controller.store.handle(event) { return }
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .shift, .control]) else { return super.keyDown(with: event) }
        if event.specialKey == .carriageReturn || event.specialKey == .enter {
            controller.rename()
        } else if event.charactersIgnoringModifiers == " ", let item = item(atRow: selectedRow) {
            if isItemExpanded(item) { collapseItem(item) } else { expandItem(item) }
        } else {
            super.keyDown(with: event)
        }
    }
}

extension Store {
    /// The keys that mean the same in the tree and in the columns. They aren't in the menu, because text fields need them as well.
    func handle(_ event: NSEvent) -> Bool {
        switch (event.specialKey, event.modifierFlags.intersection([.command, .option, .shift, .control])) {
        case (.delete, []), (.deleteForward, []), (.backspace, []): removeNodes(selectedNodes)
        case (.upArrow, .option): move(.up)
        case (.downArrow, .option): move(.down)
        case (.rightArrow, .option): move(.into)
        case (.leftArrow, .option): move(.out)
        default: return false
        }
        return true
    }
}

final class TreeCell: NSTableCellView {
    private let labels = NSTextField(labelWithString: "")
    var isFound = false { didSet { if isFound != oldValue { needsDisplay = true } } }

    init(_ identifier: NSUserInterfaceItemIdentifier, _ controller: TreeController) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.cell?.truncatesLastVisibleLine = true
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(field)
        textField = field
        field.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        guard identifier.rawValue == "name" else {
            field.textColor = .secondaryLabelColor
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2).isActive = true
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2).isActive = true
            return
        }
        field.delegate = controller
        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
        imageView = icon
        labels.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        labels.textColor = .secondaryLabelColor
        labels.translatesAutoresizingMaskIntoConstraints = false
        labels.setContentHuggingPriority(.required, for: .horizontal)
        labels.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        labels.lineBreakMode = .byTruncatingTail
        addSubview(labels)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.widthAnchor.constraint(equalToConstant: 18),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor), field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            labels.leadingAnchor.constraint(greaterThanOrEqualTo: field.trailingAnchor, constant: 6),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), labels.firstBaselineAnchor.constraint(equalTo: field.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(tags: [String], comments: Int) {
        let text = tags.map { "#\($0)" } + (comments > 0 ? ["💬 \(comments)"] : [])
        labels.stringValue = text.joined(separator: " ")
    }

    override func draw(_ dirtyRect: NSRect) {
        if isFound {
            NSColor.findHighlightColor.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 2), xRadius: 4, yRadius: 4).fill()
        }
        super.draw(dirtyRect)
    }
}
