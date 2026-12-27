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
    /// The body shows tracked changes and keeps everything Scriptian can't edit as opaque marks.
    private let isBody: Bool
    private var paragraphStart = 0
    private var firstRun: XMLElement?
    /// Marks found between paragraphs, waiting for the next one.
    private var pending: [OpaqueMark] = []
    private struct OpenField { var raw = "", instruction = "", group = OpaqueMark.newGroup(), nested = 0, inResult = false, start = 0 }
    private var openFields: [OpenField] = []
    private var openBookmarks: [String: Int] = [:]
    private var revision = Revision()
    private var openComments: [Int: Int] = [:]
    private var anchored = Set<Int>()
    /// Complex fields being read, innermost last. `hidden` skips a result that a tag replaces.
    private var fields: [(instruction: String, inResult: Bool, hidden: Bool)] = []

    init(package: OOXMLPackage, part: String, rels: [Relationship], styles: StyleSheet, numbering: Numbering, pageFields: Bool = false, annotations: Annotations = Annotations(), isBody: Bool = false) {
        self.isBody = isBody
        self.annotations = annotations
        self.pageFields = pageFields
        self.package = package; self.part = part; self.styles = styles; self.numbering = numbering
        self.rels = Dictionary(rels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func read(_ body: XMLElement) -> (NSAttributedString, Attributes) {
        blocks(body, cell: nil)
        flushPending()
        if !openFields.isEmpty { losses.insert("unfinished fields") }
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
                if cell != nil, isBody { block(e, cell) }
                else if cell != nil { losses.insert("nested tables"); e.descendants("tc").forEach { blocks($0, cell: cell) } }
                else { table(e) }
            case "sdt":
                guard let c = e.first("sdtContent") else { continue }
                let content = c.elements.filter { ["p", "tbl", "sdt"].contains($0.localName) }
                if isBody, content.first?.localName == "p", content.last?.localName == "p" {
                    let open = controlMark(e, .blockControl), start = out.length
                    pending.append(open)
                    blocks(c, cell: cell)
                    // Up to the last line break, which is where the closing mark goes.
                    open.original = (out.string as NSString).substring(with: NSRange(location: start, length: max(0, out.length - 1 - start))).replacingOccurrences(of: "\u{FFFC}", with: "")
                    insertBeforeBreak(OpaqueMark.make("</w:sdtContent></w:sdt>", .close(.blockControl), group: open.group))
                } else { contentControl(e); blocks(c, cell: cell) }
            case "customXml": losses.insert("custom XML"); blocks(e, cell: cell)
            case "bookmarkStart" where isBody, "bookmarkEnd" where isBody: bookmark(e).map { pending.append($0) }
            case "altChunk" where isBody, "oMathPara" where isBody, "oMath" where isBody: block(e, cell)
            case "ins", "moveTo", "del", "moveFrom": tracked(e) { blocks(e, cell: cell) }
            case "sectPr", "tcPr", "tblPr", "trPr": break
            default: ignore(e)
            }
        }
    }

    // MARK: Opaque marks

    /// XML of an element, with the namespaces declared between it and the root.
    private func raw(_ e: XMLElement) -> String {
        var missing: [String: XMLNode] = [:]
        let own = Set((e.namespaces ?? []).map { $0.name ?? "" })
        var up = e.parent as? XMLElement
        while let p = up, p.parent is XMLElement {
            for n in p.namespaces ?? [] where missing[n.name ?? ""] == nil && !own.contains(n.name ?? "") { missing[n.name ?? ""] = n }
            up = p.parent as? XMLElement
        }
        guard !missing.isEmpty, let c = e.copy() as? XMLElement else { return e.xmlString }
        missing.values.forEach { c.addNamespace($0.copy() as! XMLNode) }
        return c.xmlString
    }

    private func controlMark(_ e: XMLElement, _ family: OpaqueMark.Family) -> OpaqueMark {
        let start = "<w:sdt>" + [e.first("sdtPr"), e.first("sdtEndPr")].compactMap { $0.map(raw) }.joined() + "<w:sdtContent>"
        return OpaqueMark.make(start, .open(family), group: OpaqueMark.newGroup())
    }

    private func bookmark(_ e: XMLElement) -> OpaqueMark? {
        let id = e.attr("id") ?? ""
        if e.localName == "bookmarkEnd" { return openBookmarks.removeValue(forKey: id).map { OpaqueMark.make(raw(e), .close(.bookmark), group: $0) } }
        // Word's own note of where the insertion point was.
        guard let name = e.attr("name"), name != "_GoBack" else { return nil }
        let group = OpaqueMark.newGroup()
        openBookmarks[id] = group
        return OpaqueMark.make(raw(e), .open(.bookmark), group: group, name: name)
    }

    /// Places an invisible mark that looks like its surroundings, so that text typed next to it does too.
    private func place(_ m: OpaqueMark, _ para: Attributes, _ id: String, link: Any? = nil) {
        var a = out.length > paragraphStart ? out.attributes(at: out.length - 1, effectiveRange: nil) : runAttributes(firstRun?.first("rPr"), para, id)
        for k in [NSAttributedString.Key.scField, .scImageAlt, .scTab, .scSymbol] { a[k] = nil }
        a[.link] = link
        a[.scRevision] = revision.isEmpty ? nil : revision
        a[.attachment] = m
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: a))
    }

    private func insertBeforeBreak(_ m: OpaqueMark) {
        guard out.length > 0 else { return }
        var a = out.attributes(at: out.length - 1, effectiveRange: nil)
        a[.scSection] = nil
        a[.attachment] = m
        out.insert(NSAttributedString(string: "\u{FFFC}", attributes: a), at: out.length - 1)
    }

    /// Marks after the last paragraph go at its end.
    private func flushPending() {
        guard out.length > 0, out.attributes(at: out.length - 1, effectiveRange: nil).cell == nil else { return }
        pending.forEach(insertBeforeBreak)
        pending = []
    }

    /// Something that stands between paragraphs gets one of its own.
    private func block(_ e: XMLElement, _ cell: DocxCell?) {
        var a: Attributes = [.scParagraphStyle: styles.defaultParagraphID]
        if let cell { a.setBlocks([cell]) }
        styles.paragraph(styles.defaultParagraphID, list: nil, numbering: numbering).apply(to: &a)
        a = runAttributes(nil, a, styles.defaultParagraphID)
        var b = a
        b[.attachment] = OpaqueMark.make(raw(e), .block, look: OpaqueMark.look(of: e, theme: styles.theme))
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
        out.append(NSAttributedString(string: "\n", attributes: a))
    }

    /// Keeps an element of a line as it came. Returns false if there is no need to.
    private func keep(_ e: XMLElement, _ a: Attributes, inRun: Bool) -> Bool {
        let n = e.localName ?? ""
        let known = ["proofErr", "lastRenderedPageBreak", "permStart", "permEnd", "rPr", "pPr", "footnoteRef", "endnoteRef", "annotationRef",
                     "commentRangeStart", "commentRangeEnd", "commentReference", "footnoteReference", "endnoteReference"]
        let isDrawing = ["drawing", "pict", "object", "AlternateContent"].contains(n) || n.hasPrefix("oMath")
        guard isBody || pageFields && isDrawing, !known.contains(n), !n.hasPrefix("move"), !n.hasPrefix("customXml") else { return false }
        var look = isDrawing || !e.descendants("t").isEmpty ? OpaqueMark.look(of: e, theme: styles.theme) : nil
        // A placeholder for a watermark or a logo would push the header's own text aside.
        if !isBody, look?.line == nil, look?.isEquation != true { look = nil }
        let visible = look != nil
        var b = a
        b[.attachment] = OpaqueMark.make(raw(e), visible ? .object : .point, inRun: inRun, look: look)
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
        return true
    }

    /// Follows complex fields. Returns true if the element belongs to one rather than to the text.
    private func field(_ e: XMLElement, in r: XMLElement, _ para: Attributes, _ id: String, link: Any?) -> Bool {
        let type = e.localName == "fldChar" ? e.attr("fldCharType") : nil
        // While an instruction is being read everything is part of it, other fields included.
        let reading = openFields.last.map { !$0.inResult } ?? false
        guard reading || type != nil || ["instrText", "delInstrText"].contains(e.localName) else { return false }
        guard reading || type == "begin" || !openFields.isEmpty else { return true }
        let xml = "<w:r>" + (r.first("rPr").map(raw) ?? "") + raw(e).replacingOccurrences(of: "w:delInstrText", with: "w:instrText") + "</w:r>"
        if !reading, type == "begin" { openFields.append(OpenField(raw: xml)); return true }
        var f = openFields.removeLast()
        if reading {
            f.raw += xml
            switch type {
            case "begin": f.nested += 1
            case "separate" where f.nested == 0:
                f.inResult = true
                f.start = out.length
                place(OpaqueMark.make(f.raw, .open(.field), group: f.group, name: f.instruction), para, id, link: link)
            case "end":
                if f.nested > 0 { f.nested -= 1 } else { place(OpaqueMark.make(f.raw, .point, name: f.instruction), para, id, link: link); return true }
            case nil where f.nested == 0: f.instruction += e.text
            default: break
            }
        } else if type == "end" {
            if out.length == f.start + 1 {
                // A field with an empty result: nothing to wrap.
                out.deleteCharacters(in: NSRange(location: f.start, length: 1))
                place(OpaqueMark.make(f.raw + xml, .point, name: f.instruction), para, id, link: link)
            } else { place(OpaqueMark.make(xml, .close(.field), group: f.group), para, id, link: link) }
            return true
        }
        openFields.append(f)
        return true
    }

    static func fieldRuns(_ instruction: String) -> (open: String, close: String) {
        let run = { (type: String) in "<w:r><w:fldChar w:fldCharType=\"\(type)\"/></w:r>" }
        return (run("begin") + "<w:r><w:instrText xml:space=\"preserve\">\(instruction.xmlEscaped)</w:instrText></w:r>" + run("separate"), run("end"))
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
        case let n where n.hasPrefix("move") && isBody: break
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
        guard isBody else {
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
            case "ins", "del", "moveFrom", "moveTo": if !isBody { losses.insert("tracked changes") }
            default:
                if e.prefix == "w" { kept.append(e.xmlString) }
                else if isBody { kept.append(raw(e)) }
                else if e.localName != "ligatures" { losses.insert("text effects") }
            }
        }
        return kept.isEmpty ? nil : kept
    }

    private func paragraph(_ p: XMLElement, _ cell: DocxCell?) {
        let pPr = p.first("pPr")
        let id = pPr?.first("pStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
        if pPr?.first("sectPr") != nil, !isBody || cell != nil { losses.insert("multiple sections") }

        let direct = ParaProps(xml: pPr)
        let own = styles.paragraph(id, list: nil, numbering: numbering)
        let num = direct.numID ?? own.numID ?? 0, level = direct.level ?? own.level ?? 0
        var a: Attributes = [.scParagraphStyle: id]
        if let cell { a.setBlocks([cell]) }
        styles.paragraph(id, list: (num, level), numbering: numbering).merging(direct).apply(to: &a)
        a[.scParagraphExtras] = extras(pPr, known: ParaProps.known)
        let source = (pPr?.elements ?? []).filter { ["jc", "tabs", "ind", "spacing", "pBdr", "shd"].contains($0.localName) }.map(\.xmlString)
        a[.scParagraphSource] = source.isEmpty ? nil : Source(props: ParaProps(a), raw: source)

        if let b = pPr?.first("pageBreakBefore"), onOff(b) == true, out.length > 0 {
            out.append(NSAttributedString(string: "\u{0C}", attributes: runAttributes(nil, a, id)))
        }
        paragraphStart = out.length
        firstRun = p.descendants("r").first { $0.first("t") != nil }
        pending.forEach { place($0, a, id) }
        pending = []
        inline(p, a, id, link: nil)
        // The paragraph mark carries its own formatting, and can be inserted or deleted by itself.
        var mark = runAttributes(pPr?.first("rPr"), a, id)
        if isBody {
            let r = (pPr?.first("rPr")?.elements ?? []).filter { ["ins", "del", "moveFrom", "moveTo"].contains($0.localName) }.reduce(revision, Self.merge)
            mark[.scRevision] = r.isEmpty ? nil : r
            if cell == nil { mark[.scSection] = pPr?.first("sectPr").map(raw) }
        }
        out.append(NSAttributedString(string: "\n", attributes: mark))
    }

    private func runAttributes(_ rPr: XMLElement?, _ para: Attributes, _ id: String) -> Attributes {
        var a = para
        let c = rPr?.first("rStyle")?.attr("val").flatMap { styles.styles[$0] == nil ? nil : $0 }
        styles.run(id, character: c).merging(RunProps(xml: rPr, theme: styles.theme)).apply(to: &a)
        a[.scCharacterStyle] = c
        a[.scRunExtras] = extras(rPr, known: RunProps.known)
        let source = (rPr?.elements ?? []).filter { $0.prefix == "w" && $0.localName != "rStyle" && RunProps.known.contains($0.localName ?? "") }.map(\.xmlString)
        a[.scRunSource] = source.isEmpty ? nil : Source(props: RunProps(a), raw: source)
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
                    target = (target ?? "") + "#" + anchor
                }
                inline(e, para, id, link: target)
            case "ins", "moveTo", "del", "moveFrom": tracked(e) { inline(e, para, id, link: link) }
            case "smartTag", "customXml", "dir", "bdo": inline(e, para, id, link: link)
            case "smartTagPr", "customXmlPr": break
            case "fldSimple" where pageFields && PageField.isSupported(e.attr("instr") ?? ""):
                let a = runAttributes(e.first("r")?.first("rPr"), para, id)
                out.append(PageField.make(e.attr("instr")!.trimmingCharacters(in: .whitespaces), a))
            case "fldSimple" where isBody:
                if openFields.last?.inResult == false { openFields[openFields.count - 1].raw += raw(e); continue }
                let instruction = e.attr("instr") ?? "", xml = Self.fieldRuns(instruction), group = OpaqueMark.newGroup(), start = out.length
                place(OpaqueMark.make(xml.open, .open(.field), group: group, name: instruction), para, id, link: link)
                inline(e, para, id, link: link)
                if out.length == start + 1 {
                    out.deleteCharacters(in: NSRange(location: start, length: 1))
                    place(OpaqueMark.make(xml.open + xml.close, .point, name: instruction), para, id, link: link)
                } else { place(OpaqueMark.make(xml.close, .close(.field), group: group), para, id, link: link) }
            case "bookmarkStart" where isBody, "bookmarkEnd" where isBody: bookmark(e).map { place($0, para, id, link: link) }
            case "sdt" where isBody:
                guard let c = e.first("sdtContent") else { continue }
                let open = controlMark(e, .control), start = out.length + 1
                place(open, para, id, link: link)
                inline(c, para, id, link: link)
                open.original = (out.string as NSString).substring(from: start).replacingOccurrences(of: "\u{FFFC}", with: "")
                place(OpaqueMark.make("</w:sdtContent></w:sdt>", .close(.control), group: open.group), para, id, link: link)
            case "fldSimple": losses.insert("fields (tables of contents, dates, references)"); inline(e, para, id, link: link)
            case "sdt":
                contentControl(e)
                if let c = e.first("sdtContent") { inline(c, para, id, link: link) }
            default:
                var a = runAttributes(e.descendants("rPr").first { $0.prefix == "w" } ?? firstRun?.first("rPr"), para, id)
                a[.link] = link
                if !keep(e, a, inRun: false) { ignore(e) }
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
        // Bookmark names stay as text: a URL would escape them.
        if let link { a[.link] = link.hasPrefix("#") ? link : URL(string: link) ?? link }
        func add(_ s: String, _ a: Attributes) { out.append(NSAttributedString(string: s, attributes: a)) }

        for e in r.elements {
            if isBody, e.localName != "rPr", field(e, in: r, para, id, link: a[.link]) { continue }
            if pageFields {
                if e.localName == "fldChar" { fieldMark(e.attr("fldCharType"), a); continue }
                if e.localName == "instrText", !fields.isEmpty { fields[fields.count - 1].instruction += e.text; continue }
                if fields.contains(where: \.hidden) { continue }
            }
            switch e.localName {
            case "t", "delText":
                let s = e.text.components(separatedBy: .newlines).joined(separator: " ")
                guard let font = (a[.scFontName] as? String) ?? (a[.font] as? NSFont)?.familyName, SymbolRef.fonts.contains(font) else { add(s, a); continue }
                for u in s.unicodeScalars {
                    var b = a
                    let shown = SymbolRef.display(u, font: font)
                    if let shown { b[.scSymbol] = SymbolRef(shown: shown, xml: nil, text: String(u)) }
                    add(shown ?? String(u), b)
                }
            case "tab": add("\t", a)
            case "ptab":
                var b = a
                b[.scTab] = e.xmlString
                add("\t", b)
            case "cr": add("\u{2028}", a)
            case "br":
                switch e.attr("type") {
                case "page": add("\u{0C}", a)
                case "column" where isBody: _ = keep(e, a, inRun: true)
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
                if let shown = SymbolRef.display(c, font: p.fontName ?? "") {
                    b[.scSymbol] = SymbolRef(shown: shown, xml: e.xmlString)
                    add(shown, b)
                } else { add(String(Character(c)), b) }
            case "drawing": image(e, a, whole: e)
            case "endnoteReference" where annotations.endnotes[e.attr("id").flatMap(Int.init) ?? -1] != nil:
                if ["1", "true", "on"].contains(e.attr("customMarkFollows") ?? "") { losses.insert("custom endnote marks") }
                var b = a
                b[.attachment] = FootnoteMark.make(id: Int(e.attr("id")!)!, isEndnote: true)
                add("\u{FFFC}", b)
            case "footnoteReference" where annotations.footnotes[e.attr("id").flatMap(Int.init) ?? -1] != nil:
                if ["1", "true", "on"].contains(e.attr("customMarkFollows") ?? "") { losses.insert("custom footnote marks") }
                var b = a
                b[.attachment] = FootnoteMark.make(id: Int(e.attr("id")!)!)
                add("\u{FFFC}", b)
            case "AlternateContent":
                if let d = e.first("Choice")?.first("drawing"), !d.descendants("pic").isEmpty { image(d, a, whole: e) }
                else if !keep(e, a, inRun: true) { ignore(e) }
            default: if !keep(e, a, inRun: true) { ignore(e) }
            }
        }
    }

    /// `whole` is the element to keep: the drawing or the alternatives it is part of.
    private func image(_ drawing: XMLElement, _ a: Attributes, whole: XMLElement) {
        let simple = drawing.descendants("pic").count == 1 && drawing.descendants("wsp").isEmpty
        guard !isBody && !pageFields || simple, let frame = drawing.elements.first, let blip = drawing.descendants("blip").first,
              let rel = blip.attr("embed").flatMap({ rels[$0] }), !rel.external,
              let data = package.zip[OOXMLPackage.resolve(rel.target, from: part)]
        else {
            if !keep(whole, a, inRun: true) { losses.insert("shapes, charts or objects") }
            return
        }
        let crop = drawing.descendants("srcRect").first
        if !isBody && !pageFields {
            if frame.localName == "anchor" { losses.insert("floating image positions") }
            if !simple { losses.insert("shapes, charts or objects") }
            if crop?.attributes?.isEmpty == false { losses.insert("image cropping") }
            if let rot = drawing.descendants("xfrm").first?.attr("rot"), rot != "0" { losses.insert("image rotation") }
        }

        let extent = frame.first("extent")
        let emu = { (s: String?) in s.flatMap(Double.init).map { CGFloat($0) / 12_700 } }
        let size = emu(extent?.attr("cx")).flatMap { w in emu(extent?.attr("cy")).map { NSSize(width: w, height: $0) } }
        var b = a
        let image = ImageAttachment.make(data, name: (rel.target as NSString).lastPathComponent, size: size)
        if isBody || pageFields {
            image.raw = raw(whole)
            let side = { (k: String) in CGFloat(crop?.attr(k).flatMap(Double.init) ?? 0) / 100_000 }
            image.showCropped(left: side("l"), top: side("t"), right: side("r"), bottom: side("b"))
        }
        b[.attachment] = image
        b[.scImageAlt] = frame.first("docPr")?.attr("descr")
        out.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
    }

    // MARK: Tables

    private func table(_ t: XMLElement) {
        let tblPr = t.first("tblPr")
        let rows = t.elements.flatMap { e -> [XMLElement] in
            if e.localName == "tr" { return [e] }
            if ["sdt", "ins", "customXml"].contains(e.localName) { losses.insert("content controls"); return e.descendants("tr") }
            return []
        }
        func int(_ e: XMLElement?) -> Int? { e?.attr("val").flatMap(Int.init) }

        struct Cell { var xml: XMLElement; var row, column, span: Int; var rowSpan = 1; var tr: XMLElement?; var marks: [XMLElement] = []; var control: XMLElement? }
        let isMark = { (e: XMLElement) in ["bookmarkStart", "bookmarkEnd"].contains(e.localName) }
        // Bookmarks between rows and cells move into the next cell.
        var marks: [XMLElement] = []
        let marked = Set(t.elements.filter(isMark))
        var cells: [Cell] = [], open: [Int: Int] = [:], columns = 0
        for (r, tr) in rows.enumerated() {
            if isBody, !marked.isEmpty {
                let from = r == 0 ? -1 : rows[r - 1].index
                marks += marked.filter { $0.index > from && $0.index < tr.index && tr.parent === t }.sorted { $0.index < $1.index }
            }
            var c = int(tr.first("trPr")?.first("gridBefore")) ?? 0
            for tc in tr.elements where tc.localName == "tc" || tc.localName == "sdt" || isMark(tc) {
                if isMark(tc) { marks.append(tc); continue }
                let inside = tc.localName == "tc" ? [tc] : tc.descendants("tc").filter { cell in
                    // Cells of tables further in are not this row's.
                    var up = cell.parent
                    while let p = up, p !== tc { if p.localName == "tc" { return false }; up = p.parent }
                    return true
                }
                if tc.localName == "sdt", inside.count != 1 || inside.first?.parent?.parent !== tc { losses.insert("content controls") }
                let control = tc.localName == "sdt" && inside.count == 1 && inside[0].parent?.parent === tc ? tc : nil
                for tc in inside {
                let pr = tc.first("tcPr"), span = max(1, int(pr?.first("gridSpan")) ?? 1)
                let merge = pr?.first("vMerge").map { $0.attr("val") ?? "continue" }
                if merge == "continue", let i = open[c] { cells[i].rowSpan += 1 } else {
                    cells.append(Cell(xml: tc, row: r, column: c, span: span, tr: tr.first("trPr"), marks: marks, control: control))
                    marks = []
                    open[c] = merge == "restart" ? cells.count - 1 : nil
                }
                c += span
                }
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
            if isBody { pending += c.marks.compactMap(bookmark) }
            blocks(c.xml, cell: block)
            // Marks after the last paragraph of a cell stay in the cell.
            if out.length > start { pending.forEach(insertBeforeBreak); pending = [] }
            if isBody, let control = c.control {
                block.control = (controlMark(control, .control).raw, out.attributedSubstring(from: NSRange(location: start, length: out.length - start)).string.replacingOccurrences(of: "\u{FFFC}", with: ""))
            } else if c.control != nil { losses.insert("content controls") }
            if out.length == start { paragraph(Templates.fragment("<w:p/>"), block) }
        }
    }
}

/// An image with its original file. NSTextAttachment re-encodes its file wrapper as PNG as soon as
/// `image` is set, which would inflate every JPEG on save.
final class ImageAttachment: NSTextAttachment {
    private(set) var original = Data()
    private(set) var name = ""
    /// Original XML, with position, cropping, effects… It is written back as long as it is there.
    var raw: String?

    /// Shows only part of the image. Sides are fractions to leave out.
    func showCropped(left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat) {
        guard let whole = image, left + top + right + bottom != 0, left + right < 1, top + bottom < 1 else { return }
        let s = whole.size, size = bounds.size
        let part = NSRect(x: left * s.width, y: bottom * s.height, width: (1 - left - right) * s.width, height: (1 - top - bottom) * s.height)
        image = NSImage(size: part.size, flipped: false) { r in whole.draw(in: r, from: part, operation: .sourceOver, fraction: 1); return true }
        bounds.size = size
    }

    /// Copy with another size. The original XML follows, so position and effects stay.
    func resized(to size: NSSize) -> ImageAttachment {
        let n = ImageAttachment.make(original, name: name, size: size)
        n.image = image
        n.bounds = NSRect(origin: .zero, size: size)
        let cx = Int(size.width * 12_700), cy = Int(size.height * 12_700)
        n.raw = raw.map { xml in
            var xml = xml
            for tag in ["wp:extent", "a:ext"] {
                // Only the first: the others belong to extensions.
                guard let r = xml.range(of: "<\(tag)\\s[^>]*\\bcx=\"[^>]*>", options: .regularExpression) else { continue }
                let new = xml[r].replacingOccurrences(of: "\\bcx=\"-?\\d+\"", with: "cx=\"\(cx)\"", options: .regularExpression)
                    .replacingOccurrences(of: "\\bcy=\"-?\\d+\"", with: "cy=\"\(cy)\"", options: .regularExpression)
                xml.replaceSubrange(r, with: new)
            }
            return xml
        }
        return n
    }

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
