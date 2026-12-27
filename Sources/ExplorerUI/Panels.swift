import AppKit
import Binc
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

/// The documents next to this one, and what was opened last
struct FilesView: View {
    let url: URL?
    let recent: [URL]
    let open: (URL) -> Void

    var body: some View {
        List {
            if let folder = url?.deletingLastPathComponent() {
                Section(folder.lastPathComponent) { FolderContents(folder: folder, current: url, open: open) }
            }
            Section("Recent") {
                ForEach(recent, id: \.self) { file in FileRow(url: file, isCurrent: file == url, open: open) }
                if recent.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
            }
        }.listStyle(.sidebar)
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
            Label(url.deletingPathExtension().lastPathComponent, systemImage: isCurrent ? "doc.text.fill" : "doc.text").fontWeight(isCurrent ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }.buttonStyle(.plain).help(url.path)
    }
}
