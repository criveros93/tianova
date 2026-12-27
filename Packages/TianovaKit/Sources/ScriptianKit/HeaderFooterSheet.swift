import AppKit
import SwiftUI

/// Working copy behind the header and footer sheet.
@MainActor
final class HeaderFooterModel: RichTextModel {
    private let document: DocxDocument
    private var work: HeaderFooters
    private var optionsChanged = false
    @Published private(set) var slot: HeaderFooterSlot

    init(document: DocxDocument, slot: HeaderFooterSlot) {
        self.document = document
        self.slot = slot
        work = document.headerFooters
        super.init(label: "\(slot.kind.rawValue.capitalized) text")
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
        load(work.slots[slot].map { ($0.text, $0.trailing) }, base: document.headerFooterAttributes(slot.kind))
    }

    private func store() {
        guard textChanged else { return }
        var c = work.slots[slot] ?? HeaderFooterContent(text: NSAttributedString(), trailing: [:])
        (c.text, c.trailing) = contents
        c.edited = true
        work.slots[slot] = c
        textChanged = false
        optionsChanged = true
    }

    func insertField(_ instruction: String) { insert(PageField.make(instruction, plain(text.typingAttributes))) }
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
                RichTextControls(model: model)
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
            RichTextBox(text: model.text).frame(width: 520, height: 110).border(.separator)
            LossWarning(subject: name.lowercased(), losses: model.losses)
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
