import AppKit
import SwiftUI

/// Small rich text editor shared by the header, footer and footnote sheets.
@MainActor
class RichTextModel: NSObject, ObservableObject, NSTextViewDelegate {
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 110))
    let undo = UndoManager()
    var textChanged = false
    @Published private(set) var run = RunProps.base
    @Published private(set) var alignment = "left"

    init(label: String) {
        super.init()
        let layout = DecoratedLayoutManager()
        layout.delegate = layout
        layout.trailing = { [weak self] in self.flatMap { $0.text.textStorage?.isLastParagraphEmpty == true ? $0.text.typingAttributes : nil } }
        text.textContainer?.replaceLayoutManager(layout)
        text.delegate = self
        text.isRichText = true
        text.importsGraphics = false
        text.allowsUndo = true
        text.usesFontPanel = false
        text.usesRuler = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.appearance = NSAppearance(named: .aqua)
        text.backgroundColor = .white
        text.setAccessibilityLabel(label)
    }

    /// Shows `content`, or an empty text with `base` formatting.
    func load(_ content: (text: NSAttributedString, trailing: Attributes)?, base: Attributes) {
        text.textStorage?.setAttributedString(content?.text ?? NSAttributedString())
        if text.string.isEmpty { text.typingAttributes = content.flatMap { $0.trailing.isEmpty ? nil : $0.trailing } ?? base }
        undo.removeAllActions()
        textChanged = false
        refresh()
    }

    var contents: (text: NSAttributedString, trailing: Attributes) {
        let s = NSAttributedString(attributedString: text.textStorage!)
        return (s, s.isLastParagraphEmpty ? plain(text.typingAttributes) : [:])
    }

    func plain(_ a: Attributes) -> Attributes { a.filter { ![.scField, .attachment, .scImageAlt, .scSymbol, .scTab].contains($0.key) } }

    private var current: Attributes {
        let r = text.selectedRange()
        return r.length > 0 ? text.textStorage!.attributes(at: r.location, effectiveRange: nil) : text.typingAttributes
    }

    private func change(_ range: NSRange, _ f: (inout Attributes) -> Void) {
        if range.length > 0, text.shouldChangeText(in: range, replacementString: nil) {
            text.textStorage!.enumerateAttributes(in: range) { a, r, _ in
                var a = a
                f(&a)
                text.textStorage!.setAttributes(a, range: r)
            }
            text.didChangeText()
        }
        var t = text.typingAttributes
        f(&t)
        text.typingAttributes = t
        refresh()
    }

    func format(_ f: (inout RunProps) -> Void) {
        change(text.selectedRange()) { a in
            var p = RunProps(a)
            f(&p)
            p.apply(to: &a)
        }
    }

    func align(_ v: String) {
        change((text.string as NSString).paragraphRange(for: text.selectedRange())) { a in
            var p = ParaProps(a)
            p.alignment = v
            p.apply(to: &a)
        }
        textChanged = true
    }

    func insert(_ s: NSAttributedString) {
        let r = text.selectedRange()
        guard text.shouldChangeText(in: r, replacementString: s.string) else { return }
        text.textStorage!.replaceCharacters(in: r, with: s)
        text.didChangeText()
        text.setSelectedRange(NSRange(location: r.location + s.length, length: 0))
        text.window?.makeFirstResponder(text)
    }

    private func refresh() {
        run = RunProps(current)
        alignment = ParaProps(current).alignment ?? "left"
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }
    func textDidChange(_ notification: Notification) { textChanged = true }
    func textViewDidChangeSelection(_ notification: Notification) { refresh() }
    func textView(_ v: NSTextView, shouldChangeTypingAttributes old: [String: Any], toAttributes new: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] { plain(new) }
}

/// Bold, italic and size controls for a `RichTextModel`.
struct RichTextControls: View {
    @ObservedObject var model: RichTextModel

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { model.run.bold == true }, set: { v in model.format { $0.bold = v } })) { Image(systemName: "bold") }
                .help("Bold").accessibilityLabel("Bold")
            Toggle(isOn: Binding(get: { model.run.italic == true }, set: { v in model.format { $0.italic = v } })) { Image(systemName: "italic") }
                .help("Italic").accessibilityLabel("Italic")
            Stepper("Size: \(Double(model.run.size ?? 11).formatted())", onIncrement: { model.format { $0.size = min(72, $0.size! + 1) } },
                    onDecrement: { model.format { $0.size = max(6, $0.size! - 1) } })
        }
        .toggleStyle(.button)
    }
}

struct RichTextBox: NSViewRepresentable {
    let text: NSTextView
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView()
        s.hasVerticalScroller = true
        s.documentView = text
        return s
    }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}

struct LossWarning: View {
    let subject: String
    let losses: Set<String>
    var body: some View {
        if !losses.isEmpty {
            Label("Editing this \(subject) would remove or change: \(losses.sorted().joined(separator: ", ")).", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
