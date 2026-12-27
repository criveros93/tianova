import AppKit

/// Lienzo vertical con las hojas del documento.
final class PagesView: NSView {
    static let gap: CGFloat = 24
    var page = PageSetup() { didSet { resize() } }
    var pageCount = 0 { didSet { if pageCount != oldValue { resize() } } }

    override var isFlipped: Bool { true }

    func pageRect(_ i: Int) -> NSRect {
        NSRect(x: Self.gap, y: Self.gap + CGFloat(i) * (page.height + Self.gap), width: page.width, height: page.height)
    }

    func textRect(_ i: Int) -> NSRect {
        let r = pageRect(i)
        return NSRect(origin: NSPoint(x: r.minX + page.left, y: r.minY + page.top), size: page.content)
    }

    private func resize() {
        setFrameSize(NSSize(width: page.width + 2 * Self.gap, height: CGFloat(max(1, pageCount)) * (page.height + Self.gap) + Self.gap))
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        // Al imprimir o exportar no se dibuja la hoja, solo su contenido.
        guard NSGraphicsContext.currentContextDrawingToScreen() else { return }
        for i in 0..<pageCount where pageRect(i).insetBy(dx: -12, dy: -12).intersects(dirty) {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
            NSColor.white.setFill()
            pageRect(i).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: Impresión: una hoja del documento por hoja de papel

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pageCount)
        return true
    }
    override func rectForPage(_ page: Int) -> NSRect { pageRect(page - 1) }
}

/// Centra el documento cuando la ventana es más ancha que la hoja.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        if let d = documentView, r.width > d.frame.width { r.origin.x = (d.frame.width - r.width) / 2 }
        return r
    }
}

/// Área de texto de una página. Todas comparten el mismo NSLayoutManager.
final class PageTextView: NSTextView {
    weak var editor: Editor?
    static let fragmentType = NSPasteboard.PasteboardType("org.tianova.scriptian.fragment")

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        editor?.drawMarkers(in: self, dirty: dirty)
    }

    override func insertNewline(_ sender: Any?) {
        guard let editor, !hasMarkedText(), editor.handleNewline() else { return super.insertNewline(sender) }
    }
    func superInsertNewline() { super.insertNewline(nil) }

    override func deleteBackward(_ sender: Any?) {
        if hasMarkedText() || editor?.handleDelete(forward: false) != true { super.deleteBackward(sender) }
    }
    override func deleteForward(_ sender: Any?) {
        if hasMarkedText() || editor?.handleDelete(forward: true) != true { super.deleteForward(sender) }
    }
    override func insertTab(_ sender: Any?) {
        if editor?.handleTab(back: false) != true { super.insertTab(sender) }
    }
    override func insertBacktab(_ sender: Any?) {
        if editor?.handleTab(back: true) != true { super.insertBacktab(sender) }
    }

    // MARK: Portapapeles: además de RTF y texto, un fragmento .docx que conserva estilos y listas

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.fragmentType] + super.writablePasteboardTypes }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.fragmentType] + super.readablePasteboardTypes }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.fragmentType else { return super.writeSelection(to: pboard, type: type) }
        guard let data = editor?.fragment(selectedRange()) else { return false }
        return pboard.setData(data, forType: type)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let editor else { return super.readSelection(from: pboard, type: type) }
        if type == Self.fragmentType {
            guard let data = pboard.data(forType: type) else { return false }
            return editor.insert(fragment: data)
        }
        let start = selectedRange().location, target = editor.currentAttributes
        guard super.readSelection(from: pboard, type: type) else { return false }
        editor.adopt(NSRange(location: start, length: max(0, selectedRange().location - start)), target: target)
        return true
    }
}
