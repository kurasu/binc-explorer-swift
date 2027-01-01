import AppKit
import Binc
import BincSync
import ExplorerCore
import SwiftUI

/// The servers in the sidebar, with their folders and documents
struct ServerList: View {
    let services: Services
    let current: ServerAddress?
    let window: () -> NSWindow?
    let open: (ServerAddress) -> Void

    var body: some View {
        Section {
            ForEach(services.places, id: \.self) { place in
                ServerFolder(services: services, address: place, isPlace: true, current: current, window: window, open: open)
            }
            if services.places.isEmpty { Text("None yet").foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("Servers")
                Spacer()
                Button("Add a server", systemImage: "plus") {
                    Task {
                        guard let address = await services.askForAddress("Open a server, or a document on one", "Open", window()) else { return }
                        if address.isDocument { open(address) } else { services.add(place: address) }
                    }
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Add a server")
            }
        }
    }
}

private struct ServerFolder: View {
    let services: Services
    let address: ServerAddress
    var isPlace = false
    let current: ServerAddress?
    let window: () -> NSWindow?
    let open: (ServerAddress) -> Void
    @State private var isExpanded: Bool?

    /// What leads to the open document is there at once
    private var expanded: Binding<Bool> {
        let leads = current.map { !$0.isInTrash && ($0.server == address || $0.path.hasPrefix(address.path + "/") && $0.server == address.server) } ?? false
        return Binding(get: { isExpanded ?? leads }, set: { isExpanded = $0 })
    }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            if expanded.wrappedValue {
                ServerContents(services: services, address: address, current: current, window: window, open: open)
                if address.path.isEmpty { TrashFolder(services: services, server: address, current: current, window: window, open: open) }
            }
        } label: {
            Label(address.name, systemImage: address.path.isEmpty ? "server.rack" : "folder").help(address.title)
                .contextMenu {
                    Button("New Document…") {
                        Task { if let new = await services.put(BincDocument(), in: address, name: "New.binc", isNew: true, window()) { open(new) } }
                    }
                    Button("Look Again") { services.lookAgain() }
                    if !address.path.isEmpty { ChangeButtons(services: services, target: .init(address), window: window) }
                    if isPlace {
                        Divider()
                        if address.isPrivate { Button("Log Out") { Task { try? await services.logOut(from: address) } } }
                        Button("Remove from List") { services.remove(place: address) }
                    }
                }
        }
    }
}

private struct ChangeButtons: View {
    let services: Services
    let target: Services.Target
    let window: () -> NSWindow?

    var body: some View {
        Divider()
        Button(target.canRestore ? "Put Back…" : "Rename or Move…") { Task { await services.move(target, window()) } }
        Button(target.address.isInTrash ? "Remove for Good…" : "Put into the Trash…") { Task { await services.delete(target, window()) } }
    }
}

/// Reads something from a server when it is on the screen, and shows why that isn't possible
private struct Reading<Result: Sendable, Content: View>: View {
    let services: Services
    let address: ServerAddress
    /// Read it again when others have changed something in the folder
    var follows = false
    let read: () async throws -> Result
    @ViewBuilder let content: (Result) -> Content

    @State private var result: Result?
    @State private var error: ServerError?
    @State private var isTryingAgain = 0

    private struct Key: Hashable { let address: ServerAddress, changes: Int, again: Int }

    var body: some View {
        Group {
            if let result { content(result) }
            switch error {
            case .loginNeeded(let info)?: LoginLine(services: services, server: address, info: info)
            case let error?:
                VStack(alignment: .leading) {
                    Note(error.localizedDescription, isWarning: true)
                    Button("Try Again") { isTryingAgain += 1 }.controlSize(.small)
                }
            case nil: if result == nil { Text("…").foregroundStyle(.secondary) }
            }
        }.task(id: Key(address: address, changes: services.changes, again: isTryingAgain)) {
            do {
                let new = try await read()
                if !Task.isCancelled { (result, error) = (new, nil) }
            } catch {
                // What is on the screen may be old then
                if !Task.isCancelled { (result, self.error) = (nil, error as? ServerError ?? .offline(error.localizedDescription)) }
            }
        }.task(id: address) {
            if !follows { return }
            let folder = services.servers.follow(address)
            var isKnown = false
            folder.onChange = {
                guard folder.status == .live else { return }
                // What is there at first is read anyway
                if isKnown { isTryingAgain += 1 }
                isKnown = true
            }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            folder.close()
        }
    }
}

private struct ServerContents: View {
    let services: Services
    let address: ServerAddress
    let current: ServerAddress?
    let window: () -> NSWindow?
    let open: (ServerAddress) -> Void

    var body: some View {
        Reading(services: services, address: address, follows: true) { try await services.servers.list(address) } content: { entries in
            ForEach(entries, id: \.name) { entry in
                let place = address.appending(entry.name)
                if entry.isFolder {
                    ServerFolder(services: services, address: place, current: current, window: window, open: open)
                } else {
                    Button { open(place) } label: { DocumentLabel(name: title(of: place), isCurrent: place == current) }.buttonStyle(.plain)
                        .help(place.title).contextMenu {
                            Button("Open") { open(place) }
                            Button("Copy Address") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(place.title.contains(" ") ? place.description : place.title, forType: .string)
                            }
                            ChangeButtons(services: services, target: .init(place), window: window)
                        }
                }
            }
            if entries.isEmpty { Text("No documents").foregroundStyle(.secondary) }
        }
    }
}

private struct TrashFolder: View {
    let services: Services
    let server: ServerAddress
    let current: ServerAddress?
    let window: () -> NSWindow?
    let open: (ServerAddress) -> Void
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if isExpanded {
                Reading(services: services, address: server) { try await services.servers.deleted(on: server) } content: { deleted in
                    ForEach(deleted) { thing in
                        Button { if !thing.entry.isFolder { open(thing.address) } } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                DocumentLabel(name: title(of: thing.address), isCurrent: thing.address == current)
                                let when = thing.time.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
                                Text(when).font(.caption).foregroundStyle(.secondary).padding(.leading, 26)
                            }
                        }.buttonStyle(.plain).help("Was at \(thing.address.withoutTrash.title)")
                            .contextMenu { ChangeButtons(services: services, target: .init(thing.address), window: window) }
                    }
                    if deleted.isEmpty { Text("Empty").foregroundStyle(.secondary) }
                }
            }
        } label: {
            Label("Trash", systemImage: "trash").contextMenu {
                Button("Empty the Trash…") { Task { await services.delete(.init(server.at(Trash.folder)), window()) } }
            }
        }
    }
}

/// Asks before anybody logs in, because a server can name any page for that
struct LoginLine: View {
    let services: Services
    let server: ServerAddress
    let info: LoginInfo
    var isWide = false

    var body: some View {
        let layout = isWide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading))
        let isLoggingIn = services.loggingIn == server.server
        let text = isLoggingIn ? "Go on in the browser, and come back then." : Services.question(server, info)
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(text).textSelection(.enabled).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                if let problem = services.loginProblems[server.server] { Note(problem, isWarning: true) }
            }.frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
            Button(isLoggingIn ? "Cancel" : "Log In") { if isLoggingIn { services.cancelLogin() } else { services.logIn(to: server, info) } }.controlSize(.small)
        }
    }
}

/// Who else has the document open
struct PeopleView: View {
    let store: Store

    var body: some View {
        let people = store.people
        HStack(spacing: -5) {
            ForEach(people.prefix(5)) { person in
                let name = person.name.isEmpty ? "Somebody" : person.name
                let initials = name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
                Button {
                    if let id = person.nodeIDs.first(where: { store.node($0) != nil }) { store.select([id]) }
                } label: {
                    Text(initials).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white).frame(width: 24, height: 24)
                        .background(Color(nsColor: color(of: person)), in: .circle).overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
                }.buttonStyle(.plain).help("\(name) has this document open. Click to go where they are.").accessibilityLabel(name)
            }
            if people.count > 5 { Text("+\(people.count - 5)").font(.caption).padding(.leading, 9) }
        }.frame(minWidth: 1, minHeight: 28)
    }
}
