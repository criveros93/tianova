import AppKit
import TianovaOOXML

struct PageSetup: Equatable {
    var width: CGFloat = 595.3, height: CGFloat = 841.9
    var top: CGFloat = 72, bottom: CGFloat = 72, left: CGFloat = 72, right: CGFloat = 72

    var content: NSSize { NSSize(width: max(36, width - left - right), height: max(36, height - top - bottom)) }

    init() {}
    init(_ sect: XMLElement?) {
        if let s = sect?.first("pgSz") { width = twips(s.attr("w")) ?? width; height = twips(s.attr("h")) ?? height }
        if let m = sect?.first("pgMar") {
            // Word usa márgenes negativos para fijar la distancia exacta.
            top = twips(m.attr("top")).map(abs) ?? top; bottom = twips(m.attr("bottom")).map(abs) ?? bottom
            left = twips(m.attr("left")) ?? left; right = twips(m.attr("right")) ?? right
        }
    }
}

/// Documento .docx: contenido editable más el paquete original del que procede.
final class DocxDocument {
    private var package: OOXMLPackage
    private let part: String
    private let root: XMLElement
    let styles: StyleSheet
    let numbering: Numbering
    var page: PageSetup
    private(set) var content = NSAttributedString()
    /// Atributos del último párrafo cuando está vacío (no hay caracteres que los lleven).
    private(set) var trailing: Attributes = [:]
    /// Elementos del original que no se conservarían al guardar.
    private(set) var losses: Set<String> = []

    static func blank() -> DocxDocument {
        do { return try DocxDocument(package: Templates.blankPackage()) } catch { fatalError("plantilla: \(error)") }
    }

    convenience init(data: Data) throws { try self.init(package: OOXMLPackage(data: data)) }

    private init(package: OOXMLPackage) throws {
        guard let main = try package.relationships(of: "").first(where: { $0.kind == "officeDocument" })
        else { throw OOXMLError.corrupt("sin documento principal") }
        let part = OOXMLPackage.resolve(main.target, from: "")
        guard let root = try package.xml(part)?.rootElement(), root.localName == "document", let body = root.first("body")
        else { throw OOXMLError.unsupported("no es un documento de texto") }
        guard root.uri == Templates.w, root.prefix == "w" else { throw OOXMLError.unsupported("OOXML estricto") }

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
    }

    // MARK: Atributos

    func attributes(style id: String) -> Attributes {
        var a: Attributes = [.scParagraphStyle: id]
        styles.paragraph(id, list: nil, numbering: numbering).apply(to: &a)
        styles.run(id).apply(to: &a)
        return a
    }

    func styleID(_ a: Attributes) -> String {
        (a[.scParagraphStyle] as? String).flatMap { styles.styles[$0] == nil ? nil : $0 } ?? styles.defaultParagraphID
    }

    // MARK: Guardar

    func data(content: NSAttributedString, trailing: Attributes) throws -> Data {
        var pkg = package
        let writer = Writer(document: self, content: content, trailing: trailing)
        let bodyXML = writer.body()

        // Las imágenes y los vínculos se vuelven a generar; el resto de relaciones se conserva.
        var rels = try pkg.relationships(of: part)
        let dropped = rels.filter { $0.kind == "image" || $0.kind == "hyperlink" }
        rels.removeAll { $0.kind == "image" || $0.kind == "hyperlink" }
        var used = Set<String>()
        for p in pkg.zip.names where p.hasSuffix(".rels") && p != Self.relsPart(part) {
            let owner = p.replacingOccurrences(of: "_rels/", with: "").dropLast(5)
            for r in try pkg.relationships(of: String(owner)) where !r.external {
                used.insert(OOXMLPackage.resolve(r.target, from: String(owner)))
            }
        }
        for r in dropped where !r.external {
            let target = OOXMLPackage.resolve(r.target, from: part)
            if !used.contains(target) { pkg.zip[target] = nil }
        }
        let folder = (part as NSString).deletingLastPathComponent
        let base = folder.isEmpty ? "" : folder + "/"
        for m in writer.media {
            pkg.zip[base + m.target] = m.data
            try pkg.setContentType(extension: (m.target as NSString).pathExtension, m.type)
            rels.append(Relationship(id: m.id, type: OOXMLPackage.relationshipBase + "image", target: m.target))
        }
        for (url, id) in writer.links {
            rels.append(Relationship(id: id, type: OOXMLPackage.relationshipBase + "hyperlink", target: url, external: true))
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
            + "<w:body>" + bodyXML + sectionXML() + "</w:body></w:document>").utf8)
        // Nunca se entrega un archivo con XML mal formado.
        _ = try OOXMLPackage.parse(xml, name: part)
        pkg.zip[part] = xml
        return pkg.zip.serialized()
    }

    private static func relsPart(_ part: String) -> String {
        let n = part as NSString
        return n.deletingLastPathComponent + "/_rels/" + n.lastPathComponent + ".rels"
    }

    private func openingTag() -> String {
        var ns: [String: String] = [
            "w": Templates.w, "r": Templates.r,
            "wp": "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing",
            "a": "http://schemas.openxmlformats.org/drawingml/2006/main",
            "pic": "http://schemas.openxmlformats.org/drawingml/2006/picture",
        ]
        for n in root.namespaces ?? [] { ns[n.name ?? ""] = n.stringValue }
        return "<w:document" + ns.sorted { $0.key < $1.key }.map {
            " xmlns\($0.key.isEmpty ? "" : ":" + $0.key)=\"\($0.value.xmlEscaped)\""
        }.joined() + (root.attributes ?? []).map { " \($0.name!)=\"\(($0.stringValue ?? "").xmlEscaped)\"" }.joined() + ">"
    }

    private func sectionXML() -> String {
        let s = root.first("body")!.all("sectPr").last?.copy() as? XMLElement
            ?? Templates.fragment("<w:sectPr><w:pgSz/><w:pgMar w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr>")
        guard PageSetup(s) != page || s.first("pgSz")?.attr("w") == nil else { return s.xmlString }
        func set(_ tag: String, _ values: [(String, CGFloat)]) {
            let e: XMLElement
            if let found = s.first(tag) { e = found } else {
                e = Templates.fragment("<w:\(tag)/>")
                // Las referencias a encabezados y pies van primero.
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
