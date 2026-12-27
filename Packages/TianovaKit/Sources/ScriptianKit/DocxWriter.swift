import AppKit
import TianovaOOXML

/// Converts attributed text into the contents of w:body.
final class Writer {
    struct Media { var id, target, type: String; var data: Data }

    private let doc: DocxDocument, content: NSAttributedString, trailing: Attributes
    private(set) var media: [Media] = []
    private(set) var links: [String: String] = [:]
    private var imageCount = 0
    /// Keeps image names unique across the parts of the package.
    private let prefix: String
    /// Prefix for relationship ids.
    private let ids: String
    /// Runs to place at the start of the first paragraph.
    private var lead: String
    private(set) var footnotes = Set<Int>(), comments = Set<Int>()
    /// Starts high to stay clear of ids inside XML that is kept as it came.
    private var revisionID = 900_000
    private var commentStarts: [Int: [Int]] = [:], commentEnds: [Int: [Int]] = [:]

    init(document: DocxDocument, content: NSAttributedString, trailing: Attributes, prefix: String = "tianova", ids: String = "rIdTianova", lead: String = "") {
        self.ids = ids
        self.lead = lead
        self.prefix = prefix
        doc = document; self.content = content; self.trailing = trailing
    }

    private struct Paragraph { var text: NSRange; var attrs: Attributes; var mark: Attributes }

    func body() -> String {
        for (id, r) in content.commentRanges() where doc.annotations.comments[id] != nil {
            comments.insert(id)
            commentStarts[r.location, default: []].append(id)
            commentEnds[NSMaxRange(r), default: []].append(id)
        }
        var paragraphs: [Paragraph] = []
        let ns = content.string as NSString
        var p = 0
        while p < ns.length {
            var start = 0, end = 0, textEnd = 0
            ns.getParagraphStart(&start, end: &end, contentsEnd: &textEnd, for: NSRange(location: p, length: 0))
            paragraphs.append(Paragraph(text: NSRange(location: start, length: textEnd - start),
                                        attrs: content.attributes(at: start, effectiveRange: nil),
                                        mark: content.attributes(at: end - 1, effectiveRange: nil)))
            p = end
        }
        if content.isLastParagraphEmpty {
            var t = trailing
            t.setBlocks([])
            paragraphs.append(Paragraph(text: NSRange(location: ns.length, length: 0), attrs: t, mark: t))
        }

        var out = "", i = 0
        while i < paragraphs.count {
            guard let table = paragraphs[i].attrs.cell?.table else { out += paragraph(paragraphs[i]); i += 1; continue }
            var j = i
            while j < paragraphs.count, paragraphs[j].attrs.cell?.table === table { j += 1 }
            out += self.table(table, Array(paragraphs[i..<j]))
            // Word requires a paragraph between two tables and at the end of the document.
            if j == paragraphs.count || paragraphs[j].attrs.cell != nil { out += "<w:p/>" }
            i = j
        }
        return out
    }

    // MARK: Paragraphs

    private func paragraph(_ p: Paragraph) -> String {
        let id = doc.styleID(p.attrs)
        let props = ParaProps(p.attrs)
        let basis = doc.styles.paragraph(id, list: (props.numID!, props.level!), numbering: doc.numbering)
        var x = props.xml(from: basis) + (p.attrs[.scParagraphExtras] as? [String] ?? [])
        if id != doc.styles.defaultParagraphID { x.append("<w:pStyle w:val=\"\(id.xmlEscaped)\"/>") }
        let rev = p.mark[.scRevision] as? Revision
        // A paragraph without a line break of its own has no mark to track.
        let changes = NSMaxRange(p.text) < content.length
            ? [rev?.inserted.map { $0.xml("ins", id: nextRevision(), closed: true) }, rev?.deleted.map { $0.xml("del", id: nextRevision(), closed: true) }].compactMap { $0 } : []
        let mark = runProperties(p.mark, id, changes)
        if !mark.isEmpty { x.append(mark) }
        let first = lead
        lead = ""
        var body = runs(p.text, id)
        // Comments that start or end on the paragraph mark itself.
        let end = NSMaxRange(p.text)
        if end < content.length { body += (p.text.length == 0 ? "" : startComments(end)) + endComments(end + 1) }
        return "<w:p>" + SchemaOrder.wrap("pPr", x, SchemaOrder.paragraph) + first + body + "</w:p>"
    }

    private func nextRevision() -> Int { revisionID += 1; return revisionID }

    private func runProperties(_ a: Attributes, _ id: String, _ changes: [String] = []) -> String {
        let c = (a[.scCharacterStyle] as? String).flatMap { doc.styles.styles[$0] == nil ? nil : $0 }
        var x = RunProps(a).diff(from: doc.styles.run(id, character: c)).xml + (a[.scRunExtras] as? [String] ?? []) + changes
        if let c { x.append("<w:rStyle w:val=\"\(c.xmlEscaped)\"/>") }
        return SchemaOrder.wrap("rPr", x, SchemaOrder.run)
    }

    private func startComments(_ at: Int) -> String {
        (commentStarts.removeValue(forKey: at) ?? []).map { "<w:commentRangeStart w:id=\"\($0)\"/>" }.joined()
    }
    private func endComments(_ at: Int) -> String {
        (commentEnds.removeValue(forKey: at) ?? []).map { "<w:commentRangeEnd w:id=\"\($0)\"/><w:r><w:commentReference w:id=\"\($0)\"/></w:r>" }.joined()
    }

    private func runs(_ range: NSRange, _ id: String) -> String {
        var out = startComments(range.location), open: String?
        content.enumerateAttributes(in: range) { a, r, _ in
            let url = (a[.link] as? URL)?.absoluteString ?? a[.link] as? String
            if url != open {
                if open != nil { out += "</w:hyperlink>" }
                if let url {
                    let rid = links[url] ?? "\(ids)L\(links.count + 1)"
                    links[url] = rid
                    out += "<w:hyperlink r:id=\"\(rid)\">"
                }
                open = url
            }
            out += startComments(r.location)
            defer { out += endComments(NSMaxRange(r)) }
            if let field = a[.scField] as? String {
                // The stored result is a placeholder: Word recalculates page fields when it lays out.
                out += "<w:fldSimple w:instr=\" \(field.xmlEscaped) \"><w:r>" + runProperties(a, id) + "<w:t>1</w:t></w:r></w:fldSimple>"
                return
            }
            let run = "<w:r>" + runProperties(a, id) + inner(content.attributedSubstring(from: r).string, a) + "</w:r>"
            let rev = a[.scRevision] as? Revision
            let removed = rev?.deleted.map { $0.xml("del", id: nextRevision(), closed: false) + run + "</w:del>" } ?? run
            out += rev?.inserted.map { $0.xml("ins", id: nextRevision(), closed: false) + removed + "</w:ins>" } ?? removed
        }
        return out + (open == nil ? "" : "</w:hyperlink>")
    }

    private func inner(_ s: String, _ a: Attributes) -> String {
        var out = "", text = ""
        let tag = (a[.scRevision] as? Revision)?.deleted == nil ? "t" : "delText"
        func flush() {
            if !text.isEmpty { out += "<w:\(tag) xml:space=\"preserve\">\(text.xmlEscaped)</w:\(tag)>" }
            text = ""
        }
        for u in s.unicodeScalars {
            let special: String
            switch u {
            case "\t": special = "<w:tab/>"
            case "\u{2028}", "\u{0B}": special = "<w:br/>"
            case "\u{0C}": special = "<w:br w:type=\"page\"/>"
            case "\u{2011}": special = "<w:noBreakHyphen/>"
            case "\u{00AD}": special = "<w:softHyphen/>"
            case "\u{FFFC}": special = (a[.attachment] as? NSTextAttachment).map { drawing($0, a[.scImageAlt] as? String) } ?? ""
            default: text.unicodeScalars.append(u); continue
            }
            flush()
            out += special
        }
        flush()
        return out
    }

    // MARK: Images

    private static let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                                "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff", "emf": "image/x-emf",
                                "wmf": "image/x-wmf", "svg": "image/svg+xml"]

    private func drawing(_ t: NSTextAttachment, _ alt: String?) -> String {
        if let note = t as? FootnoteMark {
            guard doc.annotations.footnotes[note.id] != nil else { return "" }
            // Word does not allow two references to the same note.
            return footnotes.insert(note.id).inserted ? "<w:footnoteReference w:id=\"\(note.id)\"/>" : ""
        }
        let wrapper = t.fileWrapper, own = t as? ImageAttachment
        let name = own?.name ?? wrapper?.preferredFilename ?? wrapper?.filename ?? ""
        var ext = (name as NSString).pathExtension.lowercased()
        var data = own?.original ?? (wrapper?.isRegularFile == true ? wrapper?.regularFileContents : nil)
        if data == nil || Self.types[ext] == nil {
            // HEIC, WebP, images pasted without a file…: convert them to PNG.
            data = (data.flatMap(NSImage.init(data:)) ?? t.image)?.tiffRepresentation
                .flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
            ext = "png"
        }
        guard let data else { return name.isEmpty ? "" : "<w:t>[\(name.xmlEscaped)]</w:t>" }

        let id: String
        if let same = media.first(where: { $0.data == data }) { id = same.id } else {
            id = "\(ids)M\(media.count + 1)"
            media.append(Media(id: id, target: "media/\(prefix)\(media.count + 1).\(ext)", type: Self.types[ext]!, data: data))
        }
        var size = t.bounds.size
        if size.width <= 0 { size = NSImage(data: data)?.size ?? NSSize(width: 100, height: 100) }
        let cx = Int(size.width * 12_700), cy = Int(size.height * 12_700)
        imageCount += 1
        let descr = alt.map { " descr=\"\($0.xmlEscaped)\"" } ?? ""
        return "<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/>"
            + "<wp:docPr id=\"\(imageCount)\" name=\"Image \(imageCount)\"\(descr)/>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic>"
            + "<pic:nvPicPr><pic:cNvPr id=\"\(imageCount)\" name=\"Image \(imageCount)\"/><pic:cNvPicPr/></pic:nvPicPr>"
            + "<pic:blipFill><a:blip r:embed=\"\(id)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
            + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm>"
            + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing>"
    }

    // MARK: Tables

    private func table(_ table: NSTextTable, _ paragraphs: [Paragraph]) -> String {
        var cells: [(block: NSTextTableBlock, xml: String)] = []
        for p in paragraphs {
            let b = p.attrs.cell!
            if let i = cells.firstIndex(where: { $0.block.startingRow == b.startingRow && $0.block.startingColumn == b.startingColumn }) {
                cells[i].xml += paragraph(p)
            } else { cells.append((b, paragraph(p))) }
        }
        let columns = max(table.numberOfColumns, cells.map { $0.block.startingColumn + $0.block.columnSpan }.max()!)
        let rows = cells.map { $0.block.startingRow + $0.block.rowSpan }.max()!
        var widths = (table as? DocxTable)?.columnWidths ?? []
        while widths.count < columns { widths.append(doc.page.content.width / CGFloat(columns)) }

        var x = "<w:tbl>" + ((table as? DocxTable)?.rawProperties ?? DocxTable.defaultProperties)
        x += "<w:tblGrid>" + widths.map { "<w:gridCol w:w=\"\(twips($0))\"/>" }.joined() + "</w:tblGrid>"
        for r in 0..<rows {
            let covering = cells.filter { $0.block.startingRow <= r && r < $0.block.startingRow + $0.block.rowSpan }
            if covering.isEmpty { continue }
            let rowPr = covering.first { $0.block.startingRow == r }.flatMap { ($0.block as? DocxCell)?.rowProperties } ?? ""
            x += "<w:tr>" + rowPr
            var c = 0
            while c < columns {
                if let cell = covering.first(where: { $0.block.startingColumn == c }) {
                    let b = cell.block, starts = b.startingRow == r
                    let w = widths[c..<min(columns, c + b.columnSpan)].reduce(0, +)
                    var pr = ["<w:tcW w:w=\"\(twips(w))\" w:type=\"dxa\"/>"]
                    if b.columnSpan > 1 { pr.append("<w:gridSpan w:val=\"\(b.columnSpan)\"/>") }
                    if b.rowSpan > 1 { pr.append(starts ? "<w:vMerge w:val=\"restart\"/>" : "<w:vMerge/>") }
                    if let d = b as? DocxCell { pr += d.rawExtras } else if let h = b.backgroundColor?.hex {
                        pr.append("<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(h)\"/>")
                    }
                    x += "<w:tc>" + SchemaOrder.wrap("tcPr", pr, SchemaOrder.cell) + (starts ? cell.xml : "<w:p/>") + "</w:tc>"
                    c += b.columnSpan
                } else {
                    let leading = !covering.contains { $0.block.startingColumn < c } && rowPr.contains("gridBefore")
                    let ending = !covering.contains { $0.block.startingColumn > c } && rowPr.contains("gridAfter")
                    if !leading && !ending { x += "<w:tc><w:tcPr><w:tcW w:w=\"\(twips(widths[c]))\" w:type=\"dxa\"/></w:tcPr><w:p/></w:tc>" }
                    c += 1
                }
            }
            x += "</w:tr>"
        }
        return x + "</w:tbl>"
    }
}
