import AppKit
import Binc
import ExplorerCore
import Testing

@testable import ExplorerUI

/// How long things take in a file with a million nodes: `EXPLORER_SPEED=1 swift test -c release --filter SpeedTests`
@MainActor
struct SpeedTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EXPLORER_SPEED"] != nil)) func millionNodes() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "explorer-\(UUID()).binc")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let document = BincDocument()
            try document.transaction {
                for group in 0..<1000 {
                    let node = try document.root.add("group", name: "Group \(group)")
                    for index in 0..<999 { try node.add("entry", name: "Entry \(index)").set("amount", to: index) }
                }
            }
            try document.save(to: url)
            document.close()
        }
        print("The file has \(try Data(contentsOf: url).count >> 20) MB")
        let clock = ContinuousClock()
        func measure(_ name: String, _ body: () throws -> Void) rethrows { print(name, try clock.measure(body).formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1)))) }
        var document: ExplorerDocument!
        try measure("read") { document = try ExplorerDocument(contentsOf: url, ofType: ExplorerDocument.typeName) }
        let store = document.store
        var shown: WindowTests.Shown!
        measure("window") { shown = WindowTests.Shown(store) }
        await shown.settle()
        measure("expand all") { shown.tree.expandAll(true) }
        let last = store.document.root.children[999].children[998]
        measure("select the last one") { store.select(last) }
        measure("rename") { store.edit { last.name = "Last" } }
        measure("add") { store.addNode(inside: false) }
        measure("undo") { store.undo() }
        measure("collapse all") { shown.tree.expandAll(false) }
        measure("rename while closed") { store.edit { store.document.root.children[0].name = "First" } }
        store.search(for: "entry 99")
        let start = clock.now
        var longest = Duration.zero
        let ticks = Task {
            // How long the window can't react
            while !Task.isCancelled {
                let before = clock.now
                await Task.yield()
                longest = max(longest, clock.now - before)
            }
        }
        await store.hasSearched()
        ticks.cancel()
        print("search", clock.now - start, "blocked for at most", longest, "found", store.found?.count ?? 0)
        let first = try #require(store.history.first)
        measure("show an earlier state") { store.show(first) }
        measure("compare with now") { _ = store.compare(first, .now) }
        measure("back to now") { store.show(nil) }
        shown.window.close()
        document.close()
    }
}
