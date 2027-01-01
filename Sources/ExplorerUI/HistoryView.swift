import Binc
import ExplorerCore
import SwiftUI

/// All changes, or only the named versions, and what each of them did. The one that is chosen is shown in the whole window.
struct HistoryView: View {
    let store: Store
    @State private var isOnlyVersions = false
    @State private var comparison = Store.Comparison.change

    var body: some View {
        let history = store.history
        let entries = isOnlyVersions ? history.filter { $0.kind == .snapshot } : history
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("", selection: $isOnlyVersions) {
                    Text("All changes").tag(false)
                    Text("Versions").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Now") { store.show(nil) }.disabled(store.past == nil)
            }.controlSize(.small).padding(12)
            if entries.isEmpty { Note(isOnlyVersions ? "No version has a name yet. File > Name This Version… adds one." : "Nothing has happened yet.").padding(12) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    // The last one first. There can be very many, and only those that are visible are read.
                    ForEach(0..<entries.count, id: \.self) { index in
                        ChangeRow(store: store, change: entries[entries.count - 1 - index])
                    }
                }.id(isOnlyVersions)
            }
            if let change = store.past?.change {
                Divider()
                Details(store: store, change: change, comparison: $comparison).frame(maxHeight: 280)
            }
        }
    }
}

private struct ChangeRow: View {
    let store: Store
    let change: BincDocument.Change

    var body: some View {
        let isSelected = store.past?.change == change
        Button { store.show(isSelected ? nil : change) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: change.kind == .snapshot ? "flag.fill" : "circle.fill").font(.system(size: change.kind == .snapshot ? 10 : 5))
                    .foregroundStyle(change.kind == .snapshot ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary)).frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.document.describe(change)).lineLimit(2).fontWeight(change.kind == .snapshot ? .semibold : .regular)
                    let facts = [change.author, change.time?.formatted(date: .abbreviated, time: .shortened)].compactMap(\.self)
                    if !facts.isEmpty { Text(facts.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                Text("\(change.end)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.clear)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// What is different
private struct Details: View {
    let store: Store
    let change: BincDocument.Change
    @Binding var comparison: Store.Comparison
    /// Comparing takes a while in a large document, so it is only done once
    @State private var found: [Difference] = []

    private struct Key: Equatable {
        let change: BincDocument.Change
        let comparison: Store.Comparison
        let revision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $comparison) {
                Text("This change").tag(Store.Comparison.change)
                Text("Since last version").tag(Store.Comparison.lastVersion)
                Text("Until now").tag(Store.Comparison.now)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if found.isEmpty { Note("There is no difference.") }
                    ForEach(found) { difference in DifferenceRow(store: store, difference: difference) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .onChange(of: Key(change: change, comparison: comparison, revision: store.revision), initial: true) { found = store.compare(change, comparison) }
    }
}

private struct DifferenceRow: View {
    let store: Store
    let difference: Difference

    var body: some View {
        let (sign, color): (String, Color) = switch difference.kind {
        case .added: ("plus.circle.fill", .green)
        case .removed: ("minus.circle.fill", .red)
        case .changed: ("pencil.circle.fill", .orange)
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: sign).foregroundStyle(color).font(.caption)
            VStack(alignment: .leading, spacing: 1) {
                if store.node(difference.node) != nil {
                    Button(difference.title) { store.select([difference.node]) }.buttonStyle(.plain)
                } else {
                    Text(difference.title)
                }
                if difference.old != nil || difference.new != nil {
                    let old = Text(difference.old ?? "").strikethrough().foregroundStyle(.secondary)
                    let arrow = Text(difference.old == nil ? "" : " → ").foregroundStyle(.secondary)
                    Text("\(old)\(arrow)\(difference.new ?? "nothing")").font(.caption).lineLimit(4).textSelection(.enabled)
                }
            }
        }
    }
}

/// Asks which part of the history should go, and says what that is
struct HistoryRemoval: View {
    let store: Store
    let close: () -> Void
    @State private var choice = Choice.everything
    @State private var version: Int?
    @State private var found: Found?
    @State private var error: String?

    private enum Choice { case everything, year, month, version }
    private enum Found { case nothing, some(Compaction) }

    private var versions: [BincDocument.Change] { store.history.filter { $0.kind == .snapshot }.reversed() }

    private var limit: Compaction.Limit {
        // The same one during the whole day, or it would be looked for again and again
        let today = Calendar.current.startOfDay(for: .now)
        return switch choice {
        case .everything: .everything
        case .year: .time(Calendar.current.date(byAdding: .year, value: -1, to: today)!)
        case .month: .time(Calendar.current.date(byAdding: .month, value: -1, to: today)!)
        case .version: .revision(version ?? 0)
        }
    }

    var body: some View {
        let versions = versions
        VStack(alignment: .leading, spacing: 10) {
            Text("Remove old history").font(.headline)
            Picker("Remove", selection: $choice) {
                Text("All of it").tag(Choice.everything)
                Text("What is older than a year").tag(Choice.year)
                Text("What is older than a month").tag(Choice.month)
                if !versions.isEmpty { Text("What is before a version").tag(Choice.version) }
            }
            if choice == .version {
                Picker("Version", selection: $version) { ForEach(versions, id: \.start) { Text(store.document.describe($0)).tag(Optional($0.start)) } }
            }
            Group {
                if let error { Note(error, isWarning: true) } else {
                    switch found {
                    case nil: ProgressView().controlSize(.small)
                    case .nothing?: Text("There is nothing to remove.")
                    case .some(let result)?: Text(Self.describe(result)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            Label {
                Text("Nobody can undo this. The states before can’t be shown any more, and what was removed from the document by then is gone for good. The document stays as it is now\(store.document.url == nil ? "" : ", and is saved").")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive, action: remove).disabled(compaction == nil)
            }
        }
        .padding().frame(width: 440)
        .onAppear { version = versions.first?.start }
        .task(id: limit) {
            (found, error) = (nil, nil)
            do {
                let result = try await Compaction.make(store.document.data, limit)
                if !Task.isCancelled { found = result.map(Found.some) ?? .nothing }
            } catch { if !Task.isCancelled { self.error = store.text(of: error) } }
        }
    }

    private var compaction: Compaction? { if case .some(let result)? = found { result } else { nil } }

    static func describe(_ result: Compaction) -> String {
        let all = result.removed + result.kept
        var text = result.kept == 0 ? "All \(all.formatted()) changes and versions are removed from the history."
            : "\(result.removed.formatted()) of \(all.formatted()) changes and versions are removed from the history."
        if !result.versions.isEmpty {
            let more = result.versions.count - 5
            text += " \(result.versions.count == 1 ? "This version goes" : "These versions go") as well: "
                + result.versions.suffix(5).reversed().map { "“\($0)”" }.joined(separator: ", ") + (more > 0 ? ", and \(more) more." : ".")
        }
        func size(_ count: Int) -> String { count.formatted(.byteCount(style: .file)) }
        return text + " The file has \(size(result.oldSize)) now, and \(size(result.newSize)) then."
    }

    private func remove() {
        guard let compaction else { return }
        close()
        store.attempt { try store.use(compaction) }
    }
}
