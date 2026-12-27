import AppKit
import Binc
import ExplorerCore

/// The same nodes in columns, one for each level, as in the Finder
@MainActor
final class ColumnsController: NSViewController, NSBrowserDelegate {
    private let store: Store
    let browser = ColumnsView()
    private let items = TreeItems()
    private var isUpdating = false

    init(_ store: Store) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        browser.delegate = self
        browser.store = store
        browser.columnResizingType = .userColumnResizing
        browser.setDefaultColumnWidth(230)
        browser.minColumnWidth = 120
        browser.hasHorizontalScroller = true
        browser.autohidesScroller = true
        browser.allowsMultipleSelection = true
        browser.allowsEmptySelection = true
        browser.isTitled = false
        browser.setCellClass(ColumnCell.self)
        browser.rowHeight = 24
        browser.target = self
        browser.action = #selector(select)
        browser.setAccessibilityLabel("Nodes in columns")
        let menu = NSMenu()
        for item in NodeMenu.items(isContext: true) { menu.addItem(item) }
        browser.menu = menu
        view = browser
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        browser.loadColumnZero()
        showSelection()
    }

    private func node(_ item: Any?) -> Node? { store.node((item as? TreeItem)?.id ?? 0) }

    func rootItem(for browser: NSBrowser) -> Any? { items.item(0) }

    func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = node(item) else { return 0 }
        let ids = node.children.map(\.id)
        items.childIDs[node.id] = ids
        return ids.count
    }

    func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any { items.item(items.childIDs[(item as? TreeItem)?.id ?? 0]![index]) }

    func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool { node(item)?.children.isEmpty ?? true }

    func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? { node(item)?.title }

    func browser(_ sender: NSBrowser, willDisplayCell cell: Any, atRow row: Int, column: Int) {
        guard let cell = cell as? NSBrowserCell, let node = node(browser.item(atRow: row, inColumn: column)) else { return }
        let (name, color) = symbol(of: node)
        // Cells are copied, and only copy what they know
        cell.image = image(ofSymbol: name)
        cell.representedObject = color
    }

    @objc private func select() {
        if isUpdating { return }
        let ids = browser.selectionIndexPaths.compactMap { (browser.item(at: $0) as? TreeItem)?.id }
        store.select(ids.isEmpty ? [0] : ids)
    }

    func refresh() {
        guard isViewLoaded else { return }
        if store.server != nil { items.follow(store.document) }
        isUpdating = true
        let columns = 0...max(0, browser.lastColumn)
        let isSame = columns.allSatisfy { column in
            guard let id = column == 0 ? 0 : (browser.parentForItems(inColumn: column) as? TreeItem)?.id else { return false }
            return store.node(id).map { $0.children.map(\.id) } == items.childIDs[id]
        }
        if isSame {
            // Others can change something at any time, and the columns shouldn't move then
            for column in columns { browser.reloadData(forRowIndexes: IndexSet(integersIn: 0..<(items.childIDs[column == 0 ? 0 : (browser.parentForItems(inColumn: column) as? TreeItem)?.id ?? 0]?.count ?? 0)), inColumn: column) }
        } else {
            browser.loadColumnZero()
        }
        isUpdating = false
        showSelection()
    }

    func showSelection() {
        guard isViewLoaded else { return }
        isUpdating = true
        defer { isUpdating = false }
        let paths = store.selectedNodes.filter { $0.id != 0 }.map { node in
            IndexPath(indexes: ([node] + node.ancestors).reversed().dropFirst().map(\.index))
        }
        if browser.selectionIndexPaths != paths { browser.selectionIndexPaths = paths }
    }
}

/// With a symbol, and in the middle of its row
private final class ColumnCell: NSBrowserCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let place = NSRect(x: frame.minX + 4, y: frame.minY, width: 20, height: frame.height)
        // Only here is it known if it is dark
        let color = backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : .labelColor
        let tint = backgroundStyle == .emphasized ? color : representedObject as? NSColor ?? color
        if let image {
            let size = image.size
            let tinted = NSImage(size: size, flipped: false) { rect in
                image.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceIn)
                return true
            }
            tinted.draw(
                in: NSRect(x: place.midX - size.width / 2, y: place.midY - size.height / 2, width: size.width, height: size.height), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: stringValue, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: color, .paragraphStyle: style])
        let height = text.size().height
        text.draw(in: NSRect(x: place.maxX + 4, y: frame.midY - height / 2, width: max(0, frame.maxX - place.maxX - 22), height: height))
    }
}

final class ColumnsView: NSBrowser {
    weak var store: Store?

    /// Also what the columns in it don't use
    override func keyDown(with event: NSEvent) {
        if let store, store.handle(event) { return }
        super.keyDown(with: event)
    }
}
