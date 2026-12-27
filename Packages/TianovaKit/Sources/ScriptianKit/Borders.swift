import AppKit
import TianovaOOXML

extension NSAttributedString.Key {
    static let scBorders = Self("ScriptianBorders")   // Borders
    static let scShading = Self("ScriptianShading")   // String: hex fill of the paragraph
}

struct BorderLine: Hashable {
    var style = "single"
    var width: CGFloat = 0.75
    /// Distance from the text.
    var space: CGFloat = 1
    var color = "auto"

    /// nil when the border is explicitly none.
    init?(_ e: XMLElement?) {
        guard let e, let v = e.attr("val"), v != "nil", v != "none" else { return nil }
        style = v
        width = CGFloat(e.attr("sz").flatMap(Double.init) ?? 4) / 8
        space = CGFloat(e.attr("space").flatMap(Double.init) ?? 0)
        color = e.attr("color") ?? "auto"
    }
    init(width: CGFloat = 0.75, space: CGFloat = 1) { self.width = width; self.space = space }

    /// Room it takes next to the text.
    var extent: CGFloat { space + thickness }
    var thickness: CGFloat { max(0.5, width) * (style == "double" ? 3 : 1) }

    func xml(_ side: String) -> String {
        "<w:\(side) w:val=\"\(style.xmlEscaped)\" w:sz=\"\(Int((width * 8).rounded()))\" w:space=\"\(Int(space.rounded()))\" w:color=\"\(color.xmlEscaped)\"/>"
    }

    /// Draws from `a` to `b`, both on the edge nearest to the text; `out` points away from it.
    func draw(from a: NSPoint, to b: NSPoint, out: NSPoint) {
        (NSColor(hex: color.uppercased()) ?? .black).setStroke()
        let w = max(0.5, width)
        func line(_ d: CGFloat) {
            let p = NSBezierPath()
            p.move(to: NSPoint(x: a.x + out.x * d, y: a.y + out.y * d))
            p.line(to: NSPoint(x: b.x + out.x * d, y: b.y + out.y * d))
            p.lineWidth = w
            if style.lowercased().contains("dot") { p.setLineDash([w, 2 * w], count: 2, phase: 0) }
            else if style.lowercased().contains("dash") { p.setLineDash([4 * w, 3 * w], count: 2, phase: 0) }
            p.stroke()
        }
        line(w / 2)
        if style == "double" { line(2.5 * w) }
    }
}

struct Borders: Hashable {
    var top, left, bottom, right, between: BorderLine?
    var isEmpty: Bool { self == Borders() }

    init(top: BorderLine? = nil, left: BorderLine? = nil, bottom: BorderLine? = nil, right: BorderLine? = nil) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    init(xml e: XMLElement) {
        top = BorderLine(e.first("top")); bottom = BorderLine(e.first("bottom")); between = BorderLine(e.first("between"))
        left = BorderLine(e.first("left") ?? e.first("start")); right = BorderLine(e.first("right") ?? e.first("end"))
    }
    static let box = Borders(top: BorderLine(), left: BorderLine(space: 4), bottom: BorderLine(), right: BorderLine(space: 4))
    static let below = Borders(bottom: BorderLine())
    static let above = Borders(top: BorderLine())

    var xml: String {
        // Sides are named even when empty, to cancel those of the style.
        "<w:pBdr>" + [("top", top), ("left", left), ("bottom", bottom), ("right", right), ("between", between)]
            .map { $1?.xml($0) ?? "<w:\($0) w:val=\"nil\"/>" }.joined() + "</w:pBdr>"
    }
}

/// Straight lines drawn as shapes, and Word's horizontal rules.
struct LineShape {
    /// Line across the whole column, as a fraction of its width.
    var rule: CGFloat?
    var from = NSPoint.zero, to = NSPoint.zero
    var color = NSColor.black
    var width: CGFloat = 0.75
    var dashed = false
    /// Where a floating line hangs from; nil if it sits in the text.
    var anchor: (horizontal: String, vertical: String, alignment: String?)?

    init?(_ e: XMLElement, theme: Theme) {
        if let shape = e.descendants("wsp").first {
            guard e.descendants("wsp").count == 1, e.descendants("pic").isEmpty, shape.descendants("txbxContent").isEmpty,
                  let pr = shape.first("spPr"), let ext = pr.first("xfrm")?.first("ext"),
                  let cx = ext.attr("cx").flatMap(Double.init), let cy = ext.attr("cy").flatMap(Double.init) else { return nil }
            let w = CGFloat(cx) / 12_700, h = CGFloat(cy) / 12_700, kind = pr.first("prstGeom")?.attr("prst") ?? ""
            let ln = pr.first("ln")
            func color(_ e: XMLElement?) -> NSColor? {
                guard let c = e?.elements.first(where: { ["srgbClr", "schemeClr", "sysClr"].contains($0.localName) }) else { return nil }
                return NSColor(hex: (c.localName == "schemeClr" ? theme.color(c.attr("val") ?? "") : c.attr("lastClr") ?? c.attr("val")) ?? "")
            }
            if ["line", "straightConnector1"].contains(kind) {
                let flipped = (onOff(attribute: pr.first("xfrm")?.attr("flipV"))) != (onOff(attribute: pr.first("xfrm")?.attr("flipH")))
                from = NSPoint(x: 0, y: flipped ? h : 0); to = NSPoint(x: w, y: flipped ? 0 : h)
                width = ln?.attr("w").flatMap(Double.init).map { CGFloat($0) / 12_700 } ?? 0.75
                self.color = color(ln?.first("solidFill")) ?? color(shape.first("style")?.first("lnRef")) ?? .black
                dashed = ln?.first("prstDash").map { $0.attr("val") != "solid" } ?? false
            } else if kind == "rect", min(w, h) <= 4, max(w, h) > 20 {
                // A very thin rectangle is a line in disguise.
                from = w > h ? NSPoint(x: 0, y: h / 2) : NSPoint(x: w / 2, y: 0); to = w > h ? NSPoint(x: w, y: h / 2) : NSPoint(x: w / 2, y: h)
                width = max(0.5, min(w, h))
                self.color = color(pr.first("solidFill")) ?? color(shape.first("style")?.first("fillRef")) ?? .black
            } else { return nil }
            if let a = e.descendants("anchor").first ?? (e.localName == "anchor" ? e : nil) {
                let h = a.first("positionH"), v = a.first("positionV")
                let offset = { (e: XMLElement?) in CGFloat(e?.first("posOffset").flatMap { Double($0.text) } ?? 0) / 12_700 }
                move(offset(h), offset(v))
                anchor = (h?.attr("relativeFrom") ?? "column", v?.attr("relativeFrom") ?? "paragraph", h?.first("align")?.text)
            }
            return
        }
        guard let shape = e.descendants("rect").first ?? e.descendants("line").first ?? e.descendants("shape").first,
              shape.descendants("txbxContent").isEmpty, e.descendants("imagedata").isEmpty else { return nil }
        let style = Dictionary((shape.attr("style") ?? "").components(separatedBy: ";").map { $0.components(separatedBy: ":") }.filter { $0.count == 2 }
            .map { ($0[0].trimmingCharacters(in: .whitespaces), $0[1].trimmingCharacters(in: .whitespaces)) }) { $1 }
        color = Self.color(shape.attr("strokecolor")) ?? .black
        width = shape.attr("strokeweight").flatMap(Self.points) ?? 0.75
        let floats = style["position"] == "absolute"
        if ["t", "true", "1"].contains(shape.attr("hr") ?? "") {
            let w = style["width"].flatMap(Self.points) ?? 0
            width = max(0.5, style["height"].flatMap(Self.points) ?? 1.5)
            color = Self.color(shape.attr("fillcolor")) ?? NSColor(hex: "A0A0A0")!
            if w > 0 { to.x = w } else { rule = shape.attr("hrpct").flatMap(Double.init).map { CGFloat($0) / 1000 }.flatMap { $0 > 0 ? min(1, $0) : nil } ?? 1 }
            return
        } else if shape.localName == "line" {
            func point(_ s: String?) -> NSPoint {
                let p = (s ?? "").components(separatedBy: ",").map { Self.points($0) ?? 0 }
                return p.count == 2 ? NSPoint(x: p[0], y: p[1]) : .zero
            }
            from = point(shape.attr("from")); to = point(shape.attr("to"))
        } else if shape.attr("type")?.hasSuffix("_t32") == true || shape.attr("type")?.hasSuffix("_t20") == true {
            to = NSPoint(x: style["width"].flatMap(Self.points) ?? 0, y: style["height"].flatMap(Self.points) ?? 0)
        } else { return nil }
        guard floats else { return }
        move(style["margin-left"].flatMap(Self.points) ?? 0, style["margin-top"].flatMap(Self.points) ?? 0)
        anchor = (style["mso-position-horizontal-relative"] ?? "column", style["mso-position-vertical-relative"] ?? "paragraph", nil)
    }

    private mutating func move(_ x: CGFloat, _ y: CGFloat) { from.x += x; to.x += x; from.y += y; to.y += y }

    private static func points(_ s: String) -> CGFloat? {
        let s = s.trimmingCharacters(in: .whitespaces)
        for (unit, k) in [("pt", 1), ("in", 72), ("cm", 72 / 2.54), ("mm", 72 / 25.4), ("px", 0.75)] as [(String, CGFloat)] where s.hasSuffix(unit) {
            return Double(s.dropLast(2)).map { CGFloat($0) * k }
        }
        return Double(s).map { CGFloat($0) * 0.75 }
    }

    /// VML colors: "#4579b8 [3204]", "#abc" or a name.
    private static func color(_ s: String?) -> NSColor? {
        guard var s = s?.components(separatedBy: " ").first?.lowercased(), !s.isEmpty else { return nil }
        let names = ["black": "000000", "white": "FFFFFF", "red": "FF0000", "green": "008000", "blue": "0000FF", "gray": "808080", "silver": "C0C0C0",
                     "yellow": "FFFF00", "navy": "000080", "maroon": "800000", "teal": "008080", "purple": "800080", "olive": "808000", "lime": "00FF00", "aqua": "00FFFF", "fuchsia": "FF00FF"]
        if let hex = names[s] { return NSColor(hex: hex) }
        s = s.replacingOccurrences(of: "#", with: "")
        return NSColor(hex: s.count == 3 ? s.map { "\($0)\($0)" }.joined() : s)
    }

    func draw(at origin: NSPoint) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: origin.x + from.x, y: origin.y + from.y))
        p.line(to: NSPoint(x: origin.x + to.x, y: origin.y + to.y))
        p.lineWidth = max(0.5, width)
        if dashed { p.setLineDash([4 * p.lineWidth, 3 * p.lineWidth], count: 2, phase: 0) }
        color.setStroke()
        p.stroke()
    }
}

private func onOff(attribute v: String?) -> Bool { v == "1" || v == "true" }

/// Draws what the text system knows nothing about: paragraph borders and shading, tab leaders,
/// underlined tabs and floating lines. Shared by the body, headers, footnotes and endnotes.
final class DecoratedLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    /// Distance from the corner of the page to the text, and the top margin.
    var pageOffset = NSPoint.zero, topMargin: CGFloat = 0
    /// Attributes of the last paragraph while it is empty.
    var trailing: () -> Attributes? = { nil }

    private var ns: NSString { (textStorage?.string ?? "") as NSString }

    // MARK: Room for borders

    private func borders(_ i: Int) -> Borders? {
        guard let s = textStorage, i >= 0 else { return nil }
        return (i < s.length ? s.attribute(.scBorders, at: i, effectiveRange: nil) : trailing()?[.scBorders]) as? Borders
    }

    /// Consecutive paragraphs with the same borders share one frame.
    private func joined(_ i: Int, _ j: Int) -> Bool {
        guard let s = textStorage, i >= 0, j <= s.length, let a = borders(i), a == borders(j) else { return false }
        let p = s.attributes(at: i, effectiveRange: nil), q = j < s.length ? s.attributes(at: j, effectiveRange: nil) : trailing() ?? [:]
        let x = p[.paragraphStyle] as? NSParagraphStyle, y = q[.paragraphStyle] as? NSParagraphStyle
        return p.cell === q.cell && x?.headIndent == y?.headIndent && x?.tailIndent == y?.tailIndent
    }

    private func edges(_ p: NSRange) -> (top: BorderLine?, bottom: BorderLine?) {
        guard let b = borders(p.location) else { return (nil, nil) }
        let end = NSMaxRange(p), last = end == ns.length && !(p.length > 0 && ns.character(at: end - 1) == 0x0A)
        return (joined(p.location - 1, p.location) ? b.between : b.top, !last && joined(p.location, end) ? nil : b.bottom)
    }

    func spacing(before: Bool, glyph: Int) -> CGFloat {
        guard let s = textStorage, glyph < numberOfGlyphs else { return 0 }
        let i = characterIndexForGlyph(at: glyph), style = s.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle
        let own = (before ? style?.paragraphSpacingBefore : style?.paragraphSpacing) ?? 0
        guard s.attribute(.scBorders, at: i, effectiveRange: nil) != nil else { return own }
        let e = edges(ns.paragraphRange(for: NSRange(location: i, length: 0)))
        return own + ((before ? e.top : e.bottom)?.extent ?? 0)
    }

    func layoutManager(_ l: NSLayoutManager, paragraphSpacingBeforeGlyphAt g: Int, withProposedLineFragmentRect r: NSRect) -> CGFloat { spacing(before: true, glyph: g) }
    func layoutManager(_ l: NSLayoutManager, paragraphSpacingAfterGlyphAt g: Int, withProposedLineFragmentRect r: NSRect) -> CGFloat { spacing(before: false, glyph: g) }

    // MARK: Borders and shading

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        if !decoratesMargins { drawFrames(glyphs, origin) }
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }

    private func drawFrames(_ glyphs: NSRange, _ origin: NSPoint) {
        guard let s = textStorage else { return }
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        func each(_ key: NSAttributedString.Key, _ f: (NSRange, Any) -> Void) {
            guard shown.length > 0 else { return }
            s.enumerateAttribute(key, in: shown) { v, r, _ in
                guard let v else { return }
                var at = r.location
                while at < NSMaxRange(r), case let p = ns.paragraphRange(for: NSRange(location: at, length: 0)), p.length > 0 { f(p, v); at = NSMaxRange(p) }
            }
        }
        // Shading first, so that a paragraph never covers the border of another.
        each(.scShading) { p, v in frame(p, glyphs).map { fill($0, v, borders(p.location), at: origin, joinsNext: joinsShading(p)) } }
        each(.scBorders) { p, v in frame(p, glyphs).map { draw(v as! Borders, $0, edges(p), at: origin, joinsNext: joined(p.location, NSMaxRange(p)) ? following(p) : nil) } }
        // The empty last paragraph has no characters to carry its attributes.
        guard let t = trailing(), extraLineFragmentRect.height > 0, let c = extraLineFragmentTextContainer,
              glyphs.length == 0 ? textContainers.last === c || textContainers.count == 1 : textContainer(forGlyphAt: glyphs.location, effectiveRange: nil) === c else { return }
        let f = Frame(rect: inset(extraLineFragmentRect, t[.paragraphStyle] as? NSParagraphStyle), starts: true, ends: true)
        if let v = t[.scShading] { fill(f, v, t[.scBorders] as? Borders, at: origin, joinsNext: nil) }
        if let b = t[.scBorders] as? Borders { draw(b, f, (joined(s.length - 1, s.length) ? b.between : b.top, b.bottom), at: origin, joinsNext: nil) }
    }

    /// Text area of a paragraph on this page, and whether it starts and ends here.
    private struct Frame { var rect: NSRect; var starts, ends: Bool }

    private func inset(_ r: NSRect, _ p: NSParagraphStyle?) -> NSRect {
        let left = min(p?.headIndent ?? 0, p?.firstLineHeadIndent ?? 0), right = max(0, -(p?.tailIndent ?? 0))
        return NSRect(x: r.minX + left, y: r.minY, width: max(1, r.width - left - right), height: r.height)
    }

    private func frame(_ p: NSRange, _ shown: NSRange) -> Frame? {
        let all = glyphRange(forCharacterRange: p, actualCharacterRange: nil)
        guard all.length > 0, shown.length > 0, let page = textContainer(forGlyphAt: shown.location, effectiveRange: nil) else { return nil }
        let g = NSIntersectionRange(all, glyphRange(for: page))
        guard g.length > 0 else { return nil }
        let first = lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil), last = NSMaxRange(g) - 1
        let top = lineFragmentUsedRect(forGlyphAt: g.location, effectiveRange: nil).minY, bottom = lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil).maxY
        let style = textStorage?.attribute(.paragraphStyle, at: p.location, effectiveRange: nil) as? NSParagraphStyle
        return Frame(rect: inset(NSRect(x: first.minX, y: top, width: first.width, height: bottom - top), style),
                     starts: g.location == all.location, ends: NSMaxRange(g) == NSMaxRange(all))
    }

    /// Where the next paragraph starts, if it is on the same page and in the same cell.
    private func following(_ p: NSRange) -> CGFloat? {
        guard let s = textStorage, NSMaxRange(p) < s.length,
              s.attributes(at: p.location, effectiveRange: nil).cell === s.attributes(at: NSMaxRange(p), effectiveRange: nil).cell else { return nil }
        let g = glyphIndexForCharacter(at: NSMaxRange(p)), here = glyphIndexForCharacter(at: NSMaxRange(p) - 1)
        guard textContainer(forGlyphAt: g, effectiveRange: nil) === textContainer(forGlyphAt: here, effectiveRange: nil) else { return nil }
        return lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil).minY
    }

    /// The same, if its shading continues this one's.
    private func joinsShading(_ p: NSRange) -> CGFloat? {
        let next = NSMaxRange(p)
        guard let s = textStorage, next < s.length, s.attribute(.scShading, at: next, effectiveRange: nil) != nil,
              joined(p.location, next) || (borders(p.location) == nil && borders(next) == nil) else { return nil }
        return following(p)
    }

    private func outer(_ r: NSRect, _ b: Borders?) -> NSRect {
        let left = b?.left?.space ?? 0, right = b?.right?.space ?? 0
        return NSRect(x: r.minX - left, y: r.minY, width: r.width + left + right, height: r.height)
    }

    private func fill(_ f: Frame, _ v: Any, _ b: Borders?, at origin: NSPoint, joinsNext next: CGFloat?) {
        guard let color = (v as? String).flatMap(NSColor.init(hex:)) else { return }
        var r = outer(f.rect, b)
        if f.starts, let t = b?.top { r.origin.y -= t.space; r.size.height += t.space }
        r.size.height = next.map { $0 - r.minY } ?? r.height + (f.ends ? b?.bottom?.space ?? 0 : 0)
        color.setFill()
        r.offsetBy(dx: origin.x, dy: origin.y).fill()
    }

    private func draw(_ b: Borders, _ f: Frame, _ e: (top: BorderLine?, bottom: BorderLine?), at origin: NSPoint, joinsNext next: CGFloat?) {
        var r = outer(f.rect, b).offsetBy(dx: origin.x, dy: origin.y)
        let top = f.starts ? e.top : nil, bottom = f.ends ? e.bottom : nil
        r.origin.y -= top?.space ?? 0
        r.size.height += (top?.space ?? 0) + (bottom?.space ?? 0)
        // The sides of a shared frame reach the next paragraph.
        if let next { r.size.height = max(r.height, next + origin.y - r.minY - (bottom?.thickness ?? 0)) }
        top?.draw(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.maxX, y: r.minY), out: NSPoint(x: 0, y: -1))
        bottom?.draw(from: NSPoint(x: r.minX, y: r.maxY), to: NSPoint(x: r.maxX, y: r.maxY), out: NSPoint(x: 0, y: 1))
        let up = top?.thickness ?? 0, down = bottom?.thickness ?? 0
        b.left?.draw(from: NSPoint(x: r.minX, y: r.minY - up), to: NSPoint(x: r.minX, y: r.maxY + down), out: NSPoint(x: -1, y: 0))
        b.right?.draw(from: NSPoint(x: r.maxX, y: r.minY - up), to: NSPoint(x: r.maxX, y: r.maxY + down), out: NSPoint(x: 1, y: 0))
    }

    // MARK: Tabs and floating lines

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphs, at: origin)
        guard glyphs.length > 0 else { return }
        drawTabs(glyphs, origin)
        if !decoratesMargins { drawLines(glyphs, origin) }
    }

    /// The text views of the body can't draw outside the margins, where frames and floating lines may reach:
    /// the page does it for them.
    var decoratesMargins = false
    func drawDecorations(of c: NSTextContainer, at origin: NSPoint) {
        let glyphs = glyphRange(for: c)
        drawFrames(glyphs, origin)
        drawLines(glyphs, origin)
    }

    private func each(_ character: String, _ glyphs: NSRange, _ f: (Int) -> Void) {
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), text = ns
        var rest = shown
        while rest.length > 0, case let r = text.range(of: character, options: .literal, range: rest), r.length > 0 {
            f(r.location)
            rest = NSRange(location: NSMaxRange(r), length: NSMaxRange(shown) - NSMaxRange(r))
        }
    }

    /// Fills tabs with the dots or dashes their tab stop asks for, and underlines them if the text is.
    private func drawTabs(_ glyphs: NSRange, _ origin: NSPoint) {
        guard let s = textStorage else { return }
        each("\t", glyphs) { i in
            let a = s.attributes(at: i, effectiveRange: nil)
            let stops = (a[.paragraphStyle] as? NSParagraphStyle)?.tabStops ?? [], underline = a[.underlineStyle] as? Int ?? 0
            guard underline != 0 || stops.contains(where: { $0.options[ParaProps.leaderKey] != nil }) else { return }
            let g = glyphIndexForCharacter(at: i), line = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            guard let c = textContainer(forGlyphAt: g, effectiveRange: nil) else { return }
            let from = location(forGlyphAt: g).x, to = boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: c).maxX - line.minX
            var look: Attributes = [.font: a[.font] ?? NSFont.systemFont(ofSize: 11)]
            look[.foregroundColor] = a[.foregroundColor]
            let font = look[.font] as! NSFont, baseline = origin.y + line.minY + location(forGlyphAt: g).y, x = origin.x + line.minX
            if underline != 0, to > from {
                (a[.foregroundColor] as? NSColor ?? .black).setFill()
                let w = max(0.5, font.underlineThickness)
                NSRect(x: x + from, y: baseline - font.underlinePosition - w / 2, width: to - from, height: w).fill()
                if underline == NSUnderlineStyle.double.rawValue { NSRect(x: x + from, y: baseline - font.underlinePosition + 1.5 * w, width: to - from, height: w).fill() }
            }
            guard let leader = stops.first(where: { $0.location > from + 0.5 })?.options[ParaProps.leaderKey] as? String,
                  let sign = ["dot": ".", "hyphen": "-", "underscore": "_", "heavy": "_", "middleDot": "·"][leader] else { return }
            let width = (sign as NSString).size(withAttributes: look).width
            guard width > 0 else { return }
            // Measured from the edge of the page, so the dots of consecutive lines are aligned.
            let first = ceil((from + 2) / width), count = Int(floor((to - 2) / width) - first)
            guard count > 0 else { return }
            (String(repeating: sign, count: count) as NSString).draw(at: NSPoint(x: x + first * width, y: baseline - font.ascender), withAttributes: look)
        }
    }

    private func drawLines(_ glyphs: NSRange, _ origin: NSPoint) {
        guard let s = textStorage else { return }
        each("\u{FFFC}", glyphs) { i in
            guard let line = s.opaque(at: i)?.line, let anchor = line.anchor else { return }
            let g = glyphIndexForCharacter(at: i), here = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            guard let c = textContainer(forGlyphAt: g, effectiveRange: nil) else { return }
            var p = NSPoint(x: here.minX, y: 0)
            if anchor.horizontal == "page" { p.x = -pageOffset.x }
            let w = abs(line.to.x - line.from.x)
            if anchor.alignment == "center" { p.x = (c.size.width - w) / 2 } else if anchor.alignment == "right" { p.x = c.size.width - w }
            switch anchor.vertical {
            case "page": p.y = -pageOffset.y
            case "margin", "topMargin": p.y = topMargin - pageOffset.y
            case "line": p.y = here.minY
            default:
                let first = glyphIndexForCharacter(at: ns.paragraphRange(for: NSRange(location: i, length: 0)).location)
                if textContainer(forGlyphAt: first, effectiveRange: nil) === c { p.y = lineFragmentUsedRect(forGlyphAt: first, effectiveRange: nil).minY }
            }
            line.draw(at: NSPoint(x: origin.x + p.x, y: origin.y + p.y))
        }
    }
}
