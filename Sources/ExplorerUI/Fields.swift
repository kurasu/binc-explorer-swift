import AppKit
import Binc
import ExplorerCore
import SwiftUI

/// A line with a label
struct Row<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing).frame(width: 92, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct Heading<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content = { EmptyView() }) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            content.controlSize(.small)
        }.padding(.top, 8)
    }
}

/// Something to know about a value, or what is wrong with it
struct Note: View {
    let text: String
    var isWarning = false
    init(_ text: String, isWarning: Bool = false) { (self.text, self.isWarning) = (text, isWarning) }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .textSelection(.enabled).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
    }
}

/// A field for text. What was typed gets into the document at the end, when Return is pressed or the cursor leaves it. What isn't possible
/// stays in the field, with the reason below it. **Give it an `id` of the node and the attribute,** or it would keep what was typed.
///
/// If somebody else changes a text in the meantime, the field shows both, and `commit` gets the text with which it has started as well.
/// Anything else, such as a number, has only one of the values in the end, so the field says that there is another one.
struct CommitField: View {
    let store: Store
    let text: String
    var prompt = ""
    var isLong = false
    /// Whether the changes of two people can both be in it
    var isText = false
    let commit: (_ new: String, _ base: String) throws -> Void

    @State private var draft: String?
    /// What was in the document when somebody started to type, with everything from others that is in `draft` already
    @State private var base = ""
    @State private var selection: TextSelection?
    @State private var error: String?
    @State private var id = UUID()
    @FocusState private var isFocused: Bool

    private var typed: Binding<String> {
        Binding(get: { draft ?? text }, set: { new in
            if new == draft ?? text { return }
            if draft == nil { base = text }
            draft = new
            store.isEditing(id) { finish() }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if isLong {
                TextEditor(text: typed, selection: $selection).font(.body).scrollContentBackground(.hidden).padding(.horizontal, 1).padding(.vertical, 4)
                    .frame(minHeight: 58, maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                    .background(.background, in: .rect(cornerRadius: 5)).overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary) }
                    .focused($isFocused)
                    // The label is next to the first line
                    .alignmentGuide(.firstTextBaseline) { _ in 17 }
            } else {
                TextField(prompt, text: typed, selection: $selection).textFieldStyle(.roundedBorder).focused($isFocused).onSubmit(finish)
            }
            if let error { Note(error, isWarning: true) }
            if draft != nil, !isText, text != base { Note("Somebody else has changed this to “\(text)”. Return replaces it, and Escape keeps it.", isWarning: true) }
        }
        .onExitCommand { (draft, error) = (nil, nil) }
        .onChange(of: isFocused) { if !isFocused { finish() } }
        .onChange(of: text) { merge() }
        .onChange(of: draft) { merge() }
        .disabled(!store.isEditable)
    }

    /// Show what others have changed while somebody types
    private func merge() {
        guard isText, let draft, text != base else { return }
        // Whoever is in the middle of a letter, such as in Japanese, finishes that first
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.hasMarkedText() { return }
        let merge = TextMerge(base: base, mine: draft, theirs: text)
        (self.draft, base) = (merge.text, text)
        if case .selection(let range)? = selection?.indices, range.upperBound <= draft.endIndex, let new = Range(merge.selection(NSRange(range, in: draft)), in: merge.text) {
            selection = new.isEmpty ? TextSelection(insertionPoint: new.lowerBound) : TextSelection(range: new)
        }
        store.hasMerged()
    }

    private func finish() {
        store.hasFinished(id)
        guard let draft else { return }
        do {
            if draft != base { try commit(draft, base) }
            (self.draft, error) = (nil, nil)
        } catch { self.error = store.text(of: error) }
    }
}

/// A text of a node. Without any characters, the attribute is removed.
struct TextValueField: View {
    let store: Store
    let node: Node
    let name: String
    var prompt = ""
    var isLong = false
    /// What the text has to be like
    var keepsEmpty = false

    var body: some View {
        // The node is the same after an edit, so this is what draws it again
        let _ = store.revision
        let value = node[name]
        CommitField(store: store, text: node[name, default: ""], prompt: prompt, isLong: isLong, isText: true) { new, base in
            try store.tryEdit {
                // A whole string says more in the history, and nobody else changes a file
                if store.server == nil, case .string? = node[name], keepsEmpty || !new.isEmpty { return try node.set(name, to: new) }
                try node.setCharacters(of: name, to: new, from: base, keepsEmpty: keepsEmpty)
            }
        }
        .id("\(store.viewID(node)) \(name)")
        if let value, String(bincValue: value) == nil { OtherValue(store: store, value: value) }
    }
}

/// A value that doesn't fit into its field. It stays in the document until something else is typed.
struct OtherValue: View {
    let store: Store
    let value: Value
    var body: some View { Note("There is something else in it: \(store.shown.describe(value))", isWarning: true) }
}

/// A time that can be typed, or chosen in a calendar
struct TimeField: View {
    let store: Store
    let node: Node
    let name: String
    let use: TimeUse
    /// What happens with the new time, if it isn't just stored
    var set: ((Time?) throws -> Void)?

    @State private var isChoosing = false

    var body: some View {
        let _ = store.revision
        let value = node[name]
        let time = node.time(name, use)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            CommitField(store: store, text: time.map(Self.typed) ?? "", prompt: use.examples) { text, _ in
                let text = text.trimmingCharacters(in: .whitespaces)
                try store(text.isEmpty ? nil : use.read(text))
            }
            .id("\(store.viewID(node)) \(name)")
            if use == .planned || use == .birthday {
                Button("Choose a day", systemImage: "calendar") { isChoosing = true }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(!store.isEditable)
                    .popover(isPresented: $isChoosing) { TimeChooser(time: time, hasClock: use == .planned) { time in store.attempt { try store(time) } } }
            }
        }
        if let time, time.kind == .clock {
            if let zone = time.zone {
                if TimeZone(identifier: zone) == nil { Note("Nobody here knows the time zone \(zone).", isWarning: true) }
            } else {
                HStack(spacing: 6) {
                    Note("The same time everywhere.")
                    let own = TimeZone.current.identifier
                    if store.isEditable, let new = try? Time(kind: .clock, value: time.value, zone: own) {
                        Button("Use \(own)") { store.attempt { try store(new) } }.buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        if let value, time == nil { OtherValue(store: store, value: value) }
    }

    private func store(_ time: Time?) throws {
        if let set { return try set(time) }
        try store.tryEdit { node[name] = time }
    }

    /// As people type it
    static func typed(_ time: Time) -> String {
        guard time.kind == .clock else { return time.description }
        var parts = time.description.replacing("T", with: " ", maxReplacements: 1).split(separator: "[", maxSplits: 1).map(String.init)
        if parts[0].hasSuffix(":00") { parts[0].removeLast(3) }
        return parts.joined(separator: "[")
    }
}

private struct TimeChooser: View {
    let time: Time?
    let hasClock: Bool
    let set: (Time) -> Void
    @State private var date = Date.now
    @State private var isClock = false

    /// The clock in the picker is that of the time, so that nothing is converted
    private static let utc = TimeZone(secondsFromGMT: 0)!

    var body: some View {
        VStack(alignment: .leading) {
            DatePicker("Day", selection: $date, displayedComponents: isClock ? [.date, .hourAndMinute] : .date).datePickerStyle(.graphical).labelsHidden()
            if hasClock { Toggle("At a time", isOn: $isClock) }
        }
        .environment(\.timeZone, Self.utc)
        .environment(\.calendar, { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = Self.utc; return calendar }())
        .padding()
        .onAppear {
            // What a clock shows now, or in the time that is there
            let shown = time ?? Time.clock(.now, in: .current)
            date = (try? Time(kind: shown.kind == .clock ? .clock : .day, value: shown.value))?.date(in: Self.utc) ?? .now
            isClock = time?.kind == .clock
        }
        .onChange(of: date) { change() }
        .onChange(of: isClock) { change() }
    }

    private func change() {
        let clock = Time.clock(date, in: Self.utc)
        let zone = time?.kind == .clock ? time?.zone : TimeZone.current.identifier
        // Without seconds, which the picker doesn't show
        let new = isClock ? try? Time(kind: .clock, value: clock.value / 60000 * 60000, zone: zone) : Time.day(of: date, in: Self.utc)
        if let new, new != time { set(new) }
    }
}

/// A text that is one of a list. Any other is shown as it is, and can only be replaced.
struct Choice: View {
    let store: Store
    let current: String?
    /// What it is called if there is none, or `nil` if there always is one
    let none: String?
    let options: [(String, String)]
    let set: (String?) -> Void

    var body: some View {
        let known = options.first { $0.0 == current }?.1
        Menu(current == nil ? none ?? "" : known ?? current!) {
            if let none { Button(none) { set(nil) } }
            ForEach(options, id: \.0) { value, title in Button(title) { set(value) } }
        }
        .fixedSize().foregroundStyle(current != nil && known == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary)).disabled(!store.isEditable)
    }
}

extension Choice {
    /// For an attribute with text
    init(_ store: Store, _ node: Node, _ name: String, none: String, _ options: [(String, String)]) {
        self.init(store: store, current: node[name], none: none, options: options) { value in store.edit { node[name] = value } }
    }
}

// MARK: References

/// What a reference means, as a link, and buttons to change it
struct ReferenceEditor: View {
    let store: Store
    let node: Node
    let name: String
    /// The type of the nodes to choose from
    var wanted: String?
    /// Also changes the name of the node, as for participants
    var chosen: ((Reference) throws -> Void)?
    @State private var isChoosing = false

    var body: some View {
        let reference: Reference? = node[name]
        HStack(spacing: 6) {
            if let reference { ReferenceLink(store: store, reference: reference) }
            if store.isEditable {
                Button(reference == nil ? "Choose…" : "Change…") { isChoosing = true }.controlSize(.small)
                    .popover(isPresented: $isChoosing, arrowEdge: .leading) {
                        NodeChooser(store: store, wanted: wanted) { reference in
                            isChoosing = false
                            store.edit { if let chosen { try chosen(reference) } else { try node.set(name, to: reference) } }
                        }
                    }
                if reference != nil { RemoveButton("Remove the reference") { store.edit { node[name] = nil as Value? } } }
            }
        }
        if let value = node[name], reference == nil { OtherValue(store: store, value: value) }
        if let reference, reference.source != 0 { SourceNote(store: store, source: reference.source) }
    }
}

struct ReferenceLink: View {
    let store: Store
    let reference: Reference

    var body: some View {
        let found = store.follow(reference)
        let title = found.map(\.title) ?? reference.name ?? "Node \(reference.node)"
        if found != nil {
            Button(title) { store.go(to: reference) }.buttonStyle(.link).lineLimit(1).help(store.shown.describe(reference))
        } else {
            Text(title).foregroundStyle(.secondary).lineLimit(1).help("The node can't be found: \(store.shown.describe(reference))")
        }
    }
}

/// Where something is, or why the other document isn't open
struct SourceNote: View {
    let store: Store
    let source: Int

    var body: some View {
        let name = store.shown.sources.first { $0.id == source }.map { $0.name.isEmpty ? $0.address : $0.name } ?? "document \(source)"
        switch store.source(source) {
        case .open: Note("In “\(name)”")
        case .missing: Note("“\(name)” can't be found, so this is the name from before.", isWarning: true)
        case .opening: Note("“\(name)” is being opened…")
        case .failed(let reason): Note("“\(name)” can't be opened: \(reason).", isWarning: true)
        case .needsPermission(let place):
            Note("“\(name)” is outside of the folder of this document: \(place)", isWarning: true)
            Button("Open It for Reading") { store.allowSource(source) }.controlSize(.small)
        }
    }
}

/// A list of nodes to choose from, of this document and of its sources
struct NodeChooser: View {
    let store: Store
    let wanted: String?
    let choose: (Reference) -> Void
    @State private var text = ""
    @State private var isAll = false

    private struct Found: Identifiable {
        let id: String
        let node: Node
        let reference: Reference
        let place: String
    }

    private var found: [Found] {
        let query = Query(text)
        var result: [Found] = []
        func add(_ document: BincDocument, _ source: Int, _ place: String) {
            let nodes = isAll || wanted == nil ? document.root.subtree : document.nodes(type: wanted)
            for node in nodes where node.id != 0 && (query.isEmpty || query.matches([node.title, node.typeName])) {
                if result.count == 200 { return }
                let reference = Reference(node: node.id, source: source, name: node.name)
                result.append(Found(id: "\(source)#\(node.id)", node: node, reference: reference, place: place))
            }
        }
        add(store.shown, 0, "")
        for source in store.shown.sources { if case .open(let other) = store.source(source.id) { add(other, source.id, source.name) } }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find", text: $text).textFieldStyle(.roundedBorder)
            let found = found
            List(found) { entry in
                Button { choose(entry.reference) } label: {
                    HStack {
                        let (name, color) = symbol(of: entry.node)
                        Image(systemName: name).foregroundStyle(Color(nsColor: color)).frame(width: 18)
                        Text(entry.node.title).lineLimit(1)
                        Spacer()
                        Text(entry.place.isEmpty ? entry.node.typeName : entry.place).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                    }.contentShape(.rect)
                }.buttonStyle(.plain)
            }.frame(height: 220)
            if found.isEmpty { Note("Nothing was found.") }
            HStack {
                if wanted != nil { Toggle("All nodes", isOn: $isAll) }
                Spacer()
                // Others couldn't open a file on this computer
                if store.server == nil {
                    Button("From Another File…") {
                        if let url = chooseFile(message: "Choose a binc document with what you want to refer to.") { _ = store.addSource(url) }
                    }
                }
                Button("From a Server…") {
                    Task {
                        let start = store.server.map { $0.address.withoutTrash.folder.title + "/" } ?? "bincs://"
                        let address = await store.services.askForAddress("A document with what you want to refer to", "Add", nil, start: start)
                        if let address { await store.addSource(address) }
                    }
                }
            }.controlSize(.small)
        }.padding().frame(width: 340)
    }
}

struct RemoveButton: View {
    let help: String
    let action: () -> Void
    init(_ help: String, action: @escaping () -> Void) { (self.help, self.action) = (help, action) }

    var body: some View {
        Button(help, systemImage: "xmark.circle.fill", action: action).labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.tertiary).help(help)
    }
}

// MARK: Files

@MainActor
func chooseFile(message: String) -> URL? {
    let panel = NSOpenPanel()
    panel.message = message
    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor
func saveFile(_ data: Data, name: String, _ store: Store) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    guard panel.runModal() == .OK, let url = panel.url else { return }
    store.attempt { try data.write(to: url) }
}

extension EncodedImage {
    var fileExtension: String { [.png: "png", .jpeg: "jpg", .gif: "gif", .webP: "webp"][format] ?? "img" }
}

/// A picture, made small enough to draw. This can take long, so it isn't on the main actor.
nonisolated func decode(_ value: Value, largest: Int) -> (image: CGImage, size: CGSize)? {
    switch value {
    case .image(let image):
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
            // A few bytes can claim to be an enormous image
            max(width, height) <= 1 << 15, width * height <= 1 << 28
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: largest,
            // Cameras store pictures as the sensor has them, with a note on how to turn them
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { ($0, CGSize(width: width, height: height)) }
    case .array(let array):
        guard let (width, height, rgba) = array.pixels(largest: largest), let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)
        return image.map { ($0, CGSize(width: array.shape[1], height: array.shape[0])) }
    default: return nil
    }
}

struct Picture: View {
    let value: Value
    let largest: CGFloat
    @State private var decoded: (image: CGImage, size: CGSize)?
    @State private var hasFailed = false

    var body: some View {
        Group {
            if let decoded {
                let scale = min(1, largest / max(decoded.size.width, decoded.size.height))
                VStack(alignment: .leading, spacing: 3) {
                    Image(decorative: decoded.image, scale: 1).resizable()
                        .frame(width: max(1, decoded.size.width * scale), height: max(1, decoded.size.height * scale)).clipShape(.rect(cornerRadius: 4))
                    Note("\(Int(decoded.size.width)) × \(Int(decoded.size.height))")
                }
            } else if hasFailed {
                Note("The image can't be shown.", isWarning: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: value) {
            let (value, largest) = (value, Int(largest * 2))
            decoded = await Task.detached { decode(value, largest: largest) }.value
            hasFailed = decoded == nil
        }
    }
}

/// An image that can be replaced and removed
struct ImageEditor: View {
    let store: Store
    let node: Node
    let name: String
    var largest: CGFloat = 200

    var body: some View {
        let image: EncodedImage? = node[name]
        if let image { Picture(value: .image(image), largest: largest) }
        HStack {
            if store.isEditable { Button(image == nil ? "Choose…" : "Replace…") { choose() } }
            if let image {
                Button("Save…") { saveFile(image.data, name: "\(name).\(image.fileExtension)", store) }
                if store.isEditable { Button("Remove") { store.edit { node[name] = nil as Value? } } }
            }
        }.controlSize(.small)
        if let value = node[name], image == nil { OtherValue(store: store, value: value) }
    }

    private func choose() {
        guard let url = chooseFile(message: "Choose a PNG, JPEG, GIF or WebP image.") else { return }
        store.setFile(url, of: node, name, isImage: true)
    }
}

extension Store {
    /// Put the contents of a file into an attribute
    func setFile(_ url: URL, of node: Node, _ name: String, isImage: Bool) {
        edit {
            let data = try Data(contentsOf: url)
            try node.set(name, to: isImage ? Value.image(readImage(data)) : Value.data(data))
        }
    }
}

/// Puts views next to each other, and into the next line if there is no space
struct Flow: Layout {
    var spacing: CGFloat = 5

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, places: [CGPoint]) {
        var (x, y, line, longest): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        let places = subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + spacing, 0) }
            defer {
                x += size.width + spacing
                line = max(line, size.height)
                longest = max(longest, x - spacing)
            }
            return CGPoint(x: x, y: y)
        }
        return (CGSize(width: longest, height: y + line), places)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, arrange(bounds.width, subviews).places) {
            view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .unspecified)
        }
    }
}
