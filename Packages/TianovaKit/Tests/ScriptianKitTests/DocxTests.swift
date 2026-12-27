import AppKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

/// Builds a minimal .docx from the body XML.
func makeDocx(_ body: String, styles: String? = nil, extra: [(String, String)] = [], rels: [Relationship] = []) throws -> Data {
    var p = Templates.blankPackage()
    p.zip["word/document.xml"] = Data((xmlHeader + "<w:document xmlns:w=\"\(Templates.w)\" xmlns:r=\"\(Templates.r)\"><w:body>\(body)</w:body></w:document>").utf8)
    if let styles { p.zip["word/styles.xml"] = Data(styles.utf8) }
    for (n, x) in extra { p.zip[n] = Data(x.utf8) }
    p.setRelationships(try p.relationships(of: "word/document.xml") + rels, of: "word/document.xml")
    return p.zip.serialized()
}

func bodyXML(_ data: Data) throws -> String {
    String(decoding: try XCTUnwrap(OOXMLPackage(data: data).zip["word/document.xml"]), as: UTF8.self)
}

extension DocxDocument {
    func resaved() throws -> Data { try data(content: content, trailing: trailing) }
}

func pngData(_ w: Int = 40, _ h: Int = 20) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    memset(rep.bitmapData!, 0x80, rep.bytesPerRow * h)   // the buffer is not zeroed
    return rep.representation(using: .png, properties: [:])!
}

final class DocxTests: XCTestCase {
    func testZipRoundTripAndCorruption() throws {
        var z = ZipArchive()
        z["a.txt"] = Data(String(repeating: "test ", count: 500).utf8)
        z["folder/é.bin"] = Data([1, 2, 3])
        z["empty"] = Data()
        let data = z.serialized()
        let back = try ZipArchive(data: data)
        XCTAssertEqual(back.names, z.names)
        for n in z.names { XCTAssertEqual(back[n], z[n]) }
        XCTAssertThrowsError(try ZipArchive(data: data.prefix(data.count / 2)))
        XCTAssertThrowsError(try ZipArchive(data: Data("this is definitely not a zip file".utf8))) { XCTAssertEqual($0 as? OOXMLError, .notAZip) }
    }

    func testBlankDocumentRoundTrip() throws {
        let d = DocxDocument.blank()
        XCTAssertEqual(d.content.length, 0)
        XCTAssertEqual(RunProps(d.trailing).fontName, "Arial")
        let again = try DocxDocument(data: d.resaved())
        XCTAssertEqual(again.content.length, 0)
        XCTAssertTrue(again.losses.isEmpty)
    }

    func testFormattingIsStable() throws {
        let body = """
        <w:p><w:pPr><w:pStyle w:val="Heading1"/><w:jc w:val="center"/></w:pPr><w:r><w:t>Report</w:t></w:r></w:p>\
        <w:p><w:pPr><w:keepNext/><w:tabs><w:tab w:val="right" w:leader="dot" w:pos="5000"/></w:tabs><w:spacing w:before="120" w:line="360" w:lineRule="exact"/><w:ind w:left="720" w:hanging="360"/></w:pPr>\
        <w:r><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:b/><w:i/><w:caps/><w:color w:val="FF0000"/><w:sz w:val="28"/><w:highlight w:val="yellow"/><w:u w:val="double"/><w:vertAlign w:val="superscript"/></w:rPr><w:t xml:space="preserve">a &lt;b&gt; </w:t></w:r>\
        <w:r><w:tab/><w:t>x</w:t><w:br/><w:t>y</w:t><w:br w:type="page"/><w:t>z</w:t></w:r></w:p><w:p/>
        """
        let d = try DocxDocument(data: makeDocx(body))
        XCTAssertEqual(d.content.string, "Report\na <b> \tx\u{2028}y\u{0C}z\n")
        XCTAssertTrue(d.losses.isEmpty, "\(d.losses)")
        let r = RunProps(d.content.attributes(at: 7, effectiveRange: nil))
        XCTAssertEqual(r, RunProps(fontName: "Calibri", size: 14, bold: true, italic: true, strike: false, underline: "double",
                                   color: "FF0000", background: "FFFF00", vertAlign: "superscript"))
        let saved = try d.resaved()
        let xml = try bodyXML(saved)
        for s in ["<w:pStyle w:val=\"Heading1\"/><w:jc w:val=\"center\"/>", "<w:keepNext", "w:leader=\"dot\"", "w:hanging=\"360\"",
                  "w:line=\"360\" w:lineRule=\"exact\"", "<w:caps", "w:ascii=\"Calibri\"", "a &lt;b&gt; "] { XCTAssertTrue(xml.contains(s), s) }
        XCTAssertFalse(xml.contains("<w:sz w:val=\"36\""), "inherited style properties are not repeated")
        // Saving again changes nothing.
        XCTAssertEqual(try bodyXML(DocxDocument(data: saved).resaved()), xml)
    }

    func testLocalizedStylesAndTheme() throws {
        let styles = """
        <w:styles xmlns:w="\(Templates.w)"><w:style w:type="paragraph" w:default="1" w:styleId="a"><w:name w:val="Normal"/></w:style>\
        <w:style w:type="paragraph" w:styleId="Ttulo1"><w:name w:val="heading 1"/><w:basedOn w:val="a"/><w:rPr><w:sz w:val="40"/></w:rPr></w:style></w:styles>
        """
        let d = try DocxDocument(data: makeDocx("<w:p><w:r><w:t>x</w:t></w:r></w:p>", styles: styles))
        XCTAssertEqual(d.styles.id(for: .heading1), "Ttulo1")
        XCTAssertEqual(d.styles.defaultParagraphID, "a")
        // A missing style is added on save, based on the document's Normal.
        let quote = d.styles.id(for: .quote)
        let text = NSAttributedString(string: "quote", attributes: d.attributes(style: quote))
        let pkg = try OOXMLPackage(data: d.data(content: text, trailing: [:]))
        let xml = String(decoding: pkg.zip["word/styles.xml"]!, as: UTF8.self)
        XCTAssertTrue(xml.contains("w:styleId=\"Quote\"") && xml.contains("<w:basedOn w:val=\"a\">"))
        XCTAssertEqual(try DocxDocument(data: pkg.zip.serialized()).styles.id(for: .quote), "Quote")
    }

    func testLists() throws {
        let d = DocxDocument.blank()
        let num = d.numbering.newList(.number), bul = d.numbering.newList(.bullet)
        let s = NSMutableAttributedString()
        for (t, n, l) in [("one", num, 0), ("sub", num, 1), ("sub2", num, 1), ("two", num, 0), ("dot", bul, 0)] {
            var a = d.attributes(style: "Normal")
            d.styles.paragraph("Normal", list: (n, l), numbering: d.numbering).merging(ParaProps(numID: n, level: l)).apply(to: &a)
            s.append(NSAttributedString(string: t + "\n", attributes: a))
        }
        func markers(_ d: DocxDocument, _ s: NSAttributedString) -> [String] {
            d.numbering.markers(in: s, trailing: nil).sorted { $0.key < $1.key }.map(\.value)
        }
        XCTAssertEqual(markers(d, s), ["1.", "a.", "b.", "2.", "•"])
        let saved = try d.data(content: s, trailing: d.trailing)
        XCTAssertFalse(try bodyXML(saved).contains("<w:ind"), "the indent comes from the list level")
        let again = try DocxDocument(data: saved)
        XCTAssertEqual(markers(again, again.content), ["1.", "a.", "b.", "2.", "•"])
        XCTAssertEqual(again.content.string, s.string)
        XCTAssertEqual(Numbering.format(28, "lowerLetter"), "bb")
        XCTAssertEqual(Numbering.format(1994, "upperRoman"), "MCMXCIV")
    }

    func testTableWithMergedCells() throws {
        let tc = { (pr: String, t: String) in "<w:tc><w:tcPr><w:tcW w:w=\"2000\" w:type=\"dxa\"/>\(pr)</w:tcPr><w:p><w:r><w:t>\(t)</w:t></w:r></w:p></w:tc>" }
        let body = "<w:tbl><w:tblPr><w:tblStyle w:val=\"X\"/><w:tblBorders><w:insideH w:val=\"single\" w:sz=\"8\"/></w:tblBorders></w:tblPr><w:tblGrid><w:gridCol w:w=\"2000\"/><w:gridCol w:w=\"2000\"/><w:gridCol w:w=\"2000\"/></w:tblGrid>"
            + "<w:tr><w:trPr><w:tblHeader/></w:trPr>" + tc("<w:gridSpan w:val=\"2\"/><w:shd w:val=\"clear\" w:fill=\"DDEEFF\"/>", "A") + tc("<w:vMerge w:val=\"restart\"/>", "B") + "</w:tr>"
            + "<w:tr>" + tc("", "C") + tc("", "D") + tc("<w:vMerge/>", "") + "</w:tr></w:tbl><w:p/>"
        let d = try DocxDocument(data: makeDocx(body))
        XCTAssertEqual(d.content.string, "A\nB\nC\nD\n")
        let b = try XCTUnwrap(d.content.attributes(at: 2, effectiveRange: nil).cell)
        XCTAssertEqual([b.rowSpan, b.startingColumn], [2, 2])
        XCTAssertEqual(b.width(for: .border, edge: .minY), 0)
        XCTAssertTrue(d.trailing.cell == nil)
        let saved = try d.resaved(), xml = try bodyXML(saved)
        for s in ["w:gridSpan w:val=\"2\"", "w:vMerge w:val=\"restart\"", "<w:vMerge/>", "DDEEFF", "<w:tblHeader", "w:tblStyle"] { XCTAssertTrue(xml.contains(s), s) }
        XCTAssertEqual(try bodyXML(DocxDocument(data: saved).resaved()), xml)
    }

    func testImagesAndLinks() throws {
        let d = DocxDocument.blank()
        let s = NSMutableAttributedString(string: "see ", attributes: d.trailing)
        var a = d.trailing
        a[.link] = URL(string: "https://example.com/?a=1&b=2")
        s.append(NSAttributedString(string: "a link", attributes: a))
        a[.link] = nil
        a[.attachment] = ImageAttachment.make(pngData(), name: "x.png", size: NSSize(width: 80, height: 40))
        a[.scImageAlt] = "Logo \"T\""
        s.append(NSAttributedString(string: "\u{FFFC}", attributes: a))
        var data = try d.data(content: s, trailing: [:])
        for _ in 0..<2 {   // saving again doesn't pile up copies
            let again = try DocxDocument(data: data)
            XCTAssertTrue(again.losses.isEmpty)
            XCTAssertEqual((again.content.attribute(.link, at: 5, effectiveRange: nil) as? URL)?.absoluteString, "https://example.com/?a=1&b=2")
            let last = again.content.attributes(at: again.content.length - 1, effectiveRange: nil)
            XCTAssertEqual((last[.attachment] as? NSTextAttachment)?.bounds.size, NSSize(width: 80, height: 40))
            XCTAssertEqual(last[.scImageAlt] as? String, "Logo \"T\"")
            data = try again.resaved()
            XCTAssertEqual(try OOXMLPackage(data: data).zip.names.filter { $0.contains("media/") }.count, 1)
        }
    }

    func testImagesKeepTheirOriginalFile() throws {
        let jpeg = try XCTUnwrap(NSBitmapImageRep(data: pngData(200, 100))?.representation(using: .jpeg, properties: [:]))
        let d = DocxDocument.blank()
        var a = d.trailing
        a[.attachment] = ImageAttachment.make(jpeg, name: "photo.jpg", size: nil)
        var data = try d.data(content: NSAttributedString(string: "\u{FFFC}", attributes: a), trailing: [:])
        data = try DocxDocument(data: data).resaved()
        XCTAssertEqual(try OOXMLPackage(data: data).zip["word/media/tianova1.jpg"], jpeg)
    }

    func testUnsupportedContentIsReportedAndHeadersSurvive() throws {
        let header = "<w:hdr xmlns:w=\"\(Templates.w)\"><w:p><w:r><w:t>Header</w:t></w:r></w:p></w:hdr>"
        let rel = Relationship(id: "rId9", type: OOXMLPackage.relationshipBase + "header", target: "header1.xml")
        let body = "<w:p><w:ins w:id=\"1\"><w:r><w:t>added</w:t></w:r></w:ins><w:del w:id=\"2\"><w:r><w:delText>removed</w:delText></w:r></w:del><w:r><w:footnoteReference w:id=\"2\"/></w:r></w:p>"
            + "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId9\"/><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:cols w:num=\"2\"/></w:sectPr>"
        let d = try DocxDocument(data: makeDocx(body, extra: [("word/header1.xml", header)], rels: [rel]))
        XCTAssertEqual(d.content.string, "added")
        XCTAssertEqual(d.losses, ["footnotes or endnotes", "tracked changes"])
        XCTAssertEqual(d.page.width, 612)
        d.page.width = 792; d.page.height = 612
        let saved = try d.resaved(), xml = try bodyXML(saved)
        XCTAssertTrue(xml.contains("r:id=\"rId9\"") && xml.contains("landscape") && xml.contains("<w:cols"))
        XCTAssertNotNil(try OOXMLPackage(data: saved).zip["word/header1.xml"])
        XCTAssertTrue(try OOXMLPackage(data: saved).relationships(of: "word/document.xml").contains(rel))
        XCTAssertEqual(try DocxDocument(data: saved).page, d.page)
    }

    /// Independent reader: macOS's Word importer.
    func testAppleImporterReadsOurFiles() throws {
        let d = DocxDocument.blank()
        var a = d.attributes(style: "Normal")
        RunProps(fontName: "Arial", size: 18, bold: true).apply(to: &a)   // that importer ignores styles.xml
        let s = NSAttributedString(string: "Café, naïve", attributes: a)
        let read = try NSAttributedString(data: d.data(content: s, trailing: [:]), options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        XCTAssertEqual(read.string.trimmingCharacters(in: .newlines), s.string)
        XCTAssertEqual((read.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize, 18)
    }
}
