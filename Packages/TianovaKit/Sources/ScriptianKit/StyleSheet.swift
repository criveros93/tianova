import AppKit
import TianovaOOXML

struct Theme {
    var major: String?, minor: String?
    private var colors: [String: String] = [:]

    init(_ doc: XMLDocument?) {
        let scheme = doc?.rootElement()?.descendants("fontScheme").first
        major = scheme?.first("majorFont")?.first("latin")?.attr("typeface")
        minor = scheme?.first("minorFont")?.first("latin")?.attr("typeface")
        for e in doc?.rootElement()?.descendants("clrScheme").first?.elements ?? [] {
            colors[e.localName ?? ""] = e.elements.first.flatMap { $0.attr("lastClr") ?? $0.attr("val") }
        }
    }
    /// Hex value of a theme color by the name drawings use.
    func color(_ name: String) -> String? { colors[["tx1": "dk1", "bg1": "lt1", "tx2": "dk2", "bg2": "lt2"][name] ?? name] }
    func font(_ ref: String) -> String? { ref.hasPrefix("major") ? major : minor }
}

struct StyleDef {
    var id, name, type: String
    var basedOn, next: String?
    var isDefault = false, isQuick = false
    var run: RunProps, para: ParaProps
    var tableBorders: XMLElement?

    init?(_ e: XMLElement, theme: Theme) {
        guard let id = e.attr("styleId") else { return nil }
        self.id = id
        name = e.first("name")?.attr("val") ?? id
        type = e.attr("type") ?? "paragraph"
        basedOn = e.first("basedOn")?.attr("val")
        next = e.first("next")?.attr("val")
        isDefault = ["1", "true"].contains(e.attr("default") ?? "")
        isQuick = e.first("qFormat") != nil
        run = RunProps(xml: e.first("rPr"), theme: theme)
        para = ParaProps(xml: e.first("pPr"))
        tableBorders = e.first("tblPr")?.first("tblBorders")
    }
}

/// Styles Scriptian always offers. `rawValue` is Word's invariant name:
/// the id changes with the language ("Heading1", "Ttulo1"…), the name doesn't.
enum BuiltinStyle: String, CaseIterable {
    case normal = "Normal", title = "Title", subtitle = "Subtitle"
    case heading1 = "heading 1", heading2 = "heading 2", heading3 = "heading 3", quote = "Quote"

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .title: return "Title"
        case .subtitle: return "Subtitle"
        case .heading1: return "Heading 1"
        case .heading2: return "Heading 2"
        case .heading3: return "Heading 3"
        case .quote: return "Quote"
        }
    }
}

final class StyleSheet {
    private(set) var styles: [String: StyleDef] = [:]
    private var order: [String] = []
    private var defaultRun = RunProps.base, defaultPara = ParaProps.base
    private(set) var defaultParagraphID = "Normal"
    /// Built-in styles the document lacked, to be added on save.
    private(set) var addedXML: [String] = []
    let theme: Theme

    init(_ doc: XMLDocument?, theme: Theme) {
        self.theme = theme
        guard let root = doc?.rootElement() else { return }
        let d = root.first("docDefaults")
        defaultRun = defaultRun.merging(RunProps(xml: d?.first("rPrDefault")?.first("rPr"), theme: theme))
        defaultPara = defaultPara.merging(ParaProps(xml: d?.first("pPrDefault")?.first("pPr")))
        root.all("style").compactMap { StyleDef($0, theme: theme) }.forEach(add)
        if let id = order.first(where: { styles[$0]!.isDefault && styles[$0]!.type == "paragraph" }) { defaultParagraphID = id }
    }

    private func add(_ s: StyleDef) {
        if styles[s.id] == nil { order.append(s.id) }
        styles[s.id] = s
    }

    /// Inheritance chain, from the root to the style. Tolerates cycles.
    private func chain(_ id: String?) -> [StyleDef] {
        var out: [StyleDef] = [], seen = Set<String>(), current = id
        while let c = current, seen.insert(c).inserted, let s = styles[c] { out.insert(s, at: 0); current = s.basedOn }
        return out
    }

    func run(_ paragraphID: String, character: String? = nil) -> RunProps {
        (chain(paragraphID) + chain(character)).reduce(defaultRun) { $0.merging($1.run) }
    }

    /// Full properties of the style. The list level's indent ranks below the style's
    /// when the list comes from the style, and above it when the list is direct.
    func paragraph(_ id: String, list: (numID: Int, level: Int)?, numbering: Numbering) -> ParaProps {
        let own = chain(id).reduce(ParaProps()) { $0.merging($1.para) }
        var p = defaultPara.merging(own)
        let direct = list.map { $0.numID != (own.numID ?? 0) || $0.level != (own.level ?? 0) } ?? false
        let ref = list ?? (own.numID ?? 0, own.level ?? 0)
        if ref.numID > 0, let l = numbering.level(ref.numID, ref.level) {
            if direct || own.left == nil { p.left = l.left }
            if direct || own.firstLine == nil { p.firstLine = l.firstLine }
        }
        return p
    }

    func tableBorders(_ id: String?) -> XMLElement? { chain(id).last { $0.tableBorders != nil }?.tableBorders }

    func id(named name: String) -> String? {
        order.first { styles[$0]!.type == "paragraph" && styles[$0]!.name.lowercased() == name.lowercased() }
    }

    /// Id of the built-in style; creates it if the document lacks it.
    func id(for b: BuiltinStyle) -> String {
        if let id = id(named: b.rawValue) { return id }
        if b == .normal { return defaultParagraphID }
        let template = Templates.styleElements.first { $0.first("name")?.attr("val") == b.rawValue }!
        let old = template.attr("styleId")!
        let new = styles[old] == nil ? old : old + "Tianova"
        let xml = template.xmlString
            .replacingOccurrences(of: "w:styleId=\"\(old)\"", with: "w:styleId=\"\(new)\"")
            .replacingOccurrences(of: "\"Normal\"", with: "\"\(defaultParagraphID.xmlEscaped)\"")
        let e = Templates.fragment(xml)
        add(StyleDef(e, theme: theme)!)
        addedXML.append(xml)
        return new
    }

    /// Adds a style the document lacks and returns its id.
    func add(xml: String) -> String {
        let s = StyleDef(Templates.fragment(xml), theme: theme)!
        add(s)
        addedXML.append(xml)
        return s.id
    }

    func next(after id: String) -> String { styles[id]?.next.flatMap { styles[$0] == nil ? nil : $0 } ?? id }

    /// Entries for the style picker: built-ins first, then the document's own quick styles.
    var menu: [(label: String, builtin: BuiltinStyle?, id: String?)] {
        let names = Set(BuiltinStyle.allCases.map { $0.rawValue.lowercased() })
        return BuiltinStyle.allCases.map { ($0.label, $0, nil) } + order.compactMap { id in
            let s = styles[id]!
            return s.type == "paragraph" && s.isQuick && !names.contains(s.name.lowercased()) ? (s.name, nil, id) : nil
        }
    }

    func label(_ id: String) -> String {
        guard let s = styles[id] else { return id }
        return BuiltinStyle.allCases.first { $0.rawValue.lowercased() == s.name.lowercased() }?.label ?? s.name
    }
}

// MARK: - Lists

struct ListLevel: Equatable {
    var format, text: String
    var start: Int
    var left, firstLine: CGFloat
}

enum ListKind { case bullet, number }

final class Numbering {
    private var abstracts: [Int: [Int: ListLevel]] = [:]
    private var nums: [Int: (abstract: Int, starts: [Int: Int])] = [:]
    private(set) var added: [(num: Int, abstract: Int, levels: [ListLevel])] = []

    init(_ doc: XMLDocument?) {
        guard let root = doc?.rootElement() else { return }
        func int(_ e: XMLElement?, _ a: String = "val") -> Int? { e?.attr(a).flatMap(Int.init) }
        for a in root.all("abstractNum") {
            guard let id = int(a, "abstractNumId") else { continue }
            var levels: [Int: ListLevel] = [:]
            for l in a.all("lvl") {
                let p = ParaProps(xml: l.first("pPr"))
                levels[int(l, "ilvl") ?? 0] = ListLevel(
                    format: l.first("numFmt")?.attr("val") ?? "decimal", text: l.first("lvlText")?.attr("val") ?? "",
                    start: int(l.first("start")) ?? 1, left: p.left ?? 0, firstLine: p.firstLine ?? 0)
            }
            abstracts[id] = levels
        }
        for n in root.all("num") {
            guard let id = int(n, "numId"), let a = int(n.first("abstractNumId")) else { continue }
            var starts: [Int: Int] = [:]
            for o in n.all("lvlOverride") { if let l = int(o, "ilvl"), let s = int(o.first("startOverride")) { starts[l] = s } }
            nums[id] = (a, starts)
        }
    }

    func level(_ num: Int, _ level: Int) -> ListLevel? { nums[num].flatMap { abstracts[$0.abstract]?[level] } }
    func kind(_ num: Int, _ lvl: Int) -> ListKind { level(num, lvl)?.format == "bullet" ? .bullet : .number }
    func levels(_ num: Int) -> [ListLevel] {
        (nums[num].flatMap { abstracts[$0.abstract] } ?? [:]).sorted { $0.key < $1.key }.map(\.value)
    }

    func newList(_ kind: ListKind) -> Int {
        newList(levels: (0..<9).map { i in
            let left = CGFloat(36 * (i + 1))
            return kind == .bullet
                ? ListLevel(format: "bullet", text: ["•", "◦", "▪"][i % 3], start: 1, left: left, firstLine: -18)
                : ListLevel(format: ["decimal", "lowerLetter", "lowerRoman"][i % 3], text: "%\(i + 1).", start: 1, left: left, firstLine: -18)
        })
    }

    func newList(levels: [ListLevel]) -> Int {
        let num = (nums.keys.max() ?? 0) + 1, abstract = (abstracts.keys.max() ?? -1) + 1
        abstracts[abstract] = Dictionary(uniqueKeysWithValues: levels.enumerated().map { ($0, $1) })
        nums[num] = (abstract, [:])
        added.append((num, abstract, levels))
        return num
    }

    /// Marker of each list paragraph, keyed by the location where the paragraph starts.
    func markers(in s: NSAttributedString, trailing: ListRef?) -> [Int: String] {
        var out: [Int: String] = [:], counters: [Int: [Int: Int]] = [:], overridden = Set<Int>()
        func visit(_ ref: ListRef, at location: Int) {
            guard let num = nums[ref.numID], let l = level(ref.numID, ref.level) else { return }
            var c = counters[num.abstract] ?? [:]
            if overridden.insert(ref.numID).inserted { for (k, v) in num.starts { c[k] = v - 1 } }
            c[ref.level] = (c[ref.level] ?? l.start - 1) + 1
            for k in c.keys where k > ref.level { c[k] = nil }
            counters[num.abstract] = c
            if l.format == "bullet" { out[location] = Self.bullet(l.text); return }
            var text = l.text
            for i in 0...ref.level {
                let li = level(ref.numID, i)
                text = text.replacingOccurrences(of: "%\(i + 1)", with: Self.format(c[i] ?? li?.start ?? 1, li?.format ?? "decimal"))
            }
            out[location] = text
        }
        let ns = s.string as NSString
        s.enumerateAttribute(.scList, in: NSRange(location: 0, length: s.length)) { v, range, _ in
            guard let ref = v as? ListRef else { return }
            var p = range.location
            while p < NSMaxRange(range) {
                let para = ns.paragraphRange(for: NSRange(location: p, length: 0))
                if para.location == p { visit(ref, at: p) }
                p = NSMaxRange(para)
            }
        }
        if let trailing { visit(trailing, at: s.length) }
        return out
    }

    private static func bullet(_ t: String) -> String {
        // Word uses the Symbol and Wingdings fonts, with private use area codes.
        ["\u{F0B7}": "•", "\u{F0A7}": "▪", "o": "◦", "\u{F0D8}": "➢", "\u{F0FC}": "✓", "\u{F076}": "❖",
         "\u{F06E}": "■", "\u{F06C}": "●", "\u{F071}": "❑", "\u{F0A8}": "◻", "\u{F0FE}": "☑", "\u{F0E0}": "→", "\u{F0AE}": "→",
         "\u{F0F0}": "⇨", "\u{F0DE}": "⇒", "\u{F02D}": "−", "\u{F0E8}": "➔", "\u{F046}": "☞", "\u{F0AB}": "★", "\u{F0B2}": "✧"][t]
            ?? (t.unicodeScalars.contains { (0xE000...0xF8FF).contains($0.value) } || t.isEmpty ? "•" : t)
    }

    static func format(_ n: Int, _ f: String) -> String {
        switch f {
        case "none": return ""
        case "decimalZero": return String(format: "%02d", n)
        case "lowerLetter", "upperLetter":
            guard n > 0 else { return "\(n)" }
            let s = String(repeating: Character(UnicodeScalar(UInt8(97 + (n - 1) % 26))), count: min((n - 1) / 26 + 1, 20))
            return f == "upperLetter" ? s.uppercased() : s
        case "lowerRoman", "upperRoman":
            guard n > 0, n < 4000 else { return "\(n)" }
            var r = "", v = n
            for (k, t) in [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"),
                           (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")] {
                while v >= k { r += t; v -= k }
            }
            return f == "upperRoman" ? r.uppercased() : r
        default: return "\(n)"
        }
    }

    /// Adds the new lists to the XML. abstractNum elements must precede num elements.
    func write(into root: XMLElement) {
        for a in added {
            var x = "<w:abstractNum w:abstractNumId=\"\(a.abstract)\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
            for (i, l) in a.levels.enumerated() {
                x += "<w:lvl w:ilvl=\"\(i)\"><w:start w:val=\"\(l.start)\"/><w:numFmt w:val=\"\(l.format)\"/>"
                x += "<w:lvlText w:val=\"\(l.text.xmlEscaped)\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(twips(l.left))\" "
                x += l.firstLine < 0 ? "w:hanging=\"\(twips(-l.firstLine))\"" : "w:firstLine=\"\(twips(l.firstLine))\""
                x += "/></w:pPr></w:lvl>"
            }
            let firstNum = root.children?.firstIndex { $0.localName == "num" } ?? root.childCount
            root.insertChild(Templates.fragment(x + "</w:abstractNum>"), at: firstNum)
            let lastNum = root.children?.lastIndex { $0.localName == "num" || $0.localName == "abstractNum" } ?? root.childCount - 1
            root.insertChild(Templates.fragment("<w:num w:numId=\"\(a.num)\"><w:abstractNumId w:val=\"\(a.abstract)\"/></w:num>"), at: lastNum + 1)
        }
    }
}
