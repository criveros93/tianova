import SwiftUI

struct FootnoteSheet: View {
    @ObservedObject var model: RichTextModel
    let title: String
    let losses: Set<String>
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            RichTextControls(model: model)
            RichTextBox(text: model.text).frame(width: 520, height: 110).border(.separator)
            LossWarning(subject: "footnote", losses: losses)
            HStack {
                Spacer()
                Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction)
                Button("OK") { done(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}

struct CommentSheet: View {
    let title: String
    @State var text: String
    let done: (String?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextEditor(text: $text).font(.body).frame(width: 380, height: 110).border(.separator).focused($focused)
                .accessibilityLabel("Comment text")
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("OK") { done(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .onAppear { focused = true }
    }
}

/// Side panel with the document's comments and tracked changes.
struct ReviewPanel: View {
    @ObservedObject var editor: Editor
    let edit: (Int) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                Text("Comments").font(.headline)
                if editor.comments.isEmpty {
                    Text("Select some text and choose Review > Comment to add one.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(editor.comments) { item in card(item) }

                HStack {
                    Text("Changes").font(.headline)
                    Spacer()
                    if !editor.changes.isEmpty {
                        Menu("All") {
                            Button("Accept All") { editor.resolveAll(accept: true) }
                            Button("Reject All") { editor.resolveAll(accept: false) }
                        }
                        .controlSize(.small).fixedSize().accessibilityLabel("Accept or reject all changes")
                    }
                }
                .padding(.top, 8)
                Toggle("Track changes", isOn: Binding(get: { editor.isTracking }, set: { editor.setTracking($0) }))
                    .toggleStyle(.switch).controlSize(.small)
                if editor.changes.isEmpty { Text("No changes to review.").font(.callout).foregroundStyle(.secondary) }
                ForEach(editor.changes) { item in card(item) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.background)
        .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
    }

    private func card(_ item: ChangeItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(Color(nsColor: Editor.color(for: item.mark.author))).frame(width: 7, height: 7)
                Text(item.mark.author.isEmpty ? "Unknown author" : item.mark.author).font(.callout.weight(.semibold)).lineLimit(1)
            }
            Text(item.isDeletion ? "Deleted" : "Inserted").font(.caption).foregroundStyle(.secondary)
                + Text(CommentXML.date(item.mark.date).map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "").font(.caption).foregroundStyle(.secondary)
            Text(item.quote).font(.callout).strikethrough(item.isDeletion).lineLimit(4)
            HStack {
                Button("Accept") { editor.resolve(item, accept: true) }
                Button("Reject") { editor.resolve(item, accept: false) }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { editor.select(item.range) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Go to text") { editor.select(item.range) }
    }

    private func card(_ item: Editor.CommentItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.comment.author.isEmpty ? "Unknown author" : item.comment.author).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Menu {
                    Button("Edit…") { edit(item.id) }
                    Button("Delete") { editor.deleteComment(item.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Comment actions")
            }
            if let d = item.comment.date {
                Text(d.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.quote).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .padding(.leading, 6)
                .overlay(alignment: .leading) { Rectangle().fill(.yellow).frame(width: 2) }
            Text(item.comment.text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture { editor.selectComment(item.id) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Go to text") { editor.selectComment(item.id) }
    }
}
