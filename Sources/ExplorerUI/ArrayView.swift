import AppKit
import Binc
import ExplorerCore
import SwiftUI

/// What the table and the controls around it both know
@MainActor @Observable
final class ArrayState {
    struct Cell: Equatable { var row, column: Int }

    /// The place in the dimensions before the last two
    var layer: [Int] = []
    var selected: Cell?
    var error: String?
}

/// An array as a table that can be scrolled and edited
struct ArrayView: View {
    let store: Store
    let node: Node
    /// `nil` if the attribute has no name, so that it can't be changed
    let name: String?
    let array: NDArray
    var digits = 0
    var isLarge = false
    @State private var state = ArrayState()
    @State private var isOpen = false

    var body: some View {
        let table = ArrayTable(array, layer: state.layer, digits: digits)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(table.layer.enumerated()), id: \.offset) { axis, index in
                let size = array.shape[axis]
                if size > 0 {
                    let place = Binding(get: { index }, set: { new in
                        store.finishEditing()
                        var layer = table.layer
                        layer[axis] = max(0, min(new, size - 1))
                        state.layer = layer
                    })
                    let label = Text("Dimension \(axis + 1), 0 to \(String(size - 1))").foregroundStyle(.secondary)
                    let field = HStack(spacing: 4) {
                        TextField("", value: place, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90).labelsHidden()
                        Stepper("", value: place, in: 0...size - 1).labelsHidden()
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { label; field }
                        VStack(alignment: .leading, spacing: 3) { label; field }
                    }.font(.callout)
                }
            }
            if table.rows == 0 || table.columns == 0 { Note("It is empty.") } else {
                let height = ArrayGrid.height(of: table)
                Grid(store: store, table: table, state: state, set: editing)
                    .frame(height: isLarge ? nil : min(height, 220)).frame(maxHeight: isLarge ? .infinity : nil)
                    .clipShape(.rect(cornerRadius: 4)).overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary) }
            }
            if let error = state.error { Note(error, isWarning: true) } else if let cell = state.selected, let element = table.element(cell.row, cell.column) {
                let text = table.text(element)
                Note(table.isList ? "\(cell.row): \(text)" : "Row \(cell.row), column \(cell.column): \(text)")
            }
            HStack {
                if let name, store.isEditable { ChangeMenu(store: store, node: node, name: name, table: table, state: state) }
                if !isLarge { Button("Larger…") { store.finishEditing(); isOpen = true } }
            }.controlSize(.small)
        }
        .sheet(isPresented: $isOpen) { ArraySheet(store: store, node: node, name: name, array: array, digits: digits) { isOpen = false } }
    }

    private var editing: ((ArrayTable, ArrayState.Cell, String) throws -> Void)? {
        guard let name, store.isEditable else { return nil }
        return { table, cell, text in try store.tryEdit { try table.set(cell.row, cell.column, to: text, in: node, name) } }
    }

    private struct Grid: NSViewRepresentable {
        let store: Store
        let table: ArrayTable
        let state: ArrayState
        let set: ((ArrayTable, ArrayState.Cell, String) throws -> Void)?

        func makeNSView(context: Context) -> ArrayGrid { ArrayGrid(store: store, table: table, state: state) }
        func updateNSView(_ view: ArrayGrid, context: Context) { view.show(table, set: set) }
    }
}

/// The table in a sheet of its own, also for pictures
struct ArraySheet: View {
    let store: Store
    let node: Node
    let name: String?
    let array: NDArray
    var digits = 0
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(name ?? "Array"), \(array.description)").font(.headline)
            ArrayView(store: store, node: node, name: name, array: array, digits: digits, isLarge: true).frame(maxHeight: .infinity, alignment: .top)
            HStack {
                Spacer()
                // Return and Escape are for the cells
                Button("Done") { store.finishEditing(); close() }
            }
        }.padding().frame(minWidth: 480, idealWidth: 780, minHeight: 360, idealHeight: 560).onExitCommand(perform: close)
    }
}

/// Insert and remove rows and columns
private struct ChangeMenu: View {
    let store: Store
    let node: Node
    let name: String
    let table: ArrayTable
    let state: ArrayState

    var body: some View {
        let cell = state.selected
        Menu("Change") {
            if table.rows == 0 || cell == nil { Button("Add Row at the End") { insert(at: table.rows, isRow: true) }.disabled(hasNoPlace) }
            if let cell {
                Button("Insert Row Above") { insert(at: cell.row, isRow: true) }
                Button("Insert Row Below") { insert(at: cell.row + 1, isRow: true) }
                Button("Remove Row") { remove(at: cell.row, isRow: true) }
            }
            if !table.isList {
                Divider()
                if table.columns == 0 || cell == nil { Button("Add Column at the End") { insert(at: table.columns, isRow: false) }.disabled(hasNoPlace) }
                if let cell {
                    Button("Insert Column Before") { insert(at: cell.column, isRow: false) }
                    Button("Insert Column After") { insert(at: cell.column + 1, isRow: false) }
                    Button("Remove Column") { remove(at: cell.column, isRow: false) }
                }
            }
        }.fixedSize().disabled(!table.canMove)
            .help(table.canMove ? "Insert or remove rows and columns" : "Arrays with more than \(ArrayTable.mostToMove / 1_000_000) million elements are too large to insert something")
    }

    private var hasNoPlace: Bool { table.array.shape.dropLast(2).contains(0) }

    private func insert(at index: Int, isRow: Bool) {
        store.finishEditing()
        state.error = nil
        let isDone: Void? = store.edit { try table.insert(at: index, isRow: isRow, in: node, name) }
        guard isDone != nil else { return }
        var cell = state.selected ?? .init(row: 0, column: 0)
        if isRow { cell.row = index } else { cell.column = index }
        state.selected = cell
    }

    private func remove(at index: Int, isRow: Bool) {
        store.finishEditing()
        state.error = nil
        store.edit { try table.remove(at: index, isRow: isRow, in: node, name) }
    }
}

/// Draws the elements that are visible, and reads only those. An array can have more rows than a scroll view has points, so this one
/// scrolls by itself, by whole rows and columns.
final class ArrayGrid: NSView, NSTextFieldDelegate {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let line: CGFloat = 18
    private static let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
    private static let bar = NSScroller.scrollerWidth(for: .small, scrollerStyle: .legacy)

    private let store: Store
    private let state: ArrayState
    private(set) var table: ArrayTable
    private var set: ((ArrayTable, ArrayState.Cell, String) throws -> Void)?
    private let vertical = NSScroller(frame: NSRect(x: 0, y: 0, width: bar, height: 100))
    private let horizontal = NSScroller(frame: NSRect(x: 0, y: 0, width: 100, height: bar))
    /// The first row and column that are visible
    private(set) var top = 0, left = 0
    /// How many characters the longest element had that was visible until now. Columns only get wider, so that they don't jump back and forth.
    private var longest = 3
    /// What was scrolled of the next row or column
    private var rest = CGSize.zero
    /// The field over a cell
    private var editor: (field: NSTextField, cell: ArrayState.Cell, base: String)?
    private let id = UUID()

    init(store: Store, table: ArrayTable, state: ArrayState) {
        (self.store, self.table, self.state) = (store, table, state)
        super.init(frame: .zero)
        for scroller in [vertical, horizontal] {
            scroller.scrollerStyle = .legacy
            scroller.controlSize = .small
            scroller.target = self
            scroller.action = #selector(useScroller)
            addSubview(scroller)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    static func height(of table: ArrayTable) -> CGFloat { CGFloat(min(table.rows, 1000) + (table.isList ? 0 : 1)) * line + bar + 2 }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    /// The array as it is now
    func show(_ new: ArrayTable, set: ((ArrayTable, ArrayState.Cell, String) throws -> Void)?) {
        let isOther = new.array.shape != table.array.shape || new.layer != table.layer
        table = new
        self.set = set
        if let editor {
            if isOther || set == nil {
                cancel()
                state.error = "The array has another size now, so what was typed wasn’t set."
            } else if text(of: editor.cell) != editor.base {
                state.error = "Somebody else has changed this to \(text(of: editor.cell)). Return replaces it, and Escape keeps it."
            }
        }
        if let cell = state.selected, cell.row >= table.rows || cell.column >= table.columns {
            state.selected = table.rows == 0 || table.columns == 0 ? nil : .init(row: min(cell.row, table.rows - 1), column: min(cell.column, table.columns - 1))
        }
        scroll(to: top, left)
    }

    private func text(of cell: ArrayState.Cell) -> String { table.element(cell.row, cell.column).map(table.text) ?? "" }

    // MARK: Places

    private var head: CGFloat { table.isList ? 0 : Self.line }
    private var side: CGFloat { CGFloat(max(2, String(max(0, table.rows - 1)).count)) * Self.digit + 12 }
    /// Never wider than the view, so that the right end of a number is visible
    private var cellWidth: CGFloat {
        let wanted = CGFloat(max(longest, String(max(0, table.columns - 1)).count)) * Self.digit + 12
        return min(wanted, max(30, bounds.width - side - (vertical.isHidden ? 0 : Self.bar)))
    }
    /// How many rows and columns are visible as a whole
    private var page: (rows: Int, columns: Int) {
        (max(1, Int((bounds.height - head - (horizontal.isHidden ? 0 : Self.bar)) / Self.line)), max(1, Int((bounds.width - side - (vertical.isHidden ? 0 : Self.bar)) / cellWidth)))
    }

    private func frame(of cell: ArrayState.Cell) -> NSRect {
        NSRect(x: side + CGFloat(cell.column - left) * cellWidth, y: head + CGFloat(cell.row - top) * Self.line, width: cellWidth, height: Self.line)
    }

    private func cell(at point: NSPoint) -> ArrayState.Cell? {
        guard point.x >= side, point.y >= head else { return nil }
        let cell = ArrayState.Cell(row: top + Int((point.y - head) / Self.line), column: left + Int((point.x - side) / cellWidth))
        return cell.row < table.rows && cell.column < table.columns ? cell : nil
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scroll(to: top, left)
    }

    private func scroll(to row: Int, _ column: Int) {
        place(row, column)
        if let wanted = visibleElements.joined().map({ table.short($0).count }).max(), wanted > longest {
            longest = wanted
            place(row, column)
        }
        placeField()
        needsDisplay = true
    }

    /// The last ones may be cut
    private var visible: (rows: Range<Int>, columns: Range<Int>) {
        let page = page
        return (top..<max(top, min(table.rows, top + page.rows + 1)), left..<max(left, min(table.columns, left + page.columns + 1)))
    }
    private var visibleElements: [[Value]] { table.elements(rows: visible.rows, columns: visible.columns) }

    private func place(_ row: Int, _ column: Int) {
        // Each bar needs space, so that the other one may be needed as well
        (vertical.isHidden, horizontal.isHidden) = (true, true)
        for _ in 0..<2 {
            vertical.isHidden = table.rows <= page.rows
            horizontal.isHidden = table.columns <= page.columns
        }
        let page = page
        top = max(0, min(row, table.rows - page.rows))
        left = max(0, min(column, table.columns - page.columns))
        vertical.frame = NSRect(x: bounds.width - Self.bar, y: head, width: Self.bar, height: max(0, bounds.height - head - (horizontal.isHidden ? 0 : Self.bar)))
        horizontal.frame = NSRect(x: side, y: bounds.height - Self.bar, width: max(0, bounds.width - side - (vertical.isHidden ? 0 : Self.bar)), height: Self.bar)
        for (scroller, first, visible, all) in [(vertical, top, page.rows, table.rows), (horizontal, left, page.columns, table.columns)] {
            scroller.isEnabled = all > visible
            scroller.knobProportion = CGFloat(visible) / CGFloat(max(1, all))
            scroller.doubleValue = all > visible ? Double(first) / Double(all - visible) : 0
        }
    }

    private func reveal(_ cell: ArrayState.Cell) {
        // Again, because the columns can get wider by what is visible then
        for _ in 0..<2 { scroll(to: min(cell.row, max(top, cell.row - page.rows + 1)), min(cell.column, max(left, cell.column - page.columns + 1))) }
    }

    @objc private func useScroller(_ scroller: NSScroller) {
        let isVertical = scroller === vertical
        let (first, visible, all) = isVertical ? (top, page.rows, table.rows) : (left, page.columns, table.columns)
        let new: Int
        switch scroller.hitPart {
        case .decrementPage: new = first - visible
        case .incrementPage: new = first + visible
        // The last rows of a very large array need more digits than a fraction has
        case .knob, .knobSlot: new = scroller.doubleValue >= 1 ? all : Int((scroller.doubleValue * Double(all - visible)).rounded())
        default: return
        }
        scroll(to: isVertical ? new : top, isVertical ? left : new)
    }

    override func scrollWheel(with event: NSEvent) {
        var delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
        if !event.hasPreciseScrollingDeltas { delta = CGSize(width: delta.width * cellWidth, height: delta.height * Self.line) }
        let page = page
        let isVertical = abs(delta.height) >= abs(delta.width)
        // At its end, the inspector around it scrolls
        let canMove = isVertical ? (delta.height > 0 ? top > 0 : top < table.rows - page.rows) : (delta.width > 0 ? left > 0 : left < table.columns - page.columns)
        guard canMove else {
            rest = .zero
            return super.scrollWheel(with: event)
        }
        rest = CGSize(width: isVertical ? 0 : rest.width + delta.width, height: isVertical ? rest.height + delta.height : 0)
        let (rows, columns) = (Int(rest.height / Self.line), Int(rest.width / cellWidth))
        rest.height -= CGFloat(rows) * Self.line
        rest.width -= CGFloat(columns) * cellWidth
        if rows != 0 || columns != 0 { scroll(to: top - rows, left - columns) }
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        let (rows, columns) = visible
        if rows.isEmpty || columns.isEmpty { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byTruncatingMiddle
        func write(_ text: String, _ frame: NSRect, _ color: NSColor) {
            (text as NSString).draw(in: frame.insetBy(dx: 6, dy: 2), withAttributes: [.font: Self.font, .foregroundColor: color, .paragraphStyle: style])
        }
        for (row, elements) in zip(rows, visibleElements) {
            for (column, element) in zip(columns, elements) {
                let cell = ArrayState.Cell(row: row, column: column)
                let frame = frame(of: cell)
                let isSelected = cell == state.selected
                let hasKeys = isSelected && window?.firstResponder === self
                if isSelected {
                    (hasKeys ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor).setFill()
                    frame.fill()
                }
                if cell != editor?.cell { write(table.short(element), frame, hasKeys ? .alternateSelectedControlTextColor : .labelColor) }
            }
        }
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: side, height: bounds.height).fill()
        NSRect(x: 0, y: 0, width: bounds.width, height: head).fill()
        for row in rows { write(String(row), NSRect(x: 0, y: frame(of: .init(row: row, column: left)).minY, width: side, height: Self.line), .secondaryLabelColor) }
        if !table.isList {
            for column in columns { write(String(column), NSRect(x: frame(of: .init(row: top, column: column)).minX, y: 0, width: cellWidth, height: Self.line), .secondaryLabelColor) }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: side - 1, y: 0, width: 1, height: bounds.height).fill()
        if head > 0 { NSRect(x: 0, y: head - 1, width: bounds.width, height: 1).fill() }
        // No cut row next to the bars
        NSColor.windowBackgroundColor.setFill()
        if !horizontal.isHidden { NSRect(x: 0, y: bounds.height - Self.bar, width: bounds.width, height: Self.bar).fill() }
        if !vertical.isHidden { NSRect(x: bounds.width - Self.bar, y: 0, width: Self.bar, height: bounds.height).fill() }
    }

    // MARK: Selecting

    func select(_ cell: ArrayState.Cell) {
        state.selected = cell
        if editor == nil { state.error = nil }
        reveal(cell)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    override func mouseDown(with event: NSEvent) {
        // This finishes what is in the field
        window?.makeFirstResponder(self)
        guard editor == nil, let cell = cell(at: convert(event.locationInWindow, from: nil)) else { return }
        select(cell)
        if event.clickCount == 2 { edit() }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        let cell = state.selected ?? .init(row: top, column: left)
        switch event.specialKey {
        case .upArrow: move(-1, 0)
        case .downArrow: move(1, 0)
        case .leftArrow: move(0, -1)
        case .rightArrow: move(0, 1)
        case .pageUp: move(-page.rows, 0)
        case .pageDown: move(page.rows, 0)
        case .home: select(.init(row: 0, column: cell.column))
        case .end: select(.init(row: table.rows - 1, column: cell.column))
        case .carriageReturn, .enter: edit()
        default:
            let typed = event.characters ?? ""
            if typed == " ", table.array.elementType == .bool, let set {
                attempt { try set(table, cell, text(of: cell) == "true" ? "false" : "true") }
            } else if let first = typed.unicodeScalars.first, event.specialKey == nil, CharacterSet.alphanumerics.union(.init(charactersIn: "-.")).contains(first) {
                edit(with: typed)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private func move(_ rows: Int, _ columns: Int) {
        guard table.rows > 0, table.columns > 0 else { return }
        guard let cell = state.selected else { return select(.init(row: top, column: left)) }
        select(.init(row: max(0, min(cell.row + rows, table.rows - 1)), column: max(0, min(cell.column + columns, table.columns - 1))))
    }

    @objc func copy(_ sender: Any?) {
        guard let cell = state.selected else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(of: cell), forType: .string)
    }

    // MARK: Editing

    private func attempt(_ body: () throws -> Void) {
        do {
            try body()
            state.error = nil
        } catch { state.error = store.text(of: error) }
    }

    /// Put a field over the selected cell
    func edit(with typed: String? = nil) {
        guard set != nil, let cell = state.selected, editor == nil else { return NSSound.beep() }
        reveal(cell)
        state.error = nil
        let base = text(of: cell)
        let field = NSTextField(string: typed ?? base)
        field.font = Self.font
        field.controlSize = .small
        field.alignment = .right
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        // The usual look lets the number below shine through
        field.isBezeled = false
        field.isBordered = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.delegate = self
        field.setAccessibilityLabel(place(cell))
        editor = (field, cell, base)
        addSubview(field)
        placeField()
        window?.makeFirstResponder(field)
        if typed != nil {
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
            store.isEditing(id) { [weak self] in self?.finish() }
        }
    }

    private func placeField() {
        guard let editor else { return }
        let cell = frame(of: editor.cell)
        // The exact number can be longer than what the table shows
        let width = max(cell.width, CGFloat(min(editor.base.count, 26)) * Self.digit + 16)
        editor.field.frame = NSRect(x: max(0, min(cell.minX, bounds.width - width)), y: cell.minY, width: width, height: cell.height)
        editor.field.isHidden = cell.minY < head || cell.maxY > bounds.height || cell.minX < side || cell.minX > bounds.width
    }

    func controlTextDidChange(_ notification: Notification) { store.isEditing(id) { [weak self] in self?.finish() } }
    func controlTextDidEndEditing(_ notification: Notification) { finish() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(insertNewline): finish(then: (1, 0))
        case #selector(insertTab): finish(then: (0, 1))
        case #selector(insertBacktab): finish(then: (0, -1))
        case #selector(cancelOperation):
            cancel()
            state.error = nil
            window?.makeFirstResponder(self)
        default: return false
        }
        return true
    }

    /// Take the field away, without what is in it
    private func cancel() {
        store.hasFinished(id)
        guard let field = editor?.field else { return }
        let hadKeys = field.currentEditor() != nil
        // First, because removing it ends the editing as well
        editor = nil
        if hadKeys { window?.makeFirstResponder(self) }
        field.removeFromSuperview()
        needsDisplay = true
    }

    /// Put what was typed into the array. If that isn't possible, it stays in the field.
    private func finish(then step: (rows: Int, columns: Int)? = nil) {
        store.hasFinished(id)
        guard let editor else { return }
        let text = editor.field.stringValue
        if text != editor.base, let set {
            do { try set(table, editor.cell, text) } catch {
                state.error = store.text(of: error)
                return
            }
        }
        state.error = nil
        cancel()
        if let step { move(step.rows, step.columns) }
    }

    // MARK: Accessibility

    private func place(_ cell: ArrayState.Cell) -> String { table.isList ? "Row \(cell.row)" : "Row \(cell.row), column \(cell.column)" }

    override func accessibilityLabel() -> String? { "Table with \(table.rows) rows and \(table.columns) columns" }
    override func accessibilityValue() -> Any? { state.selected.map { "\(place($0)): \(text(of: $0))" } }
}
