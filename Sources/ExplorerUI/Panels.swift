import AppKit
import Binc
import BincSync
import ExplorerCore
import Observation
import SwiftUI

enum Tab: Int, CaseIterable {
    case node, comments, history
}

/// What can be chosen in a window, apart from the document
@MainActor @Observable
final class WindowState {
    var tab = Tab.node
    /// Asks for the name of a version
    var isNaming = false
    /// Asks which part of the history should go
    var isRemovingHistory = false
}

struct InspectorView: View {
    let store: Store
    @Bindable var state: WindowState

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $state.tab) {
                Text("Node").tag(Tab.node)
                let count = store.selected.comments.count { !$0.isResolved }
                Text(count == 0 ? "Comments" : "Comments (\(count))").tag(Tab.comments)
                Text("History").tag(Tab.history)
            }.pickerStyle(.segmented).labelsHidden().padding(10)
            Divider()
            switch state.tab {
            case .node: NodeView(store: store)
            case .comments: CommentsView(store: store)
            case .history: HistoryView(store: store)
            }
        }
    }
}

/// What people have to know about the document, above the tree
struct NoticesView: View {
    let store: Store
    @Bindable var state: WindowState
    /// How much room it needs, which depends on the width
    var setHeight: (CGFloat) -> Void = { _ in }
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            if let message = store.message {
                line("exclamationmark.triangle.fill", .red, message) { Button("Close") { store.message = nil } }
            }
            if let past = store.past {
                let when = past.change.time.map { ", \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
                line("clock.arrow.circlepath", .orange, "This is how it was after “\(store.document.describe(past.change))”\(when).") {
                    Button("Back to Now") { store.show(nil) }
                }
            }
            serverNotices
            ForEach(store.notices, id: \.self) { notice in line("info.circle.fill", .blue, notice) { EmptyView() } }
            if !store.query.isEmpty {
                let found = store.found
                let index = found?.firstIndex(of: store.selected.id)
                let text = switch found?.count {
                case nil: "Searching…"
                case 0?: "Nothing was found."
                case let count?: index.map { "\($0 + 1) of \(count)" } ?? "\(count) found"
                }
                line("magnifyingglass", .secondary, text) {
                    Button("Previous") { store.findNext(-1) }.disabled(found?.isEmpty ?? true)
                    Button("Next") { store.findNext(1) }.disabled(found?.isEmpty ?? true)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { setHeight($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $state.isRemovingHistory) { HistoryRemoval(store: store) { state.isRemovingHistory = false } }
        .sheet(isPresented: $state.isNaming) {
            VStack(alignment: .leading) {
                Text("Name this version").font(.headline)
                Text("You can always go back to it, and undo never removes it.").foregroundStyle(.secondary)
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(finish)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { state.isNaming = false }.keyboardShortcut(.cancelAction)
                    Button("Add", action: finish).keyboardShortcut(.defaultAction)
                }
            }.padding().frame(width: 360)
        }
    }

    @ViewBuilder private var serverNotices: some View {
        if let server = store.server, let status = store.status {
            let count = store.unsent
            let unsent = count == 0 ? "" : count == 1 ? " 1 change is not sent yet." : " \(count) changes are not sent yet."
            switch status {
            case .live:
                if !server.canEdit { line("lock", .blue, "You may only read this document.") { EmptyView() } }
            case .opening:
                if !server.isReceived { line("arrow.down.circle", .blue, "Getting the document from \(server.address.host)…") { EmptyView() } }
            case .offline(let reason):
                let what = server.isReceived ? "You can go on, and everything is sent later." : "The document isn’t here yet."
                line("wifi.slash", .orange, "There is no connection to \(server.address.host): \(reason). \(what)\(unsent)") {
                    Button("Try Again") { store.changeServer { $0.retry() } }
                }
            case .failed where server.isGone:
                line("trash", .orange, "The server doesn’t have this document any more. This is your copy of it.\(unsent)") {
                    Button("Put Back…") { Task { await store.services.move(.init(server), NSApp.keyWindow) } }
                }
            case .failed(let reason):
                line("exclamationmark.triangle.fill", .red, "\(server.address.host) says: \(reason).\(unsent)") {
                    Button("Try Again") { store.changeServer { $0.retry() } }
                    if count > 0 { Button("Give Up Changes") { store.changeServer { $0.discard() } } }
                }
            case .loginNeeded(let info): LoginLine(services: store.services, server: server.address, info: info, isWide: true).padding(12).background(.blue.opacity(0.1))
            }
            if server.isInTrash, !server.isGone {
                line("trash", .orange, "This document is in the trash of the server.") {
                    Button("Put Back…") { Task { await store.services.move(.init(server), NSApp.keyWindow) } }
                }
            }
            if server.unclear > 0 {
                line("questionmark.circle.fill", .orange, (server.unclear == 1 ? "The server may already have 1 change from here" : "The server may already have \(server.unclear) changes from here")
                    + ", but it has removed that part of its history. If you send them again, they could be there twice. If you give them up, they could be missing.") {
                    Button("Send Again") { store.changeServer { $0.sendAgain() } }
                    Button("Give Up") { store.changeServer { $0.discardUnclear() } }
                }
            }
            if let problem = server.storageProblem {
                line("externaldrive.badge.exclamationmark", .orange, "Changes that aren’t sent are lost when this window closes: \(problem)") { EmptyView() }
            }
        }
    }

    private func finish() {
        guard state.isNaming else { return }
        store.addSnapshot(name)
        (name, state.isNaming) = ("", false)
    }

    private func line(_ symbol: String, _ color: Color, _ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                buttons().controlSize(.small)
            }.padding(.horizontal, 12).padding(.vertical, 7).background(color.opacity(0.1))
            Divider()
        }
    }
}

/// The documents next to this one, those on servers, and what was opened last
struct FilesView: View {
    let url: URL?
    var address: ServerAddress?
    let recent: [URL]
    let services: Services
    var window: () -> NSWindow? = { nil }
    let open: (URL) -> Void

    var body: some View {
        List {
            if let folder = url?.deletingLastPathComponent() {
                Section(folder.lastPathComponent) { FolderContents(folder: folder, current: url, open: open) }
            }
            ServerList(services: services, current: address, window: window) { open(URL(string: $0.description)!) }
            Section("Recent") {
                ForEach(services.recent, id: \.self) { address in
                    Button { open(URL(string: address.description)!) } label: { DocumentLabel(name: title(of: address), isCurrent: address == self.address, isOnServer: true) }
                        .buttonStyle(.plain).help(address.title)
                }
                ForEach(recent.filter(\.isFileURL), id: \.self) { file in FileRow(url: file, isCurrent: file == url, open: open) }
                if recent.isEmpty, services.recent.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            }
        }.listStyle(.sidebar)
    }
}

struct DocumentLabel: View {
    let name: String
    let isCurrent: Bool
    var isOnServer = false

    var body: some View {
        Label(name, systemImage: isOnServer ? "network" : isCurrent ? "doc.text.fill" : "doc.text").fontWeight(isCurrent ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
}

private struct FolderContents: View {
    let folder: URL
    let current: URL?
    let open: (URL) -> Void
    @State private var entries: [(url: URL, isFolder: Bool)]?

    var body: some View {
        // Nothing until it is read, which only happens when it is on the screen
        Group {
            ForEach(entries ?? [], id: \.url) { entry in
                if entry.isFolder { FolderRow(folder: entry.url, current: current, open: open) } else {
                    FileRow(url: entry.url, isCurrent: entry.url.standardizedFileURL == current?.standardizedFileURL, open: open)
                }
            }
            if entries?.isEmpty ?? true { Text(entries == nil ? "…" : "No documents").foregroundStyle(.secondary) }
        }.task(id: folder) {
            let folder = folder
            entries = await Task.detached { read(folder) }.value
        }
    }
}

nonisolated private func read(_ folder: URL) -> [(url: URL, isFolder: Bool)] {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: .skipsHiddenFiles)) ?? []
    let entries = files.compactMap { url -> (url: URL, isFolder: Bool)? in
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isFolder = values?.isDirectory == true && values?.isPackage != true
        return isFolder || url.pathExtension.lowercased() == "binc" ? (url, isFolder) : nil
    }
    return entries.sorted { ($0.isFolder ? 0 : 1, $0.url.lastPathComponent.lowercased()) < ($1.isFolder ? 0 : 1, $1.url.lastPathComponent.lowercased()) }
}

private struct FolderRow: View {
    let folder: URL
    let current: URL?
    let open: (URL) -> Void
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if isExpanded { FolderContents(folder: folder, current: current, open: open) }
        } label: { Label(folder.lastPathComponent, systemImage: "folder") }
    }
}

private struct FileRow: View {
    let url: URL
    let isCurrent: Bool
    let open: (URL) -> Void

    var body: some View {
        Button { open(url) } label: {
            DocumentLabel(name: url.deletingPathExtension().lastPathComponent, isCurrent: isCurrent)
        }.buttonStyle(.plain).help(url.path)
    }
}
