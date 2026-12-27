import AppKit
import SwiftUI

/// Working copy behind the header and footer sheet.
@MainActor
final class HeaderFooterModel: NSObject, ObservableObject, NSTextViewDelegate {
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 110))
    private let document: DocxDocument
    private let undo = UndoManager()
    private var work: HeaderFooters
    private var textChanged = false
    private var optionsChanged = false
    @Published private(set) var slot: HeaderFooterSlot
    @Published private(set) var run = RunProps.base
    @Published private(set) var alignment = "left"

    init(document: DocxDocument, slot: HeaderFooterSlot) {
        self.document = document
        self.slot = slot
        work = document.headerFooters
        super.init()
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
        text.setAccessibilityLabel("\(slot.kind.rawValue.capitalized) text")
        load()
    }

    var losses: Set<String> { work.slots[slot]?.losses ?? [] }
    var hasEvenPages: Bool { work.differentEvenPages }

    var differentFirstPage: Bool {
        get { work.differentFirstPage }
        set {
            store()
            work.differentFirstPage = newValue
            optionsChanged = true
            show(newValue ? .first : slot.pages == .first ? .all : slot.pages)
        }
    }

    func show(_ pages: HeaderFooterSlot.Pages) {
        store()
        slot.pages = pages
        load()
    }

    /// The edited headers, or nil if nothing changed.
    var result: HeaderFooters? {
        let changed = textChanged || optionsChanged || work.slots.contains { $0.value.edited && document.headerFooters.slots[$0.key]?.edited != true }
        store()
        return changed ? work : nil
    }

    private func load() {
        let base = document.headerFooterAttributes(slot.kind)
        let content = work.slots[slot]
        text.textStorage?.setAttributedString(content?.text ?? NSAttributedString())
        text.typingAttributes = content.flatMap { $0.text.length == 0 ? $0.trailing : nil } ?? (content == nil ? base : text.typingAttributes)
        undo.removeAllActions()
        textChanged = false
        refresh()
    }

    private func store() {
        guard textChanged else { return }
        var c = work.slots[slot] ?? HeaderFooterContent(text: NSAttributedString(), trailing: [:])
        c.text = NSAttributedString(attributedString: text.textStorage!)
        c.trailing = c.text.isLastParagraphEmpty ? plain(text.typingAttributes) : [:]
        c.edited = true
        work.slots[slot] = c
        textChanged = false
        optionsChanged = true
    }

    private func plain(_ a: Attributes) -> Attributes { a.filter { ![.scField, .attachment, .scImageAlt].contains($0.key) } }

    // MARK: Formatting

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

    func insertField(_ instruction: String) {
        let s = PageField.make(instruction, plain(text.typingAttributes)), r = text.selectedRange()
        guard text.shouldChangeText(in: r, replacementString: s.string) else { return }
        text.textStorage!.replaceCharacters(in: r, with: s)
        text.didChangeText()
        text.setSelectedRange(NSRange(location: r.location + 1, length: 0))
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

struct HeaderFooterSheet: View {
    @ObservedObject var model: HeaderFooterModel
    let done: (Bool) -> Void

    private var name: String { model.slot.kind.rawValue.capitalized }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(name).font(.headline)
            HStack {
                if model.differentFirstPage || model.hasEvenPages {
                    Picker("Applies to:", selection: Binding(get: { model.slot.pages }, set: { model.show($0) })) {
                        Text(model.hasEvenPages ? "Odd pages" : model.differentFirstPage ? "Other pages" : "All pages").tag(HeaderFooterSlot.Pages.all)
                        if model.differentFirstPage { Text("First page").tag(HeaderFooterSlot.Pages.first) }
                        if model.hasEvenPages { Text("Even pages").tag(HeaderFooterSlot.Pages.even) }
                    }
                    .fixedSize()
                }
                Spacer()
                Toggle("Different first page", isOn: Binding(get: { model.differentFirstPage }, set: { model.differentFirstPage = $0 }))
            }
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { model.run.bold == true }, set: { v in model.format { $0.bold = v } })) { Image(systemName: "bold") }
                    .help("Bold").accessibilityLabel("Bold")
                Toggle(isOn: Binding(get: { model.run.italic == true }, set: { v in model.format { $0.italic = v } })) { Image(systemName: "italic") }
                    .help("Italic").accessibilityLabel("Italic")
                Stepper("Size: \(Double(model.run.size ?? 11).formatted())", onIncrement: { model.format { $0.size = min(72, $0.size! + 1) } },
                        onDecrement: { model.format { $0.size = max(6, $0.size! - 1) } })
                Picker("Alignment", selection: Binding(get: { model.alignment }, set: { model.align($0) })) {
                    Image(systemName: "text.alignleft").accessibilityLabel("Align Left").tag("left")
                    Image(systemName: "text.aligncenter").accessibilityLabel("Center").tag("center")
                    Image(systemName: "text.alignright").accessibilityLabel("Align Right").tag("right")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Page Number") { model.insertField("PAGE") }
                Button("Page Count") { model.insertField("NUMPAGES") }
            }
            .toggleStyle(.button)
            TextBox(text: model.text).frame(width: 520, height: 110).border(.separator)
            if !model.losses.isEmpty {
                Label("Editing this \(name.lowercased()) would remove or change: \(model.losses.sorted().joined(separator: ", ")).", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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

private struct TextBox: NSViewRepresentable {
    let text: NSTextView
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView()
        s.hasVerticalScroller = true
        s.documentView = text
        return s
    }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
