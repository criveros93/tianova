import AppKit
import TianovaOOXML

/// Converts w:body into attributed text. Paragraphs are separated by "\n".
final class Reader {
    private let package: OOXMLPackage, part: String, rels: [String: Relationship]
    private let styles: StyleSheet, numbering: Numbering
    private let out = NSMutableAttributedString()
    private(set) var losses: Set<String> = []
    /// Headers and footers: page number fields become editable tags.
    private let pageFields: Bool
    /// Notes and comments the body may refer to; empty for headers and for the notes themselves.
    private let annotations: Annotations
    /// Only the body shows tracked changes.
    private let tracksChanges: Bool
    private var revision = Revision()
    private var openComments: [Int: Int] = [:]
    private var anchored = Set<Int>()
    /// Complex fields being read, innermost last. `hidden` skips a result that a tag replaces.
    private var fields: [(instruction: String, inResult: Bool, hidden: Bool)] = []

    init(package: OOXMLPackage, part: String, rels: [Relationship], styles: StyleSheet, numbering: Numbering, pageFields: Bool = false, annotations: Annotations = Annotations(), tracksChanges: Bool = false) {
        self.tracksChanges = tracksChanges
        self.annotations = annotations
        self.pageFields = pageFields
        self.package = package; self.part = part; self.styles = styles; self.numbering = numbering
        self.rels = Dictionary(rels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func read(_ body: XMLElement) -> (NSAttributedString, Attributes) {
        blocks(body, cell: nil)
        for id in openComments.keys { closeComment(id) }
        var trailing: Attributes = [:]
        let end = out.length - 1
        if end >= 0, out.attributes(at: end, effectiveRange: nil).cell == nil {
            trailing = out.attributes(at: end, effectiveRange: nil)
            out.deleteCharacters(in: NSRange(location: end, length: 1))
        } else {
            let id = styles.defaultParagraphID
            trailing[.scParagraphStyle] = id
            styles.paragraph(id, list: nil, numbering: numbering).apply(to: &trailing)
            styles.run(id).apply(to: &trailing)
        }
        return (out, trailing)
    }

    // MARK: Blocks

    private func blocks(_ parent: XMLElement, cell: DocxCell?) {
        for e in parent.elements {
            switch e.localName {
            case "p": paragraph(e, cell)
            case "tbl":
                if cell != nil { losses.insert("nested tables"); e.descendants("tc").forEach { blocks($0, cell: cell) } }
                else { table(e) }
            case "sdt":
                contentControl(e)
                if let c = e.first("sdtContent") { blocks(c, cell: cell) }
            case "customXml": losses.insert("custom XML"); blocks(e, cell: cell)
            case "ins", "moveTo", "del", "moveFrom": tracked(e) { blocks(e, cell: cell) }
            case "sectPr", "tcPr", "tblPr", "trPr": break
            default: ignore(e)
            }
        }
    }

    /// Marks with no visible effect can be dropped; everything else is reported as a loss.
    private func ignore(_ e: XMLElement) {
        switch e.localName ?? "" {
        case "proofErr", "lastRenderedPageBreak", "permStart", "permEnd", "rPr", "pPr", "bookmarkEnd", "footnoteRef": break
        case "commentRangeStart": openComments[Int(e.attr("id") ?? "") ?? -1] = out.length
        case "commentRangeEnd": closeComment(Int(e.attr("id") ?? "") ?? -1)
        case "commentReference":
            // A comment on a point rather than a range: attach it to the character before.
            if let id = e.attr("id").flatMap(Int.init), openComments[id] == nil, !anchored.contains(id), out.length > 0 {
                attach(id, NSRange(location: out.length - 1, length: 1))
            }
        case "bookmarkStart":
            if e.attr("name")?.hasPrefix("_") != true { losses.insert("bookmarks") }
        case "annotationRef": break
        case "footnoteReference": losses.insert("footnotes")
        case "endnoteReference": losses.insert("endnotes")
        case "fldChar", "instrText", "fldData": losses.insert("fields (tables of contents, dates, references)")
        case "oMath", "oMathPara": losses.insert("equations")
        case "pict", "object", "drawing", "AlternateContent": losses.insert("shapes, charts or objects")
        // Moves are read as an insertion plus a deletion, which is what they amount to.
        case let n where n.hasPrefix("move") && tracksChanges: break
        case let n where n.hasPrefix("move") || n == "delText" || n.hasPrefix("customXml"): losses.insert("tracked changes")
        default: losses.insert("unrecognized elements (\(e.localName ?? "?"))")
        }
    }

    private func closeComment(_ id: Int) {
        guard let start = openComments.removeValue(forKey: id), out.length > start else { return }
        attach(id, NSRange(location: start, length: out.length - start))
    }

    private func attach(_ id: Int, _ range: NSRange) {
        guard annotations.comments[id] != nil else { return }
        anchored.insert(id)
        out.enumerateAttribute(.scComments, in: range) { v, r, _ in
            out.addAttribute(.scComments, value: ((v as? [Int] ?? []) + [id]).sorted(), range: r)
        }
    }

    private func tracked(_ e: XMLElement, _ read: () -> Void) {
        let deletion = e.localName == "del" || e.localName == "moveFrom"
        guard tracksChanges else {
            losses.insert("tracked changes")
            if !deletion { read() }
            return
        }
        let outer = revision
        revision = Self.merge(outer, e)
        read()
        revision = outer
    }

    private static func merge(_ r: Revision, _ e: XMLElement) -> Revision {
        var r = r
        if e.localName == "del" || e.localName == "moveFrom" { r.deleted = RevisionMark(e) } else { r.inserted = RevisionMark(e) }
        return r
    }

    private func extras(_ props: XMLElement?, known: Set<String>) -> [String]? {
        var kept: [String] = []
        for e in props?.elements ?? [] where !known.contains(e.localName ?? "") {
            switch e.localName ?? "" {
            case "ins", "del", "moveFrom", "moveTo": if !tracksChanges { losses.insert("tracked changes") }
            default:
                if e.prefix == "w" { kept.append(e.xmlString) }
                else if e.localName != "ligatures" { losses.insert("text effects") }
            }
        }
        return kept.isEmpty ? nil : kept
    }

    private func paragraph(_ p: XMLElement, _ cell: DocxCell?) {
        let pPr = p.first("pPr")
        let id = pPr?.first("pStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
        if pPr?.first("sectPr") != nil { losses.insert("multiple sections") }

        let direct = ParaProps(xml: pPr)
        let own = styles.paragraph(id, list: nil, numbering: numbering)
        let num = direct.numID ?? own.numID ?? 0, level = direct.level ?? own.level ?? 0
        var a: Attributes = [.scParagraphStyle: id]
        if let cell { a.setBlocks([cell]) }
        styles.paragraph(id, list: (num, level), numbering: numbering).merging(direct).apply(to: &a)
        a[.scParagraphExtras] = extras(pPr, known: ParaProps.known)

        if let b = pPr?.first("pageBreakBefore"), onOff(b) == true, out.length > 0 {
            out.append(NSAttributedString(string: "\u{0C}", attributes: runAttributes(nil, a, id)))
        }
        inline(p, a, id, link: nil)
        // The paragraph mark carries its own formatting, and can be inserted or deleted by itself.
        var mark = runAttributes(pPr?.first("rPr"), a, id)
        if tracksChanges {
            let r = (pPr?.first("rPr")?.elements ?? []).filter { ["ins", "del", "moveFrom", "moveTo"].contains($0.localName) }.reduce(revision, Self.merge)
            mark[.scRevision] = r.isEmpty ? nil : r
        }
        out.append(NSAttributedString(string: "\n", attributes: mark))
    }

    private func runAttributes(_ rPr: XMLElement?, _ para: Attributes, _ id: String) -> Attributes {
        var a = para
        let c = rPr?.first("rStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 }
        styles.run(id, character: c).merging(RunProps(xml: rPr, theme: styles.theme)).apply(to: &a)
        a[.scCharacterStyle] = c
        a[.scRunExtras] = extras(rPr, known: RunProps.known)
        a[.scRevision] = revision.isEmpty ? nil : revision
        return a
    }

    // MARK: Text

    private func inline(_ parent: XMLElement, _ para: Attributes, _ id: String, link: String?) {
        for e in parent.elements {
            switch e.localName {
            case "r": run(e, para, id, link: link)
            case "hyperlink":
                var target = e.attr("id").flatMap { rels[$0] }?.target
                if let anchor = e.attr("anchor") {
                    if target == nil { losses.insert("internal links") } else { target! += "#" + anchor }
                }
                inline(e, para, id, link: target)
            case "ins", "moveTo", "del", "moveFrom": tracked(e) { inline(e, para, id, link: link) }
            case "smartTag", "customXml", "dir", "bdo": inline(e, para, id, link: link)
            case "smartTagPr", "customXmlPr": break
            case "fldSimple" where pageFields && PageField.isSupported(e.attr("instr") ?? ""):
                let a = runAttributes(e.first("r")?.first("rPr"), para, id)
                out.append(PageField.make(e.attr("instr")!.trimmingCharacters(in: .whitespaces), a))
            case "fldSimple": losses.insert("fields (tables of contents, dates, references)"); inline(e, para, id, link: link)
            case "sdt":
                contentControl(e)
                if let c = e.first("sdtContent") { inline(c, para, id, link: link) }
            default: ignore(e)
            }
        }
    }

    /// Word wraps the page numbers from its gallery in a control that is safe to unwrap.
    private func contentControl(_ e: XMLElement) {
        if !(pageFields && e.first("sdtPr")?.first("docPartObj") != nil) { losses.insert("content controls") }
    }

    private func fieldMark(_ type: String?, _ a: Attributes) {
        func finishInstruction() {
            guard let f = fields.last, !f.inResult else { return }
            let instruction = f.instruction.trimmingCharacters(in: .whitespaces)
            let supported = PageField.isSupported(instruction)
            if supported, !fields.dropLast().contains(where: \.hidden) { out.append(PageField.make(instruction, a)) }
            if !supported { losses.insert("fields (tables of contents, dates, references)") }
            fields[fields.count - 1].hidden = supported
            fields[fields.count - 1].inResult = true
        }
        switch type {
        case "begin": fields.append(("", false, false))
        case "separate": finishInstruction()
        case "end": finishInstruction(); _ = fields.popLast()
        default: break
        }
    }

    private func run(_ r: XMLElement, _ para: Attributes, _ id: String, link: String?) {
        var a = runAttributes(r.first("rPr"), para, id)
        if let link { a[.link] = URL(string: link) ?? link }
        func add(_ s: String, _ a: Attributes) { out.append(NSAttributedString(string: s, attributes: a)) }

        for e in r.elements {
            if pageFields {
                if e.localName == "fldChar" { fieldMark(e.attr("fldCharType"), a); continue }
                if e.localName == "instrText", !fields.isEmpty { fields[fields.count - 1].instruction += e.stringValue ?? ""; continue }
                if fields.contains(where: \.hidden) { continue }
            }
            switch e.localName {
            case "t", "delText":
                add((e.stringValue ?? "").components(separatedBy: .newlines).joined(separator: " "), a)
            case "tab", "ptab": add("\t", a)
            case "cr": add("\u{2028}", a)
            case "br":
                switch e.attr("type") {
                case "page": add("\u{0C}", a)
                case "column": losses.insert("column breaks"); add("\u{2028}", a)
                default: add("\u{2028}", a)
                }
            case "noBreakHyphen": add("\u{2011}", a)
            case "softHyphen": add("\u{00AD}", a)
            case "sym":
                guard let c = e.attr("char").flatMap({ UInt32($0, radix: 16) }).flatMap(UnicodeScalar.init) else { continue }
                var b = a, p = RunProps(a)
                p.fontName = e.attr("font") ?? p.fontName
                p.apply(to: &b)
                add(String(Character(c)), b)
            case "drawing": image(e, a)
            case "footnoteReference" where annotations.footnotes[e.attr("id").flatMap(Int.init) ?? -1] != nil:
                if ["1", "true", "on"].contains(e.attr("customMarkFollows") ?? "") { losses.insert("custom footnote marks") }
                var b = a
                b[.attachment] = FootnoteMark.make(id: Int(e.attr("id")!)!)
                add("\u{FFFC}", b)
            case "AlternateContent":
                if let d = e.first("Choice")?.first("drawing"), !d.descendants("pic").isEmpty { image(d, a) } else { ignore(e) }
            default: ignore(e)
            }
        }
    }

    private func image(_ drawing: XMLElement, _ a: Attributes) {
        guard let frame = drawing.elements.first, let blip = drawing.descendants("blip").first,
              let rel = blip.attr("embed").flatMap({ rels[$0] }), !rel.external,
              let data = package.zip[OOXMLPackage.resolve(rel.target, from: part)]
        else { losses.insert("shapes, charts or objects"); return }
        if frame.localName == "anchor" { losses.insert("floating image positions") }
        if drawing.descendants("pic").count > 1 { losses.insert("shapes, charts or objects") }
        if drawing.descendants("srcRect").first?.attributes?.isEmpty == false { losses.insert("image cropping") }
        if let rot = drawing.descendants("xfrm").first?.attr("rot"), rot != "0" { losses.insert("image rotation") }

        let extent = frame.first("extent")
        let emu = { (s: String?) in s.flatMap(Double.init).map { CGFloat($0) / 12_700 } }
        let size = emu(extent?.attr("cx")).flatMap { w in emu(extent?.attr("cy")).map { NSSize(width: w, height: $0) } }
        var b = a
        b[.attachment] = ImageAttachment.make(data, name: (rel.target as NSString).lastPathComponent, size: size)
        b[.scImageAlt] = frame.first("docPr")?.attr("descr")
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
    }

    // MARK: Tables

    private func table(_ t: XMLElement) {
        let tblPr = t.first("tblPr")
        if tblPr?.first("tblpPr") != nil { losses.insert("floating table positions") }
        let rows = t.elements.flatMap { e -> [XMLElement] in
            if e.localName == "tr" { return [e] }
            if ["sdt", "ins", "customXml"].contains(e.localName) { losses.insert("content controls"); return e.descendants("tr") }
            return []
        }
        func int(_ e: XMLElement?) -> Int? { e?.attr("val").flatMap(Int.init) }

        struct Cell { var xml: XMLElement; var row, column, span: Int; var rowSpan = 1; var tr: XMLElement? }
        var cells: [Cell] = [], open: [Int: Int] = [:], columns = 0
        for (r, tr) in rows.enumerated() {
            var c = int(tr.first("trPr")?.first("gridBefore")) ?? 0
            for tc in tr.elements where tc.localName == "tc" || tc.localName == "sdt" {
                guard let tc = tc.localName == "tc" ? tc : tc.descendants("tc").first else { continue }
                let pr = tc.first("tcPr"), span = max(1, int(pr?.first("gridSpan")) ?? 1)
                let merge = pr?.first("vMerge").map { $0.attr("val") ?? "continue" }
                if merge == "continue", let i = open[c] { cells[i].rowSpan += 1 } else {
                    cells.append(Cell(xml: tc, row: r, column: c, span: span, tr: tr.first("trPr")))
                    open[c] = merge == "restart" ? cells.count - 1 : nil
                }
                c += span
            }
            columns = max(columns, c)
        }
        guard columns > 0 else { return }
        var widths = t.first("tblGrid")?.all("gridCol").map { twips($0.attr("w")) ?? 0 } ?? []
        if widths.count < columns || widths.contains(where: { $0 <= 0 }) {
            // No reliable grid: use the cell widths.
            widths = Array(repeating: 450 / CGFloat(columns), count: columns)
            for c in cells where c.span == 1 {
                let w = c.xml.first("tcPr")?.first("tcW")
                if w?.attr("type") == "dxa", let v = twips(w?.attr("w")), v > 0 { widths[c.column] = v }
            }
        }
        let table = DocxTable.make(columns: columns, widths: widths, raw: tblPr?.xmlString)
        let own = tblPr?.first("tblBorders"), styled = styles.tableBorders(tblPr?.first("tblStyle")?.attr("val"))

        for c in cells {
            let block = DocxCell(table: table, row: c.row, rowSpan: c.rowSpan, column: c.column, columnSpan: c.span)
            let pr = c.xml.first("tcPr"), direct = pr?.first("tcBorders")
            for edge in DocxCell.edges {
                let (side, alt, inner): (String, String, String?) = switch edge {
                case .minX: ("left", "start", c.column > 0 ? "insideV" : nil)
                case .maxX: ("right", "end", c.column + c.span < columns ? "insideV" : nil)
                case .minY: ("top", "top", c.row > 0 ? "insideH" : nil)
                default: ("bottom", "bottom", c.row + c.rowSpan < rows.count ? "insideH" : nil)
                }
                let b = direct?.first(side) ?? direct?.first(alt)
                    ?? own?.first(inner ?? side) ?? own?.first(inner ?? alt) ?? styled?.first(inner ?? side)
                if let b, let v = b.attr("val"), v != "nil", v != "none" {
                    let size = (b.attr("sz").flatMap(Double.init) ?? 4) / 8
                    block.setBorder(max(0.5, size), b.attr("color").flatMap { NSColor(hex: $0) } ?? .black, edge)
                }
            }
            if let fill = pr?.first("shd")?.attr("fill") { block.backgroundColor = NSColor(hex: fill) }
            switch pr?.first("vAlign")?.attr("val") {
            case "center": block.verticalAlignment = .middleAlignment
            case "bottom": block.verticalAlignment = .bottomAlignment
            default: break
            }
            block.rawExtras = extras(pr, known: ["tcW", "gridSpan", "vMerge"]) ?? []
            block.rowProperties = c.tr?.xmlString
            let start = out.length
            blocks(c.xml, cell: block)
            if out.length == start { paragraph(Templates.fragment("<w:p/>"), block) }
        }
    }
}

/// An image with its original file. NSTextAttachment re-encodes its file wrapper as PNG as soon as
/// `image` is set, which would inflate every JPEG on save.
final class ImageAttachment: NSTextAttachment {
    private(set) var original = Data()
    private(set) var name = ""

    static func make(_ data: Data, name: String, size: NSSize?) -> ImageAttachment {
        let a = ImageAttachment(data: nil, ofType: nil)
        a.original = data
        a.name = name
        let image = NSImage(data: data) ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!
        let final = size ?? image.size
        a.image = image
        a.bounds = NSRect(origin: .zero, size: final)
        return a
    }

    /// Shrinks the image proportionally so that it fits on the page.
    static func fit(_ a: NSTextAttachment, in max: NSSize) {
        let s = a.bounds.size
        let k = min(1, max.width / Swift.max(s.width, 1), max.height / Swift.max(s.height, 1))
        if k < 1 { a.bounds.size = NSSize(width: s.width * k, height: s.height * k) }
    }
}
