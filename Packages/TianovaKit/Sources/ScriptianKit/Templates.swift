import Foundation
import TianovaOOXML

/// Parts of a new document.
enum Templates {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let accent = "1E4FB8"

    static func fragment(_ xml: String) -> XMLElement {
        let doc = try! XMLDocument(xmlString: "<x xmlns:w=\"\(w)\">\(xml)</x>", options: [.nodePreserveWhitespace])
        let e = doc.rootElement()!.elements[0]
        e.detach()
        return e
    }

    /// How a section begins, read from its XML: "nextPage" unless it says otherwise.
    static func sectionType(_ xml: String) -> String {
        guard let r = xml.range(of: "<w:type\\b[^>]*w:val=\"\\w+", options: .regularExpression) else { return "nextPage" }
        return xml[r].components(separatedBy: "\"").last ?? "nextPage"
    }

    static var styleElements: [XMLElement] {
        try! XMLDocument(xmlString: styles, options: [.nodePreserveWhitespace]).rootElement()!.all("style")
    }

    private static func heading(_ n: Int, _ size: Int, _ before: Int, _ color: String) -> String {
        """
        <w:style w:type="paragraph" w:styleId="Heading\(n)"><w:name w:val="heading \(n)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/><w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="\(before)" w:after="80"/><w:outlineLvl w:val="\(n - 1)"/></w:pPr><w:rPr><w:b/><w:color w:val="\(color)"/><w:sz w:val="\(size)"/><w:szCs w:val="\(size)"/></w:rPr></w:style>
        """
    }

    static let styles = xmlHeader + """
    <w:styles xmlns:w="\(w)"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arial"/><w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="en-US"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont"><w:name w:val="Default Paragraph Font"/><w:uiPriority w:val="1"/><w:semiHidden/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="10"/><w:qFormat/><w:pPr><w:spacing w:after="80" w:line="240" w:lineRule="auto"/></w:pPr><w:rPr><w:b/><w:sz w:val="56"/><w:szCs w:val="56"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Subtitle"><w:name w:val="Subtitle"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="11"/><w:qFormat/><w:pPr><w:spacing w:after="240"/></w:pPr><w:rPr><w:color w:val="5A6B7B"/><w:sz w:val="28"/><w:szCs w:val="28"/></w:rPr></w:style>\(heading(1, 36, 360, accent))\(heading(2, 28, 280, accent))\(heading(3, 24, 240, "16324A"))<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="29"/><w:qFormat/><w:pPr><w:ind w:left="720" w:right="720"/></w:pPr><w:rPr><w:i/><w:color w:val="404040"/></w:rPr></w:style></w:styles>
    """

    static let footnotes = xmlHeader + "<w:footnotes xmlns:w=\"\(w)\" xmlns:r=\"\(r)\"><w:footnote w:type=\"separator\" w:id=\"-1\"><w:p><w:r><w:separator/></w:r></w:p></w:footnote><w:footnote w:type=\"continuationSeparator\" w:id=\"0\"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote></w:footnotes>"
    static let comments = xmlHeader + "<w:comments xmlns:w=\"\(w)\"></w:comments>"
    static let settings = xmlHeader + "<w:settings xmlns:w=\"\(w)\"></w:settings>"
    static let numbering = xmlHeader + "<w:numbering xmlns:w=\"\(w)\"></w:numbering>"

    static func blankPackage() -> OOXMLPackage {
        let ct = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        let rel = OOXMLPackage.relationshipBase
        // A4 with 2.54 cm margins
        return OOXMLPackage(parts: [
            ("[Content_Types].xml", xmlHeader + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"\(ct).document.main+xml\"/><Override PartName=\"/word/styles.xml\" ContentType=\"\(ct).styles+xml\"/></Types>"),
            ("_rels/.rels", xmlHeader + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)officeDocument\" Target=\"word/document.xml\"/></Relationships>"),
            ("word/document.xml", xmlHeader + "<w:document xmlns:w=\"\(w)\" xmlns:r=\"\(r)\"><w:body><w:p/><w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>"),
            ("word/_rels/document.xml.rels", xmlHeader + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)styles\" Target=\"styles.xml\"/></Relationships>"),
            ("word/styles.xml", styles),
        ])
    }
}
