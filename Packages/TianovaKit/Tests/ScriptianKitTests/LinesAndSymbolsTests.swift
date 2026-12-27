import AppKit
import PDFKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

@MainActor
final class LinesAndSymbolsTests: XCTestCase {
    private var undo = UndoManager()
    private func editor(_ data: Data) throws -> Editor {
        undo = UndoManager()
        return Editor(document: try DocxDocument(data: data), undoManager: undo)
    }
    private func editor(_ body: String) throws -> Editor { try editor(makeDocx(body)) }
    private func p(_ s: String, _ pPr: String = "") -> String { "<w:p><w:pPr>\(pPr)</w:pPr>\(s)</w:p>" }
    private func t(_ s: String) -> String { "<w:r><w:t xml:space=\"preserve\">\(s)</w:t></w:r>" }
    private func border(_ sides: String...) -> String {
        "<w:pBdr>" + sides.map { "<w:\($0) w:val=\"single\" w:sz=\"16\" w:space=\"4\" w:color=\"FF0000\"/>" }.joined() + "</w:pBdr>"
    }

    /// Extent of everything of a color on the first page, in points from its top left corner.
    private func extent(_ e: Editor, _ hex: String = "FF0000", tolerance: CGFloat = 70) throws -> NSRect? {
        let page = try XCTUnwrap(PDFDocument(data: e.pdf())?.page(at: 0)), size = page.bounds(for: .mediaBox).size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        page.draw(with: .mediaBox, to: NSGraphicsContext.current!.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        let want = NSColor(hex: hex)!, data = rep.bitmapData!
        var r: NSRect?
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let q = data + y * rep.bytesPerRow + x * 4
                let near = { (v: UInt8, c: CGFloat) in abs(CGFloat(v) - c * 255) < tolerance }
                guard near(q[0], want.redComponent), near(q[1], want.greenComponent), near(q[2], want.blueComponent) else { continue }
                let dot = NSRect(x: x, y: y, width: 1, height: 1)
                r = r?.union(dot) ?? dot
            }
        }
        return r
    }

    func testBordersAreDrawnAcrossTheColumn() throws {
        let line = try XCTUnwrap(extent(editor(p(t("a"), border("bottom")) + p(t("b")))))
        XCTAssertEqual(line.minX, 72, accuracy: 2)
        XCTAssertEqual(line.width, 451, accuracy: 3)
        XCTAssertLessThan(line.height, 5)
        // Also when the paragraph is empty, or is the empty end of the document.
        for body in [p("", border("bottom")) + p(t("b")), p(t("a")) + p("", border("bottom"))] {
            XCTAssertEqual(try XCTUnwrap(extent(editor(body))).width, 451, accuracy: 3, body)
        }
        // A frame reaches into the margins, and equal neighbors share it.
        let box = border("top", "left", "bottom", "right")
        let one = try XCTUnwrap(extent(editor(p(t("a"), box) + p(t("c"))))), two = try XCTUnwrap(extent(editor(p(t("a"), box) + p(t("b"), box) + p(t("c")))))
        XCTAssertLessThan(one.minX, 69)
        XCTAssertGreaterThan(one.maxX, 526)
        XCTAssertEqual(two.height, one.height + 23, accuracy: 8)
    }

    func testBordersAndShadingRoundTrip() throws {
        let e = try editor(p(t("a"), "<w:pBdr><w:bottom w:val=\"double\" w:sz=\"6\" w:space=\"1\" w:color=\"auto\" w:themeColor=\"accent1\"/></w:pBdr><w:shd w:val=\"pct10\" w:color=\"auto\" w:fill=\"DDEEFF\"/>"))
        XCTAssertTrue(e.document.losses.isEmpty)
        var xml = try bodyXML(e.data())
        for s in ["w:themeColor=\"accent1\"", "w:val=\"double\"", "pct10"] { XCTAssertTrue(xml.contains(s), s) }
        e.setParagraph("Borders") { $0.borders = .box }
        xml = try bodyXML(e.data())
        XCTAssertFalse(xml.contains("double"))
        XCTAssertTrue(xml.contains("<w:left w:val=\"single\" w:sz=\"6\" w:space=\"4\""), xml)
        XCTAssertEqual(ParaProps(try DocxDocument(data: e.data()).content.attributes(at: 0, effectiveRange: nil)).borders, .box)
        e.setParagraph("Borders") { $0.borders = Borders() }
        XCTAssertFalse(try bodyXML(e.data()).contains("pBdr"))
    }

    func testBordersOfAStyleCanBeRemoved() throws {
        let styles = Templates.styles.replacingOccurrences(of: "<w:pPr><w:keepNext/>", with: "<w:pPr><w:keepNext/>" + border("bottom"))
        let e = try editor(makeDocx(p(t("Heading"), "<w:pStyle w:val=\"Heading1\"/>") + p(t("x")), styles: styles))
        XCTAssertNotNil(try extent(e))
        XCTAssertFalse(try bodyXML(e.data()).contains("pBdr"))
        e.setParagraph("Borders") { $0.borders = Borders() }
        XCTAssertNil(try extent(e))
        XCTAssertNil(try extent(editor(e.data())))
    }

    private let vml = "xmlns:v=\"urn:schemas-microsoft-com:vml\" xmlns:o=\"urn:schemas-microsoft-com:office:office\""
    private var rule: String { "<w:r><w:pict><v:rect \(vml) style=\"width:0;height:2pt\" o:hrstd=\"t\" o:hr=\"t\" fillcolor=\"red\" stroked=\"f\"/></w:pict></w:r>" }
    private func shape(_ y: Int) -> String {
        "<w:r><w:drawing xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:wps=\"http://schemas.microsoft.com/office/word/2010/wordprocessingShape\"><wp:anchor><wp:positionH relativeFrom=\"page\"><wp:posOffset>0</wp:posOffset></wp:positionH><wp:positionV relativeFrom=\"page\"><wp:posOffset>\(y * 12_700)</wp:posOffset></wp:positionV><wp:extent cx=\"7560000\" cy=\"0\"/><a:graphic><a:graphicData uri=\"w\"><wps:wsp><wps:cNvCnPr/><wps:spPr><a:xfrm><a:ext cx=\"7560000\" cy=\"0\"/></a:xfrm><a:prstGeom prst=\"line\"/><a:ln w=\"25400\"><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill></a:ln></wps:spPr></wps:wsp></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>"
    }

    func testRulesAndLineShapes() throws {
        for body in [p(rule), p(t("text before") + rule)] {
            let e = try editor(body)
            XCTAssertEqual(try XCTUnwrap(extent(e)).width, 451, accuracy: 4)
            XCTAssertTrue(try bodyXML(e.data()).contains("o:hrstd"))
        }
        // From edge to edge of the page, 200 points down.
        let line = try XCTUnwrap(extent(editor(p(t("a")) + p(t("b") + shape(200)))))
        XCTAssertGreaterThan(line.width, 590)
        XCTAssertEqual(line.midY, 200, accuracy: 2)
    }

    func testLinesInHeaders() throws {
        let sect = "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId70\"/><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1440\" w:left=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:header=\"708\" w:footer=\"708\"/></w:sectPr>"
        for content in [p("", border("bottom")), p(t("Title"), border("bottom")), p(shape(60)), p(rule)] {
            let e = try editor(makeDocx(p(t("a")) + sect, extra: [("word/header9.xml", "<w:hdr xmlns:w=\"\(Templates.w)\">\(content)</w:hdr>")],
                                        rels: [Relationship(id: "rId70", type: OOXMLPackage.relationshipBase + "header", target: "header9.xml")]))
            let line = try XCTUnwrap(extent(e), content)
            XCTAssertGreaterThan(line.width, 440)
            XCTAssertLessThan(line.maxY, 72)
            // Editing the header keeps it.
            var h = e.document.headerFooters
            let slot = HeaderFooterSlot(kind: .header, pages: .all)
            XCTAssertEqual(h.slots[slot]?.losses, [])
            h.slots[slot]?.edited = true
            e.setHeaderFooters(h, "x")
            XCTAssertNotNil(try extent(editor(e.data())), content)
        }
    }

    func testSymbolFonts() throws {
        XCTAssertEqual(["A", "a", "z", "\u{F0E5}", "\u{F0B7}", "\u{F0FE}"].map { SymbolRef.display($0, font: "Symbol") }, ["Α", "α", "ζ", "∑", "•", "⎭"])
        XCTAssertNil(SymbolRef.display("a", font: "Arial"))
        let sym = "<w:r><w:sym w:font=\"Symbol\" w:char=\"F061\"/><w:sym w:font=\"Symbol\" w:char=\"F061\"/><w:sym w:font=\"Wingdings\" w:char=\"F0FC\"/></w:r>"
        let e = try editor(p(sym + "<w:r><w:rPr><w:rFonts w:ascii=\"Wingdings\" w:hAnsi=\"Wingdings\"/></w:rPr><w:t>lü</w:t></w:r>" + t("end")))
        XCTAssertEqual(e.storage.string, "αα\u{F0FC}\u{F06C}\u{F0FC}end")
        let xml = try bodyXML(e.data())
        XCTAssertEqual(xml.components(separatedBy: "w:char=\"F061\"").count, 3)
        XCTAssertTrue(xml.contains("w:char=\"F0FC\"") && xml.contains(">l<") && xml.contains(">ü<"), xml)
        // What is typed next to a symbol is ordinary text.
        e.text.setSelectedRange(NSRange(location: 1, length: 0))
        e.text.insertText("α", replacementRange: e.selection)
        XCTAssertTrue(try bodyXML(e.data()).contains(">α<"))
    }

    func testInsertingLines() throws {
        // In the middle, at the end, and on an empty paragraph.
        for (body, at) in [(p(t("one")) + p(t("two")), 1), (p(t("one")), 3), (p(""), 0)] {
            let e = try editor(body), before = e.storage.string
            e.text.setSelectedRange(NSRange(location: at, length: 0))
            e.insertHorizontalLine()
            XCTAssertEqual(try XCTUnwrap(extent(e, "000000", tolerance: 200)).width, 451, accuracy: 4)
            e.text.insertText("next", replacementRange: e.selection)
            let xml = try bodyXML(e.data())
            XCTAssertEqual(xml.components(separatedBy: "<w:pBdr>").count, 2, xml)
            XCTAssertNil(xml.range(of: "<w:pBdr>.*</w:pBdr></w:pPr><w:r>", options: .regularExpression), "the text goes after the line")
            while undo.canUndo { undo.undo() }
            XCTAssertEqual(e.storage.string, before)
        }
    }

    func testDashesBecomeALine() throws {
        for (typed, isLine) in [("---", true), ("—-", true), ("___", true), ("--", false), ("-a-", false)] {
            let e = try editor(p(""))
            e.text.insertText(typed, replacementRange: e.selection)
            e.text.insertNewline(nil)
            XCTAssertEqual(try bodyXML(e.data()).contains("pBdr"), isLine, typed)
            XCTAssertEqual(e.storage.string, isLine ? "\n" : typed + "\n", typed)
        }
    }

    func testResizingImagesKeepsTheRest() throws {
        let picture = "<w:r><w:drawing xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><wp:anchor behindDoc=\"1\"><wp:extent cx=\"508000\" cy=\"254000\"/><wp:docPr id=\"1\" name=\"P\"/><a:graphic><a:graphicData uri=\"x\"><pic:pic><pic:blipFill><a:blip r:embed=\"rId9\"/></pic:blipFill><pic:spPr><a:xfrm rot=\"600\"><a:ext cx=\"508000\" cy=\"254000\"/></a:xfrm></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:anchor></w:drawing></w:r>"
        var pkg = try OOXMLPackage(data: makeDocx(p(picture), rels: [Relationship(id: "rId9", type: OOXMLPackage.relationshipBase + "image", target: "media/a.png")]))
        pkg.zip["word/media/a.png"] = pngData()
        let e = try editor(pkg.zip.serialized())
        e.resizeImage(at: 0, to: NSSize(width: 100, height: 50))
        let xml = try bodyXML(e.data())
        XCTAssertEqual(xml.components(separatedBy: "cx=\"1270000\" cy=\"635000\"").count, 3, xml)
        for s in ["behindDoc", "rot=\"600\""] { XCTAssertTrue(xml.contains(s), s) }
        XCTAssertEqual(e.currentImage?.image.bounds.size, NSSize(width: 100, height: 50))
        undo.undo()
        XCTAssertEqual(e.currentImage?.image.bounds.size, NSSize(width: 40, height: 20))
        XCTAssertTrue(try bodyXML(e.data()).contains("cx=\"508000\""))
    }

    func testOutline() throws {
        let e = try editor(p(t("Top"), "<w:pStyle w:val=\"Heading1\"/>") + p(t("text")) + p(t("Sub"), "<w:pStyle w:val=\"Heading2\"/>"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(e.outline.map(\.text), ["Top", "Sub"])
        XCTAssertEqual(e.outline.map(\.level), [1, 2])
    }
}
