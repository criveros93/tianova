import AppKit
import Combine
import UniformTypeIdentifiers

/// State shown by the formatting bar and the status bar.
struct EditorStatus: Equatable {
    var run = RunProps.base, para = ParaProps.base
    var styleID = "", styleLabel = ""
    var list: ListKind?
    var inTable = false
    var page = 1, pages = 1, words = 0
    var location = 0
}

/// Ties the document to its views and holds every editing command.
@MainActor
final class Editor: NSObject, ObservableObject {
    let document: DocxDocument
    let storage = NSTextStorage()
    let layout = DecoratedLayoutManager()
    let pagesView = PagesView()
    let undoManager: UndoManager
    @Published private(set) var status = EditorStatus()
    var onChange: () -> Void = {}

    /// Attributes of the document's last paragraph while it is empty.
    private var trailing: Attributes?
    private var markers: [Int: String]?
    private var wordCount: DispatchWorkItem?
    private var trimScheduled = false
    /// Something didn't fit on any page and the last one was made endless to hold it.
    private var overflows = false
    /// Footnote ids on each page as last laid out.
    private var shownFootnotes: [Int: [Int]] = [:]
    private var settlingFootnotes = false
    /// Asks the window to open the footnote with this id.
    var onOpenFootnote: (Int) -> Void = { _ in }
    /// Asks the window for a new size for the selected image.
    var onResizeImage: () -> Void = {}
    @Published private(set) var outline: [OutlineItem] = []
    /// Name recorded in tracked changes.
    var author = NSFullUserName()
    @Published private(set) var changes: [ChangeItem] = []
    @Published private(set) var isTracking = false
    /// An edit made by one of the editor's own commands is under way.
    private(set) var isApplying = false
    /// The next characters to reach the storage were typed or pasted with tracking on.
    var markNextInsertion = false
    var deletesForward = false

    func setTracking(_ on: Bool) {
        guard on != isTracking else { return }
        isTracking = on
        document.trackChanges = on
        onChange()
    }
    @Published private(set) var comments: [CommentItem] = []
    private var pageViews: [PageTextView] = []

    init(document: DocxDocument, undoManager: UndoManager) {
        self.document = document
        self.undoManager = undoManager
        super.init()
        storage.addLayoutManager(layout)
        layout.delegate = self
        layout.trailing = { [weak self] in self?.trailing }
        storage.delegate = self
        isTracking = document.trackChanges
        pagesView.page = document.page
        placeLayout()
        pagesView.headerFooters = document.headerFooters
        layout.decoratesMargins = true
        pagesView.drawBody = { [weak self] i, origin in
            guard let self, i < self.pageViews.count, let c = self.pageViews[i].textContainer else { return }
            self.layout.drawDecorations(of: c, at: origin)
        }
        addPage()
        storage.setAttributedString(document.content)
        trailing = storage.isLastParagraphEmpty ? document.trailing : nil
        text.setSelectedRange(NSRange(location: 0, length: 0))
        if storage.length == 0 { text.typingAttributes = document.trailing }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
        trimPages()
        layoutFootnotes(all: true)
        refreshComments()
        refresh()
        countWords()
    }

    private func placeLayout() {
        let p = document.page
        (layout.pageOffset, layout.topMargin) = (NSPoint(x: p.left, y: p.top), p.top)
    }

    var text: PageTextView { pageViews[0] }
    var selection: NSRange { text.selectedRange() }
    private var ns: NSString { storage.string as NSString }

    func data() throws -> Data { try document.data(content: storage, trailing: trailing ?? fallbackTrailing) }

    // MARK: Pages

    private func addPage() {
        let i = pageViews.count
        let container = NSTextContainer(size: pagesView.textRect(i).size)
        container.lineFragmentPadding = 0
        let v = PageTextView(frame: pagesView.textRect(i), textContainer: container)
        v.editor = self
        v.isHorizontallyResizable = false
        v.isVerticallyResizable = false
        v.textContainerInset = .zero
        v.drawsBackground = false
        // The paper stays white in dark mode too.
        v.appearance = NSAppearance(named: .aqua)
        if i == 0 {
            v.isRichText = true
            v.importsGraphics = true
            v.allowsUndo = true
            v.usesFindBar = true
            v.isIncrementalSearchingEnabled = true
            v.usesFontPanel = false
            v.usesRuler = false
            v.isContinuousSpellCheckingEnabled = true
            v.isAutomaticQuoteSubstitutionEnabled = false
            v.linkTextAttributes = [.cursor: NSCursor.pointingHand]
            v.delegate = self
        }
        pageViews.append(v)
        pagesView.textPages = pageViews.count
        pagesView.addSubview(v)
        // Last: this can resume layout and add the next page before returning.
        layout.addTextContainer(container)
    }

    /// Only text ending in a line or page break has an insertion line of its own.
    private var needsInsertionLine: Bool { storage.isLastParagraphEmpty || storage.string.hasSuffix("\u{0C}") }

    /// Removes pages past the end of the text once layout has finished.
    private func trimPages() {
        guard layout.firstUnlaidCharacterIndex() >= storage.length else { return }
        var end = layout.numberOfGlyphs == 0 ? pageViews[0].textContainer
            : layout.textContainer(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil)
        if needsInsertionLine, let extra = layout.extraLineFragmentTextContainer { end = extra }
        if let end, let last = layout.textContainers.firstIndex(of: end) { removePages(after: last) }
    }

    private func removePages(after last: Int) {
        guard pageViews.count > last + 1 else { return }
        let window = pagesView.window
        var lostFocus = false
        while pageViews.count > last + 1 {
            let v = pageViews.removeLast()
            if window?.firstResponder === v { lostFocus = true }
            v.removeFromSuperview()
            layout.removeTextContainer(at: pageViews.count)
        }
        pagesView.textPages = pageViews.count
        if lostFocus { DispatchQueue.main.async { [weak self] in self.map { _ = $0.pagesView.window?.makeFirstResponder($0.pageViews.last) } } }
    }

    func setPage(_ p: PageSetup) {
        let old = document.page
        guard p != old else { return }
        undoManager.registerUndo(withTarget: self) { e in MainActor.assumeIsolated { e.setPage(old) } }
        undoManager.setActionName("Page Setup")
        document.page = p
        pagesView.page = p
        placeLayout()
        relayoutPages()
    }

    func setHeaderFooters(_ h: HeaderFooters, _ name: String) {
        let old = document.headerFooters
        undoManager.registerUndo(withTarget: self) { e in MainActor.assumeIsolated { e.setHeaderFooters(old, name) } }
        undoManager.setActionName(name)
        document.headerFooters = h
        pagesView.headerFooters = h
        relayoutPages()
    }

    /// Adds a page number to every page, in a paragraph of its own.
    func insertPageNumber(_ kind: HeaderFooterSlot.Kind, alignment: String) {
        var h = document.headerFooters
        let slot = HeaderFooterSlot(kind: kind, pages: .all)
        var a = document.headerFooterAttributes(kind)
        var p = ParaProps(a)
        p.alignment = alignment
        p.apply(to: &a)
        let number = PageField.make("PAGE", a)
        guard var c = h.slots[slot] else {
            h.slots[slot] = HeaderFooterContent(text: number, trailing: a, edited: true)
            return setHeaderFooters(h, "Insert Page Number")
        }
        let s = NSMutableAttributedString(attributedString: c.text)
        if s.length > 0, !s.isLastParagraphEmpty { s.append(NSAttributedString(string: "\n", attributes: s.attributes(at: s.length - 1, effectiveRange: nil).filter { $0.key != .attachment && $0.key != .scField })) }
        s.append(number)
        c.text = s; c.trailing = a; c.edited = true
        h.slots[slot] = c
        setHeaderFooters(h, "Insert Page Number")
    }

    private func relayoutPages() {
        overflows = false
        for i in pageViews.indices { pagesView.reserve(nil, page: i) }
        for (i, v) in pageViews.enumerated() {
            v.frame = pagesView.textRect(i)
            v.textContainer?.size = v.frame.size
        }
        fitImages(NSRange(location: 0, length: storage.length))
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
        trimPages()
        layoutFootnotes(all: true)
        refreshComments()
        // The rulers show margins, which are not part of the status.
        objectWillChange.send()
        refresh()
        onChange()
    }

    func pageIndex(at location: Int) -> Int {
        guard storage.length > 0 else { return 0 }
        if location >= storage.length, layout.extraLineFragmentTextContainer != nil { return pageViews.count - 1 }
        let g = layout.glyphIndexForCharacter(at: min(location, storage.length - 1))
        guard let c = layout.textContainer(forGlyphAt: g, effectiveRange: nil) else { return 0 }
        return layout.textContainers.firstIndex(of: c) ?? 0
    }

    func pdf() -> Data {
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
        trimPages()
        layoutFootnotes(all: true)
        return PDFExport.data(pagesView)
    }

    // MARK: Reading the formatting

    private var fallbackTrailing: Attributes {
        guard storage.length > 0 else { return document.trailing }
        var a = storage.attributes(at: storage.length - 1, effectiveRange: nil)
        if a.cell != nil { a = document.attributes(style: document.styles.defaultParagraphID) }
        return a
    }

    var currentAttributes: Attributes {
        let s = selection
        return s.length > 0 ? storage.attributes(at: s.location, effectiveRange: nil) : text.typingAttributes
    }

    private func paragraphRange(at location: Int) -> NSRange { ns.paragraphRange(for: NSRange(location: location, length: 0)) }

    /// Paragraph text without the trailing line break.
    private func contents(of p: NSRange) -> NSRange {
        var end = 0
        ns.getParagraphStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: p.location, length: 0))
        return NSRange(location: p.location, length: end - p.location)
    }

    func refresh() {
        let a = currentAttributes
        var s = status
        s.run = RunProps(a)
        s.para = ParaProps(a)
        s.styleID = document.styleID(a)
        s.styleLabel = document.styles.label(s.styleID)
        s.list = (a[.scList] as? ListRef).map { document.numbering.kind($0.numID, $0.level) }
        s.inTable = a.cell != nil
        s.pages = pagesView.pageCount
        s.location = selection.location
        s.page = min(pageIndex(at: selection.location) + 1, s.pages)
        if s != status { status = s }
    }

    private func countWords() {
        wordCount?.cancel()
        let job = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                var n = 0
                self.ns.enumerateSubstrings(in: NSRange(location: 0, length: self.ns.length), options: [.byWords, .substringNotRequired]) { _, _, _, _ in n += 1 }
                self.status.words = n
                self.refreshOutline()
            }
        }
        wordCount = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: job)
    }

    // MARK: Undoable changes

    @discardableResult
    func edit(_ range: NSRange, _ name: String, replacement: NSAttributedString? = nil, _ change: () -> Void = {}) -> Bool {
        let nested = isApplying
        isApplying = true
        defer { isApplying = nested }
        guard text.shouldChangeText(in: range, replacementString: replacement?.string) else { return false }
        storage.beginEditing()
        if let replacement { storage.replaceCharacters(in: range, with: replacement) }
        change()
        storage.endEditing()
        text.didChangeText()
        undoManager.setActionName(name)
        return true
    }

    private func transform(_ range: NSRange, _ f: (inout Attributes) -> Void) {
        storage.enumerateAttributes(in: range) { a, r, _ in
            var a = a
            f(&a)
            storage.setAttributes(a, range: r)
        }
    }

    func formatRuns(_ name: String, _ f: @escaping (inout RunProps) -> Void) {
        let change = { (a: inout Attributes) in
            var p = RunProps(a)
            f(&p)
            p.apply(to: &a)
        }
        var typing = text.typingAttributes
        if selection.length > 0 { let r = selection; edit(r, name) { transform(r, change) } }
        change(&typing)
        text.typingAttributes = typing
        if caretInTrailingParagraph { trailing = typing }
        refresh()
    }

    private var caretInTrailingParagraph: Bool { selection.location == storage.length && storage.isLastParagraphEmpty }

    /// Applies `f` to every paragraph in the selection, including the last one if it is empty.
    func formatParagraphs(_ name: String, _ f: (inout Attributes) -> Void) {
        let r = ns.paragraphRange(for: selection), sel = selection
        var typing = text.typingAttributes
        if r.length > 0 { edit(r, name) { transform(r, f) } }
        f(&typing)
        if NSMaxRange(sel) == storage.length, storage.isLastParagraphEmpty {
            var t = sel.length == 0 ? typing : trailing ?? fallbackTrailing
            if sel.length > 0 { f(&t) }
            t.setBlocks([])
            trailing = t
            onChange()
        }
        text.typingAttributes = typing
        invalidateMarkers()
        relayoutEnd()
        refresh()
    }

    private func relayoutEnd() {
        let n = storage.length
        if n > 0 { layout.invalidateLayout(forCharacterRange: NSRange(location: n - 1, length: 1), actualCharacterRange: nil) }
        pageViews.last?.needsDisplay = true
    }

    func setParagraph(_ name: String, _ f: (inout ParaProps) -> Void) {
        formatParagraphs(name) { a in
            var p = ParaProps(a)
            f(&p)
            p.apply(to: &a)
        }
    }

    func toggle(_ key: WritableKeyPath<RunProps, Bool?>, _ name: String) {
        let on = !(RunProps(currentAttributes)[keyPath: key] ?? false)
        formatRuns(name) { $0[keyPath: key] = on }
    }
    func toggleUnderline() {
        let on = RunProps(currentAttributes).underline == "none"
        formatRuns("Underline") { $0.underline = on ? "single" : "none" }
    }
    func toggleVertical(_ v: String) {
        let on = RunProps(currentAttributes).vertAlign != v
        formatRuns(v == "superscript" ? "Superscript" : "Subscript") { $0.vertAlign = on ? v : "baseline" }
    }

    // MARK: Styles

    /// Changes the style and keeps manual formatting that differed from the previous one.
    func applyStyle(_ id: String) {
        formatParagraphs("Style") { a in self.restyle(&a, to: id) }
    }

    private func restyle(_ a: inout Attributes, to id: String) {
        let c = a[.scCharacterStyle] as? String
        let manual = RunProps(a).diff(from: document.styles.run(document.styleID(a), character: c))
        a[.scParagraphStyle] = id
        a[.scParagraphExtras] = nil
        a[.scParagraphSource] = nil
        document.styles.paragraph(id, list: nil, numbering: document.numbering).apply(to: &a)
        document.styles.run(id, character: c).merging(manual).apply(to: &a)
    }

    func clearFormatting() {
        let r = selection
        let change = { (a: inout Attributes) in
            a[.scCharacterStyle] = nil
            a[.scRunExtras] = nil
            a[.scRunSource] = nil
            self.document.styles.run(self.document.styleID(a)).apply(to: &a)
        }
        if r.length > 0 { edit(r, "Clear Formatting") { transform(r, change) } }
        var t = text.typingAttributes
        change(&t)
        text.typingAttributes = t
        refresh()
    }

    // MARK: Lists

    func toggleList(_ kind: ListKind) {
        if status.list == kind { return setParagraph("Remove List") { $0.numID = 0; $0.left = 0; $0.firstLine = 0 } }
        // Continue the previous paragraph's list if it is of the same kind.
        let start = ns.paragraphRange(for: selection).location
        var num: Int?
        if start > 0, let l = storage.attribute(.scList, at: start - 1, effectiveRange: nil) as? ListRef,
           document.numbering.kind(l.numID, l.level) == kind { num = l.numID }
        setList(num ?? document.numbering.newList(kind), "List")
    }

    private func setList(_ num: Int, _ name: String) {
        setParagraph(name) { p in self.place(&p, num, p.numID == 0 ? 0 : p.level ?? 0) }
    }

    private func place(_ p: inout ParaProps, _ num: Int, _ level: Int) {
        let l = document.numbering.level(num, level)
        p.numID = num; p.level = level
        p.left = l?.left ?? p.left; p.firstLine = l?.firstLine ?? p.firstLine
    }

    func indent(_ delta: Int) {
        setParagraph(delta > 0 ? "Increase Indent" : "Decrease Indent") { p in
            if p.numID! > 0 {
                let level = min(8, max(0, p.level! + delta))
                if self.document.numbering.level(p.numID!, level) != nil { self.place(&p, p.numID!, level) }
            } else { p.left = max(0, p.left! + 36 * CGFloat(delta)) }
        }
    }

    private func invalidateMarkers() {
        markers = nil
        pageViews.forEach { $0.needsDisplay = true }
        pagesView.needsDisplay = true
    }

    func drawMarkers(in view: PageTextView, dirty: NSRect) {
        guard let container = view.textContainer else { return }
        let all = markers ?? document.numbering.markers(in: storage, trailing: trailing?[.scList] as? ListRef)
        markers = all
        if all.isEmpty { return }

        func draw(_ marker: String, _ a: Attributes, _ line: NSRect, baseline: CGFloat?) {
            guard line.intersects(dirty), let ref = a[.scList] as? ListRef else { return }
            var look: Attributes = [.font: a[.font] ?? NSFont.systemFont(ofSize: 11)]
            look[.foregroundColor] = a[.foregroundColor]
            let font = look[.font] as! NSFont
            let indent = (a[.paragraphStyle] as? NSParagraphStyle)?.headIndent ?? 0
            let y = baseline.map { $0 - font.ascender } ?? line.maxY - layout.defaultLineHeight(for: font)
            (marker as NSString).draw(at: NSPoint(x: line.minX + indent + ref.firstLine, y: y), withAttributes: look)
        }
        let glyphs = layout.glyphRange(for: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for (location, marker) in all where NSLocationInRange(location, chars) {
            let g = layout.glyphIndexForCharacter(at: location)
            let line = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            draw(marker, storage.attributes(at: location, effectiveRange: nil), line, baseline: line.minY + layout.location(forGlyphAt: g).y)
        }
        if let m = all[storage.length], let t = trailing, layout.extraLineFragmentTextContainer === container {
            draw(m, t, layout.extraLineFragmentRect, baseline: nil)
        }
    }

    // MARK: Keyboard

    /// Return key. Returns false to get NSTextView's default behavior.
    func handleNewline() -> Bool {
        // Marks at the end of the paragraph, such as the end of a bookmark, stay in it.
        if selection.length == 0, case let end = NSMaxRange(contents(of: paragraphRange(at: selection.location))), end > selection.location,
           (selection.location..<end).allSatisfy(storage.isHidden) { text.setSelectedRange(NSRange(location: end, length: 0)) }
        let a = currentAttributes, p = paragraphRange(at: selection.location), body = contents(of: p)
        if selection.length == 0, NSMaxRange(body) == selection.location, Self.isRule(ns.substring(with: body)) {
            undoManager.beginUndoGrouping()
            defer { undoManager.endUndoGrouping() }
            text.insertText("", replacementRange: body)
            insertHorizontalLine()
            return true
        }
        if selection.length == 0, body.length == 0, let l = a[.scList] as? ListRef {
            // Return on an empty item: move up a level or end the list.
            if l.level > 0 { indent(-1) } else { setParagraph("Remove List") { $0.numID = 0; $0.left = 0; $0.firstLine = 0 } }
            return true
        }
        let id = document.styleID(a), next = document.styles.next(after: id)
        let atEnd = NSMaxRange(selection) == NSMaxRange(contents(of: paragraphRange(at: NSMaxRange(selection)))) && body.length > 0
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        text.superInsertNewline()
        if caretInTrailingParagraph { captureTrailing() }
        if atEnd, next != id {
            formatParagraphs("Typing") { a in
                a[.scCharacterStyle] = nil
                a[.scRunExtras] = nil
            a[.scRunSource] = nil
                RunProps().apply(to: &a)
                self.restyle(&a, to: next)
                self.document.styles.run(next).apply(to: &a)
            }
        }
        return true
    }

    private func captureTrailing() {
        var t = text.typingAttributes
        t.setBlocks([])
        t[.attachment] = nil
        t[.link] = nil
        t[.scRevision] = nil
        t[.scSection] = nil
        trailing = t
    }

    /// Protects cell boundaries and removes the list marker on Backspace.
    func handleDelete(forward: Bool) -> Bool {
        guard selection.length == 0 else { return false }
        // Delete the character next to the invisible marks, not the marks.
        var at = selection.location
        while storage.isHidden(at: forward ? at : at - 1) { at += forward ? 1 : -1 }
        if at != selection.location { text.setSelectedRange(NSRange(location: at, length: 0)) }
        if !forward, at == paragraphRange(at: at).location, currentAttributes[.scList] != nil {
            setParagraph("Remove List") { $0.numID = 0; $0.firstLine = 0 }
            return true
        }
        // Boundary about to be deleted: the paragraph break between two different blocks.
        let boundary = forward ? at : at - 1
        guard boundary >= 0, boundary < storage.length, contents(of: paragraphRange(at: boundary)).upperBound == boundary else { return false }
        let here = storage.attributes(at: boundary, effectiveRange: nil).cell
        let after = boundary + 1 < storage.length ? storage.attributes(at: boundary + 1, effectiveRange: nil).cell : nil
        return here !== after
    }

    func handleTab(back: Bool) -> Bool {
        if let cell = currentAttributes.cell {
            moveCell(from: cell, back: back)
            return true
        }
        if currentAttributes[.scList] != nil, selection.location == paragraphRange(at: selection.location).location || back {
            indent(back ? -1 : 1)
            return true
        }
        return false
    }

    // MARK: Insert

    func insertText(_ content: NSAttributedString, _ name: String) {
        trackSelectionRemoval()
        let s = NSMutableAttributedString(attributedString: content), r = selection, whole = NSRange(location: 0, length: s.length)
        s.removeAttribute(.scRevision, range: whole)
        if isTracking { s.addAttribute(.scRevision, value: Revision(inserted: .now(author)), range: whole) }
        if edit(r, name, replacement: s) { text.setSelectedRange(NSRange(location: r.location + s.length, length: 0)) }
    }

    /// Three or more dashes on a line of their own. The system may have joined some into longer ones.
    private static func isRule(_ s: String) -> Bool {
        let weight = s.reduce(0) { $0 + ($1 == "-" || $1 == "_" ? 1 : $1 == "–" || $1 == "—" ? 2 : -1000) }
        return weight >= 3 && Set(s).isDisjoint(with: "_") != Set(s).isSubset(of: "_")
    }

    /// A line across the page: an empty paragraph with a border, as Word makes them.
    func insertHorizontalLine() {
        let p = paragraphRange(at: selection.location), body = contents(of: p)
        var line = document.attributes(style: document.styles.defaultParagraphID)
        if let cell = currentAttributes.cell { line.setBlocks([cell]) }
        var props = ParaProps(line)
        props.borders = .below
        props.apply(to: &line)
        let s = NSMutableAttributedString(string: "\n", attributes: line)
        var at = p.location
        if body.length > 0 {
            at = NSMaxRange(p)
            // At the end of the document there is no line break yet to go after.
            if NSMaxRange(body) == at { s.insert(NSAttributedString(string: "\n", attributes: currentAttributes.filter { $0.key != .attachment }), at: 0) }
        }
        text.setSelectedRange(NSRange(location: at, length: 0))
        insertText(s, "Insert Line")
        // What follows is ordinary text, even if there is nothing there yet.
        if caretInTrailingParagraph {
            var t = trailing ?? fallbackTrailing, p = ParaProps(t)
            p.borders = Borders()
            p.apply(to: &t)
            trailing = t
            text.typingAttributes = t
            invalidateMarkers()
        }
    }

    // MARK: Outline

    struct OutlineItem: Identifiable, Equatable {
        var id: Int
        var level: Int
        var text: String
        var range: NSRange
    }

    private func refreshOutline() {
        let found = headings { name in
            let name = name.lowercased()
            return name == "title" ? 1 : name.hasPrefix("heading ") ? Int(name.dropFirst(8)) : nil
        }
        let items = found.enumerated().map { OutlineItem(id: $0, level: $1.level, text: plainText($1.range), range: $1.range) }
        if items != outline { outline = items }
    }

    // MARK: Image size

    /// The selected image, or the one next to the insertion point.
    var currentImage: (image: ImageAttachment, location: Int)? {
        for i in [selection.location, selection.location - 1] where i >= 0 && i < storage.length {
            if let m = storage.attribute(.attachment, at: i, effectiveRange: nil) as? ImageAttachment { return (m, i) }
        }
        return nil
    }

    func resizeImage(at i: Int, to size: NSSize) {
        guard i < storage.length, let old = storage.attribute(.attachment, at: i, effectiveRange: nil) as? ImageAttachment, size.width >= 4, size.height >= 4 else { return }
        let new = old.resized(to: size), r = NSRange(location: i, length: 1)
        edit(r, "Resize Image") { storage.addAttribute(.attachment, value: new, range: r) }
        layout.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
        text.didChangeText()
    }

    func insertSymbol(_ s: String) {
        var a = text.typingAttributes
        a[.link] = nil
        insertText(NSAttributedString(string: s, attributes: a), "Insert Symbol")
    }

    func insertPageBreak() {
        guard currentAttributes.cell == nil else { return NSSound.beep() }
        var a = text.typingAttributes
        a[.link] = nil
        insertText(NSAttributedString(string: "\u{0C}", attributes: a), "Insert Page Break")
    }

    @discardableResult
    func insertImage(_ data: Data, name: String) -> Bool {
        guard NSImage(data: data) != nil else { return false }
        let t = ImageAttachment.make(data, name: name, size: nil)
        ImageAttachment.fit(t, in: availableSize)
        var a = text.typingAttributes
        a[.attachment] = t
        a[.link] = nil
        insertText(NSAttributedString(string: "\u{FFFC}", attributes: a), "Insert Image")
        return true
    }

    private var availableSize: NSSize {
        var s = document.page.content
        if let c = currentAttributes.cell { s.width = max(20, c.contentWidth) }
        s.height = tallestImage
        return s
    }

    /// The shortest body among the first pages, which cover every kind of header.
    private var tallestImage: CGFloat { max(24, (0..<3).map { pagesView.bodyRect($0).height }.min()! - 24) }

    /// Prepares pasted or dragged images, which arrive without a size.
    private func fitImages(_ range: NSRange) {
        let max = NSSize(width: document.page.content.width, height: tallestImage)
        storage.enumerateAttribute(.attachment, in: range) { v, r, _ in
            guard var t = v as? NSTextAttachment else { return }
            let before = t.bounds
            if t.bounds.width <= 0, let data = t.fileWrapper?.isRegularFile == true ? t.fileWrapper?.regularFileContents : nil,
               NSImage(data: data) != nil {
                t = ImageAttachment.make(data, name: t.fileWrapper?.preferredFilename ?? "", size: nil)
                storage.addAttribute(.attachment, value: t, range: r)
            }
            if t.bounds.width > 0 { ImageAttachment.fit(t, in: max) }
            if t.bounds != before { layout.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil) }
        }
    }

    var currentLink: String? {
        guard storage.length > 0 else { return nil }
        let v = storage.attribute(.link, at: min(selection.location, storage.length - 1), effectiveRange: nil)
        return (v as? URL)?.absoluteString ?? v as? String
    }

    func setLink(_ address: String?) {
        var r = selection
        if r.length == 0, r.location < storage.length, storage.attribute(.link, at: r.location, effectiveRange: nil) != nil {
            _ = storage.attribute(.link, at: r.location, longestEffectiveRange: &r, in: NSRange(location: 0, length: storage.length))
        }
        guard let address, !address.isEmpty else {
            guard r.length > 0 else { return }
            edit(r, "Remove Link") {
                transform(r) { a in
                    a[.link] = nil
                    var p = RunProps(a)
                    let b = self.document.styles.run(self.document.styleID(a))
                    a[.scCharacterStyle] = nil
                    p.color = b.color; p.underline = b.underline
                    p.apply(to: &a)
                }
            }
            return refresh()
        }
        if address.hasPrefix("#") { return setLinkTarget(address, r, address) }
        let full = address.contains(":") ? address : address.contains("@") ? "mailto:" + address : "https://" + address
        guard let url = URL(string: full) else { return NSSound.beep() }
        setLinkTarget(url, r, address)
    }

    /// `target` is a URL or "#" and the name of a bookmark.
    private func setLinkTarget(_ target: Any, _ r: NSRange, _ address: String) {
        let look = { (a: inout Attributes) in
            a[.link] = target
            var p = RunProps(a)
            p.color = Templates.accent; p.underline = "single"
            p.apply(to: &a)
        }
        if r.length > 0 { edit(r, "Insert Link") { transform(r, look) } } else {
            var a = text.typingAttributes
            look(&a)
            insertText(NSAttributedString(string: address, attributes: a), "Insert Link")
        }
        refresh()
    }

    // MARK: Pasteboard

    /// What was last copied and where. Objects can only be pasted back into the document whose parts they use.
    private static var lastCopy: (editor: WeakEditor, data: Data)?

    /// Whether something in a pasted fragment has a place in this document, and as what.
    private func pastes(_ m: OpaqueMark, sameDocument: Bool, bookmarks: inout [Int: Bool]) -> Bool {
        switch m.role {
        case .object: return sameDocument || m.isPortable
        case .block, .open(.field), .close(.field), .point: return sameDocument
        // A bookmark exists once: it can be cut and pasted but not copied.
        case .open(.bookmark):
            bookmarks[m.group] = sameDocument && !storage.opaqueMarks().contains { $0.mark.role == .open(.bookmark) && $0.mark.name == m.name }
            return bookmarks[m.group]!
        case .close(.bookmark): return bookmarks[m.group] ?? false
        case .open, .close: return false
        }
    }

    func fragment(_ range: NSRange) -> Data? {
        // Deleted text is not copied, and what is copied is no longer a change.
        let s = NSMutableAttributedString()
        storage.enumerateAttribute(.scRevision, in: range) { v, r, _ in
            if (v as? Revision)?.deleted == nil { s.append(storage.attributedSubstring(from: r)) }
        }
        s.removeAttribute(.scRevision, range: NSRange(location: 0, length: s.length))
        // Copying a paragraph doesn't copy the section it closes.
        s.removeAttribute(.scSection, range: NSRange(location: 0, length: s.length))
        guard s.length > 0 else { return nil }
        let data = try? document.data(content: s, trailing: NSMaxRange(range) == storage.length ? trailing ?? fallbackTrailing : fallbackTrailing)
        Self.lastCopy = data.map { (WeakEditor(editor: self), $0) }
        return data
    }

    func insert(fragment data: Data) -> Bool {
        guard let other = try? DocxDocument(data: data) else { return false }
        let target = currentAttributes
        var s = NSMutableAttributedString(attributedString: other.content)
        if let cell = target.cell { s = NSMutableAttributedString(attributedString: s.settingBlocks([cell])) }
        let multi = s.string.contains("\n")
        let same = Self.lastCopy?.editor.editor === self && Self.lastCopy?.data == data
        var bookmarks: [Int: Bool] = [:], dropped: [NSRange] = []
        for (m, at) in s.opaqueMarks() where !pastes(m, sameDocument: same, bookmarks: &bookmarks) { dropped.append(NSRange(location: at, length: 1)) }
        dropped.reversed().forEach(s.deleteCharacters)
        var nums: [Int: Int] = [:], comments: [Int: Int] = [:]
        s.enumerateAttributes(in: NSRange(location: 0, length: s.length)) { a, r, _ in
            var a = a
            if multi {
                // Map styles and lists to this document's own.
                let old = other.styles.styles[other.styleID(a)]
                a[.scParagraphStyle] = old.flatMap { document.styles.id(named: $0.name) } ?? document.styles.defaultParagraphID
                if let l = a[.scList] as? ListRef {
                    let same = document.numbering.levels(l.numID) == other.numbering.levels(l.numID)
                    let n = nums[l.numID] ?? (same ? l.numID : document.numbering.newList(levels: other.numbering.levels(l.numID)))
                    nums[l.numID] = n
                    a[.scList] = ListRef(numID: n, level: l.level, firstLine: l.firstLine)
                }
            } else { for k in NSAttributedString.Key.paragraphLevel { a[k] = target[k] } }
            // Notes and comments are copied under new ids.
            a[.scComments] = (a[.scComments] as? [Int])?.compactMap { old -> Int? in
                if comments[old] == nil, var c = other.annotations.comments[old] {
                    c.isOriginal = false
                    comments[old] = document.annotations.add(c)
                }
                return comments[old]
            }
            if !same {
                // Position and effects refer to parts of the other document, and to names this one may not declare.
                (a[.attachment] as? ImageAttachment)?.raw = nil
                a[.scRunExtras] = (a[.scRunExtras] as? [String])?.filter { $0.hasPrefix("<w:") }
                // Theme colors and fonts are another matter in another theme.
                a[.scRunSource] = nil
            }
            if let m = a[.attachment] as? FootnoteMark, !m.isEndnote {
                if var n = other.annotations.footnotes[m.id] {
                    n.isOriginal = false; n.edited = true
                    a[.attachment] = FootnoteMark.make(id: document.annotations.add(n))
                }
            }
            if let c = a[.scCharacterStyle] as? String, document.styles.styles[c] == nil { a[.scCharacterStyle] = nil }
            s.setAttributes(a, range: r)
        }
        if !same { s.footnoteMarks(endnotes: true).reversed().forEach { s.deleteCharacters(in: NSRange(location: $0.location, length: 1)) } }
        // A table must start in its own paragraph.
        if s.length > 0, s.attributes(at: 0, effectiveRange: nil).cell != nil, target.cell == nil,
           selection.location != paragraphRange(at: selection.location).location {
            s.insert(NSAttributedString(string: "\n", attributes: target), at: 0)
        }
        insertText(s, "Paste")
        return true
    }

    /// Fits text pasted from another application into the current cell.
    func adopt(_ range: NSRange, target: Attributes) {
        guard range.length > 0, NSMaxRange(range) <= storage.length, let cell = target.cell else { return }
        transform(range) { $0.setBlocks([cell]) }
    }

    // MARK: Footnotes

    /// Text of a page's footnotes, each preceded by its number.
    private func noteText(_ marks: [FootnoteMark]) -> NSAttributedString? {
        let s = NSMutableAttributedString()
        for m in marks {
            guard let n = m.isEndnote ? document.annotations.endnotes[m.id] : document.annotations.footnotes[m.id] else { continue }
            var a = n.text.length > 0 ? n.text.attributes(at: 0, effectiveRange: nil) : document.footnoteAttributes
            if s.length > 0 { s.append(NSAttributedString(string: "\n", attributes: s.attributes(at: s.length - 1, effectiveRange: nil).filter { $0.key != .attachment })) }
            a[.attachment] = nil
            a[.link] = nil
            var p = RunProps(a)
            p.vertAlign = "superscript"; p.underline = "none"
            var raised = a
            p.apply(to: &raised)
            s.append(NSAttributedString(string: m.label, attributes: raised))
            s.append(NSAttributedString(string: " ", attributes: a))
            s.append(n.text)
        }
        return s.length == 0 ? nil : s
    }

    private var shownEndnotes: (ids: [Int], page: PageSetup)?

    private func layoutEndnotes(all: Bool) {
        let marks = storage.footnoteMarks(endnotes: true)
        if marks.isEmpty, shownEndnotes == nil { return }
        for (i, m) in marks.enumerated() where m.mark.update(number: i + 1, format: document.endnoteFormat, attributes: storage.attributes(at: m.location, effectiveRange: nil)) {
            layout.invalidateLayout(forCharacterRange: NSRange(location: m.location, length: 1), actualCharacterRange: nil)
        }
        let ids = marks.map(\.mark.id)
        if !all, let shown = shownEndnotes, shown.ids == ids, shown.page == document.page { return }
        shownEndnotes = marks.isEmpty ? nil : (ids, document.page)
        pagesView.setEndnotes(noteText(marks.map(\.mark)))
    }

    private func marks(onPage i: Int) -> [FootnoteMark] {
        guard let c = pageViews[i].textContainer else { return [] }
        return storage.footnoteMarks(in: layout.characterRange(forGlyphRange: layout.glyphRange(for: c), actualGlyphRange: nil)).map(\.mark)
    }

    private func setReserve(_ marks: [FootnoteMark], page i: Int) {
        pagesView.reserve(noteText(marks), page: i)
        let r = pagesView.textRect(i)
        guard pageViews[i].frame != r else { return }
        pageViews[i].frame = r
        pageViews[i].textContainer?.size = r.size
    }

    /// Numbers the footnotes and gives each page room for its own. Pages are settled in order,
    /// so a reference pushed to the next page is dealt with there.
    private func layoutFootnotes(all: Bool = false) {
        layoutEndnotes(all: all)
        let marks = storage.footnoteMarks()
        if marks.isEmpty, pagesView.footnotes.isEmpty { return }
        for (i, m) in marks.enumerated() where m.mark.update(number: i + 1, attributes: storage.attributes(at: m.location, effectiveRange: nil)) {
            layout.invalidateLayout(forCharacterRange: NSRange(location: m.location, length: 1), actualCharacterRange: nil)
        }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))

        // Typing rarely moves a reference to another page: only then is everything after it laid out again.
        var page = 0
        if !all {
            while page < pageViews.count, self.marks(onPage: page).map(\.id) == shownFootnotes[page] ?? [] { page += 1 }
        }
        let settled = page
        settlingFootnotes = true
        while page < pageViews.count {
            setReserve([], page: page)
            layout.ensureLayout(for: pageViews[page].textContainer!)
            let wanted = self.marks(onPage: page)
            if !wanted.isEmpty {
                setReserve(wanted, page: page)
                layout.ensureLayout(for: pageViews[page].textContainer!)
            }
            page += 1
        }
        settlingFootnotes = false
        if settled < page {
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: storage.length))
            trimPages()
        }
        var shown: [Int: [Int]] = [:], texts: [Int: NSAttributedString] = [:]
        for i in pageViews.indices {
            let m = self.marks(onPage: i)
            if !m.isEmpty { shown[i] = m.map(\.id); texts[i] = noteText(m) }
        }
        shownFootnotes = shown
        pagesView.footnotes = texts
    }

    func footnoteIDs(onPage i: Int) -> [Int] { shownFootnotes[i] ?? [] }
    func footnoteNumber(_ id: Int) -> Int? { storage.footnoteMarks().first { $0.mark.id == id }?.mark.number }

    func insertFootnote(_ content: (text: NSAttributedString, trailing: Attributes)) {
        let id = document.annotations.add(Footnote(text: content.text, trailing: content.trailing, edited: true))
        var a = text.typingAttributes
        a[.link] = nil
        text.setSelectedRange(NSRange(location: NSMaxRange(selection), length: 0))
        var p = RunProps(a)
        p.vertAlign = "superscript"
        let typing = a
        p.apply(to: &a)
        a[.attachment] = FootnoteMark.make(id: id)
        insertText(NSAttributedString(string: "\u{FFFC}", attributes: a), "Insert Footnote")
        text.typingAttributes = typing
    }

    func setFootnote(_ id: Int, _ content: (text: NSAttributedString, trailing: Attributes)) {
        guard var n = document.annotations.footnotes[id] else { return }
        let old = n
        (n.text, n.trailing, n.edited) = (content.text, content.trailing, true)
        replaceFootnote(id, n, old)
    }

    private func replaceFootnote(_ id: Int, _ new: Footnote, _ old: Footnote) {
        undoManager.registerUndo(withTarget: self) { e in MainActor.assumeIsolated { e.replaceFootnote(id, old, new) } }
        undoManager.setActionName("Edit Footnote")
        document.annotations.footnotes[id] = new
        layoutFootnotes(all: true)
        refresh()
        onChange()
    }

    // MARK: Comments

    struct CommentItem: Identifiable, Equatable {
        var id: Int
        var comment: Comment
        var quote: String
    }

    private func refreshComments() {
        let items = storage.commentRanges().compactMap { id, r -> CommentItem? in
            guard let c = document.annotations.comments[id] else { return nil }
            let quote = storage.quote(NSRange(location: r.location, length: min(r.length, 120)))
                .replacingOccurrences(of: "\n", with: " ")
            return CommentItem(id: id, comment: c, quote: quote)
        }
        if items != comments { comments = items }
        let found = findChanges()
        if found != changes { changes = found }
    }

    /// Text a new comment would refer to: the selection or the word at the insertion point.
    var commentTarget: NSRange? {
        var r = selection
        if r.length == 0, storage.length > 0 { r = text.selectionRange(forProposedRange: r, granularity: .selectByWord) }
        return r.length > 0 && !ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? r : nil
    }

    func addComment(_ body: String, author: String, to range: NSRange) {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        let id = document.annotations.add(Comment(author: author, date: Date(), text: body))
        edit(range, "Add Comment") { transform(range) { $0[.scComments] = (($0[.scComments] as? [Int] ?? []) + [id]).sorted() } }
    }

    func deleteComment(_ id: Int) {
        guard let r = storage.commentRanges().first(where: { $0.id == id })?.range else { return }
        edit(r, "Delete Comment") {
            transform(r) { a in
                let rest = (a[.scComments] as? [Int] ?? []).filter { $0 != id }
                a[.scComments] = rest.isEmpty ? nil : rest
            }
        }
    }

    func setComment(_ id: Int, _ body: String) {
        guard var c = document.annotations.comments[id], c.text != body else { return }
        let old = c
        c.text = body; c.edited = true
        replaceComment(id, c, old)
    }

    private func replaceComment(_ id: Int, _ new: Comment, _ old: Comment) {
        undoManager.registerUndo(withTarget: self) { e in MainActor.assumeIsolated { e.replaceComment(id, old, new) } }
        undoManager.setActionName("Edit Comment")
        document.annotations.comments[id] = new
        refreshComments()
        onChange()
    }

    func selectComment(_ id: Int) {
        if let r = storage.commentRanges().first(where: { $0.id == id })?.range { select(r) }
    }

    func select(_ r: NSRange) {
        guard NSMaxRange(r) <= storage.length else { return }
        text.setSelectedRange(r)
        text.scrollRangeToVisible(r)
        pagesView.window?.makeFirstResponder(pageViews[pageIndex(at: r.location)])
    }

    func drawCommentHighlights(in view: PageTextView, dirty: NSRect) {
        guard !comments.isEmpty, NSGraphicsContext.currentContextDrawingToScreen(), let c = view.textContainer else { return }
        let chars = layout.characterRange(forGlyphRange: layout.glyphRange(for: c), actualGlyphRange: nil)
        NSColor(hex: "FFE58A")!.withAlphaComponent(0.6).setFill()
        storage.enumerateAttribute(.scComments, in: chars) { v, r, _ in
            guard (v as? [Int])?.isEmpty == false else { return }
            let g = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: c) { rect, _ in
                if rect.intersects(dirty) { rect.fill() }
            }
        }
    }

    // MARK: Tables

    private struct TableInfo {
        var range: NSRange
        var table: NSTextTable
        var cells: [(block: NSTextTableBlock, range: NSRange)]
        var isRegular: Bool { cells.allSatisfy { $0.block.rowSpan == 1 && $0.block.columnSpan == 1 } }
        var rows: Int { (cells.map { $0.block.startingRow }.max() ?? 0) + 1 }
        var columns: Int { (cells.map { $0.block.startingColumn }.max() ?? 0) + 1 }
    }

    private func tableInfo() -> TableInfo? {
        guard let table = currentAttributes.cell?.table else { return nil }
        func cell(_ p: NSRange) -> NSTextTableBlock? {
            guard p.length > 0, let c = storage.attributes(at: p.location, effectiveRange: nil).cell, c.table === table else { return nil }
            return c
        }
        var start = paragraphRange(at: selection.location).location
        while start > 0, case let p = paragraphRange(at: start - 1), cell(p) != nil { start = p.location }
        var info = TableInfo(range: NSRange(location: start, length: 0), table: table, cells: [])
        var at = start
        while at < storage.length, case let p = paragraphRange(at: at), let c = cell(p) {
            if let last = info.cells.last, last.block === c { info.cells[info.cells.count - 1].range.length += p.length }
            else { info.cells.append((c, p)) }
            at = NSMaxRange(p)
        }
        info.range.length = at - start
        return info
    }

    /// Row and column operations require a table without merged cells.
    var canEditTableStructure: Bool { tableInfo()?.isRegular ?? false }

    func insertTable(rows: Int, columns: Int) {
        guard currentAttributes.cell == nil else { return NSSound.beep() }
        let table = DocxTable.make(columns: columns, widths: Array(repeating: document.page.content.width / CGFloat(columns), count: columns), raw: nil)
        let base = document.attributes(style: document.styles.defaultParagraphID)
        let s = NSMutableAttributedString()
        for r in 0..<rows {
            for c in 0..<columns { s.append(emptyCell(newBlock(table, r, c, like: nil), base)) }
        }
        let p = paragraphRange(at: selection.location), body = contents(of: p)
        var at = p.location
        if body.length > 0 {
            at = NSMaxRange(p)
            if NSMaxRange(body) == at {   // last paragraph, no trailing line break
                s.insert(NSAttributedString(string: "\n", attributes: storage.attributes(at: at - 1, effectiveRange: nil)), at: 0)
            }
        }
        let lead = s.length - rows * columns
        if edit(NSRange(location: at, length: 0), "Insert Table", replacement: s) {
            text.setSelectedRange(NSRange(location: at + lead, length: 0))
        }
    }

    private func newBlock(_ t: DocxTable, _ r: Int, _ c: Int, like: NSTextTableBlock?) -> DocxCell {
        let b = DocxCell(table: t, row: r, column: c)
        if let like { b.copyLook(from: like) } else { DocxCell.edges.forEach { b.setBorder(0.5, DocxTable.gridColor, $0) } }
        return b
    }

    private func emptyCell(_ b: NSTextTableBlock, _ base: Attributes) -> NSAttributedString {
        var a = base
        var p = ParaProps(a)
        p.after = 0; p.before = 0
        p.apply(to: &a)
        a.setBlocks([b])
        return NSAttributedString(string: "\n", attributes: a)
    }

    enum TableEdit { case addRow, addColumn, deleteRow, deleteColumn, deleteTable }

    func editTable(_ op: TableEdit) {
        guard let info = tableInfo(), let current = currentAttributes.cell else { return NSSound.beep() }
        let R = info.rows, C = info.columns, r0 = current.startingRow, c0 = current.startingColumn
        if op == .deleteTable || (op == .deleteRow && R == 1) || (op == .deleteColumn && C == 1) {
            if edit(info.range, "Delete Table", replacement: NSAttributedString()) { text.setSelectedRange(NSRange(location: info.range.location, length: 0)) }
            return refresh()
        }
        guard info.isRegular else { return NSSound.beep() }

        var rowMap = Array(0..<R), columnMap = Array(0..<C), fresh: (row: Int?, column: Int?) = (nil, nil)
        var name = ""
        switch op {
        case .addRow: rowMap.insert(r0, at: r0 + 1); fresh.row = r0 + 1; name = "Insert Row"
        case .addColumn: columnMap.insert(c0, at: c0 + 1); fresh.column = c0 + 1; name = "Insert Column"
        case .deleteRow: rowMap.remove(at: r0); name = "Delete Row"
        case .deleteColumn: columnMap.remove(at: c0); name = "Delete Column"
        case .deleteTable: return
        }
        let oldWidths = (info.table as? DocxTable)?.columnWidths ?? []
        let total = oldWidths.count >= C ? oldWidths.reduce(0, +) : document.page.content.width
        var widths = columnMap.map { $0 < oldWidths.count ? oldWidths[$0] : total / CGFloat(C) }
        let k = total / max(1, widths.reduce(0, +))
        widths = widths.map { $0 * k }

        let table = DocxTable.make(columns: columnMap.count, widths: widths, raw: (info.table as? DocxTable)?.rawProperties)
        let out = NSMutableAttributedString()
        var caret = 0
        let focus = (min(op == .addRow ? r0 + 1 : r0, rowMap.count - 1), min(op == .addColumn ? c0 + 1 : c0, columnMap.count - 1))
        for (r, oldR) in rowMap.enumerated() {
            for (c, oldC) in columnMap.enumerated() {
                if (r, c) == focus { caret = out.length }
                let old = info.cells.first { $0.block.startingRow == oldR && $0.block.startingColumn == oldC }
                let block = newBlock(table, r, c, like: old?.block ?? current)
                if let old, r != fresh.row, c != fresh.column {
                    block.control = (old.block as? DocxCell)?.control
                    out.append(storage.attributedSubstring(from: old.range).settingBlocks([block]))
                } else { out.append(emptyCell(block, document.attributes(style: document.styles.defaultParagraphID))) }
            }
        }
        if edit(info.range, name, replacement: out) { text.setSelectedRange(NSRange(location: info.range.location + caret, length: 0)) }
        refresh()
    }

    private func moveCell(from cell: NSTextTableBlock, back: Bool) {
        guard let info = tableInfo(), let i = info.cells.firstIndex(where: { $0.block === cell }) else { return }
        let j = i + (back ? -1 : 1)
        if j < 0 { return }
        if j == info.cells.count { return info.isRegular ? addRowAtEnd() : NSSound.beep() }
        let r = info.cells[j].range
        text.setSelectedRange(NSRange(location: r.location, length: max(0, r.length - 1)))
    }

    private func addRowAtEnd() {
        editTable(.addRow)
        guard let info = tableInfo(), let first = info.cells.first(where: { $0.block.startingRow == info.rows - 1 }) else { return }
        text.setSelectedRange(NSRange(location: first.range.location, length: 0))
    }
}

/// Remembers where something was copied without keeping the document open.
private struct WeakEditor { weak var editor: Editor? }

// MARK: - Delegates

extension Editor: @preconcurrency NSLayoutManagerDelegate, @preconcurrency NSTextStorageDelegate, NSTextViewDelegate {
    func layoutManager(_ l: NSLayoutManager, didCompleteLayoutFor container: NSTextContainer?, atEnd: Bool) {
        if let container, atEnd {
            // While footnotes are being settled, page by page, no page may disappear.
            if !settlingFootnotes, let i = l.textContainers.firstIndex(of: container) { removePages(after: i) }
        } else if container == nil || container === l.textContainers.last {
            // AppKit may report the last page again, as unfinished, when everything is already in place.
            if let c = container, l.numberOfGlyphs > 0, !needsInsertionLine || l.extraLineFragmentTextContainer != nil,
               l.textContainer(forGlyphAt: l.numberOfGlyphs - 1, effectiveRange: nil, withoutAdditionalLayout: true) === c { return }
            // Two consecutive empty pages mean something fits on no page: stop adding more.
            let empty = l.textContainers.suffix(2).filter { l.glyphRange(forBoundingRectWithoutAdditionalLayout: NSRect(origin: .zero, size: $0.size), in: $0).length == 0 }
            if pageViews.count > 2, empty.count == 2 {
                // Without room for the rest, the text system would keep asking for it.
                overflows = true
                l.textContainers.last?.size.height = 1_000_000
                return
            }
            addPage()
        }
        if !trimScheduled {
            trimScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.trimScheduled = false
                self?.trimPages()
            }
        }
    }

    func layoutManager(_ l: NSLayoutManager, paragraphSpacingBeforeGlyphAt g: Int, withProposedLineFragmentRect r: NSRect) -> CGFloat { layout.spacing(before: true, glyph: g) }
    func layoutManager(_ l: NSLayoutManager, paragraphSpacingAfterGlyphAt g: Int, withProposedLineFragmentRect r: NSRect) -> CGFloat { layout.spacing(before: false, glyph: g) }

    /// A section that starts on a new page ends the current one.
    func layoutManager(_ l: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt i: Int) -> NSLayoutManager.ControlCharacterAction {
        guard action.contains(.paragraphBreak), i < storage.length, storage.attribute(.scSection, at: i, effectiveRange: nil) != nil,
              startsNewPage(after: i) else { return action }
        return .containerBreak
    }

    /// The type of break is a property of the section that follows it.
    private func startsNewPage(after i: Int) -> Bool {
        let rest = NSRange(location: i + 1, length: storage.length - i - 1)
        var next: String?
        storage.enumerateAttribute(.scSection, in: rest) { v, _, stop in
            if let v = v as? String { next = v; stop.pointee = true }
        }
        let type = next.map { Templates.sectionType($0) } ?? document.lastSectionType
        return type != "continuous" && type != "nextColumn"
    }

    func textView(_ v: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings strings: [String]?) -> Bool {
        trackEdit(ranges.map(\.rangeValue), strings)
    }

    func textStorage(_ s: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
        guard markNextInsertion, mask.contains(.editedCharacters), range.length > 0 else { return }
        markNextInsertion = false
        s.addAttribute(.scRevision, value: Revision(inserted: .now(author)), range: range)
    }

    func textStorage(_ s: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
        markers = nil
        if mask.contains(.editedCharacters), range.length > 0, (s.string as NSString).range(of: "\u{FFFC}", range: range).length > 0 {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.fitImages(NSIntersectionRange(range, NSRange(location: 0, length: self.storage.length)))
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        if overflows, let v = pageViews.last {
            overflows = false
            v.textContainer?.size = pagesView.textRect(pageViews.count - 1).size
        }
        if storage.isLastParagraphEmpty { if trailing == nil { captureTrailing() } } else { trailing = nil }
        trimPages()
        markNextInsertion = false
        layoutFootnotes()
        refreshComments()
        invalidateMarkers()
        refresh()
        countWords()
        onChange()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if selection.length == 0, caretInTrailingParagraph, let trailing { text.typingAttributes = trailing }
        leaveLink()
        refresh()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    /// Attributes for typing next to a link or image without extending it.
    private func plain(_ a: Attributes) -> Attributes {
        var a = a
        a[.link] = nil; a[.attachment] = nil; a[.scImageAlt] = nil; a[.scCharacterStyle] = nil
        let b = document.styles.run(document.styleID(a))
        var p = RunProps(a)
        p.color = b.color; p.underline = b.underline
        p.apply(to: &a)
        return a
    }

    private func leaveLink() {
        let at = selection.location
        // New text is marked when it is inserted, or not at all.
        for k in [NSAttributedString.Key.scSection, .scTab, .scSymbol] where text.typingAttributes[k] != nil { text.typingAttributes[k] = nil }
        if text.typingAttributes[.scRevision] != nil { text.typingAttributes[.scRevision] = nil }
        // Text typed at the end of a comment's range is not part of it.
        if selection.length == 0, let own = text.typingAttributes[.scComments] as? [Int] {
            let next = at < storage.length ? storage.attribute(.scComments, at: at, effectiveRange: nil) as? [Int] ?? [] : []
            let kept = own.filter(next.contains)
            text.typingAttributes[.scComments] = kept.isEmpty ? nil : kept
        }
        guard selection.length == 0, at > 0, at <= storage.length,
              let before = storage.attribute(.link, at: at - 1, effectiveRange: nil) as? NSObject else { return }
        let after = at < storage.length ? storage.attribute(.link, at: at, effectiveRange: nil) as? NSObject : nil
        if after != before { text.typingAttributes = plain(text.typingAttributes) }
    }

    func textView(_ v: NSTextView, doubleClickedOn cell: any NSTextAttachmentCellProtocol, in rect: NSRect, at index: Int) {
        if let m = storage.attribute(.attachment, at: index, effectiveRange: nil) as? FootnoteMark, !m.isEndnote { onOpenFootnote(m.id) }
        if storage.attribute(.attachment, at: index, effectiveRange: nil) is ImageAttachment {
            text.setSelectedRange(NSRange(location: index, length: 1))
            onResizeImage()
        }
    }

    /// An untrusted document must not be able to open local files or other applications.
    func textView(_ v: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let name = link as? String, name.hasPrefix("#") {
            if let at = storage.opaqueMarks().first(where: { $0.mark.role == .open(.bookmark) && "#" + $0.mark.name == name })?.location {
                select(NSRange(location: at + 1, length: 0))
            } else { NSSound.beep() }
            return true
        }
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        if let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) } else { NSSound.beep() }
        return true
    }
}
