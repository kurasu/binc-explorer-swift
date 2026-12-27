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
