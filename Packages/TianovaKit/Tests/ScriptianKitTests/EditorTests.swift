import AppKit
import PDFKit
import XCTest
@testable import ScriptianKit

@MainActor
final class EditorTests: XCTestCase {
    private var undo: UndoManager!

    private func editor(_ d: DocxDocument = .blank()) -> Editor {
        undo = UndoManager()
        return Editor(document: d, undoManager: undo)
    }
    private func type(_ e: Editor, _ s: String) {
        for (i, line) in s.components(separatedBy: "\n").enumerated() {
            if i > 0 { e.text.insertNewline(nil) }
            if !line.isEmpty { e.text.insertText(line, replacementRange: e.selection) }
        }
    }
    private func reopen(_ e: Editor) throws -> DocxDocument { try DocxDocument(data: e.data()) }
    private func style(_ d: DocxDocument, _ at: Int) -> String { d.styleID(d.content.attributes(at: at, effectiveRange: nil)) }

    func testHeadingThenBody() throws {
        let e = editor()
        e.applyStyle(e.document.styles.id(for: .heading1))
        type(e, "Chapter\nText")
        let d = try reopen(e)
        XCTAssertEqual(d.content.string, "Chapter\nText")
        XCTAssertEqual(style(d, 0), "Heading1")
        XCTAssertEqual(style(d, 10), "Normal")
        XCTAssertEqual(RunProps(d.content.attributes(at: 10, effectiveRange: nil)).size, 11)
        XCTAssertFalse(try bodyXML(e.data()).contains("<w:sz"), "no redundant direct formatting")
    }

    func testToggleBoldAndUndo() throws {
        let e = editor()
        type(e, "bold words")
        e.text.setSelectedRange(NSRange(location: 0, length: 4))
        e.toggle(\.bold, "Bold")
        XCTAssertEqual(e.status.run.bold, true)
        XCTAssertTrue(try bodyXML(e.data()).contains("<w:r><w:rPr><w:b/></w:rPr><w:t xml:space=\"preserve\">bold</w:t></w:r>"))
        undo.undo()
        XCTAssertFalse(try bodyXML(e.data()).contains("<w:b/>"))
    }

    func testListContinuesAndEnds() throws {
        let e = editor()
        e.toggleList(.number)
        type(e, "one\ntwo\n\nafter")
        XCTAssertEqual(e.storage.string, "one\ntwo\nafter")
        let d = try reopen(e)
        XCTAssertEqual(d.numbering.markers(in: d.content, trailing: nil).sorted { $0.key < $1.key }.map(\.value), ["1.", "2."])
        let p = ParaProps(d.content.attributes(at: 9, effectiveRange: nil))
        XCTAssertEqual([p.left, p.firstLine], [0, 0])
        // Backspace at the start removes the marker, not the text.
        e.text.setSelectedRange(NSRange(location: 4, length: 0))
        e.text.deleteBackward(nil)
        XCTAssertEqual(e.storage.string, "one\ntwo\nafter")
        XCTAssertNil(e.status.list)
    }

    func testEmptyTrailingListItemIsSaved() throws {
        let e = editor()
        e.toggleList(.bullet)
        type(e, "a\n")
        XCTAssertNotNil(try reopen(e).trailing[.scList])
    }

    func testPagination() {
        let e = editor()
        type(e, "Page one")
        e.insertPageBreak()
        type(e, "Page two")
        XCTAssertEqual(e.status.pages, 2)
        XCTAssertEqual(e.status.page, 2)
        let long = String(repeating: "Lorem ipsum dolor sit amet. ", count: 1500)
        e.text.insertText(long, replacementRange: e.selection)
        XCTAssertGreaterThan(e.pagesView.pageCount, 8)
        let pdf = PDFDocument(data: e.pdf())
        XCTAssertEqual(pdf?.pageCount, e.pagesView.pageCount)
        XCTAssertTrue(pdf?.page(at: 1)?.string?.contains("Page two") ?? false)
        e.text.setSelectedRange(NSRange(location: 8, length: e.storage.length - 8))
        e.text.deleteBackward(nil)
        XCTAssertEqual(e.pagesView.pageCount, 1)
    }

    func testOpeningPageBreaksAddsNoBlankPages() throws {
        let br = "<w:r><w:br w:type=\"page\"/></w:r>"
        for (body, pages) in [("<w:p><w:r><w:t>a</w:t></w:r>\(br)<w:r><w:t>b</w:t></w:r></w:p>", 2),
                              ("<w:p><w:r><w:t>a</w:t></w:r>\(br)\(br)<w:r><w:t>b</w:t></w:r></w:p>", 3),
                              ("<w:p>\(br)</w:p><w:p/>", 2), ("<w:p/>", 1)] {
            XCTAssertEqual(editor(try DocxDocument(data: makeDocx(body))).pagesView.pageCount, pages, body)
        }
    }

    func testTableEditing() throws {
        let e = editor()
        type(e, "above")
        e.insertTable(rows: 2, columns: 2)
        XCTAssertTrue(e.status.inTable)
        type(e, "A1"); e.text.insertTab(nil)
        type(e, "B1"); e.text.insertTab(nil)
        type(e, "A2"); e.text.insertTab(nil)
        type(e, "B2"); e.text.insertTab(nil)   // adds a row
        type(e, "A3")
        XCTAssertEqual(e.storage.string, "above\nA1\nB1\nA2\nB2\nA3\n\n")
        e.editTable(.addColumn)
        XCTAssertEqual(e.storage.string, "above\nA1\n\nB1\nA2\n\nB2\nA3\n\n\n")
        e.editTable(.deleteColumn)
        XCTAssertEqual(e.storage.string, "above\nA1\nB1\nA2\nB2\nA3\n\n")
        // Backspace at the start of a cell doesn't merge it with the previous one.
        e.text.setSelectedRange(NSRange(location: 9, length: 0))
        e.text.deleteBackward(nil)
        XCTAssertEqual(e.storage.string, "above\nA1\nB1\nA2\nB2\nA3\n\n")
        let d = try reopen(e)
        XCTAssertEqual(d.content.string, e.storage.string)
        XCTAssertEqual(d.content.attributes(at: 6, effectiveRange: nil).cell?.table.numberOfColumns, 2)
        e.editTable(.deleteTable)
        XCTAssertEqual(e.storage.string, "above\n")
    }

    func testCopyKeepsStylesAndLists() throws {
        let a = editor()
        a.applyStyle("Heading1")
        type(a, "Report\n")
        a.toggleList(.number)
        type(a, "one\ntwo")
        let board = NSPasteboard(name: .init("ScriptianTests"))
        board.declareTypes([PageTextView.fragmentType], owner: nil)
        a.text.setSelectedRange(NSRange(location: 0, length: a.storage.length))
        XCTAssertTrue(a.text.writeSelection(to: board, type: PageTextView.fragmentType))
        let b = editor()
        XCTAssertTrue(b.text.readSelection(from: board, type: PageTextView.fragmentType))
        let d = try reopen(b)
        XCTAssertEqual(style(d, 0), "Heading1")
        XCTAssertEqual(d.numbering.markers(in: d.content, trailing: nil).values.sorted(), ["1.", "2."])
    }

    func testImageAndLink() throws {
        let e = editor()
        XCTAssertTrue(e.insertImage(pngData(2000, 500), name: "x.png"))
        XCTAssertFalse(e.insertImage(Data("none".utf8), name: "x.png"))
        type(e, " ")
        e.setLink("example.com")
        type(e, " end")
        let d = try reopen(e)
        let t = d.content.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
        XCTAssertLessThanOrEqual(t!.bounds.width, d.page.content.width)
        XCTAssertNotNil(d.content.attribute(.link, at: 3, effectiveRange: nil))
        let last = d.content.attributes(at: d.content.length - 1, effectiveRange: nil)
        XCTAssertNil(last[.link])
        XCTAssertEqual(RunProps(last).underline, "none")
    }

    func testPastedImageKeepsItsFileAndFitsThePage() throws {
        let e = editor(), png = pngData(1500, 100)
        let file = FileWrapper(regularFileWithContents: png)
        file.preferredFilename = "wide.png"
        let rich = NSAttributedString(attachment: NSTextAttachment(fileWrapper: file))
        let board = NSPasteboard(name: .init("ScriptianTestsImage"))
        board.declareTypes([.rtfd], owner: nil)
        board.setData(rich.rtfd(from: NSRange(location: 0, length: 1), documentAttributes: [:]), forType: .rtfd)
        XCTAssertTrue(e.text.readSelection(from: board, type: .rtfd))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let image = try XCTUnwrap(e.storage.attribute(.attachment, at: 0, effectiveRange: nil) as? ImageAttachment)
        XCTAssertEqual(image.original, png)
        XCTAssertLessThanOrEqual(image.bounds.width, e.document.page.content.width)
    }

    func testPageSetupUndo() {
        let e = editor()
        var p = PageSetup()
        (p.width, p.height) = (792, 612)
        let old = e.document.page
        e.setPage(p)
        XCTAssertEqual(e.pagesView.pageRect(0).width, 792)
        undo.undo()
        XCTAssertEqual(e.document.page, old)
    }

    func testMenuActionsExist() {
        _ = NSApplication.shared
        func walk(_ m: NSMenu) {
            for i in m.items {
                if let s = i.submenu { walk(s) } else if let a = i.action {
                    let targets: [AnyClass] = [DocumentWindowController.self, ScriptianDocument.self, NSDocumentController.self, NSApplication.self, NSWindow.self, NSTextView.self]
                    XCTAssertTrue(targets.contains { $0.instancesRespond(to: a) } || ["undo:", "redo:"].contains(a.description), i.title)
                }
            }
        }
        walk(ScriptianApp.mainMenu())
    }

    func testTypingStaysFastInLongDocuments() {
        let e = editor()
        let line = String(repeating: "Lorem ipsum dolor sit amet consectetur. ", count: 14) + "\n"
        e.insertPageNumber(.footer, alignment: "center")
        e.text.insertText(String(repeating: line, count: 1500), replacementRange: e.selection)
        XCTAssertGreaterThan(e.pagesView.pageCount, 200)
        e.text.setSelectedRange(NSRange(location: 10, length: 0))
        let time = ContinuousClock().measure { for _ in 0..<20 { e.text.insertText("x", replacementRange: e.selection) } } / 20
        print("KEYSTROKE", time)
        XCTAssertLessThan(time, .milliseconds(30))
    }
}
