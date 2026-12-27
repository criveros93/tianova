import AppKit
import PDFKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

@MainActor
final class HeaderFooterTests: XCTestCase {
    private let all = HeaderFooterSlot(kind: .footer, pages: .all), top = HeaderFooterSlot(kind: .header, pages: .all)

    /// A document with a Word-style footer: gallery control, complex field and cached result.
    private func wordDocument(_ sect: String = "", extraFooter: String = "") throws -> Data {
        let footer = "<w:ftr xmlns:w=\"\(Templates.w)\"><w:sdt><w:sdtPr><w:docPartObj/></w:sdtPr><w:sdtContent><w:p><w:pPr><w:jc w:val=\"center\"/></w:pPr>"
            + "<w:r><w:t xml:space=\"preserve\">Page </w:t></w:r><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r><w:r><w:instrText xml:space=\"preserve\"> PAGE  </w:instrText></w:r><w:r><w:instrText>\\* MERGEFORMAT</w:instrText></w:r>"
            + "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r><w:r><w:t>7</w:t></w:r><w:r><w:fldChar w:fldCharType=\"end\"/></w:r><w:r><w:t xml:space=\"preserve\"> of </w:t></w:r><w:fldSimple w:instr=\" NUMPAGES \"><w:r><w:t>9</w:t></w:r></w:fldSimple></w:p></w:sdtContent></w:sdt>\(extraFooter)</w:ftr>"
        let rel = Relationship(id: "rId9", type: OOXMLPackage.relationshipBase + "footer", target: "footer1.xml")
        return try makeDocx("<w:p><w:r><w:t>one</w:t><w:br w:type=\"page\"/><w:t>two</w:t></w:r></w:p><w:sectPr><w:footerReference w:type=\"default\" r:id=\"rId9\"/><w:pgSz w:w=\"11906\" w:h=\"16838\"/>\(sect)<w:docGrid/></w:sectPr>",
                            extra: [("word/footer1.xml", footer)], rels: [rel])
    }
    private func editor(_ data: Data? = nil) throws -> (Editor, UndoManager) {
        let u = UndoManager()
        return (Editor(document: try data.map(DocxDocument.init(data:)) ?? .blank(), undoManager: u), u)
    }
    private func part(_ data: Data, _ name: String) throws -> String {
        String(decoding: try XCTUnwrap(OOXMLPackage(data: data).zip[name], name), as: UTF8.self)
    }

    func testReadsWordPageFields() throws {
        let d = try DocxDocument(data: wordDocument())
        XCTAssertTrue(d.losses.isEmpty)
        XCTAssertEqual(d.headerFooters.slots[all]?.losses, [])
        XCTAssertEqual(d.headerFooters.text(.footer, page: 1, count: 12)?.string, "Page 2 of 12")
        XCTAssertNil(d.headerFooters.text(.header, page: 0, count: 1))
    }

    func testUntouchedFooterIsSavedVerbatim() throws {
        let data = try wordDocument()
        XCTAssertEqual(try part(DocxDocument(data: data).resaved(), "word/footer1.xml"), try part(data, "word/footer1.xml"))
    }

    func testNumberStartAndFirstPage() throws {
        let d = try DocxDocument(data: wordDocument("<w:pgNumType w:start=\"5\"/><w:titlePg/>"))
        XCTAssertNil(d.headerFooters.text(.footer, page: 0, count: 2))
        XCTAssertEqual(d.headerFooters.text(.footer, page: 1, count: 2)?.string, "Page 6 of 2")
        d.headerFooters.differentFirstPage = false
        XCTAssertFalse(try bodyXML(d.resaved()).contains("titlePg"))
        XCTAssertEqual(PageField.value("PAGE \\* roman", page: 4, count: 9), "iv")
    }

    func testInsertPageNumberUndoAndSave() throws {
        let (e, undo) = try editor()
        e.insertPageNumber(.footer, alignment: "center")
        let data = try e.data(), xml = try bodyXML(data)
        XCTAssertTrue(xml.contains("<w:footerReference") && xml.contains("r:id="))
        XCTAssertTrue(try part(data, "word/footerTianova-default.xml").contains("<w:fldSimple w:instr=\" PAGE \""))
        // Save, reopen, add another line and save again: still a single footer.
        let (again, _) = try editor(data)
        XCTAssertEqual(again.document.headerFooters.text(.footer, page: 2, count: 3)?.string, "3")
        again.insertPageNumber(.footer, alignment: "right")
        let second = try again.data()
        XCTAssertEqual(try DocxDocument(data: second).headerFooters.text(.footer, page: 0, count: 1)?.string, "1\n1")
        XCTAssertEqual(try bodyXML(second).components(separatedBy: "<w:footerReference").count, 2)
        undo.undo()
        XCTAssertFalse(try bodyXML(e.data()).contains("footerReference"))
    }

    func testImagesInHeaderAndBodyDoNotCollide() throws {
        let (e, _) = try editor()
        e.insertImage(pngData(30, 30), name: "a.png")
        var a = e.document.headerFooterAttributes(.header)
        a[.attachment] = ImageAttachment.make(pngData(50, 10), name: "b.png", size: nil)
        var h = e.document.headerFooters
        h.slots[top] = HeaderFooterContent(text: NSAttributedString(string: "\u{FFFC}", attributes: a), trailing: [:], edited: true)
        e.setHeaderFooters(h, "x")
        var data = try e.data()
        for _ in 0..<2 {
            let d = try DocxDocument(data: data)
            let image = d.headerFooters.slots[top]?.text.attribute(.attachment, at: 0, effectiveRange: nil) as? ImageAttachment
            XCTAssertEqual(image?.original, pngData(50, 10))
            d.headerFooters.slots[top]?.edited = true
            data = try d.resaved()
            XCTAssertEqual(try OOXMLPackage(data: data).zip.names.filter { $0.contains("media/") }.count, 2)
        }
    }

    func testPDFShowsNumbersAndTallHeaderPushesBody() throws {
        let (e, _) = try editor(wordDocument())
        let pdf = try XCTUnwrap(PDFDocument(data: e.pdf()))
        XCTAssertEqual(pdf.pageCount, 2)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("Page 2 of 2") ?? false, pdf.page(at: 1)?.string ?? "")
        let before = e.pagesView.textRect(0).minY
        var h = e.document.headerFooters
        h.slots[top] = HeaderFooterContent(text: NSAttributedString(string: "a\nb\nc\nd\ne\nf", attributes: e.document.headerFooterAttributes(.header)), trailing: [:], edited: true)
        e.setHeaderFooters(h, "x")
        XCTAssertGreaterThan(e.pagesView.textRect(0).minY, before)
        XCTAssertEqual(e.text.frame.minY, e.pagesView.textRect(0).minY)
    }

    func testSheetModel() throws {
        let d = try DocxDocument(data: wordDocument(extraFooter: "<w:p><w:r><w:pict/></w:r></w:p>"))
        let m = HeaderFooterModel(document: d, slot: all)
        XCTAssertEqual(m.losses, ["shapes, charts or objects"])
        XCTAssertNil(m.result, "opening the sheet changes nothing")
        m.differentFirstPage = true
        XCTAssertEqual(m.slot.pages, .first)
        m.text.insertText("Cover ", replacementRange: NSRange(location: 0, length: 0))
        m.insertField("PAGE")
        m.text.insertText("!", replacementRange: m.text.selectedRange())
        m.show(.all)
        d.headerFooters = try XCTUnwrap(m.result)
        let again = try DocxDocument(data: d.resaved())
        XCTAssertEqual(again.headerFooters.text(.footer, page: 0, count: 2)?.string, "Cover 1!")
        XCTAssertTrue(again.headerFooters.text(.footer, page: 1, count: 2)?.string.hasPrefix("Page 2 of 2") ?? false)
        XCTAssertNotNil(try OOXMLPackage(data: d.resaved()).xml("word/footer1.xml")?.rootElement()?.descendants("pict").first, "the footer that was not edited stays intact")
    }
}
