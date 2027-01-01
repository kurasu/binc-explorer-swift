import Binc
import ExplorerCore
import SwiftUI

/// Everything about the selected node: a form if it has a type that applications share, and all values
struct NodeView: View {
    let store: Store
    @AppStorage("showsAllValues") private var showsAllValues = false

    var body: some View {
        let node = store.selected
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if store.selection.count > 1 {
                    Text("\(store.selection.count) nodes are selected").font(.headline)
                    Button("Remove Them") { store.removeNodes(store.selectedNodes) }.disabled(!store.isEditable)
                    Note("This shows the first one.")
                    Divider()
                }
                Head(store: store, node: node)
                let form = FormType(rawValue: node.type ?? "")
                if form != nil {
                    Picker("", selection: $showsAllValues) {
                        Text(form!.title).tag(false)
                        Text("All values").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().padding(.vertical, 4)
                }
                if let form, !showsAllValues { form.view(store, node) } else { AllValues(store: store, node: node) }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Name, type and tags
private struct Head: View {
    let store: Store
    let node: Node
    @State private var tag = ""

    var body: some View {
        let path = node.ancestors.reversed()
        if !path.isEmpty {
            Flow(spacing: 3) {
                ForEach(path) { parent in
                    Button(parent.title.prefix(30) + " ›") { store.select(parent) }.buttonStyle(.link).font(.caption)
                }
            }
        }
        Row("Name") {
            CommitField(store: store, text: node.name, prompt: "No name", isText: true) { name, base in try store.setName(of: node, to: name, from: base) }.id(store.viewID(node))
        }
        Row("Type") {
            HStack(spacing: 4) {
                CommitField(store: store, text: node.type ?? "", prompt: node.typeID == 0 ? "No type" : node.typeName) { type, _ in set(type: type) }.id(store.viewID(node))
                Menu {
                    ForEach(Kind.common, id: \.0) { type, title in Button(title) { set(type: type) } }
                    Divider()
                    ForEach(Set(store.shown.types.values).subtracting(Kind.common.map(\.0)).sorted().prefix(100), id: \.self) { type in
                        Button(type) { set(type: type) }
                    }
                } label: { Label("Types", systemImage: "list.bullet").labelStyle(.iconOnly) }
                .menuStyle(.borderlessButton).fixedSize().disabled(!store.isEditable).help("Types that are used")
            }
        }
        Row("Tags") {
            Flow {
                ForEach(node.tags.sorted(), id: \.self) { tag in
                    HStack(spacing: 2) {
                        Text(tag)
                        if store.isEditable { RemoveButton("Remove the tag \(tag)") { store.edit { node.tags.remove(tag) } } }
                    }.padding(.horizontal, 7).padding(.vertical, 2).background(.tint.opacity(0.15), in: .capsule)
                }
                if store.isEditable {
                    TextField("Add tag", text: $tag).textFieldStyle(.plain).frame(width: 90).padding(.vertical, 2).onSubmit {
                        let new = tag.trimmingCharacters(in: .whitespaces)
                        if !new.isEmpty { store.edit { _ = node.tags.insert(new) } }
                        tag = ""
                    }.id(store.viewID(node))
                } else if node.tags.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
            }
        }
        if node.id != 0 { Row("Id") { Text(isPreliminary(node.id) ? "The server hasn’t given it one yet" : String(node.id)).foregroundStyle(.secondary).textSelection(.enabled) } }
    }

    private func set(type: String) { store.edit { if type != node.type ?? "" { node.type = type.isEmpty ? nil : type } } }
}

/// The attributes as they are in the file
struct AllValues: View {
    let store: Store
    let node: Node
    @State private var isAdding = false

    var body: some View {
        Heading("Values") {
            if store.isEditable {
                Button("Add…") { isAdding = true }.popover(isPresented: $isAdding, arrowEdge: .leading) {
                    NewValue(store: store, node: node) { isAdding = false }
                }
            }
        }
        let attributes = node.attributes
        if attributes.isEmpty { Note("There are none.") }
        // Somebody can have thousands
        ForEach(attributes.prefix(300), id: \.viewID) { attribute in AttributeRow(store: store, node: node, attribute: attribute).id("\(store.viewID(node)) \(attribute.viewID)") }
        if attributes.count > 300 { Note("and \(attributes.count - 300) more, which are not shown") }
    }
}

private struct AttributeRow: View {
    let store: Store
    let node: Node
    let attribute: Node.Attribute

    var body: some View {
        Row(attribute.name ?? "#\(attribute.id)") {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) { editor }.frame(maxWidth: .infinity, alignment: .leading)
                if store.isEditable { RemoveButton("Remove \(attribute.name ?? "it")") { set(nil) } }
            }
        }
    }

    private func set(_ value: Value?) { store.attempt { try trySet(value) } }

    private func trySet(_ value: Value?) throws {
        try store.tryEdit {
            if let name = attribute.name, let value { try node.setKeepingUnit(name, to: value) } else { node[id: attribute.id] = value }
        }
    }

    @ViewBuilder private var editor: some View {
        let value = attribute.value
        switch value {
        case .bool(let isOn): Toggle("", isOn: Binding(get: { isOn }, set: { set(.bool($0)) })).labelsHidden().disabled(!store.isEditable)
        case .reference(let reference):
            if let name = attribute.name { ReferenceEditor(store: store, node: node, name: name) } else { ReferenceLink(store: store, reference: reference) }
        case .image:
            if let name = attribute.name { ImageEditor(store: store, node: node, name: name) } else { Picture(value: value, largest: 200) }
        case .data(let data):
            Text("\(data.count) bytes").textSelection(.enabled)
            HStack {
                Button("Save…") { saveFile(data, name: attribute.name ?? "data", store) }
                if store.isEditable, let name = attribute.name {
                    Button("Replace…") {
                        if let url = chooseFile(message: "Choose a file with the new contents.") { store.setFile(url, of: node, name, isImage: false) }
                    }
                }
            }.controlSize(.small)
        case .array(let array):
            Text(store.shown.describe(value, unit: attribute.unit)).textSelection(.enabled)
            if array.isPicture { Picture(value: value, largest: 200) } else { ArrayTable(table: ArrayExcerpt(array)) }
        case .text(let text):
            if let name = attribute.name { TextValueField(store: store, node: node, name: name, isLong: true, keepsEmpty: true) }
            Text(text.shown).textSelection(.enabled)
            let formats = Set(text.runs.flatMap(\.formats.keys)).sorted()
            if !formats.isEmpty { Note("Formats: \(formats.joined(separator: ", "))") }
        default:
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                let type = ValueType(value)!
                let isLong = type == .string && (value.description.count > 60 || value.description.contains("\n"))
                if type == .string, let name = attribute.name {
                    TextValueField(store: store, node: node, name: name, isLong: isLong, keepsEmpty: true)
                } else {
                    CommitField(store: store, text: value.description, isLong: isLong) { text, _ in try trySet(type.read(text)) }.help(type.title)
                }
                if type.isNumber, let name = attribute.name {
                    CommitField(store: store, text: attribute.unit ?? "", prompt: "Unit") { unit, _ in
                        let unit = unit.trimmingCharacters(in: .whitespaces)
                        try store.tryEdit { try node.set(name, to: value, unit: unit.isEmpty ? nil : unit) }
                    }.frame(width: 64).help("What it is measured in, such as kg, Cel or EUR")
                }
            }
        }
    }
}

extension FormattedText {
    /// Only the formats that everybody understands
    @MainActor var shown: AttributedString {
        runs.reduce(into: AttributedString()) { result, run in
            var part = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            for (names, value) in [(["strong", "bold"], .stronglyEmphasized), (["emphasis", "italic"], .emphasized), (["code"], .code)] as [([String], InlinePresentationIntent)]
            where names.contains(where: { run.formats[$0] == .bool(true) }) { intent.insert(value) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            // It only looks like one, because the address could be anything
            if run.formats["link"] != nil { part.underlineStyle = .single }
            result += part
        }
    }
}

private struct ArrayTable: View {
    let table: ArrayExcerpt

    var body: some View {
        if table.rows.isEmpty { Note("It is empty.") } else {
            ScrollView(.horizontal) {
                Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, element in Text(element) }
                            if table.hasMoreColumns { Text("…") }
                        }
                    }
                    if table.hasMoreRows { GridRow { Text("…") } }
                }.font(.caption.monospacedDigit()).padding(6).textSelection(.enabled)
            }.background(.quinary, in: .rect(cornerRadius: 4))
        }
    }
}

/// Asks for a new attribute
private struct NewValue: View {
    let store: Store
    let node: Node
    let close: () -> Void
    @State private var name = ""
    @State private var type = ValueType.string
    @State private var text = ""
    @State private var isOn = false
    @State private var unit = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                Menu {
                    ForEach(Set(store.shown.attributes.values).subtracting(node.attributes.compactMap(\.name)).sorted().prefix(100), id: \.self) { known in
                        Button(known) { name = known }
                    }
                } label: { Label("Names", systemImage: "list.bullet").labelStyle(.iconOnly) }.menuStyle(.borderlessButton).fixedSize()
            }
            Picker("Type", selection: $type) { ForEach(ValueType.allCases) { Text($0.title).tag($0) } }
            if type == .bool {
                Toggle("Yes", isOn: $isOn)
            } else if type == .reference {
                NodeChooser(store: store, wanted: nil) { add(.reference($0)) }
            } else if !type.isChosen {
                TextField(type == .time ? "2027-01-11 18:00" : "Value", text: $text).textFieldStyle(.roundedBorder).onSubmit(add)
                if type.isNumber { TextField("Unit, such as kg or EUR", text: $unit).textFieldStyle(.roundedBorder).onSubmit(add) }
            }
            if let error { Note(error, isWarning: true) }
            if type != .reference {
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                    Button(type.isChosen ? "Choose File…" : "Add", action: add).keyboardShortcut(.defaultAction).disabled(name.isEmpty)
                }
            }
        }.padding().frame(width: 320)
    }

    private func add() {
        if type == .image || type == .binary {
            guard let url = chooseFile(message: "Choose the file for \(name).") else { return }
            store.setFile(url, of: node, name, isImage: type == .image)
            return close()
        }
        do { add(type == .bool ? .bool(isOn) : try type.read(text)) } catch { self.error = store.text(of: error) }
    }

    private func add(_ value: Value) {
        let name = name.trimmingCharacters(in: .whitespaces), unit = unit.trimmingCharacters(in: .whitespaces)
        do {
            if name.isEmpty { throw "Write a name first" as TypingError }
            if node[name] != nil { throw "There is a value with this name already" as TypingError }
            try store.tryEdit { try node.set(name, to: value, unit: type.isNumber && !unit.isEmpty ? unit : nil) }
            close()
        } catch { self.error = store.text(of: error) }
    }
}

/// Nodes with fields, which stay the same when the server gives a new node its id
struct StableNodes<Content: View>: View {
    private struct Entry: Identifiable { let id: Int, node: Node }
    let store: Store
    let nodes: [Node]
    @ViewBuilder let content: (Node) -> Content

    var body: some View { ForEach(nodes.map { Entry(id: store.viewID($0), node: $0) }) { content($0.node) } }
}

extension Node.Attribute {
    /// Its id can change when the server confirms it
    fileprivate var viewID: String { name ?? "\(id)" }
}
