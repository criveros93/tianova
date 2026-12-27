import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Menu and bar commands that need a window or panels.
@MainActor @objc protocol DocumentCommands {
    func insertImage(_ sender: Any?)
    func editLink(_ sender: Any?)
    func editHeader(_ sender: Any?)
    func editFooter(_ sender: Any?)
    func insertFootnote(_ sender: Any?)
    func insertComment(_ sender: Any?)
    func focusText()
}

final class DocumentWindowController: NSWindowController, DocumentCommands, NSMenuItemValidation {
    let editor: Editor
    let zoom = ZoomModel()
    private var observer: NSObjectProtocol?
    private var panelWidth = NSLayoutConstraint()
    private weak var reviewPanel: NSView?
    private var navigatorWidth = NSLayoutConstraint()
    private weak var navigatorPanel: NSView?
    private(set) var rulers: [RulerView] = []
    private var rulerSizes: [NSLayoutConstraint] = []
    private static let rulerKey = "ShowsRulers"

    private func showRulers(_ on: Bool) {
        rulerSizes.forEach { $0.constant = on ? RulerView.thickness : 0 }
        rulers.forEach { $0.isHidden = !on }
    }
    @objc func toggleRulers(_ s: Any?) {
        let on = rulers[0].isHidden
        showRulers(on)
        UserDefaults.standard.set(on, forKey: Self.rulerKey)
    }

    init(editor: Editor) {
        self.editor = editor
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1140, height: 820),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.minSize = NSSize(width: 520, height: 400)
        w.tabbingMode = .preferred
        super.init(window: w)
        shouldCascadeWindows = true

        let scroll = NSScrollView()
        scroll.contentView = CenteringClipView()
        scroll.documentView = editor.pagesView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.5
        scroll.maxMagnification = 3
        scroll.backgroundColor = .underPageBackgroundColor
        zoom.scroll = scroll
        observer = NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.zoom.value = scroll.magnification }
        }

        let bar = NSHostingView(rootView: FormatBar(editor: editor, commands: self))
        let status = NSHostingView(rootView: StatusBar(editor: editor, zoom: zoom))
        let root = NSView()
        let panel = NSHostingView(rootView: ReviewPanel(editor: editor) { [weak self] in self?.editComment($0) })
        panel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(panel)
        panelWidth = panel.widthAnchor.constraint(equalToConstant: 0)
        let navigator = NSHostingView(rootView: NavigatorPanel(editor: editor))
        navigator.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(navigator)
        navigatorWidth = navigator.widthAnchor.constraint(equalToConstant: 0)
        navigator.isHidden = true
        navigatorPanel = navigator
        let across = RulerView(editor: editor, vertical: false, clip: scroll.contentView), down = RulerView(editor: editor, vertical: true, clip: scroll.contentView)
        for r in [across, down] {
            r.translatesAutoresizingMaskIntoConstraints = false
            r.onPageSetup = { [weak self] in self?.configurePage(nil) }
            root.addSubview(r)
        }
        rulers = [across, down]
        rulerSizes = [across.heightAnchor.constraint(equalToConstant: 0), down.widthAnchor.constraint(equalToConstant: 0)]
        for v in [bar, scroll, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
            v.leadingAnchor.constraint(equalTo: v === scroll ? down.trailingAnchor : root.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: v === scroll ? panel.leadingAnchor : root.trailingAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor), bar.heightAnchor.constraint(equalToConstant: 44),
            scroll.topAnchor.constraint(equalTo: across.bottomAnchor), scroll.bottomAnchor.constraint(equalTo: status.topAnchor),
            panel.topAnchor.constraint(equalTo: bar.bottomAnchor), panel.bottomAnchor.constraint(equalTo: status.topAnchor),
            panel.trailingAnchor.constraint(equalTo: root.trailingAnchor), panelWidth,
            across.topAnchor.constraint(equalTo: bar.bottomAnchor), across.leadingAnchor.constraint(equalTo: navigator.trailingAnchor),
            across.trailingAnchor.constraint(equalTo: panel.leadingAnchor),
            down.topAnchor.constraint(equalTo: across.bottomAnchor), down.bottomAnchor.constraint(equalTo: status.topAnchor),
            down.leadingAnchor.constraint(equalTo: navigator.trailingAnchor),
            navigator.topAnchor.constraint(equalTo: bar.bottomAnchor), navigator.bottomAnchor.constraint(equalTo: status.topAnchor),
            navigator.leadingAnchor.constraint(equalTo: root.leadingAnchor), navigatorWidth,
            status.bottomAnchor.constraint(equalTo: root.bottomAnchor), status.heightAnchor.constraint(equalToConstant: 26),
        ])
        NSLayoutConstraint.activate(rulerSizes)
        showRulers(UserDefaults.standard.object(forKey: Self.rulerKey) as? Bool ?? true)
        w.contentView = root
        reviewPanel = panel
        showReview(!editor.comments.isEmpty || !editor.changes.isEmpty)
        w.initialFirstResponder = editor.text
        w.center()
        editor.onOpenFootnote = { [weak self] in self?.editFootnote($0) }
        editor.onResizeImage = { [weak self] in self?.resizeImage(nil) }
        editor.pagesView.onEditFootnotes = { [weak self] page in self?.chooseFootnote(onPage: page) }
        editor.pagesView.onEditMargin = { [weak self] in self?.editHeaderFooter($0) }
    }

    required init?(coder: NSCoder) { fatalError("no nib") }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    func focusText() { window?.makeFirstResponder(editor.text) }

    // MARK: Format

    @objc func toggleBold(_ s: Any?) { editor.toggle(\.bold, "Bold") }
    @objc func toggleItalic(_ s: Any?) { editor.toggle(\.italic, "Italic") }
    @objc func toggleUnderlined(_ s: Any?) { editor.toggleUnderline() }
    @objc func toggleStrike(_ s: Any?) { editor.toggle(\.strike, "Strikethrough") }
    @objc func toggleSuperscript(_ s: Any?) { editor.toggleVertical("superscript") }
    @objc func toggleSubscript(_ s: Any?) { editor.toggleVertical("subscript") }
    @objc func biggerText(_ s: Any?) { editor.formatRuns("Size") { $0.size = min(400, $0.size! + 1) } }
    @objc func smallerText(_ s: Any?) { editor.formatRuns("Size") { $0.size = max(1, $0.size! - 1) } }
    @objc func clearFormat(_ s: Any?) { editor.clearFormatting() }
    @objc func applyStyle(_ s: NSMenuItem) { editor.applyStyle(editor.document.styles.id(for: BuiltinStyle.allCases[s.tag])) }
    @objc func setAlignment(_ s: NSMenuItem) {
        let v = ["left", "center", "right", "both"][s.tag]
        editor.setParagraph("Alignment") { $0.alignment = v }
    }
    @objc func toggleBullets(_ s: Any?) { editor.toggleList(.bullet) }
    @objc func toggleNumbers(_ s: Any?) { editor.toggleList(.number) }
    @objc func increaseIndent(_ s: Any?) { editor.indent(1) }
    @objc func decreaseIndent(_ s: Any?) { editor.indent(-1) }

    // MARK: Table

    @objc func insertTable(_ s: Any?) { editor.insertTable(rows: 3, columns: 3); focusText() }
    @objc func addRow(_ s: Any?) { editor.editTable(.addRow) }
    @objc func addColumn(_ s: Any?) { editor.editTable(.addColumn) }
    @objc func deleteRow(_ s: Any?) { editor.editTable(.deleteRow) }
    @objc func deleteColumn(_ s: Any?) { editor.editTable(.deleteColumn) }
    @objc func deleteTable(_ s: Any?) { editor.editTable(.deleteTable) }

    // MARK: View

    @objc func zoomIn(_ s: Any?) { zoom.set(zoom.value + 0.1) }
    @objc func zoomOut(_ s: Any?) { zoom.set(zoom.value - 0.1) }
    @objc func zoomActual(_ s: Any?) { zoom.set(1) }

    // MARK: Insert

    @objc func insertLine(_ s: Any?) { editor.insertHorizontalLine(); focusText() }
    /// Tags: 0 bottom, 1 top, 2 box, 3 none.
    @objc func setBorders(_ s: NSMenuItem) {
        let b = [Borders.below, .above, .box, Borders()][s.tag]
        editor.setParagraph("Borders") { $0.borders = b }
    }

    @objc func resizeImage(_ s: Any?) {
        guard let (image, at) = editor.currentImage else { return }
        let natural = NSImage(data: image.original)?.size ?? image.bounds.size
        present { close in
            NSHostingController(rootView: ImageSizeSheet(size: image.bounds.size, original: natural) { [weak self] size in
                close()
                if let size { self?.editor.resizeImage(at: at, to: size) }
            })
        }
    }

    @objc func toggleNavigator(_ s: Any?) {
        let on = navigatorWidth.constant == 0
        navigatorWidth.constant = on ? 230 : 0
        navigatorPanel?.isHidden = !on
    }

    @objc func insertContents(_ s: Any?) { editor.insertTableOfContents(); focusText() }
    @objc func updateContents(_ s: Any?) { editor.updateTablesOfContents() }
    @objc func insertPageBreak(_ s: Any?) { editor.insertPageBreak() }

    @objc func insertImage(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.beginSheetModal(for: window!) { [weak self] r in
            guard let self, r == .OK, let url = p.url else { return }
            do {
                if !self.editor.insertImage(try Data(contentsOf: url), name: url.lastPathComponent) {
                    self.warn("The image “\(url.lastPathComponent)” could not be read.")
                }
            } catch { self.presentError(error) }
            self.focusText()
        }
    }

    @objc func editLink(_ sender: Any?) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = editor.currentLink ?? ""
        field.placeholderString = "https://"
        let a = NSAlert()
        a.messageText = "Link"
        a.informativeText = "Enter a web or email address."
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        if editor.currentLink != nil { a.addButton(withTitle: "Remove Link") }
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window!) { [weak self] r in
            guard let self else { return }
            let v = field.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !v.isEmpty { self.editor.setLink(v) }
            if r == .alertThirdButtonReturn { self.editor.setLink(nil) }
            self.focusText()
        }
    }

    @objc func editHeader(_ s: Any?) { editHeaderFooter(editor.document.headerFooters.slot(.header, page: editor.status.page - 1)) }
    @objc func editFooter(_ s: Any?) { editHeaderFooter(editor.document.headerFooters.slot(.footer, page: editor.status.page - 1)) }

    /// Tags: 0 bottom center, 1 bottom right, 2 top right.
    @objc func insertPageNumber(_ s: NSMenuItem) { editor.insertPageNumber(s.tag == 2 ? .header : .footer, alignment: s.tag == 0 ? "center" : "right") }

    private func editHeaderFooter(_ slot: HeaderFooterSlot) {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let model = HeaderFooterModel(document: editor.document, slot: slot)
        sheet.contentViewController = NSHostingController(rootView: HeaderFooterSheet(model: model) { [weak self, weak sheet] accepted in
            guard let self, let sheet else { return }
            self.window?.endSheet(sheet)
            if accepted, let h = model.result { self.editor.setHeaderFooters(h, "Edit \(slot.kind.rawValue.capitalized)") }
            self.focusText()
        })
        window.beginSheet(sheet)
        sheet.makeFirstResponder(model.text)
    }

    // MARK: Footnotes and comments

    private func present(_ make: (@escaping () -> Void) -> NSViewController, focus: NSResponder? = nil) {
        guard let window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentViewController = make { [weak self, weak sheet] in
            if let sheet { self?.window?.endSheet(sheet) }
            self?.focusText()
        }
        window.beginSheet(sheet)
        if let focus { sheet.makeFirstResponder(focus) }
    }

    @objc func insertFootnote(_ s: Any?) { footnoteSheet("New Footnote", nil) { [weak self] in self?.editor.insertFootnote($0) } }

    private func editFootnote(_ id: Int) {
        guard let n = editor.document.annotations.footnotes[id] else { return }
        footnoteSheet("Footnote \(editor.footnoteNumber(id) ?? 0)", n) { [weak self] in self?.editor.setFootnote(id, $0) }
    }

    private func footnoteSheet(_ title: String, _ note: Footnote?, _ save: @escaping ((text: NSAttributedString, trailing: Attributes)) -> Void) {
        let model = RichTextModel(label: "Footnote text")
        model.load(note.map { ($0.text, $0.trailing) }, base: editor.document.footnoteAttributes)
        present({ close in
            NSHostingController(rootView: FootnoteSheet(model: model, title: title, losses: note?.losses ?? []) { accepted in
                close()
                if accepted, model.textChanged || note == nil { save(model.contents) }
            })
        }, focus: model.text)
    }

    /// Opens the only footnote on the page, or asks which one.
    private func chooseFootnote(onPage page: Int) {
        let ids = editor.footnoteIDs(onPage: page)
        if ids.count == 1 { return editFootnote(ids[0]) }
        let menu = NSMenu()
        for id in ids {
            let item = NSMenuItem(title: "Edit Footnote \(editor.footnoteNumber(id) ?? 0)…", action: #selector(editFootnoteItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = id
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
    @objc private func editFootnoteItem(_ s: NSMenuItem) { editFootnote(s.tag) }

    @objc func insertComment(_ s: Any?) {
        guard let target = editor.commentTarget else { return warn("Select the text you want to comment on.") }
        present { close in
            NSHostingController(rootView: CommentSheet(title: "New Comment", text: "") { [weak self] body in
                close()
                guard let body else { return }
                self?.editor.addComment(body, author: NSFullUserName(), to: target)
                self?.showReview(true)
            })
        }
    }

    private func editComment(_ id: Int) {
        guard let c = editor.document.annotations.comments[id] else { return }
        present { close in
            NSHostingController(rootView: CommentSheet(title: "Edit Comment", text: c.text) { [weak self] body in
                close()
                if let body { self?.editor.setComment(id, body) }
            })
        }
    }

    private var reviewVisible: Bool { panelWidth.constant > 0 }
    private func showReview(_ on: Bool) {
        panelWidth.constant = on ? 260 : 0
        reviewPanel?.isHidden = !on
    }
    @objc func toggleTracking(_ s: Any?) {
        editor.setTracking(!editor.isTracking)
        if editor.isTracking { showReview(true) }
    }
    @objc func acceptChange(_ s: Any?) { editor.currentChange.map { editor.resolve($0, accept: true) } }
    @objc func rejectChange(_ s: Any?) { editor.currentChange.map { editor.resolve($0, accept: false) } }
    @objc func acceptAllChanges(_ s: Any?) { editor.resolveAll(accept: true) }
    @objc func rejectAllChanges(_ s: Any?) { editor.resolveAll(accept: false) }
    @objc func nextChange(_ s: Any?) { editor.selectNextChange(1) }
    @objc func previousChange(_ s: Any?) { editor.selectNextChange(-1) }
    @objc func toggleReview(_ s: Any?) { showReview(!reviewVisible) }

    @objc func configurePage(_ s: Any?) {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentViewController = NSHostingController(rootView: PageSetupSheet(page: editor.document.page) { [weak self, weak sheet] p in
            guard let self, let sheet else { return }
            self.window?.endSheet(sheet)
            if let p { self.editor.setPage(p) }
            self.focusText()
        })
        window?.beginSheet(sheet)
    }

    @objc func exportPDF(_ s: Any?) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = ((document?.displayName ?? "Document") as NSString).deletingPathExtension + ".pdf"
        p.beginSheetModal(for: window!) { [weak self] r in
            guard let self, r == .OK, let url = p.url else { return }
            do { try self.editor.pdf().write(to: url, options: .atomic) } catch { self.presentError(error) }
        }
    }

    private func warn(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.beginSheetModal(for: window!)
    }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        let s = editor.status
        switch i.action {
        case #selector(toggleBold): i.state = s.run.bold == true ? .on : .off
        case #selector(toggleItalic): i.state = s.run.italic == true ? .on : .off
        case #selector(toggleUnderlined): i.state = s.run.underline != "none" ? .on : .off
        case #selector(toggleStrike): i.state = s.run.strike == true ? .on : .off
        case #selector(toggleSuperscript): i.state = s.run.vertAlign == "superscript" ? .on : .off
        case #selector(toggleSubscript): i.state = s.run.vertAlign == "subscript" ? .on : .off
        case #selector(toggleBullets): i.state = s.list == .bullet ? .on : .off
        case #selector(toggleNumbers): i.state = s.list == .number ? .on : .off
        case #selector(applyStyle): i.state = s.styleLabel == i.title ? .on : .off
        case #selector(setAlignment): i.state = ["left", "center", "right", "both"][i.tag] == s.para.alignment ? .on : .off
        case #selector(toggleNavigator): i.title = navigatorWidth.constant > 0 ? "Hide Navigator" : "Show Navigator"
        case #selector(resizeImage): return editor.currentImage != nil
        case #selector(setBorders): i.state = [Borders.below, .above, .box, Borders()][i.tag] == s.para.borders ? .on : .off
        case #selector(toggleRulers): i.title = rulers[0].isHidden ? "Show Rulers" : "Hide Rulers"
        case #selector(toggleReview): i.title = reviewVisible ? "Hide Review Panel" : "Show Review Panel"
        case #selector(toggleTracking): i.state = editor.isTracking ? .on : .off
        case #selector(acceptChange), #selector(rejectChange): return editor.currentChange != nil
        case #selector(acceptAllChanges), #selector(rejectAllChanges), #selector(nextChange), #selector(previousChange): return !editor.changes.isEmpty
        case #selector(updateContents): return editor.hasTableOfContents
        case #selector(insertTable), #selector(insertPageBreak), #selector(insertContents): return !s.inTable
        case #selector(addRow), #selector(addColumn), #selector(deleteRow), #selector(deleteColumn): return editor.canEditTableStructure
        case #selector(deleteTable): return s.inTable
        default: break
        }
        return true
    }
}
