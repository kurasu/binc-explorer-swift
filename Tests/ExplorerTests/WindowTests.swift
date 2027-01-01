import AppKit
import Binc
import ExplorerCore
import SwiftUI
import Testing

@testable import ExplorerUI

/// Real windows that nobody sees. With `EXPLORER_PICTURES=folder`, there are pictures of them to look at.
@MainActor @Suite(.serialized)
struct WindowTests {
    /// The first one that is made is the shared one, as when the program starts
    static let documents = DocumentController()
    init() {
        _ = NSApplication.shared
        _ = Self.documents
    }

    /// A window with a document
    @MainActor
    final class Shown {
        let controller: WindowController
        var store: Store { controller.store }
        var window: NSWindow { controller.window! }
        var tree: TreeController { controller.tree }

        convenience init(_ document: BincDocument, isDark: Bool = false, height: CGFloat = 760) { self.init(Store(document), isDark: isDark, height: height) }

        init(_ store: Store, isDark: Bool = false, height: CGFloat = 760) {
            _ = NSApplication.shared
            UserDefaults.standard.set(false, forKey: "showsAllValues")
            store.author = "Anna Berg"
            store.openURL = { _ in Issue.record("Nothing may open the browser") }
            controller = WindowController(store)
            // Behind the desktop, so that nobody sees it, but it is drawn
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.collectionBehavior = [.stationary, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: 1180, height: height))
            window.orderBack(nil)
        }

        /// Let SwiftUI draw
        func settle(_ milliseconds: Int = 150) async {
            try? await Task.sleep(for: .milliseconds(milliseconds))
            window.layoutIfNeeded()
        }

        func picture(_ name: String) async { await WindowTests.picture(of: window, name) }

        func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView? = nil) -> [Kind] {
            let view = view ?? window.contentView!
            return (view as? Kind).map { [$0] } ?? view.subviews.flatMap { views(kind, in: $0) }
        }

        /// Type into the field that has a text, and press Return
        func type(_ text: String, into old: String, isReturn: Bool = true) async throws {
            let field = try #require(views(NSTextField.self).first { $0.isEditable && $0.stringValue == old }, "There is no field with “\(old)”")
            #expect(window.makeFirstResponder(field))
            await settle()
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            await settle()
            if isReturn { editor.insertNewline(nil) }
            await settle()
        }

        func close() {
            window.close()
            store.document.close()
        }
    }

    static func picture(of window: NSWindow, _ name: String) async {
        guard let folder = ProcessInfo.processInfo.environment["EXPLORER_PICTURES"] else { return }
        try? await Task.sleep(for: .milliseconds(400))
        // What the screen would show, with materials and all. Only one's own windows can be read without permission.
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let create = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), to: Create.self)
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue() else { return }
        try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }

    static func example(_ name: String) throws -> BincDocument {
        try BincDocument(data: Data(contentsOf: repositories.appending(path: "binc-rs/docs/conventions/examples/\(name).binc")))
    }

    static func small() throws -> BincDocument {
        let document = BincDocument()
        try document.transaction("Start", author: "Anna Berg", time: Date(timeIntervalSince1970: 1_800_000_000)) {
            document.root.name = "Garden"
            let trees = try document.root.add("group", name: "Trees")
            let apple = try trees.add("plant", name: "Apple")
            try apple.set("height", to: 4.5, unit: "m")
            apple["text"] = "Red ones"
            apple.tags = ["fruit"]
            _ = try trees.add("plant", name: "Birch")
            let flowers = try document.root.add("group", name: "Flowers")
            _ = try flowers.add("plant", name: "Tulip")
        }
        return document
    }

    @Test func treeFollows() async throws {
        let shown = Shown(try Self.small())
        defer { shown.close() }
        await shown.settle()
        #expect(shown.tree.titles == ["Garden", "Trees", "Apple", "Birch", "Flowers", "Tulip"])
        let store = shown.store
        let flowers = try #require(store.document.nodes(name: "Flowers").first)
        store.select(flowers)
        #expect(shown.tree.outline.selectedRow == 4)
        let new = try #require(store.addNode(inside: true))
        #expect(shown.tree.titles.count == 7 && store.selected == new && shown.tree.outline.selectedRow == 6)

        shown.tree.rename()
        await shown.settle()
        let editor = try #require(shown.window.firstResponder as? NSTextView)
        editor.insertText("Rose", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        #expect(new.name == "Rose" && shown.tree.titles.last == "Rose")
        #expect(shown.window.firstResponder === shown.tree.outline)

        // Escape forgets it, and a click elsewhere doesn't
        shown.tree.rename()
        (shown.window.firstResponder as? NSTextView)?.insertText("Lily", replacementRange: NSRange(location: 0, length: 4))
        (shown.window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation))
        #expect(new.name == "Rose" && shown.tree.titles.last == "Rose")
        shown.tree.rename()
        (shown.window.firstResponder as? NSTextView)?.insertText("Lily", replacementRange: NSRange(location: 0, length: 4))
        store.select(flowers)
        #expect(new.name == "Lily" && shown.tree.titles.last == "Lily")

        store.select(new)
        store.move(.up)
        #expect(shown.tree.titles.suffix(2) == ["Lily", "Tulip"])
        store.move(.out)
        #expect(new.parent?.id == 0 && shown.tree.titles.suffix(3) == ["Flowers", "Tulip", "Lily"])
        #expect(shown.tree.drop([new], on: try #require(store.document.nodes(name: "Trees").first), at: 0))
        #expect(shown.tree.titles == ["Garden", "Trees", "Lily", "Apple", "Birch", "Flowers", "Tulip"])
        #expect(!shown.tree.drop([flowers.parent!], on: flowers, at: 0))
        store.removeNodes([new])
        #expect(store.selected.name == "Apple" && shown.tree.titles.count == 6)
        while store.canUndo { store.undo() }
        #expect(shown.tree.titles.count == 1)
        while store.canRedo { store.redo() }
        #expect(shown.tree.titles == ["Garden", "Trees", "Flowers"])
        shown.tree.expandAll(true)
        #expect(shown.tree.titles.count == 6)
        #expect(store.message == nil)
    }

    @Test func columns() async throws {
        let shown = Shown(try Self.small())
        defer { shown.close() }
        shown.controller.show(columns: true)
        let store = shown.store
        store.select(try #require(store.document.nodes(name: "Birch").first))
        await shown.settle()
        #expect(shown.controller.columns.browser.selectionIndexPaths == [IndexPath(indexes: [0, 1])])
        await shown.picture("columns")
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: shown.window.windowNumber, context: nil,
            characters: "\u{F700}", charactersIgnoringModifiers: "\u{F700}", isARepeat: false, keyCode: 126))
        shown.controller.columns.browser.keyDown(with: key)
        #expect(shown.controller.columns.browser.selectionIndexPaths == [IndexPath(indexes: [0, 0])] && store.selected.name == "Birch")
        store.undo()
        try store.document.nodes(name: "Apple").first!.remove()
        #expect(shown.controller.columns.browser.selectionIndexPaths == [IndexPath(indexes: [0, 0])])
        shown.controller.show(columns: false)
        #expect(shown.tree.titles.count == 5 && shown.tree.outline.selectedRow == 2)
    }

    @Test func fields() async throws {
        let shown = Shown(try Self.small())
        defer { shown.close() }
        let store = shown.store
        let apple = try #require(store.document.nodes(name: "Apple").first)
        store.select(apple)
        await shown.settle()
        await shown.picture("values")
        try await shown.type("Pear", into: "Apple")
        #expect(apple.name == "Pear")
        try await shown.type("5.25", into: "4.5")
        #expect(apple["height"] == Value.double(5.25) && apple.unit(of: "height") == "m")
        try await shown.type("cm", into: "m")
        #expect(apple["height"] == Value.double(5.25) && apple.unit(of: "height") == "cm")
        // An exact number keeps its point
        try apple.set("price", to: Decimal(string: "19.99")!, unit: "EUR")
        await shown.settle()
        try await shown.type("20", into: "19.99")
        #expect(apple["price"] == Value.int64(2000) && apple.unit(of: "price") == "EUR" && apple.digits(of: "price") == 2)
        let exact = store.document.hash
        try await shown.type("19.999", into: "20.00")
        #expect(store.document.hash == exact)
        await shown.picture("exact number")
        try await shown.type("20.50", into: "19.999")
        #expect(apple["price"] as Decimal? == Decimal(string: "20.5"))
        // What isn't possible stays in the field, and changes nothing
        let hash = store.document.hash
        try await shown.type("high", into: "5.25")
        #expect(store.document.hash == hash)
        await shown.picture("wrong value")
        // Saving takes over what is still in a field
        try await shown.type("Plum", into: "Pear", isReturn: false)
        #expect(apple.name == "Pear")
        store.finishEditing()
        #expect(apple.name == "Plum")
        store.undo()
        await shown.settle()
        #expect(apple.name == "Pear")
    }

    @Test(arguments: [false, true]) func forms(isDark: Bool) async throws {
        let suffix = isDark ? " dark" : ""
        for (file, types) in [
            ("tasks", [Kind.task]), ("people", [Kind.person]), ("repeating", [Kind.event, Kind.eventChange]), ("events", [Kind.event]), ("bookmarks", [Kind.bookmark, Kind.folder]),
        ] {
            let shown = Shown(try Self.example(file), isDark: isDark, height: 1000)
            for type in types {
                // The one with the most in it
                let node = try #require(shown.store.document.nodes(type: type).max { $0.attributes.count + $0.children.count < $1.attributes.count + $1.children.count })
                shown.store.select(node)
                await shown.settle()
                await shown.picture("\(file) \(type)\(suffix)")
            }
            shown.close()
        }
    }

    /// The dialog for rules, and an event of which a part was changed
    @Test func rules() async throws {
        let shown = Shown(try Self.example("repeating"), height: 1000)
        defer { shown.close() }
        let store = shown.store
        func rule(_ name: String, _ picture: String) async throws {
            let node = try #require(store.document.nodes(name: name).first)
            let host = NSHostingView(rootView: RuleEditor(store: store, node: node, start: try #require(node.time("start", .planned)), rule: node["repeat", default: ""]) {})
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.level = shown.window.level
            window.ignoresMouseEvents = true
            window.orderBack(nil)
            await shown.settle()
            await Self.picture(of: window, picture)
            // As if somebody presses Return
            let button = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            #expect(window.performKeyEquivalent(with: button))
            window.close()
        }
        let run = try #require(store.document.nodes(name: "Morning run").first)
        store.edit { run["repeat"] = "FREQ=MONTHLY;BYMONTHDAY=1,15,-1;COUNT=9" }
        try await rule("Morning run", "rule numbers")
        #expect(run["repeat"] == "FREQ=MONTHLY;BYMONTHDAY=15,-1,1;COUNT=9" || run["repeat"] == "FREQ=MONTHLY;BYMONTHDAY=1,15,-1;COUNT=9")
        // The start moves to the first of the days
        #expect(run["start", default: Time.day(2000, 1, 1)].description == "2026-01-15T07:00:00")
        try await rule("Team lunch", "rule position")
        try await rule("Night walk", "rule unknown")
        #expect(store.document.nodes(name: "Night walk").first!["repeat"] == "FREQ=MONTHLY;BYDAY=-1FR")
        let lunch = try #require(store.document.nodes(name: "Team lunch").first)
        store.select(lunch)
        await shown.settle()
        await shown.picture("event rule")

        // What the pencil next to a time does
        let time = Array(try #require(Event(lunch)).times().prefix(4))[3]
        store.split(try #require(Event(lunch)), at: time)
        await shown.settle()
        let (old, new) = (try #require(Event(lunch)), store.selected)
        #expect(new != lunch && new.name == "Team lunch" && new.index == lunch.index + 1 && new["start"] == time.of && Array(old.times()).count == 3)
        await shown.picture("event split")
        #expect(store.message == nil)
    }

    /// Arrays as tables, which are scrolled and edited with keys
    @Test func tables() async throws {
        let document = try Self.small()
        let node = document.root.children[0].children[0]
        node["counts"] = try NDArray((0..<200).map { row in (0..<30).map { row * 100 + $0 } }, of: .int32)
        node["huge"] = NDArray(.double, shape: [3, 1 << 40, 1 << 16])
        node["list"] = try NDArray([true, false, true], of: .bool)
        node["photo"] = try NDArray([[[255, 0, 0], [0, 255, 0]], [[0, 0, 255], [9, 9, 9]]], of: .uint8)
        let shown = Shown(document, height: 1100)
        defer { shown.close() }
        let store = shown.store
        store.select(node)
        await shown.settle(300)
        func grid(_ type: NDArray.ElementType, in window: NSWindow? = nil) throws -> ArrayGrid {
            try #require(shown.views(ArrayGrid.self, in: window?.contentView).first { $0.table.array.elementType == type }, "There is no table for \(type)")
        }
        func press(_ character: String, _ key: NSEvent.SpecialKey?, _ grid: ArrayGrid) async throws {
            let text = key.map { String($0.unicodeScalar) } ?? character
            grid.keyDown(with: try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: grid.window!.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: 0)))
            await shown.settle(40)
        }
        func editor(_ grid: ArrayGrid) throws -> NSTextView { try #require(grid.window?.firstResponder as? NSTextView, "There is no field") }
        func element(_ name: String, _ index: Int...) throws -> String {
            let table = ArrayTable(try #require(node[name]), layer: Array(index.dropLast(2)))
            return try #require(table.element(index[index.count - 2], index[index.count - 1])).description
        }

        // Type a number, and go on below
        var counts = try grid(.int32)
        shown.window.makeFirstResponder(counts)
        counts.select(.init(row: 1, column: 2))
        try await press("7", nil, counts)
        try editor(counts).insertText("5", replacementRange: NSRange(location: 1, length: 0))
        try editor(counts).doCommand(by: #selector(NSResponder.insertNewline))
        await shown.settle()
        #expect(try element("counts", 1, 2) == "75" && shown.window.firstResponder === counts && counts.accessibilityValue() as? String == "Row 2, column 2: 202")
        store.undo()
        await shown.settle()
        #expect(try element("counts", 1, 2) == "102")

        // What isn't possible stays in the field, and Escape takes it away
        try await press("x", nil, counts)
        try editor(counts).doCommand(by: #selector(NSResponder.insertNewline))
        await shown.settle()
        #expect(try editor(counts).string == "x" && element("counts", 2, 2) == "202")
        await shown.picture("table error")
        try editor(counts).doCommand(by: #selector(NSResponder.cancelOperation))
        await shown.settle()
        #expect(shown.window.firstResponder === counts)

        // Whatever needs the document takes over what was typed
        try await press("8", nil, counts)
        store.finishEditing()
        #expect(try element("counts", 2, 2) == "8")
        // If the size changes in the meantime, it could be another cell
        await shown.settle()
        try await press("9", nil, counts)
        store.edit { try node.array("counts").remove(0..<1) }
        await shown.settle()
        #expect(try element("counts", 2, 2) == "302" && element("counts", 1, 2) == "8" && shown.window.firstResponder === counts)
        store.undo()
        await shown.settle()

        try await press("", .end, counts)
        try await press("", .rightArrow, counts)
        #expect(counts.accessibilityValue() as? String == "Row 199, column 3: 19903" && counts.top > 180)
        try await press("", .pageUp, counts)
        #expect(counts.top < 199)

        // With the wheel, until the end
        func scroll(_ grid: ArrayGrid, x: Int32 = 0, y: Int32) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
            grid.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        counts.select(.init(row: 0, column: 0))
        for _ in 0..<4 { try scroll(counts, y: -9) }
        #expect(counts.top == 2 && counts.left == 0)
        try scroll(counts, x: -500, y: 0)
        #expect(counts.top == 2 && counts.left > 3)
        try scroll(counts, y: 5000)
        #expect(counts.top == 0)

        // More rows than a window could ever have points
        let huge = try grid(.double)
        shown.window.makeFirstResponder(huge)
        huge.select(.init(row: (1 << 40) - 1, column: (1 << 16) - 1))
        try await press("", .carriageReturn, huge)
        try editor(huge).selectAll(nil)
        try editor(huge).insertText("0.1", replacementRange: try editor(huge).selectedRange())
        try editor(huge).doCommand(by: #selector(NSResponder.insertTab))
        await shown.settle()
        #expect(try element("huge", 0, (1 << 40) - 1, (1 << 16) - 1) == "0.1" && element("huge", 1, (1 << 40) - 1, (1 << 16) - 1) == "0.0")
        let list = try grid(.bool)
        shown.window.makeFirstResponder(list)
        list.select(.init(row: 1, column: 0))
        try await press(" ", nil, list)
        #expect(ArrayTable(try #require(node["list"])).element(1, 0) == .bool(true))
        await shown.picture("tables")

        // An earlier state can be read only
        store.show(try #require(store.history.last))
        await shown.settle(300)
        #expect(store.message == nil)
        store.show(nil)
        await shown.settle(300)
        counts = try grid(.int32)
        #expect(counts.table.rows == 200)

        // In a window of its own
        let host = NSHostingView(rootView: ArraySheet(store: store, node: node, name: "counts", array: try #require(node["counts"])) {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.level = shown.window.level
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        await shown.settle(300)
        try grid(.int32, in: window).select(.init(row: 100, column: 20))
        await Self.picture(of: window, "table large")
        window.close()
    }

    @Test func everyExample() async throws {
        // Forms have to show anything, also what isn't as the conventions say
        let folder = repositories.appending(path: "binc-rs/docs/conventions/examples")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "binc" {
            let shown = Shown(try BincDocument(data: Data(contentsOf: file)))
            for node in shown.store.document.root.subtree {
                shown.store.select(node)
                await shown.settle(5)
            }
            #expect(shown.store.message == nil)
            shown.close()
        }
    }

    @Test func searchAndHistory() async throws {
        let shown = Shown(try Self.small())
        defer { shown.close() }
        let store = shown.store
        store.search(for: "red")
        await store.hasSearched()
        #expect(store.found?.count == 1 && store.selected.name == "Apple")
        store.search(for: "plant")
        await store.hasSearched()
        #expect(store.found?.count == 3)
        store.findNext(1)
        #expect(store.selected.name == "Birch")
        store.findNext(-1)
        store.findNext(-1)
        #expect(store.selected.name == "Tulip")
        await shown.picture("search")
        store.search(for: "")

        store.addSnapshot("Before winter")
        store.edit { store.selected.name = "Snowdrop" }
        store.edit { store.selected["height"] = 0.1 }
        shown.controller.state.tab = .history
        #expect(store.history.count == 4)
        let version = try #require(store.history.first { $0.kind == .snapshot })
        store.show(version)
        #expect(shown.tree.titles.last == "Tulip" && !store.isEditable)
        #expect(store.compare(version, .now).count == 2)
        #expect(store.edit { store.selected.name = "Weed" } == nil && store.message != nil)
        store.message = nil
        await shown.picture("history")
        store.show(nil)
        #expect(shown.tree.titles.last == "Snowdrop" && store.isEditable)
    }

    @Test func comments() async throws {
        let shown = Shown(try Self.small())
        defer { shown.close() }
        let store = shown.store
        store.select(try #require(store.document.nodes(name: "Apple").first))
        let first = try #require(store.edit { try store.selected.addComment("Is it time to pick them?", author: "Walter Sobchak", time: Date(timeIntervalSince1970: 1_800_000_000)) })
        store.edit { try store.selected.addComment("Next week", author: "Anna Berg", answering: first) }
        store.edit { try store.selected.addComment("Water it", author: "Anna Berg").resolve() }
        shown.controller.state.tab = .comments
        await shown.settle()
        try await shown.type("The left one is ill", into: "")
        #expect(store.document.comments.last?.text == "The left one is ill" && store.document.comments.last?.author == "Anna Berg")
        await shown.picture("comments")
    }

    @Test func files() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "explorer-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Garden.binc")
        let first = try Self.small()
        try first.save(to: url)
        first.close()

        func open() throws -> ExplorerDocument { try ExplorerDocument(contentsOf: url, ofType: ExplorerDocument.typeName) }
        let document = try open()
        let store = document.store
        #expect(store.notices.isEmpty && !document.isDocumentEdited)
        store.edit { store.document.root.name = "Park" }
        #expect(document.isDocumentEdited)
        store.undo()
        #expect(!document.isDocumentEdited)
        store.edit { store.document.root.name = "Park" }

        let second = try open()
        #expect(second.store.notices.count == 1 && !second.store.isEditable && second.store.document.root.name == "Garden")
        second.close()

        func save(_ url: URL, _ operation: NSDocument.SaveOperationType) async throws {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                document.save(to: url, ofType: ExplorerDocument.typeName, for: operation) { error in if let error { done.resume(throwing: error) } else { done.resume() } }
            }
        }
        try await save(url, .saveOperation)
        #expect(!document.isDocumentEdited)
        let copy = folder.appending(path: "Copy.binc")
        try await save(copy, .saveToOperation)
        #expect(document.fileURL?.lastPathComponent == "Garden.binc")
        let other = folder.appending(path: "Other.binc")
        try await save(other, .saveAsOperation)
        #expect(document.fileURL?.lastPathComponent == "Other.binc")
        document.close()
        for file in [url, copy, other] { #expect(try BincDocument.openReadOnly(file).root.name == "Park") }

        // A file that breaks off shows what is before that
        try Data(contentsOf: url).dropLast(3).write(to: url)
        let torn = try open()
        #expect(torn.store.notices.count == 1 && torn.store.document.root.name == "Garden")

        // Something that can't be read is only damage if no newer program can have written it: the name of a node that an unknown edit may have added
        let name: [UInt8] = [~6, 3, 5, 1, 0x61]
        for (edits, isDamaged) in [(name, true), ([~50, 0] + name, false)] {
            let url = folder.appending(path: "Other.binc")
            try Data(Array("binc".utf8) + [0, 0, 0, 1] + edits).write(to: url)
            let other = try ExplorerDocument(contentsOf: url, ofType: ExplorerDocument.typeName)
            #expect(other.store.notices.count == 1 && other.store.notices[0].hasPrefix("The file is damaged") == isDamaged && !other.store.isEditable)
            #expect(other.store.notices[0].contains("newer version") == !isDamaged)
            other.close()
        }
        torn.close()
        try Data("something else".utf8).write(to: url)
        #expect(throws: (any Error).self) { try open() }
    }

    @Test func removingHistory() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "explorer-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Garden.binc")
        let first = try Self.small()
        try first.nodes(name: "Birch").first!.remove()
        try first.save(to: url)
        first.close()
        let document = try ExplorerDocument(contentsOf: url, ofType: ExplorerDocument.typeName)
        let shown = Shown(document.store)
        let store = shown.store
        store.addSnapshot("Before winter")
        store.edit { store.document.root.name = "Park" }
        store.select(try #require(store.document.nodes(name: "Tulip").first))
        #expect(document.isDocumentEdited && shown.controller.validateMenuItem(NodeMenu.item("", #selector(WindowController.removeHistory))))
        shown.controller.removeHistory(nil)
        await shown.settle(700)
        let sheet = try #require(shown.window.attachedSheet)
        await Self.picture(of: sheet, "remove history")
        shown.controller.state.isRemovingHistory = false
        await shown.settle(500)

        let result = try #require(await Compaction.make(store.document.data, .everything))
        #expect(result.removed == 4 && HistoryRemoval.describe(result).hasPrefix("All 4 changes and versions are removed from the history. This version goes as well: “Before winter”. The file has "))
        try store.use(result)
        await shown.settle()
        #expect(!document.isDocumentEdited && !store.canUndo && store.document.url?.lastPathComponent == "Garden.binc" && store.selected.name == "Tulip")
        #expect(shown.tree.titles == ["Park", "Trees", "Apple", "Flowers", "Tulip"])
        let data = try Data(contentsOf: url)
        #expect(data == store.document.data && data.range(of: Data("Birch".utf8)) == nil)
        // It is still locked, and can be edited and saved
        #expect { try BincDocument.open(url) } throws: { if case BincError.inUse = $0 { true } else { false } }
        store.edit { store.selected.name = "Rose" }
        #expect(document.isDocumentEdited && shown.tree.titles.last == "Rose" && store.canUndo)
        try store.document.save()
        #expect(throws: TypingError.self) { try store.use(result) }

        // If the file can't be written, then nothing happens
        let again = try #require(await Compaction.make(store.document.data, .everything))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        #expect(throws: (any Error).self) { try store.use(again) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        #expect(try BincDocument.openReadOnly(url).root.subtree.last?.name == "Rose" && store.canUndo)
        store.edit { store.document.root.name = "Garden" }
        try store.document.save()
        #expect(try BincDocument.openReadOnly(url).root.name == "Garden")
        shown.window.close()
        document.close()
    }

    /// As the program does it, with its menu and the list of documents
    @Test func program() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "explorer-\(UUID())")
        try FileManager.default.createDirectory(at: folder.appending(path: "Older"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Garden", "House"] {
            let document = try Self.small()
            document.root.name = name
            try document.save(to: folder.appending(path: "\(name).binc"))
            document.close()
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        delegate.applicationWillFinishLaunching(Notification(name: NSApplication.willFinishLaunchingNotification))
        let documents = Self.documents
        #expect(NSDocumentController.shared === documents)
        let unused = try #require(try documents.openUntitledDocumentAndDisplay(false) as? ExplorerDocument)
        #expect(documents.documents == [unused])
        let document: ExplorerDocument = try await withCheckedThrowingContinuation { done in
            documents.openDocument(withContentsOf: folder.appending(path: "Garden.binc"), display: false) { document, _, error in
                if let document = document as? ExplorerDocument { done.resume(returning: document) } else { done.resume(throwing: error!) }
            }
        }
        #expect(documents.documents == [document] && document.store.document.root.name == "Garden")
        document.makeWindowControllers()
        let controller = try #require(document.windowControllers.first as? WindowController)
        let window = try #require(controller.window)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.orderBack(nil)
        (window.contentViewController as? NSSplitViewController)?.splitViewItems[0].isCollapsed = false
        try await Task.sleep(for: .milliseconds(600))
        #expect(window.title == "Garden" || window.title == "Garden.binc")
        await Self.picture(of: window, "program")

        // Every command finds somebody who does it
        for menu in app.mainMenu!.items.compactMap(\.submenu).filter({ $0.title != "Services" && $0.title != "Window" }) {
            for item in menu.items where item.submenu == nil && !item.isSeparatorItem {
                let action = try #require(item.action)
                let responders: [NSObject] = [app, documents, document, controller, window, controller.window!.contentViewController!, NSText(), delegate]
                #expect(responders.contains { $0.responds(to: action) }, "\(item.title)")
            }
        }
        #expect(!controller.validateMenuItem(NodeMenu.item("", #selector(WindowController.redoEdit))) && !document.isDocumentEdited)
        document.store.edit { document.store.document.root.name = "Park" }
        #expect(controller.validateMenuItem(NodeMenu.item("", #selector(WindowController.undoEdit))))
        #expect(document.isDocumentEdited)

        // Closing asks about changes
        window.performClose(nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.attachedSheet != nil && documents.documents == [document])
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        document.store.undo()
        document.close()
        #expect(documents.documents.isEmpty)
    }

    @Test func references() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "explorer-\(UUID())")
        try FileManager.default.createDirectory(at: folder.appending(path: "a b/tasks"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let people = BincDocument()
        try people.assignID()
        let walter = try people.root.add(Kind.person, name: "Walter Sobchak")
        let file = folder.appending(path: "a b/People.binc")
        try people.save(to: file)
        people.close()
        let tasks = BincDocument()
        let task = try tasks.root.addPrepared(Kind.task)
        try tasks.save(to: folder.appending(path: "a b/tasks/Tasks.binc"))
        let shown = Shown(tasks)
        defer { shown.close() }
        let store = shown.store
        let source = try #require(store.addSource(file))
        #expect(tasks.sources.first?.address == "../People.binc")
        store.edit { try task.set("assignee", to: Reference(node: walter.id, source: source, name: "Walter")) }
        let reference = try #require(task["assignee"] as Reference?)
        #expect(store.follow(reference)?.name == "Walter Sobchak")
        var opened: (URL, Int)?
        store.openDocument = { opened = ($0, $1) }
        store.go(to: reference)
        #expect(opened?.0.lastPathComponent == "People.binc" && opened?.1 == walter.id)

        // The next time, it is outside of the folder, and has to be allowed
        let again = Store(tasks)
        guard case .needsPermission = again.source(source) else { throw "It was opened without asking" as TypingError }
        #expect(again.follow(reference) == nil)
        again.allowSource(source)
        #expect(again.follow(reference)?.name == "Walter Sobchak")
    }

    @Test func large() async throws {
        let document = BincDocument()
        try document.transaction {
            for group in 0..<100 {
                let node = try document.root.add("group", name: "Group \(group)")
                for index in 0..<1000 {
                    let child = try node.add("entry", name: "Entry \(index)")
                    child["amount"] = index
                }
            }
        }
        let clock = ContinuousClock()
        var shown: Shown!
        print("open", clock.measure { shown = Shown(document) })
        defer { shown.close() }
        let store = shown.store
        await shown.settle()
        print("expand", clock.measure { shown.tree.expandAll(true) })
        #expect(shown.tree.outline.numberOfRows == 100_101)
        let last = document.root.children[99].children[999]
        print("select", clock.measure { store.select(last) })
        let edit = clock.measure { store.edit { last.name = "Last" } }
        print("edit", edit)
        print("add", clock.measure { store.addNode(inside: false) })
        print("remove", clock.measure { store.removeNodes([last]) })
        print("undo", clock.measure { store.undo() })
        store.search(for: "entry 99")
        let start = clock.now
        await store.hasSearched()
        print("search", clock.now - start)
        #expect(store.found?.count == 1900)
        #expect(edit < .milliseconds(500))
    }
}
