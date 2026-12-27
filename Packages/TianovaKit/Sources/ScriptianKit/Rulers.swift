import AppKit
import Combine
import SwiftUI

/// Ruler along the top (margins, indents and tabs) or the left side (top and bottom margins) of the document.
/// Nothing changes until the mouse is released, so each drag is a single step to undo.
@MainActor
final class RulerView: NSView {
    static let thickness: CGFloat = 24

    enum Handle: Equatable {
        case startMargin, endMargin
        case firstLine, hanging, leftIndent, rightIndent
        case tab(Int)
    }

    private let editor: Editor
    private let isVertical: Bool
    var onPageSetup: () -> Void = {}
    /// Kind of the tabs added with a click.
    private(set) var tabKind = "left"
    private var drag: (handle: Handle, page: PageSetup, para: ParaProps, removing: Bool)?
    private var subscription: AnyCancellable?
    private var observer: NSObjectProtocol?
    private static let kinds = ["left", "center", "right", "decimal"]
    /// Centimeters or inches, as set in System Settings.
    private let metric: Bool

    init(editor: Editor, vertical: Bool, clip: NSClipView, metric: Bool = Locale.current.measurementSystem != .us) {
        self.editor = editor
        isVertical = vertical
        self.metric = metric
        super.init(frame: .zero)
        // Views draw outside their bounds by default since macOS 14.
        clipsToBounds = true
        clip.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        // The publisher fires before the change.
        subscription = editor.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.update() }
        setAccessibilityElement(true)
        setAccessibilityRole(.ruler)
        setAccessibilityLabel(vertical ? "Vertical ruler" : "Horizontal ruler")
        setAccessibilityHelp("Margins can also be set in File, Page Setup.")
    }
    required init?(coder: NSCoder) { fatalError("no nib") }
    deinit { observer.map(NotificationCenter.default.removeObserver) }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); update() }

    private func update() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Geometry. Distances are in points from the edge of the paper unless they say otherwise.

    private var page: PageSetup { drag?.page ?? editor.document.page }
    private var para: ParaProps { drag?.para ?? editor.status.para }
    private var sheet: NSRect { editor.pagesView.pageRect(max(0, editor.status.page - 1)) }
    private var length: CGFloat { isVertical ? page.height : page.width }
    private var start: CGFloat { isVertical ? page.top : page.left }
    private var end: CGFloat { isVertical ? page.height - page.bottom : page.width - page.right }

    /// Column the indents are measured in: the page's, or the table cell's.
    private var column: (start: CGFloat, width: CGFloat) {
        guard !isVertical, let cell = editor.currentAttributes.cell else { return (start, end - start) }
        let before = ((cell.table as? DocxTable)?.columnWidths ?? []).prefix(cell.startingColumn).reduce(0, +)
        return (page.left + before + DocxCell.paddingX, max(8, cell.contentWidth))
    }

    /// Position in this view of a distance from the edge of the paper.
    func position(_ d: CGFloat) -> CGFloat {
        let p = NSPoint(x: sheet.minX + d, y: sheet.minY + d), q = convert(p, from: editor.pagesView)
        return isVertical ? q.y : q.x
    }
    private func distance(_ p: NSPoint) -> CGFloat {
        let q = convert(p, to: editor.pagesView)
        return isVertical ? q.y - sheet.minY : q.x - sheet.minX
    }

    private func place(of h: Handle) -> CGFloat {
        let c = column, p = para
        switch h {
        case .startMargin: return start
        case .endMargin: return end
        case .firstLine: return c.start + p.left! + p.firstLine!
        case .hanging, .leftIndent: return c.start + p.left!
        case .rightIndent: return c.start + c.width - p.right!
        case .tab(let i): return c.start + (p.tabs!.indices.contains(i) ? p.tabs![i].position : 0)
        }
    }

    func handle(at p: NSPoint) -> Handle? {
        let along = isVertical ? p.y : p.x
        func near(_ h: Handle, _ reach: CGFloat = 6) -> Bool { abs(along - position(place(of: h))) <= reach }
        if isVertical { return near(.startMargin) ? .startMargin : near(.endMargin) ? .endMargin : nil }
        // Unindented markers sit right on the margin: its grey side moves the margin, and the other the marker.
        if near(.startMargin), along < position(start) - 1 || (9...12).contains(p.y) { return .startMargin }
        if near(.endMargin), along > position(end) + 1 || p.y < 13 { return .endMargin }
        if p.y < 11, near(.firstLine) { return .firstLine }
        if p.y >= 11, p.y < 18, near(.hanging) { return .hanging }
        if p.y >= 18, near(.leftIndent) { return .leftIndent }
        if p.y >= 11, near(.rightIndent) { return .rightIndent }
        return para.tabs!.indices.map(Handle.tab).first { near($0, 5) }
    }

    // MARK: Dragging

    private var corner: NSRect { isVertical ? .zero : NSRect(x: 0, y: 0, width: Self.thickness, height: Self.thickness) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if corner.contains(p) {
            tabKind = Self.kinds[(Self.kinds.firstIndex(of: tabKind)! + 1) % Self.kinds.count]
            return needsDisplay = true
        }
        let d = distance(p), page = editor.document.page, para = editor.status.para
        if let h = handle(at: p) { drag = (h, page, para, false) } else if d > start, d < end, !isVertical {
            let c = column, at = snap(d - c.start)
            guard at > 0, at < c.width else { return }
            var new = para
            new.tabs = (para.tabs! + [TabStop(position: at, kind: tabKind)]).sorted { $0.position < $1.position }
            drag = (.tab(new.tabs!.firstIndex { $0.position == at }!), page, new, false)
        } else if event.clickCount == 2 { return onPageSetup() }
        showGuide()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let handle = drag?.handle else { return }
        let p = convert(event.locationInWindow, from: nil), free = event.modifierFlags.contains(.option)
        let d = distance(p), c = column, old = editor.status.para
        let x = free ? d - c.start : snap(d - c.start)
        // Room left for the text, whatever is dragged.
        let least: CGFloat = 72, narrow = min(36, c.width)
        func margin(_ v: CGFloat, _ other: CGFloat) -> CGFloat { min(max(0, free ? v : snap(v)), length - other - least) }
        switch handle {
        case .startMargin:
            if isVertical { drag!.page.top = margin(d, page.bottom) } else { drag!.page.left = margin(d, page.right) }
        case .endMargin:
            if isVertical { drag!.page.bottom = margin(length - d, page.top) } else { drag!.page.right = margin(length - d, page.left) }
        case .firstLine: drag!.para.firstLine = min(max(x, -c.start), c.width - old.right! - narrow) - old.left!
        case .hanging:
            let left = min(max(x, -c.start), c.width - old.right! - narrow)
            drag!.para.left = left
            drag!.para.firstLine = old.left! + old.firstLine! - left
        case .leftIndent:
            drag!.para.left = min(max(x, -c.start - min(0, old.firstLine!)), c.width - old.right! - narrow - max(0, old.firstLine!))
        case .rightIndent: drag!.para.right = max(0, c.width - max(x, old.left! + max(0, old.firstLine!) + narrow))
        case .tab(let i):
            drag!.para.tabs![i].position = min(max(1, x), c.width)
            // As in Word, a tab pulled off the ruler goes away.
            drag!.removing = p.y < -12 || p.y > bounds.height + 12
        }
        showGuide()
    }

    override func mouseUp(with event: NSEvent) {
        guard let (handle, page, para, removing) = drag else { return }
        drag = nil
        editor.pagesView.guide = nil
        update()
        let old = editor.status.para
        switch handle {
        case .startMargin, .endMargin: editor.setPage(page)
        case .tab(let i):
            var tabs = para.tabs!
            let moved = tabs.remove(at: i)
            // One dropped on another takes its place.
            if !removing { tabs = (tabs.filter { abs($0.position - moved.position) > 0.5 } + [moved]).sorted { $0.position < $1.position } }
            if tabs != old.tabs { editor.setParagraph("Tabs") { $0.tabs = tabs } }
        case .rightIndent: if para.right != old.right { editor.setParagraph("Indent") { $0.right = para.right } }
        default:
            if para.left != old.left || para.firstLine != old.firstLine {
                editor.setParagraph("Indent") { p in
                    if handle != .firstLine { p.left = para.left }
                    if handle != .leftIndent { p.firstLine = para.firstLine }
                }
            }
        }
    }

    /// Eighths of an inch or quarters of a centimeter. Holding Option allows any value.
    private func snap(_ v: CGFloat) -> CGFloat {
        let step: CGFloat = metric ? 72 / 2.54 / 4 : 9
        return ((v / step).rounded() * step * 20).rounded() / 20
    }

    private func showGuide() {
        needsDisplay = true
        guard let drag else { return }
        let d = place(of: drag.handle)
        editor.pagesView.guide = drag.removing ? nil : (isVertical, (isVertical ? sheet.minY : sheet.minX) + d)
    }

    override func resetCursorRects() {
        for d in [start, end] {
            let at = position(d)
            let r = isVertical ? NSRect(x: 0, y: at - 5, width: bounds.width, height: 10)
                : d == start ? NSRect(x: at - 6, y: 0, width: 5, height: bounds.height) : NSRect(x: at + 1, y: 0, width: 5, height: bounds.height)
            // Scrolled out of view, the intersection is a null rectangle, which AppKit rejects with an exception.
            let visible = r.intersection(bounds)
            if !visible.isEmpty { addCursorRect(visible, cursor: isVertical ? .resizeUpDown : .resizeLeftRight) }
        }
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let a = position(0), b = position(length), s = position(start), e = position(end)
        func band(_ from: CGFloat, _ to: CGFloat) -> NSRect {
            isVertical ? NSRect(x: 5, y: from, width: bounds.width - 10, height: to - from) : NSRect(x: from, y: 5, width: to - from, height: bounds.height - 10)
        }
        NSGraphicsContext.saveGraphicsState()
        if !isVertical { NSRect(x: corner.maxX, y: 0, width: bounds.width - corner.maxX, height: bounds.height).clip() }
        NSColor.labelColor.withAlphaComponent(0.13).setFill()
        band(a, b).fill()
        NSColor.textBackgroundColor.setFill()
        band(s, e).fill()
        drawScale(from: a, to: b, zero: s)
        if !isVertical { drawMarkers() }
        NSGraphicsContext.restoreGraphicsState()
        if !isVertical { drawTab(tabKind, NSPoint(x: corner.midX, y: 16), .secondaryLabelColor) }
        NSColor.separatorColor.setFill()
        (isVertical ? NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height) : NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1)).fill()
    }

    /// Numbers count from the margin in both directions, as in Word.
    private func drawScale(from a: CGFloat, to b: CGFloat, zero: CGFloat) {
        let scale = (b - a) / max(1, length), unit = (metric ? 72 / 2.54 : 72) * scale, parts = metric ? 2 : 8
        guard unit > 4 else { return }
        let look: Attributes = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]
        let step = unit / CGFloat(parts), middle = (isVertical ? bounds.width : bounds.height) / 2
        for i in Int(ceil((a - zero) / step))...max(Int(ceil((a - zero) / step)), Int(floor((b - zero) / step))) where i != 0 {
            let at = zero + CGFloat(i) * step
            if i % parts == 0 {
                let label = "\(abs(i / parts))" as NSString, size = label.size(withAttributes: look)
                // Cut in half by the edge of the paper it reads as something else.
                if at - a < 5 || b - at < 5 { continue }
                // Two digits side by side don't fit when the page is small.
                if unit < 16, (i / parts) % 2 != 0 { continue }
                label.draw(at: isVertical ? NSPoint(x: middle - size.width / 2, y: at - size.height / 2) : NSPoint(x: at - size.width / 2, y: middle - size.height / 2), withAttributes: look)
            } else {
                let h: CGFloat = i % (parts / 2 == 0 ? 1 : parts / 2) == 0 ? 5 : 2
                if step < 5, h == 2 { continue }
                NSColor.tertiaryLabelColor.setFill()
                (isVertical ? NSRect(x: middle - h / 2, y: at, width: h, height: 1) : NSRect(x: at, y: middle - h / 2, width: 1, height: h)).fill()
            }
        }
    }

    private func drawMarkers() {
        func shape(_ points: [(CGFloat, CGFloat)], _ x: CGFloat) {
            let p = NSBezierPath()
            for (i, q) in points.enumerated() { i == 0 ? p.move(to: NSPoint(x: x + q.0, y: q.1)) : p.line(to: NSPoint(x: x + q.0, y: q.1)) }
            p.close()
            NSColor.controlBackgroundColor.setFill(); p.fill()
            NSColor(Color.scriptian).setStroke(); p.lineWidth = 1.2; p.stroke()
        }
        for (i, t) in para.tabs!.enumerated() where !(drag?.handle == .tab(i) && drag?.removing == true) {
            let at = position(place(of: .tab(i)))
            // Clear of the scale, or the mark is hard to tell apart.
            NSColor.textBackgroundColor.setFill()
            NSRect(x: at - 7, y: 6, width: 14, height: 12).fill()
            drawTab(t.kind, NSPoint(x: at, y: 18), .labelColor)
        }
        let up: [(CGFloat, CGFloat)] = [(0, 12), (4.5, 16), (4.5, 18), (-4.5, 18), (-4.5, 16)]
        shape([(-4.5, 1), (4.5, 1), (4.5, 4), (0, 8.5), (-4.5, 4)], position(place(of: .firstLine)))
        shape(up, position(place(of: .hanging)))
        shape([(-4.5, 18), (4.5, 18), (4.5, 22.5), (-4.5, 22.5)], position(place(of: .leftIndent)))
        shape(up, position(place(of: .rightIndent)))
    }

    /// The marks Word uses, resting on `p`.
    private func drawTab(_ kind: String, _ p: NSPoint, _ color: NSColor) {
        color.setFill()
        NSRect(x: p.x - 0.75, y: p.y - 7, width: 1.5, height: 7).fill()
        let (from, width): (CGFloat, CGFloat) = kind == "right" || kind == "end" ? (-6, 6.75) : kind == "center" || kind == "decimal" ? (-4.5, 9) : (-0.75, 6.75)
        NSRect(x: p.x + from, y: p.y - 1.5, width: width, height: 1.5).fill()
        if kind == "decimal" { NSRect(x: p.x + 2, y: p.y - 5, width: 2, height: 2).fill() }
    }
}
