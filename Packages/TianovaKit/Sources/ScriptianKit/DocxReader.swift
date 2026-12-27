import AppKit
import TianovaOOXML

/// Convierte w:body en texto con atributos. Los párrafos se separan con «\n».
final class Reader {
    private let package: OOXMLPackage, part: String, rels: [String: Relationship]
    private let styles: StyleSheet, numbering: Numbering
    private let out = NSMutableAttributedString()
    private(set) var losses: Set<String> = []

    init(package: OOXMLPackage, part: String, rels: [Relationship], styles: StyleSheet, numbering: Numbering) {
        self.package = package; self.part = part; self.styles = styles; self.numbering = numbering
        self.rels = Dictionary(rels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func read(_ body: XMLElement) -> (NSAttributedString, Attributes) {
        blocks(body, cell: nil)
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

    // MARK: Bloques

    private func blocks(_ parent: XMLElement, cell: DocxCell?) {
        for e in parent.elements {
            switch e.localName {
            case "p": paragraph(e, cell)
            case "tbl":
                if cell != nil { losses.insert("tablas anidadas"); e.descendants("tc").forEach { blocks($0, cell: cell) } }
                else { table(e) }
            case "sdt":
                losses.insert("controles de contenido")
                if let c = e.first("sdtContent") { blocks(c, cell: cell) }
            case "customXml", "ins", "moveTo":
                losses.insert(e.localName == "customXml" ? "XML personalizado" : "control de cambios"); blocks(e, cell: cell)
            case "del", "moveFrom": losses.insert("control de cambios")
            case "sectPr", "tcPr", "tblPr", "trPr": break
            default: ignore(e)
            }
        }
    }

    /// Marcas sin efecto visible que se pueden descartar; todo lo demás se declara como pérdida.
    private func ignore(_ e: XMLElement) {
        switch e.localName ?? "" {
        case "proofErr", "lastRenderedPageBreak", "permStart", "permEnd", "rPr", "pPr", "bookmarkEnd": break
        case "bookmarkStart":
            if e.attr("name")?.hasPrefix("_") != true { losses.insert("marcadores") }
        case "commentRangeStart", "commentRangeEnd", "commentReference", "annotationRef": losses.insert("comentarios")
        case "footnoteReference", "endnoteReference": losses.insert("notas al pie o finales")
        case "fldChar", "instrText", "fldData": losses.insert("campos (índices, fechas, referencias)")
        case "oMath", "oMathPara": losses.insert("ecuaciones")
        case "pict", "object", "drawing", "AlternateContent": losses.insert("formas, gráficos u objetos")
        case let n where n.hasPrefix("move") || n == "delText" || n.hasPrefix("customXml"): losses.insert("control de cambios")
        default: losses.insert("elementos no reconocidos (\(e.localName ?? "?"))")
        }
    }

    private func extras(_ props: XMLElement?, known: Set<String>) -> [String]? {
        var kept: [String] = []
        for e in props?.elements ?? [] where !known.contains(e.localName ?? "") {
            switch e.localName ?? "" {
            case "ins", "del", "moveFrom", "moveTo", "rPrChange", "pPrChange", "tcPrChange", "cellIns", "cellDel", "cellMerge":
                losses.insert("control de cambios")
            default:
                if e.prefix == "w" { kept.append(e.xmlString) }
                else if e.localName != "ligatures" { losses.insert("efectos de texto") }
            }
        }
        return kept.isEmpty ? nil : kept
    }

    private func paragraph(_ p: XMLElement, _ cell: DocxCell?) {
        let pPr = p.first("pPr")
        let id = pPr?.first("pStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
        if pPr?.first("sectPr") != nil { losses.insert("varias secciones") }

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
        // La marca de párrafo lleva su propio formato.
        out.append(NSAttributedString(string: "\n", attributes: runAttributes(pPr?.first("rPr"), a, id)))
    }

    private func runAttributes(_ rPr: XMLElement?, _ para: Attributes, _ id: String) -> Attributes {
        var a = para
        let c = rPr?.first("rStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 }
        styles.run(id, character: c).merging(RunProps(xml: rPr, theme: styles.theme)).apply(to: &a)
        a[.scCharacterStyle] = c
        a[.scRunExtras] = extras(rPr, known: RunProps.known)
        return a
    }

    // MARK: Texto

    private func inline(_ parent: XMLElement, _ para: Attributes, _ id: String, link: String?) {
        for e in parent.elements {
            switch e.localName {
            case "r": run(e, para, id, link: link)
            case "hyperlink":
                var target = e.attr("id").flatMap { rels[$0] }?.target
                if let anchor = e.attr("anchor") {
                    if target == nil { losses.insert("vínculos internos") } else { target! += "#" + anchor }
                }
                inline(e, para, id, link: target)
            case "ins", "moveTo": losses.insert("control de cambios"); inline(e, para, id, link: link)
            case "del", "moveFrom": losses.insert("control de cambios")
            case "smartTag", "customXml", "dir", "bdo": inline(e, para, id, link: link)
            case "smartTagPr", "customXmlPr": break
            case "fldSimple": losses.insert("campos (índices, fechas, referencias)"); inline(e, para, id, link: link)
            case "sdt":
                losses.insert("controles de contenido")
                if let c = e.first("sdtContent") { inline(c, para, id, link: link) }
            default: ignore(e)
            }
        }
    }

    private func run(_ r: XMLElement, _ para: Attributes, _ id: String, link: String?) {
        var a = runAttributes(r.first("rPr"), para, id)
        if let link { a[.link] = URL(string: link) ?? link }
        func add(_ s: String, _ a: Attributes) { out.append(NSAttributedString(string: s, attributes: a)) }

        for e in r.elements {
            switch e.localName {
            case "t":
                add((e.stringValue ?? "").components(separatedBy: .newlines).joined(separator: " "), a)
            case "tab", "ptab": add("\t", a)
            case "cr": add("\u{2028}", a)
            case "br":
                switch e.attr("type") {
                case "page": add("\u{0C}", a)
                case "column": losses.insert("saltos de columna"); add("\u{2028}", a)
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
        else { losses.insert("formas, gráficos u objetos"); return }
        if frame.localName == "anchor" { losses.insert("posición de imágenes flotantes") }
        if drawing.descendants("pic").count > 1 { losses.insert("formas, gráficos u objetos") }
        if drawing.descendants("srcRect").first?.attributes?.isEmpty == false { losses.insert("recorte de imágenes") }
        if let rot = drawing.descendants("xfrm").first?.attr("rot"), rot != "0" { losses.insert("rotación de imágenes") }

        let extent = frame.first("extent")
        let emu = { (s: String?) in s.flatMap(Double.init).map { CGFloat($0) / 12_700 } }
        let size = emu(extent?.attr("cx")).flatMap { w in emu(extent?.attr("cy")).map { NSSize(width: w, height: $0) } }
        var b = a
        b[.attachment] = ImageAttachment.make(data, name: (rel.target as NSString).lastPathComponent, size: size)
        b[.scImageAlt] = frame.first("docPr")?.attr("descr")
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
    }

    // MARK: Tablas

    private func table(_ t: XMLElement) {
        let tblPr = t.first("tblPr")
        if tblPr?.first("tblpPr") != nil { losses.insert("posición de tablas flotantes") }
        let rows = t.elements.flatMap { e -> [XMLElement] in
            if e.localName == "tr" { return [e] }
            if ["sdt", "ins", "customXml"].contains(e.localName) { losses.insert("controles de contenido"); return e.descendants("tr") }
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
            // Sin rejilla fiable: se usan los anchos de las celdas.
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

enum ImageAttachment {
    static func make(_ data: Data, name: String, size: NSSize?) -> NSTextAttachment {
        let wrapper = FileWrapper(regularFileWithContents: data)
        wrapper.preferredFilename = name
        let a = NSTextAttachment(fileWrapper: wrapper)
        let image = NSImage(data: data) ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!
        let final = size ?? image.size
        a.image = image
        a.bounds = NSRect(origin: .zero, size: final)
        return a
    }

    /// Reduce la imagen, sin deformarla, para que quepa en la página.
    static func fit(_ a: NSTextAttachment, in max: NSSize) {
        let s = a.bounds.size
        let k = min(1, max.width / Swift.max(s.width, 1), max.height / Swift.max(s.height, 1))
        if k < 1 { a.bounds.size = NSSize(width: s.width * k, height: s.height * k) }
    }
}
