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

        let reader = Reader(package: package, part: part, rels: rels, styles: styles, numbering: numbering)
        (content, trailing) = reader.read(body)
        losses = reader.losses

        guard let sect = body.all("sectPr").last else { return }
        headerFooters.differentFirstPage = onOff(sect.first("titlePg")) ?? false
        headerFooters.differentEvenPages = onOff(try linked("settings")?.rootElement()?.first("evenAndOddHeaders")) ?? false
        headerFooters.firstNumber = sect.first("pgNumType")?.attr("start").flatMap(Int.init) ?? 1
        for e in sect.elements {
            guard let kind = HeaderFooterSlot.Kind(rawValue: String((e.localName ?? "").replacingOccurrences(of: "Reference", with: ""))),
                  let pages = HeaderFooterSlot.Pages(rawValue: e.attr("type") ?? "default"),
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

    func styleID(_ a: Attributes) -> String {
        (a[.scParagraphStyle] as? String).flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
    }

    // MARK: Saving

    func data(content: NSAttributedString, trailing: Attributes) throws -> Data {
        var pkg = package
        let writer = Writer(document: self, content: content, trailing: trailing)
        let bodyXML = writer.body()

        let folder = (part as NSString).deletingLastPathComponent
        let base = folder.isEmpty ? "" : folder + "/"

        // Headers and footers first: untouched ones stay exactly as they came.
        var newReferences: [(slot: HeaderFooterSlot, id: String, target: String)] = []
        for (slot, c) in headerFooters.slots.sorted(by: { "\($0.key)" < "\($1.key)" }) where c.edited {
            let name = "\(slot.kind.rawValue)Tianova-\(slot.pages.rawValue)"
            let path = c.part ?? base + name + ".xml"
            let w = Writer(document: self, content: c.text, trailing: c.trailing, prefix: name)
            let tag = slot.kind == .header ? "hdr" : "ftr"
            let xml = Data((xmlHeader + "<w:\(tag)" + Self.namespaces([:]) + ">" + w.body() + "</w:\(tag)>").utf8)
            _ = try OOXMLPackage.parse(xml, name: path)
            pkg.zip[path] = xml
            pkg.setRelationships(try regenerate(&pkg, path, w), of: path)
            if c.part == nil {
                try pkg.setContentType(part: path, "application/vnd.openxmlformats-officedocument.wordprocessingml.\(slot.kind.rawValue)+xml")
                newReferences.append((slot, "rId" + name, name + ".xml"))
            }
        }

        var rels = try regenerate(&pkg, part, writer)
        for n in newReferences {
            rels.append(Relationship(id: n.id, type: OOXMLPackage.relationshipBase + n.slot.kind.rawValue, target: n.target))
        }

        func update(_ kind: String, template: String, _ edit: (XMLElement) -> Void) throws {
            let existing = rels.first { $0.kind == kind }
            let path = existing.map { OOXMLPackage.resolve($0.target, from: part) } ?? base + kind + ".xml"
            let doc = try pkg.xml(path) ?? XMLDocument(xmlString: template, options: [.nodePreserveWhitespace])
            edit(doc.rootElement()!)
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
        pkg.setRelationships(rels, of: part)

        let xml = Data((xmlHeader + openingTag() + (root.first("background")?.xmlString ?? "")
            + "<w:body>" + bodyXML + sectionXML(newReferences.map { ($0.slot, $0.id) }) + "</w:body></w:document>").utf8)
        // Never hand out a file with malformed XML.
        _ = try OOXMLPackage.parse(xml, name: part)
        pkg.zip[part] = xml
        return pkg.zip.serialized()
    }

    /// Relationships of `part` with its images and links regenerated and all others kept.
    private func regenerate(_ pkg: inout OOXMLPackage, _ part: String, _ writer: Writer) throws -> [Relationship] {
        var rels = try pkg.relationships(of: part)
        let dropped = rels.filter { $0.kind == "image" || $0.kind == "hyperlink" }
        rels.removeAll { $0.kind == "image" || $0.kind == "hyperlink" }
        var used = Set<String>()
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
        ].merging(extra) { $1 }.sorted { $0.key < $1.key }.map {
            " xmlns\($0.key.isEmpty ? "" : ":" + $0.key)=\"\($0.value.xmlEscaped)\""
        }.joined()
    }

    private func openingTag() -> String {
        let own = Dictionary((root.namespaces ?? []).map { ($0.name ?? "", $0.stringValue ?? "") }) { $1 }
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
