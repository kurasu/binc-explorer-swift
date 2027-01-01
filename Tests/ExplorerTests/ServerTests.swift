import AppKit
import Binc
import BincSync
import ExplorerCore
import SwiftUI
import Testing

@testable import ExplorerUI

extension WindowTests {
    /// With real servers. Nothing here uses the keychain, a browser, or the settings of the user.
    @MainActor @Suite(.enabled(if: hasServer), .serialized, .timeLimit(.minutes(1)))
    struct OnServers {
        private let folder: Folder
        private let services: Services
        private let server: Program

        init() async throws {
            _ = WindowTests()
            folder = try Folder()
            server = try await Program.server(in: folder)
            services = try Self.services()
        }

        static func services() throws -> Services {
            let folder = try Folder()
            let defaults = try #require(UserDefaults(suiteName: folder.url.path + "/defaults"))
            let services = Services(folder: folder.url, logins: Logins(.file(folder.url.appending(path: "logins"))), defaults: defaults)
            services.openBrowser = { _ in Issue.record("Nothing may open the browser") }
            services.ask = { question, _ in
                Issue.record("Nobody answers: \(question.title)")
                return nil
            }
            return services
        }

        private func show(_ path: String, _ services: Services? = nil) async throws -> Shown {
            let services = services ?? self.services
            return Shown(Store(await services.servers.open(server.address(path)), services: services))
        }

        private func close(_ shown: Shown) async {
            shown.window.close()
            shown.store.close()
            await shown.store.server?.close()
        }

        @Test func editingTogether() async throws {
            try await services.servers.create(try WindowTests.small(), at: server.address("garden.binc"))
            let shown = try await show("garden.binc")
            let store = shown.store
            try await wait("received") { store.server?.isReceived == true }
            let other = await Servers().open(server.address("garden.binc"))
            try await other.settle()
            await shown.settle()
            #expect(shown.tree.titles == ["Garden", "Trees", "Apple", "Birch", "Flowers", "Tulip"])

            // The server gives a new node another id, and everything stays selected
            let flowers = try #require(store.document.nodes(name: "Flowers").first)
            store.select(flowers)
            let new = try #require(store.addNode(inside: true))
            let old = new.id
            #expect(isPreliminary(old) && store.selection == [old])
            // Somebody is typing a name while this happens, and while others change the tree
            shown.tree.rename()
            await shown.settle()
            let editor = try #require(shown.window.firstResponder as? NSTextView)
            editor.insertText("Ro", replacementRange: editor.selectedRange())
            try other.document.root.add("group", name: "Bushes")
            try #require(other.document.nodes(name: "Tulip").first).name = "Red tulip"
            try await wait("confirmed") { store.unsent == 0 && !store.document.nodes(name: "Bushes").isEmpty && !store.document.nodes(name: "Red tulip").isEmpty }
            #expect(shown.window.firstResponder === editor)
            editor.insertText("se", replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
            #expect(new.name == "Rose" && !isPreliminary(new.id) && store.selected == new)
            #expect(shown.tree.titles == ["Garden", "Trees", "Apple", "Birch", "Flowers", "Red tulip", "Rose", "Bushes"])
            #expect(shown.tree.outline.selectedRow == 6)
            try await wait("the other one has it") { !other.document.nodes(name: "Rose").isEmpty }

            // The same in a field of the inspector, with a node that is confirmed only later
            server.stop()
            try await wait("offline") { if case .offline = store.status { true } else { false } }
            let late = try #require(store.addNode(inside: false))
            store.edit { try late.set("text", to: "Old") }
            await shown.settle()
            #expect(store.unsent == 2)
            await shown.picture("server-offline")
            let field = try #require(shown.views(NSTextField.self).first { $0.isEditable && $0.stringValue == "Old" })
            shown.window.makeFirstResponder(field)
            await shown.settle()
            let second = try #require(field.currentEditor() as? NSTextView)
            second.selectAll(nil)
            second.insertText("Ne", replacementRange: second.selectedRange())
            try await server.start()
            store.changeServer { $0.retry() }
            try await wait("sent") { store.unsent == 0 && store.status == .live }
            await shown.settle()
            #expect(!isPreliminary(late.id) && shown.window.firstResponder === second)
            second.insertText("w", replacementRange: second.selectedRange())
            second.insertNewline(nil)
            await shown.settle()
            #expect(late["text", default: ""] == "New")

            // Columns
            shown.controller.show(columns: true)
            await shown.settle()
            let inside = try #require(store.addNode(inside: true))
            store.edit { inside.name = "Below" }
            try await wait("confirmed") { !isPreliminary(inside.id) }
            #expect(store.selected == inside && shown.controller.columns.browser.selectionIndexPath?.count == 3)
            let columns = shown.controller.columns
            #expect(columns.browser(columns.browser, objectValueForItem: columns.browser.item(at: try #require(columns.browser.selectionIndexPath))) as? String == "Below")
            shown.controller.show(columns: false)

            // Undo takes back only what was done here
            store.undo()
            store.undo()
            #expect(store.document.nodes(name: "Below").isEmpty && !store.document.nodes(name: "Red tulip").isEmpty)
            await other.close()
            await close(shown)
        }

        /// Two people write in the same text, and nothing gets lost
        @Test func typingTogether() async throws {
            let document = try WindowTests.small()
            let long = try #require(document.nodes(name: "Birch").first)
            long["text"] = FormattedText("White", ["strong": true]) + " bark\nYellow leaves"
            try await services.servers.create(document, at: server.address("garden.binc"))
            let shown = try await show("garden.binc")
            let store = shown.store
            try await wait("received") { store.server?.isReceived == true }
            let other = await Servers().open(server.address("garden.binc"))
            try await other.settle()
            let apple = try #require(store.document.nodes(name: "Apple").first), theirs = try #require(other.document.nodes(name: "Apple").first)
            store.select(apple)
            await shown.settle()

            func start(_ old: String, at place: Int) async throws -> NSTextView {
                let field = try #require(shown.views(NSTextField.self).first { $0.isEditable && $0.stringValue == old }, "There is no field with “\(old)”")
                shown.window.makeFirstResponder(field)
                await shown.settle()
                let editor = try #require(field.currentEditor() as? NSTextView)
                editor.setSelectedRange(NSRange(location: place, length: 0))
                await shown.settle(50)
                return editor
            }
            func type(_ text: String, _ editor: NSTextView) { for letter in text { editor.insertText(String(letter), replacementRange: editor.selectedRange()) } }
            func change(_ what: String, _ change: () throws -> Void, _ isHere: @escaping () -> Bool) async throws {
                try change()
                try await wait(what, isHere)
                await shown.settle()
            }

            // A string
            var editor = try await start("Red ones", at: 3)
            type(" and green", editor)
            try await change("the end", { try theirs.text("text").append(" from the garden") }) { apple["text"] == "Red ones from the garden" }
            #expect(editor.string == "Red and green ones from the garden" && editor.selectedRange() == NSRange(location: 13, length: 0))
            #expect(shown.window.firstResponder === editor)
            try await change("the start", { try theirs.text("text").insert("🍎 ", at: 0) }) { apple["text", default: ""].hasPrefix("🍎") }
            #expect(editor.selectedRange() == NSRange(location: 16, length: 0))
            #expect(editor.undoManager?.canUndo == false)
            await shown.picture("server-typing")
            type("ish", editor)
            // This one meets what is being sent
            try theirs.text("text").append("!")
            editor.insertNewline(nil)
            let both = "🍎 Red and greenish ones from the garden!"
            try await wait("both have both") { apple["text"] == both && theirs["text"] == both }
            await shown.settle()

            // The name, in the inspector and in the tree
            editor = try await start("Apple", at: 5)
            type(" tree", editor)
            try await change("the name", { try theirs.nameText.insert("Old ", at: 0) }) { apple.name == "Old Apple" }
            #expect(editor.string == "Old Apple tree")
            store.finishEditing()
            try await wait("both names") { theirs.name == "Old Apple tree" }
            await shown.settle()
            shown.tree.rename()
            await shown.settle()
            editor = try #require(shown.window.firstResponder as? NSTextView)
            editor.setSelectedRange(NSRange(location: 14, length: 0))
            type("s", editor)
            try await change("the name", { try theirs.nameText.remove(0..<4) }) { apple.name == "Apple tree" }
            #expect(editor.string == "Apple trees" && editor.selectedRange() == NSRange(location: 11, length: 0))
            editor.insertNewline(nil)
            try await wait("both names") { theirs.name == "Apple trees" }

            // Only one number can win, and the field says that there is another one
            await shown.settle()
            editor = try await start("4.5", at: 3)
            type("5", editor)
            try await change("the number", { try theirs.set("height", to: 6.0, unit: "m") }) { apple["height"] == 6.0 }
            await shown.picture("server-number")
            #expect(editor.string == "4.55")
            editor.doCommand(by: #selector(NSResponder.cancelOperation))
            await shown.settle()
            #expect(apple["height"] == 6.0 && store.unsent == 0)

            // A long text with formats
            let birch = try #require(store.document.nodes(name: "Birch").first), theirBirch = try #require(other.document.nodes(name: "Birch").first)
            store.select(birch)
            await shown.settle()
            editor = try #require(shown.views(NSTextView.self).first { $0.isEditable && $0.string.hasPrefix("White") })
            shown.window.makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 10, length: 0))
            await shown.settle(50)
            type("\nBrown", editor)
            try await change("the text", { try theirBirch.text("text").insert("Snow", at: 0, formats: .following) }) { birch.text("text").string.hasPrefix("Snow") }
            #expect(editor.string == "SnowWhite bark\nBrown\nYellow leaves" && editor.selectedRange() == NSRange(location: 20, length: 0))
            type(" twigs", editor)
            store.finishEditing()
            try await wait("both texts") { theirBirch.text("text").string == "SnowWhite bark\nBrown twigs\nYellow leaves" }
            #expect(theirBirch.text("text").runs.first?.text == "SnowWhite" && birch["text"] == theirBirch["text"])
            store.undo()
            try await wait("only what was typed is undone") { theirBirch.text("text").string == "SnowWhite bark\nYellow leaves" }
            await other.close()
            await close(shown)
        }

        @Test func people() async throws {
            try await services.servers.create(try WindowTests.small(), at: server.address("team/garden.binc"))
            try await services.servers.create(BincDocument(), at: server.address("team/plans/summer.binc"))
            try await services.servers.create(BincDocument(), at: server.address("notes.binc"))
            services.add(place: server.address())
            let shown = try await show("team/garden.binc")
            let store = shown.store
            let (first, second) = (await Servers().open(server.address("team/garden.binc")), await Servers().open(server.address("team/garden.binc")))
            try await first.settle()
            try await second.settle()
            first.setPresence("Walter Sobchak", selecting: Array(first.document.nodes(name: "Birch")))
            second.setPresence("Eva Lind", selecting: Array(second.document.nodes(name: "Tulip")))
            try await wait("both are there") { store.people.count == 2 && store.people.allSatisfy { !$0.nodeIDs.isEmpty } }
            let birch = try #require(store.document.nodes(name: "Birch").first)
            #expect(store.people(at: birch.id).map(\.name) == ["Walter Sobchak"])
            store.select(birch)
            try await wait("they see it") { first.people.contains { $0.name == "Anna Berg" || $0.nodeIDs == [birch.id] } }

            shown.controller.showFiles(of: nil, store.server?.address) { _ in }
            shown.controller.showSidebar()
            await shown.settle(500)
            await shown.picture("server-people")
            await second.close()
            try await wait("one is gone") { store.people.count == 1 }
            await first.close()
            await close(shown)
        }

        @Test func movingAndDeleting() async throws {
            let documents = WindowTests.documents
            var answers = ["\(server.address("a/plans").description)", "nothing", "../b/garden.binc", ""]
            var questions: [Question] = []
            services.ask = { question, _ in
                questions.append(question)
                return answers.isEmpty ? nil : answers.removeFirst()
            }
            let address = try #require(await services.put(BincDocument(), in: server.address("a"), name: "New.binc", isNew: true, nil))
            #expect(address == server.address("a/plans.binc") && questions[0].field == "binc://localhost:\(server.port)/a/New.binc")
            #expect(try await services.servers.list(server.address("a")).map(\.name) == ["plans.binc"])

            let document = await documents.open(address, services, display: false)
            let connection = try #require(document.server)
            try await connection.settle()
            #expect(document.windowControllers[0].window?.title == "plans" && !document.isUnused && services.recent == [address] && services.places == [server.address()])
            #expect(await documents.open(address, services, display: false) === document)
            #expect(!document.validateUserInterfaceItem(NSMenuItem(title: "", action: #selector(NSDocument.save(_:)), keyEquivalent: "")))
            document.store.edit { document.store.document.root.name = "Plans" }
            #expect(!document.isDocumentEdited)
            try await connection.settle()
            #expect(document.windowControllers[0].window?.subtitle == "binc://localhost:\(server.port)/a")

            // The dialog stays with what is wrong
            try await services.servers.create(BincDocument(), at: server.address("a/nothing"))
            answers[0] = "nothing"
            await services.move(.init(connection), nil)
            #expect(questions.count == 3 && questions[2].field == "nothing" && questions[2].text != questions[1].text)
            try await wait("moved") { connection.address == server.address("b/garden.binc") }
            #expect(document.windowControllers[0].window?.title == "garden" && services.recent == [server.address("b/garden.binc")])

            await services.delete(.init(connection), nil)
            #expect(questions.last?.title == "Put “garden.binc” into the trash?")
            try await wait("in the trash") { connection.isInTrash }
            #expect(document.windowControllers[0].window?.title == "garden" && services.recent.isEmpty)
            let shown = Shown(document.store)
            await shown.settle()
            await shown.picture("server-trash")
            #expect(try await services.servers.deleted(on: address.server).map(\.address) == [connection.address])

            answers = ["/b/again.binc"]
            await services.move(.init(connection), nil)
            #expect(questions.last?.title == "Put “garden.binc” back" && questions.last?.field == "/b/garden.binc")
            try await wait("put back") { connection.address == server.address("b/again.binc") }

            // Removed for good, but it is still here
            answers = ["", "", "/b/last.binc"]
            await services.delete(.init(connection), nil)
            try await wait("in the trash") { connection.isInTrash }
            await services.delete(.init(connection), nil)
            #expect(questions.last?.title == "Remove “again.binc” for good?")
            connection.retry()
            try await wait("gone") { connection.isGone }
            await shown.settle()
            await shown.picture("server-gone")
            await services.move(.init(connection), nil)
            try await wait("restored") { connection.status == .live && !connection.isGone }
            #expect(connection.address == server.address("b/last.binc") && connection.document.root.name == "Plans")

            // A copy as a file has what the server doesn't have yet
            document.store.edit { document.store.document.root.name = "Newer" }
            let file = folder.url.appending(path: "copy.binc")
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                document.save(to: file, ofType: ExplorerDocument.typeName, for: .saveToOperation) { error in if let error { done.resume(throwing: error) } else { done.resume() } }
            }
            #expect(try BincDocument.openReadOnly(file).root.name == "Newer")

            // Whoever opens it again at once waits until everything is sent
            shown.window.close()
            document.close()
            let again = await documents.open(server.address("b/last.binc"), services, display: false)
            #expect(again !== document && again.server?.storageProblem == nil && again.store.document.root.name == "Newer")
            again.close()
        }

        /// Copies go when they are old, or when the document was removed for good, but never with changes that only they have
        @Test func storedCopies() async throws {
            let documents = WindowTests.documents
            let servers = services.servers
            services.ask = { _, _ in "" }
            func stored() async -> [String] { await servers.storedDocuments().map(\.address.path) }
            func open(_ path: String) async throws -> ExplorerDocument {
                let document = await documents.open(server.address(path), services, display: false)
                try await document.server?.settle()
                return document
            }
            func close(_ document: ExplorerDocument) async throws {
                let address = try #require(document.server).address
                document.close()
                await documents.waitUntilClosed(address)
            }
            for name in ["a", "b", "c", "d/e", "f"] {
                try await servers.create(try WindowTests.small(), at: server.address(name + ".binc"))
                try await close(open(name + ".binc"))
            }
            #expect(await stored() == ["a.binc", "b.binc", "c.binc", "d/e.binc", "f.binc"])

            // In the trash, it can still be put back
            await services.delete(.init(server.address("a.binc")), nil)
            #expect(await stored().contains("a.binc"))
            let trash = try await servers.deleted(on: server.address())
            await services.delete(.init(try #require(trash.first).address), nil)
            #expect(await stored() == ["b.binc", "c.binc", "d/e.binc", "f.binc"])

            // Another document has the old address now, and one is still in a window
            await services.delete(.init(server.address("b.binc")), nil)
            try await servers.create(try WindowTests.small(), at: server.address("b.binc"))
            let window = try await open("c.binc")
            await services.delete(.init(try #require(window.server)), nil)
            try await wait("in the trash") { window.server?.isInTrash == true }
            await services.delete(.init(server.address("d")), nil)
            await services.delete(.init(server.address(Trash.folder)), nil)
            #expect(try await servers.deleted(on: server.address()).isEmpty)
            // The one in the window is at its old address, or in the trash already
            #expect(await stored().count == 3)
            #expect(window.store.document.root.name == "Garden")
            try await close(window)
            #expect(await stored() == ["b.binc", "f.binc"])

            // One has a change that the server doesn't have
            let garden = try await open("f.binc")
            server.stop()
            try await wait("offline") { if case .offline = garden.server?.status { true } else { false } }
            garden.store.edit { garden.store.document.root.name = "Only here" }
            try await close(garden)
            await services.removeOldCopies(now: .now + Services.timeForCopies - 60)
            #expect(await stored() == ["b.binc", "f.binc"])
            await services.removeOldCopies(now: .now + Services.timeForCopies + 60)
            #expect(await stored() == ["f.binc"])
            let again = await documents.open(server.address("f.binc"), services, display: false)
            #expect(again.store.document.root.name == "Only here")
            try await close(again)
        }

        /// What AppKit does when the program ends, and when it starts again
        @Test func windowsComeBack() async throws {
            let documents = WindowTests.documents
            let before = documents.services
            documents.services = services
            defer { documents.services = before }
            try await services.servers.create(try WindowTests.small(), at: server.address("a b/garden.binc"))
            let document = await documents.open(server.address("a b/garden.binc"), display: false)
            try await document.server?.settle()
            let controller = try #require(document.windowControllers.first as? WindowController), window = try #require(controller.window)
            #expect(window.isRestorable && window.restorationClass == ServerWindows.self)
            func saved() throws -> NSKeyedUnarchiver {
                let coder = NSKeyedArchiver(requiringSecureCoding: true)
                controller.window(window, willEncodeRestorableState: coder)
                coder.finishEncoding()
                return try NSKeyedUnarchiver(forReadingFrom: coder.encodedData)
            }
            func restore(_ state: NSCoder) async -> NSWindow? {
                await withCheckedContinuation { done in
                    ServerWindows.restoreWindow(withIdentifier: .init("window"), state: state) { window, _ in done.resume(returning: window) }
                }
            }
            let state = try saved()
            document.store.edit { document.store.document.root.name = "Park" }
            document.close()
            // Also without the server
            server.stop()
            let window2 = try #require(await restore(state))
            let again = try #require(window2.windowController?.document as? ExplorerDocument)
            #expect(again !== document && again.server?.address == server.address("a b/garden.binc") && again.store.document.root.name == "Park" && window2.title == "garden")
            again.close()
            #expect(await restore(try NSKeyedUnarchiver(forReadingFrom: NSKeyedArchiver(requiringSecureCoding: true).encodedData)) == nil)
            #expect(documents.documents.isEmpty)
        }

        @Test func loggingIn() async throws {
            let (folder, services) = (try Folder(), try Self.services())
            let config = folder.url.appending(path: "config.toml")
            let provider = try await Program.provider(config)
            defer { provider.stop() }
            let files = try Folder()
            let server = try await Program.server(in: files, ["--config", config.path])
            services.add(place: server.address())
            let shown = Shown(Store(await services.servers.open(server.address("plans.binc")), services: services))
            let store = shown.store
            try await wait("asked") { if case .loginNeeded = store.status { true } else { false } }
            shown.controller.showFiles(of: nil, store.server?.address) { _ in }
            shown.controller.showSidebar()
            await shown.settle(500)
            await shown.picture("server-login")
            guard case .loginNeeded(let info)? = store.status else { return }

            // Cancelled first, and refused by nobody
            services.openBrowser = { _ in }
            services.logIn(to: server.address(), info)
            #expect(services.loggingIn == server.address())
            services.cancelLogin()
            #expect(services.loggingIn == nil)

            services.openBrowser = { url in
                Task { _ = try? await URLSession.shared.data(from: URL(string: url.absoluteString + "&login=alice")!) }
            }
            services.logIn(to: server.address(), info)
            try await wait("logged in") { services.loggingIn == nil }
            #expect(services.loginProblems.isEmpty)
            try await services.servers.create(try WindowTests.small(), at: server.address("plans.binc"))
            store.changeServer { $0.retry() }
            try await wait("live") { store.status == .live }
            #expect(store.document.root.name == "Garden")
            await shown.settle(300)
            await shown.picture("server-logged-in")

            // Somebody else has a folder that others may only read
            let logins = Logins(.file(folder.url.appending(path: "other")))
            let name = try await logins.logIn(to: server.address(), info) { url in
                Task { _ = try? await URLSession.shared.data(from: URL(string: url.absoluteString + "&login=bob")!) }
            }
            let other = Servers(tokens: logins)
            try await other.create(try Rights([.person(name): .manage, .everybody: .read]).document(), at: server.address("shared/.rights.binc"))
            try await other.create(try WindowTests.small(), at: server.address("shared/garden.binc"))
            let reader = Shown(Store(await services.servers.open(server.address("shared/garden.binc")), services: services))
            try await wait("it is there") { reader.store.status == .live }
            #expect(!reader.store.isEditable && reader.store.server?.canEdit == false)
            let rights = await other.open(server.address("shared/.rights.binc"))
            try await rights.settle()
            await reader.settle(300)
            await reader.picture("server-only-reading")
            try Rights([.person(name): .manage, .everybody: .write]).write(to: rights.document)
            try await wait("now it can be changed") { reader.store.isEditable }
            await rights.close()
            await close(reader)
            // The list has the folder by now
            await shown.settle(1200)
            await shown.picture("server-list-followed")

            try await services.logOut(from: server.address())
            try await wait("logged out") { if case .loginNeeded = store.status { true } else { false } }
            await close(shown)
        }

        @Test func otherDocuments() async throws {
            let people = BincDocument()
            let walter = try people.root.add("binc.person", name: "Walter Sobchak")
            try people.assignID()
            let plan = BincDocument()
            let source = try plan.addSource(try #require(people.id), name: "People", address: "team/people.binc")
            let far = try plan.addSource(UUID(), name: "Far", address: "bincs://example.com/people.binc")
            let local = try plan.addSource(UUID(), name: "Local", address: "file:///etc/passwd")
            let task = try plan.root.add("binc.task", name: "Dig")
            try task.set("assignee", to: Reference(node: walter.id, source: source.id, name: "Walter"))
            try await services.servers.create(people, at: server.address("team/people.binc"))
            try await services.servers.create(plan, at: server.address("plan.binc"))

            let shown = try await show("plan.binc")
            let store = shown.store
            try await wait("received") { store.server?.isReceived == true }
            let reference = Reference(node: walter.id, source: source.id, name: "Walter")
            try await wait("opened") { store.follow(reference)?.name == "Walter Sobchak" }
            guard case .needsPermission("bincs://example.com/people.binc") = store.source(far.id), case .missing = store.source(local.id) else {
                Issue.record("other places need permission, and files are never opened")
                return
            }
            var opened: [(URL, Int)] = []
            store.openDocument = { opened.append(($0, $1)) }
            store.go(to: reference)
            #expect(opened.map(\.0.absoluteString) == [server.address("team/people.binc").description] && opened.map(\.1) == [walter.id])

            // Another one, with the shortest address
            let more = BincDocument()
            more.root.name = "More"
            try await services.servers.create(more, at: server.address("x y/more.binc"))
            await store.addSource(server.address("x y/more.binc"))
            #expect(store.message == nil && store.document.sources.last?.address == "x%20y/more.binc" && store.document.sources.last?.name == "More")
            store.select(try #require(store.document.nodes(name: "Dig").first))
            await shown.settle()
            await shown.picture("server-reference")

            // A document in a file asks first
            let file = Store(BincDocument(), services: services)
            await file.addSource(server.address("team/people.binc"))
            #expect(file.document.sources.first?.address == server.address("team/people.binc").description)
            let again = Store(try BincDocument(data: file.document.data), services: services)
            guard case .needsPermission = again.source(1) else {
                Issue.record("it has to ask")
                return
            }
            again.allowSource(1)
            try await wait("allowed") { if case .open = again.source(1) { true } else { false } }
            file.close()
            again.close()
            await close(shown)
        }

        @Test func destinations() throws {
            let from = try #require(ServerAddress("binc://host/a/b.binc"))
            for (to, expected) in [
                ("c.binc", "a/c.binc"), ("c/", "a/c/b.binc"), ("../c.binc", "c.binc"), ("/", "b.binc"), ("/x/./y.binc", "x/y.binc"),
                ("binc://host/z.binc", "z.binc"), ("binc://host/z/", "z/b.binc"), ("binc://host", "b.binc"),
            ] { #expect(try from.destination(to).path == expected, "\(to)") }
            #expect(throws: TypingError.self) { try from.destination("../../c.binc") }
            #expect(from.address(of: from.at("c.binc")) == "../c.binc" && from.address(of: from.at("a/d e.binc")) == "d%20e.binc")
            #expect(from.source("../c.binc") == from.at("c.binc") && from.source("file:/x") == nil && from.source("../../x") == nil)
        }
    }
}
