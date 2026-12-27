import AppKit
import TianovaOOXML

extension NSAttributedString.Key {
    /// String: XML of the section that ends at this paragraph mark.
    static let scSection = Self("ScriptianSection")
}

/// Something Scriptian doesn't edit, carried through the text as one character with its original XML.
final class OpaqueMark: NSTextAttachment {
    /// Things that wrap a stretch of the document. `blockControl` is a content control around whole paragraphs.
    enum Family { case field, bookmark, control, blockControl }
    enum Role: Equatable {
        case open(Family), close(Family)
        /// Invisible, on its own.
        case point
        /// Visible, within a line.
        case object
        /// Visible, and stands between paragraphs in the file, such as a table inside a table.
        case block
    }

    private(set) var raw = ""
    private(set) var role = Role.point
    /// Whether the XML goes inside w:r.
    private(set) var inRun = false
    /// Shared by the two ends of a pair.
    private(set) var group = 0
    /// Field instruction or bookmark name.
    private(set) var name = ""
    /// Text a content control held when it was read.
    var original: String?

    static func make(_ raw: String, _ role: Role, inRun: Bool = false, group: Int = 0, name: String = "", look: Look? = nil) -> OpaqueMark {
        let m = OpaqueMark(data: nil, ofType: nil)
        m.raw = raw; m.role = role; m.inRun = inRun; m.group = group; m.name = name
        m.attachmentCell = OpaqueCell(look)
        return m
    }

    var isHidden: Bool { role != .object && role != .block }
    /// Equations depend on nothing else in the file, so they can be pasted into other documents.
    var isPortable: Bool {
        role == .object && raw.hasPrefix("<m:") && raw.range(of: "[</\\s](?!(m|w|xml|xmlns):)[A-Za-z0-9]+:", options: .regularExpression) == nil
    }

    private static var lastGroup = 0
    static func newGroup() -> Int { lastGroup += 1; return lastGroup }

    // MARK: Appearance

    struct Look {
        var label: String
        /// Size on the page, or nil for a tag as tall as a line of text.
        var size: NSSize?
        var isEquation = false
        var line: LineShape?
    }
    /// Set for lines and rules, which are drawn as they are.
    var line: LineShape? { (attachmentCell as? OpaqueCell)?.look?.line }

    static func look(of e: XMLElement, theme: Theme) -> Look {
        let local = e.localName ?? ""
        if local.hasPrefix("oMath") { return Look(label: equation(e), isEquation: true) }
        func text(_ e: XMLElement) -> String {
            e.descendants("p").map { $0.descendants("t").map(\.text).joined() }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if local == "tbl" { return Look(label: "Table: " + text(e)) }
        // The fallback repeats the content for older applications.
        let e = e.first("Choice") ?? e
        if let line = LineShape(e, theme: theme) { return Look(label: "Line", line: line) }
        let kind: String
        var content = ""
        if let box = e.descendants("txbxContent").first { kind = "Text box"; content = text(box) }
        else if !e.descendants("chart").isEmpty { kind = "Chart" }
        else if !e.descendants("relIds").isEmpty { kind = "Diagram" }
        else if local == "object" { kind = "Embedded object" }
        else if ["drawing", "pict", "AlternateContent"].contains(local) { kind = "Shape" }
        else { kind = "Object"; content = e.descendants("t").map(\.text).joined() }
        return Look(label: content.isEmpty ? kind : kind + ": " + content, size: size(of: e))
    }

    private static func size(of e: XMLElement) -> NSSize? {
        if let frame = (e.localName == "inline" ? e : e.descendants("inline").first)?.first("extent"),
           let w = frame.attr("cx").flatMap(Double.init), let h = frame.attr("cy").flatMap(Double.init) {
            return NSSize(width: w / 12_700, height: h / 12_700)
        }
        guard let style = (e.descendants("shape") + e.descendants("rect")).first?.attr("style"), !style.contains("absolute") else { return nil }
        func points(_ key: String) -> CGFloat? {
            for item in style.components(separatedBy: ";") {
                let pair = item.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, pair[0] == key, pair[1].hasSuffix("pt"), let v = Double(pair[1].dropLast(2)) { return CGFloat(v) }
            }
            return nil
        }
        guard let w = points("width"), let h = points("height") else { return nil }
        return NSSize(width: w, height: h)
    }

    /// One-line rendering of an equation, unambiguous rather than pretty.
    static func equation(_ e: XMLElement) -> String {
        func all(_ e: XMLElement?) -> String { (e?.elements ?? []).map(equation).joined() }
        func grouped(_ e: XMLElement?) -> String { let s = all(e); return s.count > 1 ? "(\(s))" : s }
        func char(_ pr: String, _ key: String) -> String? { e.first(pr)?.first(key).map { $0.attr("val") ?? "" } }
        switch e.localName ?? "" {
        case "t": return e.text
        case "f": return grouped(e.first("num")) + "/" + grouped(e.first("den"))
        case "sSup": return grouped(e.first("e")) + "^" + grouped(e.first("sup"))
        case "sSub": return grouped(e.first("e")) + "_" + grouped(e.first("sub"))
        case "sSubSup": return grouped(e.first("e")) + "_" + grouped(e.first("sub")) + "^" + grouped(e.first("sup"))
        case "rad": return grouped(e.first("deg")) + "√(" + all(e.first("e")) + ")"
        case "nary":
            let low = grouped(e.first("sub")), high = grouped(e.first("sup"))
            return (char("naryPr", "chr") ?? "∫") + (low.isEmpty ? "" : "_" + low) + (high.isEmpty ? "" : "^" + high) + " " + all(e.first("e"))
        case "d":
            return (char("dPr", "begChr") ?? "(") + e.all("e").map { all($0) }.joined(separator: char("dPr", "sepChr") ?? "|") + (char("dPr", "endChr") ?? ")")
        case "m": return "[" + e.all("mr").map { $0.all("e").map { all($0) }.joined(separator: ", ") }.joined(separator: "; ") + "]"
        case "func": return all(e.first("fName")) + " " + all(e.first("e"))
        case let n where n.hasSuffix("Pr"): return ""
        case "oMathPara": return e.all("oMath").map { all($0) }.joined(separator: "  ")
        default: return all(e)
        }
    }
}

private final class OpaqueCell: NSTextAttachmentCell {
    let look: OpaqueMark.Look?

    init(_ look: OpaqueMark.Look?) { self.look = look; super.init(textCell: "") }
    required init(coder: NSCoder) { fatalError("not archived") }

    private func text(_ size: CGFloat) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let italic = NSFontManager.shared.font(withFamily: "Times New Roman", traits: .italicFontMask, weight: 5, size: size)
        return NSAttributedString(string: look?.label ?? "", attributes: look?.isEquation == true
            ? [.font: italic ?? NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black, .paragraphStyle: p]
            : [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor(hex: "44566B")!, .paragraphStyle: p])
    }

    private func pointSize(_ container: NSTextContainer?, _ index: Int) -> CGFloat {
        guard let s = container?.layoutManager?.textStorage, index < s.length else { return 11 }
        return (s.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize ?? 11
    }

    nonisolated override func cellSize() -> NSSize { .zero }
    nonisolated override func cellBaselineOffset() -> NSPoint { .zero }
    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        guard let look else { return .zero }
        let widest = max(20, line.width)
        if let shape = look.line {
            if shape.anchor != nil { return .zero }
            let w = shape.rule.map { $0 * (line.width - 1) } ?? max(1, abs(shape.to.x - shape.from.x))
            // A rule has a line of its own; one too wide for what is left of this one would never fit.
            return NSRect(x: 0, y: 0, width: min(w, widest - 1), height: max(shape.width, abs(shape.to.y - shape.from.y)))
        }
        if let size = look.size {
            let k = min(1, widest / max(1, size.width), 500 / max(1, size.height))
            return NSRect(x: 0, y: 0, width: max(8, size.width * k), height: max(4, size.height * k))
        }
        let own = text(pointSize(container, characterIndex)).size()
        if look.isEquation {
            let font = text(pointSize(container, characterIndex)).attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            return NSRect(x: 0, y: font?.descender ?? 0, width: min(widest, ceil(own.width) + 2), height: ceil(own.height))
        }
        return NSRect(x: 0, y: -3, width: min(widest, 260, ceil(own.width) + 12), height: 15)
    }

    override func draw(withFrame frame: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
        guard let look, frame.width > 0 else { return }
        if let shape = look.line {
            guard shape.anchor == nil else { return }
            var s = shape
            if s.rule != nil { s.to = NSPoint(x: frame.width, y: 0) }
            if s.from.y == s.to.y { s.from.y = frame.height / 2; s.to.y = s.from.y }
            return s.draw(at: frame.origin)
        }
        if look.isEquation { return text(pointSize(layoutManager.textContainers.first, characterIndex)).draw(in: frame) }
        let box = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
        NSColor(hex: "F0F4F9")!.setFill(); box.fill()
        NSColor(hex: "B9C6D6")!.setStroke(); box.lineWidth = 0.5; box.stroke()
        text(9).draw(with: frame.insetBy(dx: 5, dy: 1.5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    override func draw(withFrame frame: NSRect, in view: NSView?) {}
    override func wantsToTrackMouse() -> Bool { look != nil }
}

extension NSAttributedString {
    func opaque(at i: Int) -> OpaqueMark? { i >= 0 && i < length ? attribute(.attachment, at: i, effectiveRange: nil) as? OpaqueMark : nil }
    func isHidden(at i: Int) -> Bool { opaque(at: i)?.isHidden == true }

    func opaqueMarks(in range: NSRange? = nil) -> [(mark: OpaqueMark, location: Int)] {
        var out: [(OpaqueMark, Int)] = []
        enumerateAttribute(.attachment, in: range ?? NSRange(location: 0, length: length)) { v, r, _ in
            if let m = v as? OpaqueMark { out.append((m, r.location)) }
        }
        return out
    }

    /// Text for display: marks go away and other objects become `object`.
    func quote(_ range: NSRange, object: String = "") -> String {
        guard (string as NSString).range(of: "\u{FFFC}", range: range).length > 0 else { return (string as NSString).substring(with: range) }
        var s = ""
        enumerateAttribute(.attachment, in: range) { v, r, _ in
            if v == nil { s += (string as NSString).substring(with: r) } else if (v as? OpaqueMark)?.isHidden != true { s += object }
        }
        return s
    }
}
