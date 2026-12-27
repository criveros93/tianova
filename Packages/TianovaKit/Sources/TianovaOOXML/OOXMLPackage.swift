import Foundation

public struct Relationship: Equatable {
    public var id, type, target: String
    public var external: Bool

    public init(id: String, type: String, target: String, external: Bool = false) {
        self.id = id; self.type = type; self.target = target; self.external = external
    }
    /// Último componente del tipo: «image», «hyperlink», «styles»…
    public var kind: String { type.components(separatedBy: "/").last ?? type }
}

/// Paquete OOXML (docx, xlsx, pptx): partes, relaciones y tipos de contenido.
public struct OOXMLPackage {
    public static let relationshipBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    public var zip: ZipArchive

    public init(data: Data) throws {
        zip = try ZipArchive(data: data)
        guard zip["[Content_Types].xml"] != nil else { throw OOXMLError.notAZip }
    }

    public init(parts: [(String, String)]) {
        zip = ZipArchive()
        for (name, xml) in parts { zip[name] = Data(xml.utf8) }
    }

    public func xml(_ part: String) throws -> XMLDocument? {
        try zip[part].map { try Self.parse($0, name: part) }
    }

    public static func parse(_ data: Data, name: String) throws -> XMLDocument {
        do {
            return try XMLDocument(data: data, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever])
        } catch { throw OOXMLError.corrupt(name) }
    }

    // MARK: Relaciones

    static func relsPath(_ part: String) -> String {
        let ns = part as NSString
        let dir = ns.deletingLastPathComponent
        return (dir.isEmpty ? "" : dir + "/") + "_rels/" + ns.lastPathComponent + ".rels"
    }

    public func relationships(of part: String) throws -> [Relationship] {
        guard let root = try xml(Self.relsPath(part))?.rootElement() else { return [] }
        return root.all("Relationship").compactMap {
            guard let id = $0.attr("Id"), let type = $0.attr("Type"), let target = $0.attr("Target") else { return nil }
            return Relationship(id: id, type: type, target: target, external: $0.attr("TargetMode") == "External")
        }
    }

    public mutating func setRelationships(_ rels: [Relationship], of part: String) {
        var s = xmlHeader + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        for r in rels {
            s += "<Relationship Id=\"\(r.id.xmlEscaped)\" Type=\"\(r.type.xmlEscaped)\" Target=\"\(r.target.xmlEscaped)\""
            s += r.external ? " TargetMode=\"External\"/>" : "/>"
        }
        zip[Self.relsPath(part)] = Data((s + "</Relationships>").utf8)
    }

    /// Convierte el destino de una relación en la ruta de la parte dentro del paquete.
    public static func resolve(_ target: String, from part: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        var path = part.split(separator: "/").dropLast().map(String.init)
        for c in target.split(separator: "/") {
            if c == ".." { _ = path.popLast() } else if c != "." { path.append(String(c)) }
        }
        return path.joined(separator: "/")
    }

    // MARK: Tipos de contenido

    public mutating func setContentType(extension ext: String, _ type: String) throws {
        try addContentType(element: "Default", key: "Extension", value: ext, type)
    }

    public mutating func setContentType(part: String, _ type: String) throws {
        try addContentType(element: "Override", key: "PartName", value: "/" + part, type)
    }

    private mutating func addContentType(element: String, key: String, value: String, _ type: String) throws {
        guard let doc = try xml("[Content_Types].xml"), let root = doc.rootElement() else { throw OOXMLError.corrupt("tipos") }
        if root.all(element).contains(where: { $0.attr(key)?.lowercased() == value.lowercased() }) { return }
        let e = XMLElement(name: element, uri: root.uri)
        e.setAttributesWith([key: value, "ContentType": type])
        // Los «Default» van antes que los «Override».
        root.insertChild(e, at: element == "Default" ? 0 : root.childCount)
        zip["[Content_Types].xml"] = doc.xmlData
    }
}

public let xmlHeader = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

public extension XMLElement {
    var elements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }
    func all(_ local: String) -> [XMLElement] { elements.filter { $0.localName == local } }
    func first(_ local: String) -> XMLElement? { elements.first { $0.localName == local } }
    func attr(_ local: String) -> String? { attributes?.first { $0.localName == local }?.stringValue }
    /// Busca descendientes en profundidad por nombre local.
    func descendants(_ local: String) -> [XMLElement] {
        elements.flatMap { ($0.localName == local ? [$0] : []) + $0.descendants(local) }
    }
}

public extension String {
    /// Escapa para XML y descarta los caracteres de control que XML 1.0 no admite.
    var xmlEscaped: String {
        var s = ""
        for u in unicodeScalars {
            switch u {
            case "&": s += "&amp;"
            case "<": s += "&lt;"
            case ">": s += "&gt;"
            case "\"": s += "&quot;"
            case "\t", "\n", "\r": s += "&#\(u.value);"
            default: if u.value >= 0x20, u.value != 0xFFFE, u.value != 0xFFFF { s.unicodeScalars.append(u) }
            }
        }
        return s
    }
}
