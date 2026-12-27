import AppKit
import TianovaOOXML

/// Custom attributes that travel with the text to preserve Word's semantics.
extension NSAttributedString.Key {
    static let scParagraphStyle = Self("ScriptianParagraphStyle")   // String: style id
    static let scCharacterStyle = Self("ScriptianCharacterStyle")   // String: style id
    static let scList = Self("ScriptianList")                       // ListRef
    static let scParagraphExtras = Self("ScriptianParagraphExtras") // [String]: XML we don't interpret
    static let scRunExtras = Self("ScriptianRunExtras")             // [String]
    static let scFontName = Self("ScriptianFontName")               // String: original font, not installed
    static let scBaseSize = Self("ScriptianBaseSize")               // CGFloat: actual size of super/subscripts
    static let scRunSource = Self("ScriptianRunSource")             // Source<RunProps>
    static let scParagraphSource = Self("ScriptianParagraphSource") // Source<ParaProps>
    static let scTab = Self("ScriptianTab")                         // String: XML of a tab relative to the margins
    static let scImageAlt = Self("ScriptianImageAlt")               // String

    static let paragraphLevel: [NSAttributedString.Key] = [.paragraphStyle, .scParagraphStyle, .scList, .scParagraphExtras, .scParagraphSource, .scBorders, .scShading]
}

typealias Attributes = [NSAttributedString.Key: Any]

struct ListRef: Hashable {
    var numID: Int
    var level: Int
    /// Marker position relative to the left indent (negative = hanging).
    var firstLine: CGFloat
}

func twips(_ s: String?) -> CGFloat? { s.flatMap(Double.init).map { CGFloat($0) / 20 } }
func twips(_ v: CGFloat) -> Int { Int((v * 20).rounded()) }

func onOff(_ e: XMLElement?) -> Bool? {
    guard let e else { return nil }
    return !["0", "false", "off", "none"].contains(e.attr("val") ?? "1")
}

extension NSColor {
    convenience init?(hex: String) {
        guard hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    /// nil for dynamic system colors: they are equivalent to the automatic color.
    var hex: String? {
        guard type != .catalog, let c = usingColorSpace(.sRGB) else { return nil }
        let f = { (x: CGFloat) in Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", f(c.redComponent), f(c.greenComponent), f(c.blueComponent))
    }
}

let highlightColors: [String: String] = [
    "yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF", "magenta": "FF00FF", "blue": "0000FF",
    "red": "FF0000", "darkBlue": "000080", "darkCyan": "008080", "darkGreen": "008000",
    "darkMagenta": "800080", "darkRed": "800000", "darkYellow": "808000", "darkGray": "808080",
    "lightGray": "C0C0C0", "black": "000000", "white": "FFFFFF",
]

// MARK: - Character formatting

struct RunProps: Hashable {
    var fontName: String?
    var size: CGFloat?
    var bold, italic, strike: Bool?
    var underline: String?   // w:u value; "none" = no underline
    var color: String?       // hex or "auto"
    var background: String?  // hex or "none"
    var vertAlign: String?   // baseline, superscript, subscript

    static let tallest: CGFloat = 400
    static let base = RunProps(fontName: "Times New Roman", size: 10, bold: false, italic: false, strike: false,
                               underline: "none", color: "auto", background: "none", vertAlign: "baseline")

    private static let underlines: [(String, Int)] = [
        ("single", 0x01), ("double", 0x09), ("thick", 0x02), ("dotted", 0x101), ("dash", 0x201), ("dotDash", 0x301),
    ]

    func merging(_ o: RunProps) -> RunProps {
        RunProps(fontName: o.fontName ?? fontName, size: o.size ?? size, bold: o.bold ?? bold,
                 italic: o.italic ?? italic, strike: o.strike ?? strike, underline: o.underline ?? underline,
                 color: o.color ?? color, background: o.background ?? background, vertAlign: o.vertAlign ?? vertAlign)
    }

    /// Only what differs from `basis`.
    func diff(from b: RunProps) -> RunProps {
        func d<T: Equatable>(_ k: KeyPath<RunProps, T?>) -> T? { self[keyPath: k] == b[keyPath: k] ? nil : self[keyPath: k] }
        return RunProps(fontName: d(\.fontName), size: d(\.size), bold: d(\.bold), italic: d(\.italic),
                        strike: d(\.strike), underline: d(\.underline), color: d(\.color),
                        background: d(\.background), vertAlign: d(\.vertAlign))
    }

    init(fontName: String? = nil, size: CGFloat? = nil, bold: Bool? = nil, italic: Bool? = nil, strike: Bool? = nil,
         underline: String? = nil, color: String? = nil, background: String? = nil, vertAlign: String? = nil) {
        self.fontName = fontName; self.size = size; self.bold = bold; self.italic = italic; self.strike = strike
        self.underline = underline; self.color = color; self.background = background; self.vertAlign = vertAlign
    }

    init(xml e: XMLElement?, theme: Theme) {
        self.init()
        guard let e else { return }
        if let f = e.first("rFonts") {
            fontName = (f.attr("asciiTheme") ?? f.attr("hAnsiTheme")).flatMap(theme.font)
                ?? f.attr("ascii") ?? f.attr("hAnsi")
        }
        size = e.first("sz")?.attr("val").flatMap(Double.init).map { CGFloat($0) / 2 }
        bold = onOff(e.first("b")); italic = onOff(e.first("i")); strike = onOff(e.first("strike"))
        if let u = e.first("u")?.attr("val") {
            underline = u == "none" || Self.underlines.contains { $0.0 == u } ? u : "single"
        }
        if let c = e.first("color")?.attr("val") { color = c.lowercased() == "auto" ? "auto" : c.uppercased() }
        if let h = e.first("highlight")?.attr("val") { background = highlightColors[h] ?? "none" }
        else if let fill = e.first("shd")?.attr("fill") { background = fill == "auto" ? "none" : fill.uppercased() }
        vertAlign = e.first("vertAlign")?.attr("val")
    }

    /// Reads the full formatting from text attributes.
    init(_ a: Attributes) {
        let font = a[.font] as? NSFont ?? NSFont(name: "Helvetica", size: 12)!
        let traits = NSFontManager.shared.traits(of: font)
        let family = font.familyName ?? "Arial"
        let sup = a[.superscript] as? Int ?? 0
        let u = a[.underlineStyle] as? Int ?? 0
        self.init(fontName: a[.scFontName] as? String ?? (family.hasPrefix(".") ? "Arial" : family),
                  size: ((a[.scBaseSize] as? CGFloat ?? font.pointSize) * 2).rounded() / 2,
                  bold: traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask),
                  strike: (a[.strikethroughStyle] as? Int ?? 0) != 0,
                  underline: u == 0 ? "none" : Self.underlines.first { $0.1 == u }?.0 ?? "single",
                  color: (a[.foregroundColor] as? NSColor)?.hex ?? "auto",
                  background: (a[.backgroundColor] as? NSColor)?.hex ?? "none",
                  vertAlign: sup > 0 ? "superscript" : sup < 0 ? "subscript" : "baseline")
    }

    /// Writes the formatting, leaving other attributes untouched.
    func apply(to a: inout Attributes) {
        let p = Self.base.merging(self)
        let raised = p.vertAlign != "baseline"
        // Letters taller than a page would leave the text system looking for room forever.
        let (font, exact) = Self.font(p.fontName!, min(Self.tallest, raised ? p.size! * 0.65 : p.size!), p.bold!, p.italic!)
        a[.font] = font
        a[.scFontName] = exact ? nil : p.fontName
        a[.scBaseSize] = raised || p.size! > Self.tallest ? p.size : nil
        a[.superscript] = raised ? (p.vertAlign == "superscript" ? 1 : -1) : nil
        a[.strikethroughStyle] = p.strike! ? 1 : nil
        a[.underlineStyle] = Self.underlines.first { $0.0 == p.underline }?.1
        a[.foregroundColor] = NSColor(hex: p.color!)
        a[.backgroundColor] = NSColor(hex: p.background!)
    }

    /// The requested font or, if not installed (Calibri, Aptos…), a similar one with `exact` set to false.
    private static func font(_ name: String, _ size: CGFloat, _ bold: Bool, _ italic: Bool) -> (NSFont, exact: Bool) {
        let m = NSFontManager.shared
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        func find(_ family: String) -> NSFont? {
            guard let f = m.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: size),
                  f.familyName == family else { return nil }
            let got = m.traits(of: f)
            return got.contains(.boldFontMask) == bold && got.contains(.italicFontMask) == italic ? f : nil
        }
        if let f = find(name) { return (f, true) }
        let serif = ["Cambria", "Garamond", "Constantia", "Book", "Serif", "Roman"].contains { name.contains($0) }
        return (find(serif ? "Times New Roman" : "Helvetica Neue") ?? find("Helvetica") ?? .systemFont(ofSize: size), false)
    }

    /// Unwrapped XML elements for the properties that are present.
    var xml: [String] {
        var x: [String] = []
        func flag(_ v: Bool?, _ n: String) { if let v { x.append(v ? "<w:\(n)/>" : "<w:\(n) w:val=\"0\"/>") } }
        if let f = fontName?.xmlEscaped { x.append("<w:rFonts w:ascii=\"\(f)\" w:hAnsi=\"\(f)\" w:cs=\"\(f)\"/>") }
        flag(bold, "b"); flag(italic, "i"); flag(strike, "strike")
        if let color { x.append("<w:color w:val=\"\(color)\"/>") }
        if let size { x.append("<w:sz w:val=\"\(Int(size * 2))\"/>"); x.append("<w:szCs w:val=\"\(Int(size * 2))\"/>") }
        if let background {
            if background == "none" { x.append("<w:highlight w:val=\"none\"/>") }
            else if let n = highlightColors.first(where: { $0.value == background })?.key { x.append("<w:highlight w:val=\"\(n)\"/>") }
            else { x.append("<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(background)\"/>") }
        }
        if let underline { x.append("<w:u w:val=\"\(underline)\"/>") }
        if let vertAlign { x.append("<w:vertAlign w:val=\"\(vertAlign)\"/>") }
        return x
    }

    static let known: Set<String> = ["rStyle", "rFonts", "b", "bCs", "i", "iCs", "strike", "color", "sz", "szCs",
                                     "highlight", "u", "shd", "vertAlign"]
}

// MARK: - Original XML

/// The XML some formatting was read from. It says more than Scriptian understands (theme colors, fonts for
/// other scripts, distances in characters…), so whatever hasn't changed since is written back the same.
struct Source<Props: Hashable>: Hashable {
    var props: Props
    var raw: [String]

    static func tag(_ xml: String) -> String { String(xml.dropFirst(3).prefix { $0.isLetter }) }

    /// Replaces the elements of `generated` whose properties are as they were in the file.
    func restore(_ generated: [String], _ now: Props, _ groups: [(PartialKeyPath<Props>, [String])]) -> [String] {
        var same = Set<String>()
        for tags in Set(groups.map(\.1)) {
            let keys = groups.filter { $0.1 == tags }.map(\.0)
            if keys.allSatisfy({ now[keyPath: $0] as? AnyHashable == props[keyPath: $0] as? AnyHashable }) { same.formUnion(tags) }
        }
        let back = raw.filter { same.contains(Self.tag($0)) }, tags = Set(back.map(Self.tag))
        // Tags that set the same property replace each other.
        let covered = Set(groups.filter { !tags.isDisjoint(with: $0.1) }.flatMap(\.1))
        return generated.filter { !covered.contains(Self.tag($0)) } + back
    }
}

extension Source where Props == RunProps {
    static let groups: [(PartialKeyPath<RunProps>, [String])] = [
        (\.fontName, ["rFonts"]), (\.bold, ["b", "bCs"]), (\.italic, ["i", "iCs"]), (\.strike, ["strike"]), (\.color, ["color"]),
        (\.size, ["sz", "szCs"]), (\.background, ["highlight", "shd"]), (\.underline, ["u"]), (\.vertAlign, ["vertAlign"]),
    ]
}
extension Source where Props == ParaProps {
    static let groups: [(PartialKeyPath<ParaProps>, [String])] = [
        (\.alignment, ["jc"]), (\.tabs, ["tabs"]), (\.borders, ["pBdr"]), (\.shading, ["shd"]),
        (\.left, ["ind"]), (\.right, ["ind"]), (\.firstLine, ["ind"]),
        (\.before, ["spacing"]), (\.after, ["spacing"]), (\.line, ["spacing"]), (\.lineRule, ["spacing"]),
    ]
}

// MARK: - Paragraph formatting

struct TabStop: Hashable {
    var position: CGFloat
    var kind: String    // left, center, right, decimal, clear…
    var leader: String?
}

struct ParaProps: Hashable {
    var alignment: String?   // left, center, right, both
    var left, right, firstLine, before, after: CGFloat?
    var line: CGFloat?       // multiple if lineRule is auto; points otherwise
    var lineRule: String?    // auto, atLeast, exact
    var tabs: [TabStop]?
    var numID, level: Int?
    var borders: Borders?
    var shading: String?     // hex or "none"

    static let base = ParaProps(alignment: "left", left: 0, right: 0, firstLine: 0, before: 0, after: 0,
                                line: 1, lineRule: "auto", tabs: [], numID: 0, level: 0, borders: Borders(), shading: "none")

    func merging(_ o: ParaProps) -> ParaProps {
        var r = ParaProps(alignment: o.alignment ?? alignment, left: o.left ?? left, right: o.right ?? right,
                          firstLine: o.firstLine ?? firstLine, before: o.before ?? before, after: o.after ?? after,
                          line: o.line ?? line, lineRule: o.lineRule ?? lineRule, tabs: tabs,
                          numID: o.numID ?? numID, level: o.level ?? level,
                          borders: o.borders ?? borders, shading: o.shading ?? shading)
        if let extra = o.tabs {
            let kept = (tabs ?? []).filter { t in !extra.contains { abs($0.position - t.position) < 0.1 } }
            r.tabs = (kept + extra.filter { $0.kind != "clear" }).sorted { $0.position < $1.position }
        }
        return r
    }

    init(alignment: String? = nil, left: CGFloat? = nil, right: CGFloat? = nil, firstLine: CGFloat? = nil,
         before: CGFloat? = nil, after: CGFloat? = nil, line: CGFloat? = nil, lineRule: String? = nil,
         tabs: [TabStop]? = nil, numID: Int? = nil, level: Int? = nil, borders: Borders? = nil, shading: String? = nil) {
        self.alignment = alignment; self.left = left; self.right = right; self.firstLine = firstLine
        self.before = before; self.after = after; self.line = line; self.lineRule = lineRule
        self.tabs = tabs; self.numID = numID; self.level = level
        self.borders = borders; self.shading = shading
    }

    init(xml e: XMLElement?) {
        self.init()
        guard let e else { return }
        if let jc = e.first("jc")?.attr("val") {
            alignment = ["start": "left", "end": "right", "distribute": "both"][jc] ?? jc
        }
        if let i = e.first("ind") {
            left = twips(i.attr("left") ?? i.attr("start")); right = twips(i.attr("right") ?? i.attr("end"))
            firstLine = twips(i.attr("hanging")).map { -$0 } ?? twips(i.attr("firstLine"))
        }
        if let s = e.first("spacing") {
            before = twips(s.attr("before")); after = twips(s.attr("after"))
            if let l = twips(s.attr("line")) {
                let rule = s.attr("lineRule") ?? "auto"
                lineRule = rule; line = rule == "auto" ? l / 12 : l
            }
        }
        if let t = e.first("tabs") {
            tabs = t.all("tab").compactMap { x in
                twips(x.attr("pos")).map { TabStop(position: $0, kind: x.attr("val") ?? "left", leader: x.attr("leader")) }
            }
        }
        borders = e.first("pBdr").map(Borders.init(xml:))
        shading = e.first("shd")?.attr("fill").map { $0.lowercased() == "auto" ? "none" : $0.uppercased() }
        numID = e.first("numPr")?.first("numId")?.attr("val").flatMap(Int.init)
        level = e.first("numPr")?.first("ilvl")?.attr("val").flatMap(Int.init)
    }

    static let leaderKey = NSTextTab.OptionKey(rawValue: "ScriptianLeader")

    init(_ a: Attributes) {
        let p = a[.paragraphStyle] as? NSParagraphStyle ?? .default
        let list = a[.scList] as? ListRef
        let exact = p.maximumLineHeight > 0 && p.maximumLineHeight == p.minimumLineHeight
        let r = { (v: CGFloat) in (v * 20).rounded() / 20 }
        self.init(
            alignment: [.center: "center", .right: "right", .justified: "both"][p.alignment] ?? "left",
            left: r(p.headIndent), right: r(max(0, -p.tailIndent)),
            firstLine: list?.firstLine ?? r(p.firstLineHeadIndent - p.headIndent),
            before: r(p.paragraphSpacingBefore), after: r(p.paragraphSpacing),
            line: p.minimumLineHeight > 0 ? r(p.minimumLineHeight) : p.lineHeightMultiple > 0 ? p.lineHeightMultiple : 1,
            lineRule: exact ? "exact" : p.minimumLineHeight > 0 ? "atLeast" : "auto",
            tabs: a[.paragraphStyle] == nil ? [] : p.tabStops.map {
                let kind = $0.options[.columnTerminators] != nil ? "decimal"
                    : [.center: "center", .right: "right"][$0.alignment] ?? "left"
                return TabStop(position: $0.location, kind: kind, leader: $0.options[Self.leaderKey] as? String)
            },
            numID: list?.numID ?? 0, level: list?.level ?? 0,
            borders: a[.scBorders] as? Borders ?? Borders(), shading: a[.scShading] as? String ?? "none")
    }

    func apply(to a: inout Attributes) {
        let p = Self.base.merging(self)
        let s = NSMutableParagraphStyle()
        s.textBlocks = (a[.paragraphStyle] as? NSParagraphStyle)?.textBlocks ?? []
        s.alignment = ["center": .center, "right": .right, "both": .justified][p.alignment!] ?? .left
        s.headIndent = p.left!
        s.tailIndent = -p.right!
        s.paragraphSpacingBefore = p.before!
        s.paragraphSpacing = p.after!
        switch p.lineRule! {
        case "exact": s.minimumLineHeight = p.line!; s.maximumLineHeight = p.line!
        case "atLeast": s.minimumLineHeight = p.line!
        default: s.lineHeightMultiple = p.line == 1 ? 0 : p.line!
        }
        s.defaultTabInterval = 36
        s.tabStops = p.tabs!.map {
            var o: [NSTextTab.OptionKey: Any] = [:]
            if let l = $0.leader { o[Self.leaderKey] = l }
            if $0.kind == "decimal" {
                o[.columnTerminators] = NSTextTab.columnTerminators(for: .current)
            }
            let al: NSTextAlignment = ["center": .center, "right": .right, "end": .right, "decimal": .right][$0.kind] ?? .left
            return NSTextTab(textAlignment: al, location: $0.position, options: o)
        }
        if p.numID! > 0 {
            a[.scList] = ListRef(numID: p.numID!, level: p.level!, firstLine: p.firstLine!)
            // The marker is drawn separately; the text starts after it.
            s.firstLineHeadIndent = p.firstLine! < 0 ? p.left! : p.left! + p.firstLine! + 18
        } else {
            a[.scList] = nil
            s.firstLineHeadIndent = p.left! + p.firstLine!
        }
        a[.paragraphStyle] = s
        a[.scBorders] = p.borders!.isEmpty ? nil : p.borders
        a[.scShading] = p.shading == "none" ? nil : p.shading
    }

    /// XML for the differences from `b`. Both must be complete.
    func xml(from b: ParaProps) -> [String] {
        var x: [String] = []
        let near = { (p: CGFloat?, q: CGFloat?) in abs((p ?? 0) - (q ?? 0)) < 0.03 }
        if numID != b.numID || (numID != 0 && level != b.level) {
            x.append(numID == 0 ? "<w:numPr><w:numId w:val=\"0\"/></w:numPr>"
                : "<w:numPr><w:ilvl w:val=\"\(level!)\"/><w:numId w:val=\"\(numID!)\"/></w:numPr>")
        }
        if tabs != b.tabs {
            let gone = (b.tabs ?? []).filter { t in !tabs!.contains { near($0.position, t.position) } }
                .map { TabStop(position: $0.position, kind: "clear", leader: nil) }
            x.append("<w:tabs>" + (gone + tabs!).sorted { $0.position < $1.position }.map {
                "<w:tab w:val=\"\($0.kind)\"" + ($0.leader.map { " w:leader=\"\($0)\"" } ?? "") + " w:pos=\"\(twips($0.position))\"/>"
            }.joined() + "</w:tabs>")
        }
        var sp = ""
        if !near(before, b.before) { sp += " w:before=\"\(twips(before!))\"" }
        if !near(after, b.after) { sp += " w:after=\"\(twips(after!))\"" }
        if lineRule != b.lineRule || abs(line! - b.line!) > 0.003 {
            sp += " w:line=\"\(lineRule == "auto" ? Int((line! * 240).rounded()) : twips(line!))\" w:lineRule=\"\(lineRule!)\""
        }
        if !sp.isEmpty { x.append("<w:spacing\(sp)/>") }
        var ind = ""
        if !near(left, b.left) { ind += " w:left=\"\(twips(left!))\"" }
        if !near(right, b.right) { ind += " w:right=\"\(twips(right!))\"" }
        if !near(firstLine, b.firstLine) {
            ind += firstLine! < 0 ? " w:hanging=\"\(twips(-firstLine!))\"" : " w:firstLine=\"\(twips(firstLine!))\""
        }
        if !ind.isEmpty { x.append("<w:ind\(ind)/>") }
        if borders != b.borders { x.append(borders!.xml) }
        if shading != b.shading { x.append("<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(shading == "none" ? "auto" : shading!)\"/>") }
        if alignment != b.alignment { x.append("<w:jc w:val=\"\(alignment!)\"/>") }
        return x
    }

    static let known: Set<String> = ["pStyle", "numPr", "tabs", "spacing", "ind", "jc", "rPr", "sectPr", "pageBreakBefore", "pBdr", "shd"]
}

/// Order required by the WordprocessingML schema; Word rejects files that don't follow it.
enum SchemaOrder {
    static let paragraph = index("pStyle keepNext keepLines pageBreakBefore framePr widowControl numPr suppressLineNumbers pBdr shd tabs suppressAutoHyphens kinsoku wordWrap overflowPunct topLinePunct autoSpaceDE autoSpaceDN bidi adjustRightInd snapToGrid spacing ind contextualSpacing mirrorIndents suppressOverlap jc textDirection textAlignment textboxTightWrap outlineLvl divId cnfStyle rPr sectPr pPrChange")
    static let run = index("ins del moveFrom moveTo rStyle rFonts b bCs i iCs caps smallCaps strike dstrike outline shadow emboss imprint noProof snapToGrid vanish webHidden color spacing w kern position sz szCs highlight u effect bdr shd fitText vertAlign rtl cs em lang eastAsianLayout specVanish oMath rPrChange")
    static let cell = index("cnfStyle tcW gridSpan hMerge vMerge tcBorders shd noWrap tcMar textDirection tcFitText vAlign hideMark headers cellIns cellDel cellMerge tcPrChange")

    private static func index(_ s: String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: s.split(separator: " ").enumerated().map { (String($1), $0) })
    }

    static func wrap(_ tag: String, _ items: [String], _ order: [String: Int]) -> String {
        if items.isEmpty { return "" }
        let key = { (s: String) in order[String(s.dropFirst(3).prefix { $0.isLetter })] ?? 999 }
        let sorted = items.enumerated().sorted { (key($0.element), $0.offset) < (key($1.element), $1.offset) }
        return "<w:\(tag)>" + sorted.map(\.element).joined() + "</w:\(tag)>"
    }
}
