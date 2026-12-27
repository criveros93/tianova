import AppKit

/// Vertical canvas holding the document's sheets.
final class PagesView: NSView {
    static let gap: CGFloat = 24
    var page = PageSetup() { didSet { insets = [:]; resize() } }
    var headerFooters = HeaderFooters() { didSet { insets = [:]; needsDisplay = true } }
    /// Draws what goes under the text of a page.
    var drawBody: (Int, NSPoint) -> Void = { _, _ in }
    /// Line that follows a ruler marker while it is dragged.
    var guide: (horizontal: Bool, at: CGFloat)? { didSet { needsDisplay = true } }
    /// Called on a double click in the top or bottom margin.
    var onEditMargin: (HeaderFooterSlot) -> Void = { _ in }
    /// Footnotes of each page, ready to draw, and the height set aside for them.
    var footnotes: [Int: NSAttributedString] = [:] { didSet { needsDisplay = true } }
    private(set) var reserved: [Int: CGFloat] = [:]
    /// Called on a double click on the footnotes of a page.
    var onEditFootnotes: (Int) -> Void = { _ in }
    private static let noteSpacing: CGFloat = 12
    private let renderer = HeaderFooterRenderer()
    private var insets: [HeaderFooterSlot: CGFloat] = [:]
    /// Pages of text, followed by those the endnotes need.
    var textPages = 0 { didSet { if textPages != oldValue { resize() } } }
    var pageCount: Int { textPages + endnotes.pages }
    private let endnotes = EndnotePages()

    /// Places the endnotes on pages of their own after the text.
    func setEndnotes(_ notes: NSAttributedString?) {
        let height = (1..<3).map { bodyRect($0).height }.min()!
        endnotes.layOut(notes, NSSize(width: page.content.width, height: height))
        resize()
    }

    override var isFlipped: Bool { true }

    func pageRect(_ i: Int) -> NSRect {
        NSRect(x: Self.gap, y: Self.gap + CGFloat(i) * (page.height + Self.gap), width: page.width, height: page.height)
    }

    /// Area for the body text of a page: the space between margins minus its footnotes.
    func textRect(_ i: Int) -> NSRect {
        var r = bodyRect(i)
        r.size.height -= reserved[i] ?? 0
        return r
    }

    /// Sets aside room for `notes`, always leaving some for the body.
    func reserve(_ notes: NSAttributedString?, page i: Int) {
        reserved[i] = notes.map { min(renderer.height($0, width: page.content.width) + Self.noteSpacing, max(0, bodyRect(i).height - 60)) }
    }

    func bodyRect(_ i: Int) -> NSRect {
        let r = pageRect(i), top = inset(.header, i), bottom = inset(.footer, i)
        return NSRect(x: r.minX + page.left, y: r.minY + top, width: page.content.width, height: max(36, page.height - top - bottom))
    }

    /// Margin on one side of a page: a tall header or footer pushes the body, as in Word.
    private func inset(_ kind: HeaderFooterSlot.Kind, _ i: Int) -> CGFloat {
        let slot = headerFooters.slot(kind, page: i)
        if let known = insets[slot] { return known }
        let margin = kind == .header ? page.top : page.bottom
        let distance = kind == .header ? page.header : page.footer
        let text = headerFooters.text(kind, page: i, count: 1)
        let height = text.map { renderer.height($0, width: page.content.width) + distance } ?? 0
        let value = max(margin, min(height, page.height * 0.4))
        insets[slot] = value
        return value
    }

    private func drawHeaderFooter(_ kind: HeaderFooterSlot.Kind, _ i: Int) {
        guard let text = headerFooters.text(kind, page: i, count: pageCount) else { return }
        let r = pageRect(i), width = page.content.width
        let top = kind == .header ? page.header : page.height - page.footer - renderer.height(text, width: width), y = r.minY + top
        renderer.place(pageOffset: NSPoint(x: page.left, y: top), topMargin: page.top)
        renderer.draw(text, at: NSPoint(x: r.minX + page.left, y: y), width: width)
    }

    private func drawFootnotes(_ i: Int) {
        guard let text = footnotes[i] else { return }
        let r = bodyRect(i), height = reserved[i] ?? 0
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: r.minX, y: r.maxY - height, width: r.width, height: height).clip()
        NSColor.black.setFill()
        NSRect(x: r.minX, y: r.maxY - height + 5, width: r.width / 3, height: 0.5).fill()
        renderer.draw(text, at: NSPoint(x: r.minX, y: r.maxY - height + Self.noteSpacing), width: r.width)
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard event.clickCount == 2, let i = (0..<pageCount).first(where: { pageRect($0).contains(p) }) else { return super.mouseDown(with: event) }
        let body = bodyRect(i)
        if footnotes[i] != nil, p.y > textRect(i).maxY, p.y <= body.maxY { return onEditFootnotes(i) }
        if p.y < body.minY { onEditMargin(headerFooters.slot(.header, page: i)) }
        else if p.y > body.maxY { onEditMargin(headerFooters.slot(.footer, page: i)) }
    }

    private func resize() {
        setFrameSize(NSSize(width: page.width + 2 * Self.gap, height: CGFloat(max(1, pageCount)) * (page.height + Self.gap) + Self.gap))
        needsDisplay = true
    }

    override func draw(_ dirty: NSRect) {
        // When printing or exporting, draw only the content, not the sheet.
        let screen = NSGraphicsContext.currentContextDrawingToScreen()
        if screen { drawSheets(dirty) }
        for i in 0..<pageCount where pageRect(i).intersects(dirty) {
            // Headers and footers are dimmed on screen to set them apart from the body.
            NSGraphicsContext.saveGraphicsState()
            pageRect(i).clip()
            let context = NSGraphicsContext.current!.cgContext
            if screen { context.setAlpha(0.6); context.beginTransparencyLayer(auxiliaryInfo: nil) }
            // The paper is always white, whatever the system appearance.
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                drawHeaderFooter(.header, i)
                drawHeaderFooter(.footer, i)
            }
            if screen { context.endTransparencyLayer(); context.setAlpha(1) }
            drawFootnotes(i)
            if i < textPages { NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { drawBody(i, textRect(i).origin) } }
            if i >= textPages { endnotes.draw(i - textPages, at: bodyRect(i).origin) }
            NSGraphicsContext.restoreGraphicsState()
        }
        if screen { drawGuide(dirty) }
    }

    private func drawGuide(_ dirty: NSRect) {
        guard let guide else { return }
        let p = NSBezierPath()
        p.move(to: guide.horizontal ? NSPoint(x: dirty.minX, y: guide.at) : NSPoint(x: guide.at, y: dirty.minY))
        p.line(to: guide.horizontal ? NSPoint(x: dirty.maxX, y: guide.at) : NSPoint(x: guide.at, y: dirty.maxY))
        // Tied to the document, so the dashes match between redraws.
        p.setLineDash([4, 3], count: 2, phase: guide.horizontal ? dirty.minX : dirty.minY)
        NSColor(hex: Templates.accent)!.setStroke()
        p.stroke()
    }

    private func drawSheets(_ dirty: NSRect) {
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

    // MARK: Printing: one document sheet per sheet of paper

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pageCount)
        return true
    }
    override func rectForPage(_ page: Int) -> NSRect { pageRect(page - 1) }
}

/// Endnotes laid out over as many pages as they take.
private final class EndnotePages {
    private let storage = NSTextStorage(), layout = DecoratedLayoutManager()
    var pages: Int { layout.textContainers.count }

    init() { layout.delegate = layout; storage.addLayoutManager(layout) }

    func layOut(_ notes: NSAttributedString?, _ size: NSSize) {
        while !layout.textContainers.isEmpty { layout.removeTextContainer(at: 0) }
        storage.setAttributedString(notes ?? NSAttributedString())
        guard storage.length > 0 else { return }
        repeat {
            let c = NSTextContainer(size: size)
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            layout.ensureLayout(for: c)
            // Something that fits on no page must not add pages forever.
            if layout.glyphRange(for: c).length == 0 { break }
        } while NSMaxRange(layout.glyphRange(for: layout.textContainers.last!)) < layout.numberOfGlyphs
    }

    func draw(_ i: Int, at origin: NSPoint) {
        guard i < pages else { return }
        let glyphs = layout.glyphRange(for: layout.textContainers[i])
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}

/// Centers the document when the window is wider than the sheet.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        if let d = documentView, r.width > d.frame.width { r.origin.x = (d.frame.width - r.width) / 2 }
        return r
    }
}

/// Text area of one page. All of them share the same NSLayoutManager.
final class PageTextView: NSTextView {
    weak var editor: Editor?
    static let fragmentType = NSPasteboard.PasteboardType("org.tianova.scriptian.fragment")

    override func draw(_ dirty: NSRect) {
        editor?.drawCommentHighlights(in: self, dirty: dirty)
        super.draw(dirty)
        editor?.drawMarkers(in: self, dirty: dirty)
        editor?.drawRevisions(in: self, dirty: dirty)
    }

    override func insertNewline(_ sender: Any?) {
        guard let editor, !hasMarkedText(), editor.handleNewline() else { return super.insertNewline(sender) }
    }
    func superInsertNewline() { super.insertNewline(nil) }

    override func deleteBackward(_ sender: Any?) {
        if hasMarkedText() || editor?.handleDelete(forward: false) != true { super.deleteBackward(sender) }
    }
    override func deleteForward(_ sender: Any?) {
        editor?.deletesForward = true
        defer { editor?.deletesForward = false }
        if hasMarkedText() || editor?.handleDelete(forward: true) != true { super.deleteForward(sender) }
    }
    /// Invisible marks take no keystrokes to cross.
    override func moveRight(_ sender: Any?) {
        let at = selectedRange()
        super.moveRight(sender)
        while at.length == 0, selectedRange().length == 0, editor?.storage.isHidden(at: selectedRange().location - 1) == true,
              case let before = selectedRange().location, before < (editor?.storage.length ?? 0) {
            super.moveRight(sender)
            if selectedRange().location <= before { break }
        }
    }
    override func moveLeft(_ sender: Any?) {
        let at = selectedRange()
        super.moveLeft(sender)
        while at.length == 0, selectedRange().length == 0, editor?.storage.isHidden(at: selectedRange().location) == true,
              case let before = selectedRange().location, before > 0 {
            super.moveLeft(sender)
            if selectedRange().location >= before { break }
        }
    }
    override func insertTab(_ sender: Any?) {
        if editor?.handleTab(back: false) != true { super.insertTab(sender) }
    }
    override func insertBacktab(_ sender: Any?) {
        if editor?.handleTab(back: true) != true { super.insertBacktab(sender) }
    }

    /// Accents and input methods compose text in place: any selection has to be dealt with first.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() { editor?.trackSelectionRemoval() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    // MARK: Pasteboard: besides RTF and text, a .docx fragment that keeps styles and lists

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.fragmentType] + super.writablePasteboardTypes }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.fragmentType] + super.readablePasteboardTypes }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .string {
            return pboard.setString(editor?.storage.quote(selectedRange()) ?? "", forType: type)
        }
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
        editor.trackSelectionRemoval()
        let start = selectedRange().location, target = editor.currentAttributes
        guard super.readSelection(from: pboard, type: type) else { return false }
        editor.adopt(NSRange(location: start, length: max(0, selectedRange().location - start)), target: target)
        return true
    }
}
