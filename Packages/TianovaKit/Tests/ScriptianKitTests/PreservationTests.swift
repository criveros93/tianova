import AppKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

@MainActor
final class PreservationTests: XCTestCase {
    private var undo = UndoManager()
    private func editor(_ data: Data) throws -> Editor {
        undo = UndoManager()
        return Editor(document: try DocxDocument(data: data), undoManager: undo)
    }
    private func editor(_ body: String) throws -> Editor { try editor(makeDocx(body)) }
    private func p(_ s: String, _ pPr: String = "") -> String { "<w:p>\(pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>")\(s)</w:p>" }
    private func t(_ s: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(s)</w:t></w:r>" }
    private func fc(_ s: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(s)\"/></w:r>" }
    private func field(_ i: String, _ result: String) -> String { fc("begin") + "<w:r><w:instrText xml:space=\"preserve\">\(i)</w:instrText></w:r>" + fc("separate") + result + fc("end") }
    private func shown(_ e: Editor) -> String { e.storage.quote(NSRange(location: 0, length: e.storage.length)) }
    private func select(_ e: Editor, _ s: String) { e.text.setSelectedRange((e.storage.string as NSString).range(of: s)) }
    private func count(_ s: String, _ x: String) -> Int { s.components(separatedBy: x).count - 1 }

    /// Checks that nothing is reported as lost, that `parts` survive a save, and that saving again changes nothing.
    @discardableResult
    private func assertKept(_ data: Data, _ parts: [String], line: UInt = #line) throws -> String {
        let e = try editor(data)
        XCTAssertTrue(e.document.losses.isEmpty, "\(e.document.losses)", line: line)
        let saved = try e.data(), xml = try bodyXML(saved)
        for s in parts { XCTAssertTrue(xml.contains(s), "\(s)\n\(xml)", line: line) }
        // <a></a> and <a/> are the same thing.
        let normal = { (x: String) in x.replacingOccurrences(of: "<([\\w:]+)([^<>]*)></\\1>", with: "<$1$2/>", options: .regularExpression) }
        XCTAssertEqual(normal(try bodyXML(DocxDocument(data: saved).resaved())), normal(xml), line: line)
        return xml
    }

    func testFieldsKeepInstructionAndResult() throws {
        let nested = field(" IF \(1) = 1 ", field(" DATE ", t("today")))
        let xml = try assertKept(makeDocx(p(t("On ") + nested + t(" ok")) + p("<w:fldSimple w:instr=\" AUTHOR \">\(t("Ana"))</w:fldSimple>") + p(fc("begin") + "<w:r><w:instrText> XE \"word\" </w:instrText></w:r>" + fc("end") + t("x"))),
                                 [" DATE ", " AUTHOR ", "XE", "today"])
        XCTAssertEqual(count(xml, "\"begin\""), 4)
        XCTAssertEqual(count(xml, "\"end\""), 4)
        // An instruction holding another field is kept whole.
        let e = try editor(p(fc("begin") + "<w:r><w:instrText> IF </w:instrText></w:r>" + field(" PAGE ", t("7")) + "<w:r><w:instrText> = 1 </w:instrText></w:r>" + fc("separate") + t("yes") + fc("end")))
        XCTAssertEqual(shown(e), "yes")
        XCTAssertEqual(count(try bodyXML(e.data()), "\"begin\""), 2)
    }

    func testBrokenPairsAreNotWritten() throws {
        let e = try editor(p(t("a ") + field(" DATE ", t("today")) + t(" z")) + p("<w:bookmarkStart w:id=\"3\" w:name=\"here\"/>" + t("mark") + "<w:bookmarkEnd w:id=\"3\"/>"))
        // Remove the start of both.
        for name in [" DATE ", "here"] {
            let at = try XCTUnwrap(e.storage.opaqueMarks().first { $0.mark.name == name }).location
            XCTAssertTrue(e.edit(NSRange(location: at, length: 1), "x", replacement: NSAttributedString()))
        }
        let xml = try bodyXML(e.data())
        XCTAssertFalse(xml.contains("fldChar"), xml)
        XCTAssertFalse(xml.contains("bookmark"), xml)
        XCTAssertEqual(shown(e), "a today z\nmark")
        // Deleting the whole result deletes the field.
        let f = try editor(p(t("a ") + field(" DATE ", t("today"))))
        select(f, "today")
        f.text.insertText("", replacementRange: f.selection)
        XCTAssertFalse(try bodyXML(f.data()).contains("DATE"))
    }

    func testBookmarksLinksAndEffects() throws {
        let body = "<w:bookmarkStart w:id=\"1\" w:name=\"Überblick\"/>" + p(t("one")) + "<w:bookmarkEnd w:id=\"1\"/>"
            + p("<w:hyperlink w:anchor=\"Überblick\">\(t("go"))</w:hyperlink>" + "<w:r><w:rPr><w14:glow xmlns:w14=\"http://schemas.microsoft.com/office/word/2010/wordml\" w14:rad=\"5\"/></w:rPr><w:t>glow</w:t></w:r>")
        let data = try makeDocx(body)
        try assertKept(data, ["w:name=\"Überblick\"", "w:anchor=\"Überblick\"", "<w:bookmarkEnd w:id=\"1\"", "w14:rad"])
        let e = try editor(data)
        let link = try XCTUnwrap(e.storage.attribute(.link, at: (e.storage.string as NSString).range(of: "go").location, effectiveRange: nil))
        e.text.setSelectedRange(NSRange(location: e.storage.length, length: 0))
        XCTAssertTrue(e.textView(e.text, clickedOnLink: link, at: 0))
        XCTAssertEqual(e.selection, NSRange(location: 1, length: 0))
    }

    private let math = "xmlns:m=\"http://schemas.openxmlformats.org/officeDocument/2006/math\""
    func testEquationsAndPastingElsewhere() throws {
        let eq = "<m:oMath \(math)><m:sSup><m:e><m:r><m:t>x</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup><m:r><m:t>=</m:t></m:r><m:f><m:num><m:r><m:t>1</m:t></m:r></m:num><m:den><m:r><m:t>ab</m:t></m:r></m:den></m:f></m:oMath>"
        let data = try makeDocx(p(t("Let ") + eq) + p("<m:oMathPara \(math)>\(eq)</m:oMathPara>"))
        try assertKept(data, ["<m:sSup>", "<m:oMathPara"])
        XCTAssertEqual(OpaqueMark.equation(try XMLDocument(xmlString: eq).rootElement()!), "x^2=1/(ab)")
        let e = try editor(data), other = Editor(document: .blank(), undoManager: UndoManager())
        let copy = try XCTUnwrap(e.fragment(NSRange(location: 0, length: e.storage.length)))
        XCTAssertTrue(other.insert(fragment: copy))
        XCTAssertEqual(count(try bodyXML(other.data()), "<m:sSup>"), 2)
    }

    private let wp = "xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""
    private func rel(_ id: String, _ kind: String, _ target: String) -> Relationship { Relationship(id: id, type: OOXMLPackage.relationshipBase + kind, target: target) }

    func testImagesKeepPositionAndCropAndNewOnesDoNotClash() throws {
        let picture = "<w:r><w:drawing \(wp)><wp:anchor behindDoc=\"1\"><wp:positionH relativeFrom=\"page\"><wp:posOffset>99</wp:posOffset></wp:positionH><wp:extent cx=\"508000\" cy=\"254000\"/><wp:docPr id=\"1\" name=\"P\"/><a:graphic><a:graphicData uri=\"x\"><pic:pic><pic:blipFill><a:blip r:embed=\"rIdTianovaM1\"/><a:srcRect l=\"25000\"/></pic:blipFill><pic:spPr/></pic:pic></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>"
        var pkg = try OOXMLPackage(data: makeDocx(p(picture + t("x")), rels: [rel("rIdTianovaM1", "image", "media/tianova1.png")]))
        pkg.zip["word/media/tianova1.png"] = pngData()
        let data = pkg.zip.serialized()
        try assertKept(data, ["<wp:anchor", "posOffset>99<", "srcRect"])

        let e = try editor(data)
        XCTAssertEqual((e.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)?.bounds.size, NSSize(width: 40, height: 20))
        e.text.setSelectedRange(NSRange(location: e.storage.length, length: 0))
        let second = pngData(10, 10)
        XCTAssertTrue(e.insertImage(second, name: "b.png"))
        let saved = try OOXMLPackage(data: e.data())
        let images = try saved.relationships(of: "word/document.xml").filter { $0.kind == "image" }
        XCTAssertEqual(Set(images.map(\.id)).count, 2)
        XCTAssertEqual(images.map { saved.zip["word/" + $0.target] }, [pngData(), second])
        // Without the image, its file goes too.
        e.text.setSelectedRange(NSRange(location: 0, length: e.storage.length))
        e.text.insertText("gone", replacementRange: e.selection)
        XCTAssertFalse(try OOXMLPackage(data: e.data()).zip.names.contains { $0.contains("media") })
    }

    func testShapesAndChartsKeepTheirParts() throws {
        let chart = "<w:r><w:drawing \(wp)><wp:inline><wp:extent cx=\"2540000\" cy=\"1270000\"/><wp:docPr id=\"4\" name=\"C\"/><a:graphic><a:graphicData uri=\"c\"><c:chart xmlns:c=\"http://schemas.openxmlformats.org/drawingml/2006/chart\" r:id=\"rId50\"/></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
        let box = "<w:r><w:pict><v:shape xmlns:v=\"urn:schemas-microsoft-com:vml\" style=\"position:absolute;width:90pt;height:30pt\"><v:fill r:id=\"rId51\"/><v:textbox><w:txbxContent>\(p(t("Inside")))</w:txbxContent></v:textbox></v:shape></w:pict></w:r>"
        var pkg = try OOXMLPackage(data: makeDocx(p(chart) + p(box + t("after")), extra: [("word/charts/chart1.xml", "<c/>")],
                                                  rels: [rel("rId50", "chart", "charts/chart1.xml"), rel("rId51", "image", "media/fill.png")]))
        pkg.zip["word/media/fill.png"] = pngData()
        let data = pkg.zip.serialized()
        try assertKept(data, ["<c:chart", "Inside", "r:id=\"rId51\""])
        let e = try editor(data), saved = try OOXMLPackage(data: e.data())
        XCTAssertNotNil(saved.zip["word/charts/chart1.xml"])
        XCTAssertNotNil(saved.zip["word/media/fill.png"])
        XCTAssertEqual(Set(try saved.relationships(of: "word/document.xml").map(\.id)).isSuperset(of: ["rId50", "rId51"]), true)
        // Copies work in the same document and are left out of others.
        let copy = try XCTUnwrap(e.fragment(NSRange(location: 0, length: 1)))
        let other = Editor(document: .blank(), undoManager: UndoManager())
        XCTAssertTrue(other.insert(fragment: copy))
        XCTAssertFalse(try bodyXML(other.data()).contains("chart"))
        XCTAssertTrue(e.insert(fragment: copy))
        XCTAssertEqual(count(try bodyXML(e.data()), "<c:chart"), 2)
    }

    func testContentControls() throws {
        func sdt(_ pr: String, _ c: String) -> String { "<w:sdt><w:sdtPr>\(pr)</w:sdtPr><w:sdtContent>\(c)</w:sdtContent></w:sdt>" }
        let body = p(t("Name: ") + sdt("<w:tag w:val=\"name\"/><w:showingPlcHdr/>", t("Click here")) + t(".")) + sdt("<w:tag w:val=\"block\"/>", p(t("first")) + "<w:tbl><w:tblGrid><w:gridCol w:w=\"3000\"/></w:tblGrid><w:tr><w:tc>\(p(t("cell")))</w:tc></w:tr></w:tbl>" + p(t("last"))) + p(t("end"))
        let data = try makeDocx(body)
        let xml = try assertKept(data, ["showingPlcHdr", "w:val=\"block\""])
        XCTAssertNotNil(xml.range(of: "<w:sdt><w:sdtPr><w:tag w:val=\"block\".*?<w:p>.*?last</w:t></w:r></w:p></w:sdtContent></w:sdt><w:p>", options: .regularExpression), xml)
        let e = try editor(data)
        select(e, "Click here")
        e.text.insertText("Ana", replacementRange: e.selection)
        let edited = try bodyXML(e.data())
        XCTAssertTrue(edited.contains("w:val=\"name\""))
        XCTAssertFalse(edited.contains("showingPlcHdr"), "typed text is not a placeholder")
        // Joining the paragraphs around a control still gives well-formed XML.
        for s in ["first", "end"] {
            e.text.setSelectedRange(NSRange(location: (e.storage.string as NSString).range(of: s).location, length: 0))
            e.text.deleteBackward(nil)
            _ = try e.data()
        }
    }

    func testNestedTables() throws {
        func table(_ c: String) -> String { "<w:tbl><w:tblPr><w:tblpPr w:tblpX=\"5\"/></w:tblPr><w:tblGrid><w:gridCol w:w=\"4000\"/></w:tblGrid><w:tr><w:tc>\(c)</w:tc></w:tr></w:tbl>" }
        let xml = try assertKept(makeDocx(table(table(p(t("deep"))) + p("")) + p(t("after"))), ["deep", "w:tblpX"])
        XCTAssertEqual(count(xml, "<w:tbl>"), 2)
        XCTAssertNotNil(xml.range(of: "</w:tbl><w:p[^>]*?(/>|>.*?</w:p>)</w:tc>", options: .regularExpression), xml)
    }

    func testSections() throws {
        let first = "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId70\"/><w:pgSz w:w=\"16838\" w:h=\"11906\" w:orient=\"landscape\"/></w:sectPr>"
        let last = "<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/></w:sectPr>"
        let header = "<w:hdr xmlns:w=\"\(Templates.w)\">\(p(t("Inherited")))</w:hdr>"
        let make = { (type: String) in
            try makeDocx(self.p(self.t("one")) + self.p(self.t("two"), first) + self.p(self.t("three")) + last.replacingOccurrences(of: "<w:pgSz", with: type + "<w:pgSz"),
                         extra: [("word/header9.xml", header)], rels: [self.rel("rId70", "header", "header9.xml")])
        }
        let data = try make("")
        let xml = try assertKept(data, ["w:orient=\"landscape\"", "r:id=\"rId70\""])
        XCTAssertEqual(count(xml, "<w:sectPr"), 2)
        let e = try editor(data)
        XCTAssertEqual(e.pagesView.pageCount, 2)
        XCTAssertEqual(e.pageIndex(at: e.storage.length - 1), 1)
        XCTAssertEqual(e.document.headerFooters.text(.header, page: 0, count: 1)?.string, "Inherited")
        XCTAssertEqual(try editor(make("<w:type w:val=\"continuous\"/>")).pagesView.pageCount, 1)
        // A new line at the end of a section doesn't repeat the break.
        e.text.setSelectedRange(NSRange(location: 7, length: 0))
        e.text.insertNewline(nil)
        e.text.insertText("more", replacementRange: e.selection)
        XCTAssertEqual(count(try bodyXML(e.data()), "<w:sectPr"), 2)
        XCTAssertEqual(e.pagesView.pageCount, 2)
    }

    func testEndnotes() throws {
        let notes = (1...2).map { "<w:endnote w:id=\"\($0)\">\(p("<w:r><w:endnoteRef/></w:r>" + t(" Note \($0)")))</w:endnote>" }.joined()
        let data = try makeDocx(p(t("a") + "<w:r><w:endnoteReference w:id=\"2\"/></w:r>" + t("b") + "<w:r><w:endnoteReference w:id=\"1\"/></w:r>"),
                                extra: [("word/endnotes.xml", "<w:endnotes xmlns:w=\"\(Templates.w)\">\(notes)</w:endnotes>")], rels: [rel("rId60", "endnotes", "endnotes.xml")])
        try assertKept(data, ["<w:endnoteReference w:id=\"2\"", "<w:endnoteReference w:id=\"1\""])
        let e = try editor(data)
        XCTAssertEqual(e.pagesView.pageCount, 2)
        XCTAssertEqual(e.storage.footnoteMarks(endnotes: true).map(\.mark.label), ["i", "ii"])
        let text = try XCTUnwrap(PDFDocumentText(e.pdf()))
        XCTAssertTrue(text.contains("i Note 2") && text.contains("ii Note 1"), text)
        e.text.setSelectedRange(NSRange(location: 0, length: e.storage.length))
        e.text.insertText("x", replacementRange: e.selection)
        XCTAssertEqual(e.pagesView.pageCount, 1)
    }

    func testMarksStayOutOfTheWay() throws {
        let e = try editor(p(t("one")) + p("<w:bookmarkStart w:id=\"1\" w:name=\"b\"/>" + t("two") + "<w:bookmarkEnd w:id=\"1\"/>", "<w:pStyle w:val=\"Heading1\"/>"))
        XCTAssertEqual(e.storage.length, 9)
        // Return after a heading gives a normal paragraph, wherever the mark is.
        e.text.setSelectedRange(NSRange(location: 8, length: 0))
        e.text.insertNewline(nil)
        XCTAssertEqual(e.status.styleLabel, "Normal")
        undo.undo()
        // Backspace joins paragraphs without touching the mark.
        e.text.setSelectedRange(NSRange(location: 5, length: 0))
        e.text.deleteBackward(nil)
        XCTAssertEqual(shown(e), "onetwo")
        XCTAssertEqual(e.storage.opaqueMarks().count, 2)
        // One key press crosses a mark.
        e.text.setSelectedRange(NSRange(location: 2, length: 0))
        e.text.moveRight(nil); e.text.moveRight(nil)
        e.text.insertText("|", replacementRange: e.selection)
        XCTAssertEqual(shown(e), "onet|wo")
    }

    func testLineOfOnlyMarksKeepsItsHeight() throws {
        let plain = try editor(p(t("a")) + p("") + p(t("b"))), marked = try editor(p(t("a")) + p("<w:bookmarkStart w:id=\"1\" w:name=\"b\"/><w:bookmarkEnd w:id=\"1\"/>") + p(t("b")))
        func y(_ e: Editor) -> CGFloat { e.layout.lineFragmentRect(forGlyphAt: e.layout.numberOfGlyphs - 1, effectiveRange: nil).minY }
        XCTAssertEqual(y(plain), y(marked), accuracy: 0.5)
    }

    /// Files written by Word separate words this way all the time.
    func testSpacesOnTheirOwnSurvive() throws {
        let e = try editor(p(t("a") + t(" ") + "<w:r><w:rPr><w:b/></w:rPr><w:t>b</w:t></w:r>" + t("  ") + t("c")))
        XCTAssertEqual(e.storage.string, "a b  c")
        XCTAssertEqual(try DocxDocument(data: e.data()).content.string, "a b  c")
    }

    func testLettersTallerThanThePageDoNotHang() throws {
        let e = try editor(p("<w:r><w:rPr><w:sz w:val=\"3276\"/></w:rPr><w:t>作業中の文書には</w:t></w:r>") + p(t("after")))
        XCTAssertTrue(try bodyXML(e.data()).contains("w:val=\"3276\""))
        var small = PageSetup()
        small.height = 200
        e.setPage(small)
        XCTAssertLessThan(e.pagesView.pageCount, 20)
        e.text.setSelectedRange(NSRange(location: 0, length: 8))
        e.text.insertText("x", replacementRange: e.selection)
        e.setPage(PageSetup())
        XCTAssertGreaterThanOrEqual(e.pageIndex(at: e.storage.length - 1), 0)
    }

    func testFormattingBeyondWhatIsShown() throws {
        let rPr = "<w:rPr><w:rFonts w:asciiTheme=\"minorHAnsi\" w:cstheme=\"minorBidi\"/><w:b/><w:bCs/><w:color w:val=\"8496B0\" w:themeColor=\"text2\"/><w:sz w:val=\"24\"/><w:szCs w:val=\"30\"/></w:rPr>"
        let body = p("<w:r>\(rPr)<w:t>word</w:t></w:r><w:r><w:ptab w:relativeTo=\"margin\" w:alignment=\"right\" w:leader=\"dot\"/></w:r>" + t("5"), "<w:ind w:firstLine=\"420\" w:firstLineChars=\"200\"/>")
        let kept = ["w:cstheme=\"minorBidi\"", "<w:bCs", "w:themeColor=\"text2\"", "<w:szCs w:val=\"30\"", "w:firstLineChars", "<w:ptab"]
        try assertKept(makeDocx(body), kept)
        let e = try editor(body)
        e.text.setSelectedRange(NSRange(location: 0, length: 4))
        e.formatRuns("Color") { $0.color = "FF0000"; $0.size = 20 }
        let xml = try bodyXML(e.data())
        for s in ["themeColor", "w:val=\"30\""] { XCTAssertFalse(xml.contains(s), s) }
        for s in ["cstheme", "<w:bCs", "<w:color w:val=\"FF0000\"", "<w:szCs w:val=\"40\""] { XCTAssertTrue(xml.contains(s), s) }
    }

    func testControlsAroundCells() throws {
        let cell = { (s: String) in "<w:tc>\(self.p(self.t(s)))</w:tc>" }
        let body = "<w:tbl><w:tblGrid><w:gridCol w:w=\"3000\"/><w:gridCol w:w=\"3000\"/></w:tblGrid><w:tr>\(cell("one"))<w:sdt><w:sdtPr><w:tag w:val=\"x\"/><w:showingPlcHdr/></w:sdtPr><w:sdtContent>\(cell("two"))</w:sdtContent></w:sdt></w:tr></w:tbl>" + p("")
        let xml = try assertKept(makeDocx(body), ["w:val=\"x\"", "showingPlcHdr"])
        XCTAssertNotNil(xml.range(of: "<w:sdtContent><w:tc>.*two.*</w:tc></w:sdtContent></w:sdt></w:tr>", options: .regularExpression), xml)
        let e = try editor(body)
        select(e, "two")
        e.text.insertText("new", replacementRange: e.selection)
        XCTAssertFalse(try bodyXML(e.data()).contains("showingPlcHdr"))
    }

    // MARK: Table of contents

    func testTableOfContents() throws {
        let h = { (n: Int, s: String) in self.p(self.t(s), "<w:pStyle w:val=\"Heading\(n)\"/>") }, page = "<w:r><w:br w:type=\"page\"/></w:r>"
        let e = try editor(p(t("Intro")) + h(1, "Alpha") + h(2, "Beta") + p(page + t("x")) + h(1, "Gamma"))
        e.setTracking(true)
        e.text.setSelectedRange(NSRange(location: 0, length: 0))
        e.insertTableOfContents()
        XCTAssertTrue(e.changes.isEmpty, "generated text is not a tracked change")
        XCTAssertTrue(shown(e).hasPrefix("Alpha\t1\nBeta\t1\nGamma\t2\n\nIntro"), shown(e))
        let xml = try bodyXML(e.data())
        XCTAssertEqual(count(xml, "<w:bookmarkStart"), 3)
        XCTAssertEqual(count(xml, "PAGEREF _Toc"), 3)
        for s in ["TOC \\o &quot;1-3&quot;", "w:leader=\"dot\"", "<w:pStyle w:val=\"TOC2\"", "w:anchor=\"_Toc"] { XCTAssertTrue(xml.contains(s) || xml.contains(s.replacingOccurrences(of: "&quot;", with: "\"")), s) }
        // Read back and updated after an edit.
        let again = try editor(e.data())
        XCTAssertTrue(again.document.losses.isEmpty)
        XCTAssertTrue(again.hasTableOfContents)
        let at = (again.storage.string as NSString).range(of: "Gamma", options: .backwards)
        again.text.insertText("Delta", replacementRange: at)
        again.updateTablesOfContents()
        XCTAssertTrue(shown(again).contains("Delta\t2\n"), shown(again))
        XCTAssertFalse(shown(again).components(separatedBy: "\n\n")[0].contains("Gamma"), "deleted text stays out")
        undo.undo(); undo.undo()
        XCTAssertTrue(shown(again).contains("Gamma\t2"))
    }

    func testContentsWithoutHeadingsAndOptions() throws {
        let e = try editor(p(t("text")))
        e.insertTableOfContents()
        XCTAssertTrue(shown(e).hasPrefix("No headings found.\n\ntext"), shown(e))
        undo.undo()
        XCTAssertEqual(shown(e), "text")
        XCTAssertNil(ContentsOptions(" TOC \\h \\z \\c \"Figure\" "))
        XCTAssertNil(ContentsOptions(" PAGEREF x "))
        let o = try XCTUnwrap(ContentsOptions(" TOC \\o \"2-3\" \\n \\t \"Appendix,1\" "))
        XCTAssertEqual([o.level(ofStyleNamed: "heading 1"), o.level(ofStyleNamed: "Heading 2"), o.level(ofStyleNamed: "Appendix")], [nil, 2, 1])
        XCTAssertFalse(o.showsPages)
    }

    func testLongTableOfContentsShiftsPages() throws {
        let body = (1...120).map { p(t("Chapter \($0)"), "<w:pStyle w:val=\"Heading1\"/><w:pageBreakBefore/>") }.joined()
        let e = try editor(body)
        let start = Date()
        e.insertTableOfContents()
        print("TOC 120", Date().timeIntervalSince(start))
        let location = (e.storage.string as NSString).range(of: "Chapter 120", options: .backwards).location
        XCTAssertTrue(shown(e).contains("Chapter 120\t\(e.pageIndex(at: location) + 1)\n"))
        XCTAssertGreaterThan(e.pageIndex(at: location), 120)
    }
}

import PDFKit
func PDFDocumentText(_ data: Data) -> String? { PDFDocument(data: data)?.string }
