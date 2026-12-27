import AppKit
import TianovaOOXML

struct PageSetup: Equatable {
    var width: CGFloat = 595.3, height: CGFloat = 841.9
    var top: CGFloat = 72, bottom: CGFloat = 72, left: CGFloat = 72, right: CGFloat = 72
    /// Distance from the paper edge to the header and the footer.
    var header: CGFloat = 35.4, footer: CGFloat = 35.4

    var content: NSSize { NSSize(width: max(36, width - left - right), height: max(36, height - top - bottom)) }

    init() {}
    init(_ sect: XMLElement?) {
        if let s = sect?.first("pgSz") { width = twips(s.attr("w")) ?? width; height = twips(s.attr("h")) ?? height }
        if let m = sect?.first("pgMar") {
            // Word uses negative margins to set an exact distance.
            top = twips(m.attr("top")).map(abs) ?? top; bottom = twips(m.attr("bottom")).map(abs) ?? bottom
            left = twips(m.attr("left")) ?? left; right = twips(m.attr("right")) ?? right
            header = twips(m.attr("header")) ?? header; footer = twips(m.attr("footer")) ?? footer
        }
    }
}

/// A .docx document: editable content plus the original package it came from.
final class DocxDocument {
    private var package: OOXMLPackage
    private let part: String
    private let root: XMLElement
    let styles: StyleSheet
    let numbering: Numbering
    var page: PageSetup
    var headerFooters = HeaderFooters()
    var annotations = Annotations()
    /// How the section that ends the document begins.
    let lastSectionType: String
    private(set) var endnoteFormat = "lowerRoman"
    /// Whether new edits are recorded as tracked changes.
    var trackChanges = false
    private var originalTrackChanges = false
    private(set) var content = NSAttributedString()
    /// Attributes of the last paragraph when it is empty (there are no characters to carry them).
    private(set) var trailing: Attributes = [:]
    /// Elements of the original that would not survive a save.
    private(set) var losses: Set<String> = []

    static func blank() -> DocxDocument {
        do { return try DocxDocument(package: Templates.blankPackage()) } catch { fatalError("template: \(error)") }
    }

    convenience init(data: Data) throws { try self.init(package: OOXMLPackage(data: data)) }

    private init(package: OOXMLPackage) throws {
        guard let main = try package.relationships(of: "").first(where: { $0.kind == "officeDocument" })
        else { throw OOXMLError.corrupt("missing main document") }
        let part = OOXMLPackage.resolve(main.target, from: "")
        guard let root = try package.xml(part)?.rootElement(), root.localName == "document", let body = root.first("body")
        else { throw OOXMLError.unsupported("not a text document") }
        guard root.uri == Templates.w, root.prefix == "w" else { throw OOXMLError.unsupported("strict OOXML") }

        let rels = try package.relationships(of: part)
        func linked(_ kind: String) throws -> XMLDocument? {
            try rels.first { $0.kind == kind }.flatMap { try package.xml(OOXMLPackage.resolve($0.target, from: part)) }
        }
        let styles = StyleSheet(try linked("styles"), theme: Theme(try linked("theme")))
        let numbering = Numbering(try linked("numbering"))
        self.package = package; self.part = part; self.root = root
        self.styles = styles; self.numbering = numbering
        page = PageSetup(body.all("sectPr").last)
        lastSectionType = body.all("sectPr").last?.first("type")?.attr("val") ?? "nextPage"

        if let rel = rels.first(where: { $0.kind == "footnotes" }), let root = try linked("footnotes")?.rootElement() {
            let path = OOXMLPackage.resolve(rel.target, from: part), noteRels = try package.relationships(of: path)
            for e in root.all("footnote") where e.attr("type") == nil || e.attr("type") == "normal" {
                guard let id = e.attr("id").flatMap(Int.init) else { continue }
                let r = Reader(package: package, part: path, rels: noteRels, styles: styles, numbering: numbering)
                let (text, trailing) = r.read(e)
                annotations.footnotes[id] = Footnote(text: text.trimmingLeadingSpace, trailing: trailing, losses: r.losses, isOriginal: true)
            }
        }
        if let rel = rels.first(where: { $0.kind == "endnotes" }), let root = try linked("endnotes")?.rootElement() {
            let path = OOXMLPackage.resolve(rel.target, from: part), noteRels = try package.relationships(of: path)
            for e in root.all("endnote") where e.attr("type") == nil || e.attr("type") == "normal" {
                guard let id = e.attr("id").flatMap(Int.init) else { continue }
                let (text, trailing) = Reader(package: package, part: path, rels: noteRels, styles: styles, numbering: numbering).read(e)
                annotations.endnotes[id] = Footnote(text: text.trimmingLeadingSpace, trailing: trailing, isOriginal: true)
            }
            let settings = try linked("settings")?.rootElement()
            endnoteFormat = (body.all("sectPr").last?.first("endnotePr")?.first("numFmt") ?? settings?.first("endnotePr")?.first("numFmt"))?.attr("val") ?? endnoteFormat
        }
        for e in try linked("comments")?.rootElement()?.all("comment") ?? [] {
            if let id = e.attr("id").flatMap(Int.init) { annotations.comments[id] = CommentXML.read(e) }
        }

        let reader = Reader(package: package, part: part, rels: rels, styles: styles, numbering: numbering, annotations: annotations, isBody: true)
        (content, trailing) = reader.read(body)
        losses = reader.losses
        if !Set(annotations.comments.keys).isSubset(of: content.commentRanges().map(\.id)) { losses.insert("comments without text") }

        trackChanges = onOff(try linked("settings")?.rootElement()?.first("trackRevisions")) ?? false
        originalTrackChanges = trackChanges

        guard let sect = body.all("sectPr").last else { return }
        headerFooters.differentFirstPage = onOff(sect.first("titlePg")) ?? false
        headerFooters.differentEvenPages = onOff(try linked("settings")?.rootElement()?.first("evenAndOddHeaders")) ?? false
        headerFooters.firstNumber = sect.first("pgNumType")?.attr("start").flatMap(Int.init) ?? 1
        // A section without a header of its own takes the previous section's.
        let sections = body.all("p").compactMap { $0.first("pPr")?.first("sectPr") } + [sect]
        for e in sections.reversed().flatMap(\.elements) {
            guard let kind = HeaderFooterSlot.Kind(rawValue: String((e.localName ?? "").replacingOccurrences(of: "Reference", with: ""))),
                  let pages = HeaderFooterSlot.Pages(rawValue: e.attr("type") ?? "default"),
                  headerFooters.slots[HeaderFooterSlot(kind: kind, pages: pages)] == nil,
                  let rel = rels.first(where: { $0.id == e.attr("id") }) else { continue }
            let path = OOXMLPackage.resolve(rel.target, from: part)
            guard let root = try package.xml(path)?.rootElement() else { continue }
            let r = Reader(package: package, part: path, rels: try package.relationships(of: path), styles: styles, numbering: numbering, pageFields: true)
            let (text, trailing) = r.read(root)
            headerFooters.slots[HeaderFooterSlot(kind: kind, pages: pages)] = HeaderFooterContent(text: text, trailing: trailing, part: path, losses: r.losses)
        }
    }

    // MARK: Attributes

    func attributes(style id: String) -> Attributes {
        var a: Attributes = [.scParagraphStyle: id]
        styles.paragraph(id, list: nil, numbering: numbering).apply(to: &a)
        styles.run(id).apply(to: &a)
        return a
    }

    /// Starting formatting for a new header or footer.
    func headerFooterAttributes(_ kind: HeaderFooterSlot.Kind) -> Attributes {
        var a = attributes(style: styles.id(named: kind.rawValue) ?? styles.defaultParagraphID)
        var p = ParaProps(a)
        p.after = 0
        p.apply(to: &a)
        return a
    }

    /// Starting formatting for a new footnote.
    var footnoteAttributes: Attributes {
        let named = styles.id(named: "footnote text")
        var a = attributes(style: named ?? styles.defaultParagraphID)
        if named == nil {
            var p = ParaProps(a), r = RunProps(a)
            p.after = 0; p.line = 1; p.lineRule = "auto"
            r.size = 9
            p.apply(to: &a); r.apply(to: &a)
        }
        return a
    }

    func styleID(_ a: Attributes) -> String {
        (a[.scParagraphStyle] as? String).flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
    }

    // MARK: Saving

    func data(content: NSAttributedString, trailing: Attributes) throws -> Data {
        var pkg = package
        // What the original XML refers to stays; other images and links are written again.
        let referenced = Self.references(in: content)
        let originals = try pkg.relationships(of: part).filter { ($0.kind != "image" && $0.kind != "hyperlink") || referenced.contains($0.id) }
        let writer = Writer(document: self, content: content, trailing: trailing, taken: Set(originals.flatMap { [$0.id, $0.target] }))
        let bodyXML = writer.body()

        let folder = (part as NSString).deletingLastPathComponent
        let base = folder.isEmpty ? "" : folder + "/"

        // Headers and footers first: untouched ones stay exactly as they came.
        var newReferences: [(slot: HeaderFooterSlot, id: String, target: String)] = []
        for (slot, c) in headerFooters.slots.sorted(by: { "\($0.key)" < "\($1.key)" }) where c.edited {
            let name = "\(slot.kind.rawValue)Tianova-\(slot.pages.rawValue)"
            let path = c.part ?? base + name + ".xml"
            let kept = Self.references(in: c.text)
            let own = try pkg.relationships(of: path).filter { kept.contains($0.id) }
            let w = Writer(document: self, content: c.text, trailing: c.trailing, prefix: name, taken: Set(own.flatMap { [$0.id, $0.target] }))
            let tag = slot.kind == .header ? "hdr" : "ftr"
            let names = Self.declared(in: try pkg.xml(path)?.rootElement())
            let xml = Data((xmlHeader + "<w:\(tag)" + Self.namespaces(names) + ">" + w.body() + "</w:\(tag)>").utf8)
            _ = try OOXMLPackage.parse(xml, name: path)
            pkg.zip[path] = xml
            pkg.setRelationships(try regenerate(&pkg, path, w, keeping: kept), of: path)
            if c.part == nil {
                try pkg.setContentType(part: path, "application/vnd.openxmlformats-officedocument.wordprocessingml.\(slot.kind.rawValue)+xml")
                newReferences.append((slot, "rId" + name, name + ".xml"))
            }
        }

        var rels = try regenerate(&pkg, part, writer, keeping: referenced)
        for n in newReferences {
            rels.append(Relationship(id: n.id, type: OOXMLPackage.relationshipBase + n.slot.kind.rawValue, target: n.target))
        }

        func update(_ kind: String, template: String, _ edit: (XMLElement) throws -> Void) throws {
            let existing = rels.first { $0.kind == kind }
            let path = existing.map { OOXMLPackage.resolve($0.target, from: part) } ?? base + kind + ".xml"
            let doc = try pkg.xml(path) ?? XMLDocument(xmlString: template, options: [.nodePreserveWhitespace])
            try edit(doc.rootElement()!)
            pkg.zip[path] = doc.xmlData
            if existing == nil {
                rels.append(Relationship(id: "rIdTianova" + kind, type: OOXMLPackage.relationshipBase + kind, target: kind + ".xml"))
                try pkg.setContentType(part: path, "application/vnd.openxmlformats-officedocument.wordprocessingml.\(kind)+xml")
            }
        }
        if !styles.addedXML.isEmpty {
            try update("styles", template: Templates.styles) { r in styles.addedXML.forEach { r.addChild(Templates.fragment($0)) } }
        }
        if !numbering.added.isEmpty { try update("numbering", template: Templates.numbering, numbering.write) }
        if trackChanges != originalTrackChanges {
            try update("settings", template: Templates.settings) { r in
                r.first("trackRevisions")?.detach()
                guard trackChanges else { return }
                // The schema fixes the order: these are the elements that go before.
                let earlier: Set = ["writeProtection", "view", "zoom", "removePersonalInformation", "removeDateAndTime", "doNotDisplayPageBoundaries", "displayBackgroundShape", "printPostScriptOverText", "printFractionalCharacterWidth", "printFormsData", "embedTrueTypeFonts", "embedSystemFonts", "saveSubsetFonts", "saveFormsData", "mirrorMargins", "alignBordersAndEdges", "bordersDoNotSurroundHeader", "bordersDoNotSurroundFooter", "gutterAtTop", "hideSpellingErrors", "hideGrammaticalErrors", "activeWritingStyle", "proofState", "formsDesign", "attachedTemplate", "linkStyles", "stylePaneFormatFilter", "stylePaneSortMethod", "documentType", "mailMerge", "revisionView"]
                let i = r.children?.lastIndex { earlier.contains($0.localName ?? "") }
                r.insertChild(Templates.fragment("<w:trackRevisions/>"), at: i.map { $0 + 1 } ?? 0)
            }
        }
        let originalNotes = Set(annotations.footnotes.filter { $0.value.isOriginal }.keys)
        if writer.footnotes != originalNotes || writer.footnotes.contains(where: { annotations.footnotes[$0]!.edited }) {
            let notesPart = rels.first { $0.kind == "footnotes" }.map { OOXMLPackage.resolve($0.target, from: part) } ?? base + "footnotes.xml"
            try update("footnotes", template: Templates.footnotes) { try writeFootnotes(writer.footnotes, into: $0, &pkg, notesPart) }
        }
        let originalComments = Set(annotations.comments.filter { $0.value.isOriginal }.keys)
        if writer.comments != originalComments || writer.comments.contains(where: { annotations.comments[$0]!.edited }) {
            var gone: [String] = []
            try update("comments", template: Templates.comments) { gone = writeComments(writer.comments, into: $0) }
            try forgetComments(gone, &pkg, rels)
        }
        pkg.setRelationships(rels, of: part)

        let xml = Data((xmlHeader + openingTag() + (root.first("background")?.xmlString ?? "")
            + "<w:body>" + bodyXML + sectionXML(newReferences.map { ($0.slot, $0.id) }) + "</w:body></w:document>").utf8)
        // Never hand out a file with malformed XML.
        _ = try OOXMLPackage.parse(xml, name: part)
        pkg.zip[part] = xml
        return pkg.zip.serialized()
    }

    private func writeFootnotes(_ used: Set<Int>, into root: XMLElement, _ pkg: inout OOXMLPackage, _ path: String) throws {
        var rels = try pkg.relationships(of: path)
        let existing = root.all("footnote").filter { $0.attr("type") == nil || $0.attr("type") == "normal" }
        for e in existing where !used.contains(e.attr("id").flatMap(Int.init) ?? .min) { e.detach() }
        for id in used.sorted() {
            let n = annotations.footnotes[id]!
            let old = existing.first { $0.attr("id") == "\(id)" }
            if old != nil, !n.edited { continue }
            let number = "<w:r><w:rPr><w:vertAlign w:val=\"superscript\"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space=\"preserve\"> </w:t></w:r>"
            let w = Writer(document: self, content: n.text, trailing: n.trailing, prefix: "footnote\(id)-", ids: "rIdTianovaN\(id)", lead: number)
            let xml = xmlHeader + "<x" + Self.namespaces([:]) + "><w:footnote w:id=\"\(id)\">" + w.body() + "</w:footnote></x>"
            let e = try OOXMLPackage.parse(Data(xml.utf8), name: path).rootElement()!.elements[0]
            e.detach()
            for (prefix, uri) in [("r", Templates.r)] where root.resolveNamespace(forName: prefix + ":x") == nil {
                root.addNamespace(XMLNode.namespace(withName: prefix, stringValue: uri) as! XMLNode)
            }
            if let old { root.replaceChild(at: old.index, with: e) } else { root.addChild(e) }
            // Other notes may use the same relationships, so none is removed.
            let added = w.links.map { Relationship(id: $0.value, type: OOXMLPackage.relationshipBase + "hyperlink", target: $0.key, external: true) }
                + w.media.map { Relationship(id: $0.id, type: OOXMLPackage.relationshipBase + "image", target: $0.target) }
            rels.removeAll { r in added.contains { $0.id == r.id } }
            rels += added
            let folder = (path as NSString).deletingLastPathComponent
            for m in w.media {
                pkg.zip[(folder.isEmpty ? "" : folder + "/") + m.target] = m.data
                try pkg.setContentType(extension: (m.target as NSString).pathExtension, m.type)
            }
        }
        if !rels.isEmpty { pkg.setRelationships(rels, of: path) }
    }

    /// Returns the paragraph ids of the comments that were removed.
    private func writeComments(_ used: Set<Int>, into root: XMLElement) -> [String] {
        var gone: [String] = [], present = Set<Int>()
        for e in root.all("comment") {
            guard let id = e.attr("id").flatMap(Int.init), used.contains(id) else {
                gone += e.all("p").compactMap { $0.attr("paraId") }
                e.detach()
                continue
            }
            present.insert(id)
            if let c = annotations.comments[id], c.edited { CommentXML.replaceText(of: e, with: c.text) }
        }
        for id in used.subtracting(present).sorted() { root.addChild(CommentXML.make(id, annotations.comments[id]!)) }
        return gone
    }

    /// Word keeps replies, resolved states and ids in side parts that must not mention missing comments.
    private func forgetComments(_ paragraphs: [String], _ pkg: inout OOXMLPackage, _ rels: [Relationship]) throws {
        guard !paragraphs.isEmpty else { return }
        var durable = Set<String>()
        for kind in ["commentsExtended", "commentsIds", "commentsExtensible"] {
            guard let rel = rels.first(where: { $0.kind == kind }) else { continue }
            let path = OOXMLPackage.resolve(rel.target, from: part)
            guard let doc = try pkg.xml(path), let root = doc.rootElement() else { continue }
            for e in root.elements {
                if paragraphs.contains(e.attr("paraId") ?? "") || durable.contains(e.attr("durableId") ?? "") {
                    e.attr("durableId").map { _ = durable.insert($0) }
                    e.detach()
                } else if let parent = e.attributes?.first(where: { $0.localName == "paraIdParent" }), paragraphs.contains(parent.stringValue ?? "") {
                    parent.detach()
                }
            }
            pkg.zip[path] = doc.xmlData
        }
    }

    /// Relationship ids mentioned by the XML that is written back as it came.
    private static func references(in content: NSAttributedString) -> Set<String> {
        var ids = Set<String>()
        let pattern = try! NSRegularExpression(pattern: "\\w+:\\w+=\"([^\"]+)\"")
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { v, _, _ in
            guard let raw = (v as? OpaqueMark)?.raw ?? (v as? ImageAttachment)?.raw else { return }
            let ns = raw as NSString
            for m in pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length)) { ids.insert(ns.substring(with: m.range(at: 1))) }
        }
        return ids
    }

    /// Relationships of `part` with its images and links regenerated and all others kept.
    private func regenerate(_ pkg: inout OOXMLPackage, _ part: String, _ writer: Writer, keeping: Set<String> = []) throws -> [Relationship] {
        var rels = try pkg.relationships(of: part)
        let replaced = { (r: Relationship) in (r.kind == "image" || r.kind == "hyperlink") && !keeping.contains(r.id) }
        let dropped = rels.filter(replaced)
        rels.removeAll(where: replaced)
        var used = Set(rels.filter { !$0.external }.map { OOXMLPackage.resolve($0.target, from: part) })
        for p in pkg.zip.names where p.hasSuffix(".rels") && p != Self.relsPart(part) {
            let owner = String(p.replacingOccurrences(of: "_rels/", with: "").dropLast(5))
            for r in try pkg.relationships(of: owner) where !r.external { used.insert(OOXMLPackage.resolve(r.target, from: owner)) }
        }
        for r in dropped where !r.external {
            let target = OOXMLPackage.resolve(r.target, from: part)
            if !used.contains(target) { pkg.zip[target] = nil }
        }
        let folder = (part as NSString).deletingLastPathComponent
        for m in writer.media {
            pkg.zip[(folder.isEmpty ? "" : folder + "/") + m.target] = m.data
            try pkg.setContentType(extension: (m.target as NSString).pathExtension, m.type)
            rels.append(Relationship(id: m.id, type: OOXMLPackage.relationshipBase + "image", target: m.target))
        }
        for (url, id) in writer.links {
            rels.append(Relationship(id: id, type: OOXMLPackage.relationshipBase + "hyperlink", target: url, external: true))
        }
        return rels
    }

    private static func relsPart(_ part: String) -> String {
        let n = part as NSString
        return n.deletingLastPathComponent + "/_rels/" + n.lastPathComponent + ".rels"
    }

    private static func namespaces(_ extra: [String: String]) -> String {
        [
            "w": Templates.w, "r": Templates.r,
            "wp": "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
            "a": "http://schemas.openxmlformats.org/drawingml/2006/main",
            "pic": "http://schemas.openxmlformats.org/drawingml/2006/picture",
            "m": "http://schemas.openxmlformats.org/officeDocument/2006/math",
        ].merging(extra) { $1 }.sorted { $0.key < $1.key }.map {
            " xmlns\($0.key.isEmpty ? "" : ":" + $0.key)=\"\($0.value.xmlEscaped)\""
        }.joined()
    }

    private static func declared(in e: XMLElement?) -> [String: String] {
        Dictionary((e?.namespaces ?? []).map { ($0.name ?? "", $0.stringValue ?? "") }) { $1 }
    }

    private func openingTag() -> String {
        let own = Self.declared(in: root)
        return "<w:document" + Self.namespaces(own)
            + (root.attributes ?? []).map { " \($0.name!)=\"\(($0.stringValue ?? "").xmlEscaped)\"" }.joined() + ">"
    }

    private func sectionXML(_ references: [(HeaderFooterSlot, String)]) -> String {
        let s = root.first("body")!.all("sectPr").last?.copy() as? XMLElement
            ?? Templates.fragment("<w:sectPr><w:pgSz/><w:pgMar w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr>")
        for (slot, id) in references {
            let e = Templates.fragment("<w:\(slot.kind.rawValue)Reference w:type=\"\(slot.pages.rawValue)\"/>")
            e.addAttribute(XMLNode.attribute(withName: "r:id", uri: Templates.r, stringValue: id) as! XMLNode)
            s.insertChild(e, at: 0)
        }
        if headerFooters.differentFirstPage != (onOff(s.first("titlePg")) ?? false) {
            s.first("titlePg")?.detach()
            if headerFooters.differentFirstPage {
                let later = ["textDirection", "bidi", "rtlGutter", "docGrid", "printerSettings", "sectPrChange"]
                let i = s.children?.firstIndex { later.contains($0.localName ?? "") }
                s.insertChild(Templates.fragment("<w:titlePg/>"), at: i ?? s.childCount)
            }
        }
        guard PageSetup(s) != page || s.first("pgSz")?.attr("w") == nil else { return s.xmlString }
        func set(_ tag: String, _ values: [(String, CGFloat)]) {
            let e: XMLElement
            if let found = s.first(tag) { e = found } else {
                e = Templates.fragment("<w:\(tag)/>")
                // Header and footer references come first.
                let i = s.children?.lastIndex { ["headerReference", "footerReference", "footnotePr", "endnotePr", "type", "pgSz"].contains($0.localName ?? "") }
                s.insertChild(e, at: i.map { $0 + 1 } ?? 0)
            }
            for (k, v) in values {
                e.removeAttribute(forName: "w:" + k)
                e.addAttribute(XMLNode.attribute(withName: "w:" + k, uri: Templates.w, stringValue: "\(twips(v))") as! XMLNode)
            }
        }
        set("pgSz", [("w", page.width), ("h", page.height)])
        let size = s.first("pgSz")!
        size.removeAttribute(forName: "w:orient")
        if page.width > page.height {
            size.addAttribute(XMLNode.attribute(withName: "w:orient", uri: Templates.w, stringValue: "landscape") as! XMLNode)
        }
        set("pgMar", [("top", page.top), ("right", page.right), ("bottom", page.bottom), ("left", page.left)])
        return s.xmlString
    }
}
