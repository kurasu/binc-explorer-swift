import Binc
import ExplorerCore
import SwiftUI

/// The comments on the selected node, or all of them
struct CommentsView: View {
    let store: Store
    @State private var isAll = false
    @State private var showsResolved = true

    var body: some View {
        let node = store.selected
        let document = store.shown
        let all = isAll ? document.comments : node.comments
        // An answer to something that was removed stands alone
        let first = all.filter { ($0.answered?.isRemoved ?? true) && (showsResolved || !$0.isResolved) }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("", selection: $isAll) {
                    Text("This node").tag(false)
                    Text("All").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Toggle("Resolved", isOn: $showsResolved)
            }.controlSize(.small).padding(12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if first.isEmpty { Note(isAll ? "There are no comments." : "There are no comments on “\(node.title)”.") }
                    ForEach(first) { comment in
                        if isAll {
                            Button(comment.node.title) { store.select(comment.node) }.buttonStyle(.link).font(.caption).lineLimit(1)
                        }
                        Thread(store: store, comment: comment)
                    }
                }.padding(.horizontal, 12).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
            }
            if store.isEditable {
                Divider()
                Composer(store: store, prompt: "Comment on “\(node.title.prefix(30))”", text: draft(node.id)) { text in
                    store.edit { try node.addComment(text, author: store.author) } != nil
                }.padding(12)
            }
        }
    }

    /// What was typed but not sent stays with its node
    private func draft(_ id: Int) -> Binding<String> {
        Binding(get: { store.drafts[id] ?? "" }, set: { store.drafts[id] = $0.isEmpty ? nil : $0 })
    }
}

private struct Composer: View {
    let store: Store
    let prompt: String
    @Binding var text: String
    /// Returns whether it was sent
    let send: (String) -> Bool

    var body: some View {
        HStack(alignment: .bottom) {
            TextField(prompt, text: $text, axis: .vertical).lineLimit(1...6).textFieldStyle(.roundedBorder).onSubmit(finish)
            Button("Send", systemImage: "arrow.up.circle.fill", action: finish).labelStyle(.iconOnly).buttonStyle(.borderless).imageScale(.large)
                .disabled(isEmpty)
        }
    }

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    private func finish() { if !isEmpty, send(text.trimmingCharacters(in: .whitespacesAndNewlines)) { text = "" } }
}

private struct Thread: View {
    let store: Store
    let comment: BincDocument.Comment
    @State private var isAnswering = false
    @State private var answer = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CommentRow(store: store, comment: comment)
            // Answers to answers are in the same list
            ForEach(answers) { answer in CommentRow(store: store, comment: answer).padding(.leading, 14) }
            if store.isEditable {
                if isAnswering {
                    Composer(store: store, prompt: "Answer", text: $answer) { text in
                        isAnswering = store.edit { try comment.node.addComment(text, author: store.author, answering: comment) } == nil
                        return !isAnswering
                    }
                } else {
                    HStack {
                        Button("Answer") { isAnswering = true }
                        Button(comment.isResolved ? "Reopen" : "Resolve") { store.edit { try comment.isResolved ? comment.reopen() : comment.resolve() } }
                    }.buttonStyle(.link).font(.caption)
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.quinary, in: .rect(cornerRadius: 7))
        .opacity(comment.isResolved ? 0.6 : 1)
    }

    private var answers: [BincDocument.Comment] {
        var result: [BincDocument.Comment] = []
        var next = comment.answers
        while let first = next.popLast() {
            result.append(first)
            next += first.answers
        }
        return result.sorted { $0.id < $1.id }
    }
}

private struct CommentRow: View {
    let store: Store
    let comment: BincDocument.Comment
    @State private var isEditing = false
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(comment.author ?? "Somebody").fontWeight(.semibold)
                if let time = comment.time { Text(time.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary) }
                if comment.edited != nil { Text("edited").foregroundStyle(.tertiary) }
                if comment.isResolved { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Resolved") }
                Spacer()
                if store.isEditable {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Edit") { (text, isEditing) = (comment.text, true) }
                        Button("Remove", role: .destructive) { store.edit { try comment.remove() } }
                    }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }.font(.caption).lineLimit(1)
            if isEditing {
                Composer(store: store, prompt: "", text: $text) { text in
                    isEditing = store.edit { try comment.setText(text) } == nil
                    return !isEditing
                }.onExitCommand { isEditing = false }
            } else {
                Text(comment.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
