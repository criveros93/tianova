import AppKit
import PDFKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

@MainActor
final class AnnotationTests: XCTestCase {
    private let w14 = "xmlns:w14=\"http://schemas.microsoft.com/office/word/2010/wordml\"", w15 = "xmlns:w15=\"http://schemas.microsoft.com/office/word/2012/wordml\""

    private func wordDocument() throws -> Data {
        let note = { (id: Int, t: String) in "<w:footnote w:id=\"\(id)\"><w:p><w:r><w:rPr><w:vertAlign w:val=\"superscript\"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space=\"preserve\"> \(t)</w:t></w:r></w:p></w:footnote>" }
        let notes = "<w:footnotes xmlns:w=\"\(Templates.w)\"><w:footnote w:type=\"separator\" w:id=\"-1\"><w:p/></w:footnote>" + note(1, "First note") + note(2, "Second note") + "</w:footnotes>"
        let comment = { (id: Int, t: String) in "<w:comment w:id=\"\(id)\" w:author=\"Ana Pérez\" w:date=\"2026-01-02T03:04:05Z\" w:initials=\"AP\"><w:p w14:paraId=\"0000000\(id)\"><w:r><w:annotationRef/></w:r><w:r><w:t>\(t)</w:t></w:r></w:p></w:comment>" }
        let comments = "<w:comments xmlns:w=\"\(Templates.w)\" \(w14)>" + comment(0, "Question") + comment(1, "Reply") + comment(2, "Point") + "</w:comments>"
        let extended = "<w15:commentsEx \(w15)><w15:commentEx w15:paraId=\"00000000\" w15:done=\"0\"/><w15:commentEx w15:paraId=\"00000001\" w15:paraIdParent=\"00000000\" w15:done=\"0\"/><w15:commentEx w15:paraId=\"00000002\" w15:done=\"1\"/></w15:commentsEx>"
        let ref = { (id: Int) in "<w:r><w:commentReference w:id=\"\(id)\"/></w:r>" }
        let body = "<w:p><w:r><w:t xml:space=\"preserve\">One </w:t></w:r><w:commentRangeStart w:id=\"0\"/><w:commentRangeStart w:id=\"1\"/><w:r><w:t>two</w:t></w:r><w:r><w:footnoteReference w:id=\"1\"/></w:r></w:p><w:p><w:r><w:t>three</w:t></w:r><w:commentRangeEnd w:id=\"0\"/>\(ref(0))<w:commentRangeEnd w:id=\"1\"/>\(ref(1))<w:r><w:t xml:space=\"preserve\"> four</w:t></w:r>\(ref(2))<w:r><w:footnoteReference w:id=\"2\"/></w:r></w:p>"
        let rel = { (id: String, kind: String) in Relationship(id: id, type: OOXMLPackage.relationshipBase + kind, target: kind + ".xml") }
        return try makeDocx(body, extra: [("word/footnotes.xml", notes), ("word/comments.xml", comments), ("word/commentsExtended.xml", extended)],
                            rels: [rel("rId7", "footnotes"), rel("rId8", "comments"),
                                   Relationship(id: "rId9", type: "http://schemas.microsoft.com/office/2011/relationships/commentsExtended", target: "commentsExtended.xml")])
    }
    private var undo = UndoManager()
    private func editor(_ data: Data? = nil) throws -> Editor {
        undo = UndoManager()
        return Editor(document: try data.map(DocxDocument.init(data:)) ?? .blank(), undoManager: undo)
    }
    private func part(_ data: Data, _ name: String) throws -> String { String(decoding: try XCTUnwrap(OOXMLPackage(data: data).zip["word/" + name], name), as: UTF8.self) }
    private func note(_ e: Editor, _ s: String) -> (text: NSAttributedString, trailing: Attributes) {
        (NSAttributedString(string: s, attributes: e.document.footnoteAttributes), [:])
    }

    func testReadsAndKeepsWordAnnotationsVerbatim() throws {
        let data = try wordDocument(), e = try editor(data)
        XCTAssertTrue(e.document.losses.isEmpty, "\(e.document.losses)")
        XCTAssertEqual(e.document.annotations.footnotes[1]?.text.string, "First note")
        XCTAssertEqual(e.comments.map(\.quote), ["two three", "two three", "r"])
        XCTAssertEqual(e.comments[0].comment.author, "Ana Pérez")
        XCTAssertNotNil(e.comments[0].comment.date)
        let saved = try e.data()
        for p in ["footnotes.xml", "comments.xml", "commentsExtended.xml"] { XCTAssertEqual(try part(saved, p), try part(data, p), p) }
        let again = try editor(saved)
        XCTAssertEqual(again.comments, e.comments)
        XCTAssertEqual(again.storage.string, e.storage.string)
        XCTAssertEqual(try bodyXML(again.data()), try bodyXML(saved))
    }

    func testDeletingACommentCleansItsSideParts() throws {
        let e = try editor(wordDocument())
        e.deleteComment(0)
        let saved = try e.data()
        XCTAssertFalse(try part(saved, "comments.xml").contains("Question"))
        let extended = try part(saved, "commentsExtended.xml")
        XCTAssertFalse(extended.contains("00000000"))
        XCTAssertTrue(extended.contains("00000001") && extended.contains("00000002"))
        undo.undo()
        XCTAssertEqual(e.comments.count, 3)
        XCTAssertTrue(try part(e.data(), "comments.xml").contains("Question"))
    }

    func testEditingACommentKeepsItsParagraphID() throws {
        let e = try editor(wordDocument())
        e.setComment(0, "New <text>\nsecond line")
        let xml = try part(e.data(), "comments.xml")
        XCTAssertTrue(xml.contains("00000000") && xml.contains("New &lt;text&gt;"))
        XCTAssertEqual(try DocxDocument(data: e.data()).annotations.comments[0]?.text, "New <text>\nsecond line")
        undo.undo()
        XCTAssertEqual(e.comments[0].comment.text, "Question")
    }

    func testAddComment() throws {
        let e = try editor()
        e.text.insertText("Some words here", replacementRange: e.selection)
        e.text.setSelectedRange(NSRange(location: 6, length: 0))
        let target = try XCTUnwrap(e.commentTarget)
        XCTAssertEqual(target, NSRange(location: 5, length: 5))
        e.addComment("Why?", author: "Test Author", to: target)
        // Typing right after the range does not extend it.
        e.text.setSelectedRange(NSRange(location: 10, length: 0))
        e.text.insertText("X", replacementRange: e.selection)
        XCTAssertEqual(e.comments.map(\.quote), ["words"])
        let again = try editor(e.data())
        XCTAssertEqual(again.comments.map(\.comment.text), ["Why?"])
        XCTAssertEqual(again.comments.map(\.quote), ["words"])
        XCTAssertTrue(try part(e.data(), "comments.xml").contains("w:initials=\"TA\""))
    }

    func testFootnotesAreNumberedByPosition() throws {
        let e = try editor(wordDocument())
        e.text.setSelectedRange(NSRange(location: 3, length: 0))
        e.insertFootnote(note(e, "Inserted"))
        e.text.insertText("!", replacementRange: e.selection)
        XCTAssertEqual(e.storage.footnoteMarks().map(\.mark.number), [1, 2, 3])
        XCTAssertEqual(e.pagesView.footnotes[0]?.string, "1 Inserted\n2 First note\n3 Second note")
        let saved = try e.data()
        XCTAssertTrue(try part(saved, "footnotes.xml").contains("w:type=\"separator\""))
        let again = try editor(saved)
        XCTAssertTrue(again.document.losses.isEmpty)
        XCTAssertEqual(again.pagesView.footnotes[0]?.string, "1 Inserted\n2 First note\n3 Second note")
        // Deleting the reference deletes the note.
        again.text.setSelectedRange(NSRange(location: 3, length: 1))
        again.text.deleteBackward(nil)
        XCTAssertEqual(again.pagesView.footnotes[0]?.string, "1 First note\n2 Second note")
        XCTAssertFalse(try part(again.data(), "footnotes.xml").contains("Inserted"))
        undo.undo()
        XCTAssertTrue(try part(again.data(), "footnotes.xml").contains("Inserted"))
    }

    func testEditedFootnoteOnlyRewritesItself() throws {
        let e = try editor(wordDocument())
        var a = e.document.footnoteAttributes
        a[.link] = URL(string: "https://example.com")
        e.setFootnote(1, (NSAttributedString(string: "Changed", attributes: a), [:]))
        let d = try DocxDocument(data: e.data())
        XCTAssertEqual(d.annotations.footnotes[1]?.text.string, "Changed")
        XCTAssertNotNil(d.annotations.footnotes[1]?.text.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertEqual(d.annotations.footnotes[2]?.text.string, "Second note")
        undo.undo()
        XCTAssertEqual(e.pagesView.footnotes[0]?.string, "1 First note\n2 Second note")
    }

    func testFootnotesTakeRoomOnTheirPageAndReachThePDF() throws {
        let e = try editor(), line = String(repeating: "Lorem ipsum dolor sit amet. ", count: 20) + "\n"
        e.text.insertText(String(repeating: line, count: 40), replacementRange: e.selection)
        let before = e.pagesView.pageCount
        for i in stride(from: 39, through: 0, by: -4) {
            e.text.setSelectedRange(NSRange(location: i * line.count + 5, length: 0))
            e.insertFootnote(note(e, "Marker\(i) " + String(repeating: "note text ", count: 30)))
        }
        XCTAssertGreaterThanOrEqual(e.pagesView.pageCount, before)
        let pdf = try XCTUnwrap(PDFDocument(data: e.pdf()))
        XCTAssertEqual(pdf.pageCount, e.pagesView.pageCount)
        for (mark, location) in e.storage.footnoteMarks() {
            let page = e.pageIndex(at: location)
            XCTAssertTrue(e.footnoteIDs(onPage: page).contains(mark.id), "a note sits on the page of its reference")
            XCTAssertTrue(pdf.page(at: page)?.string?.contains(e.document.annotations.footnotes[mark.id]!.text.string.prefix(8)) ?? false)
            XCTAssertLessThanOrEqual(e.pagesView.textRect(page).maxY, e.pagesView.bodyRect(page).maxY - 20)
        }
    }

    func testTypingStaysFastWithManyFootnotes() throws {
        let e = try editor(), line = String(repeating: "Lorem ipsum dolor sit amet. ", count: 20) + "\n"
        let s = NSMutableAttributedString()
        for i in 0..<600 {
            var a = e.document.attributes(style: "Normal")
            s.append(NSAttributedString(string: line, attributes: a))
            if i % 6 == 0 {
                a[.attachment] = FootnoteMark.make(id: e.document.annotations.add(Footnote(text: note(e, "Note \(i)").text, trailing: [:], edited: true)))
                s.append(NSAttributedString(string: "\u{FFFC}", attributes: a))
            }
        }
        let long = try editor(e.document.data(content: s, trailing: [:]))
        XCTAssertGreaterThan(long.pagesView.pageCount, 60)
        XCTAssertEqual(long.pagesView.footnotes.values.reduce(0) { $0 + $1.string.components(separatedBy: "\n").count }, 100)
        long.text.setSelectedRange(NSRange(location: 10, length: 0))
        let time = ContinuousClock().measure { for _ in 0..<20 { long.text.insertText("x", replacementRange: long.selection) } } / 20
        print("KEYSTROKE NOTES", long.pagesView.pageCount, time)
        XCTAssertLessThan(time, .milliseconds(60))
    }

    func testCopyBringsNotesAndComments() throws {
        let a = try editor(wordDocument()), board = NSPasteboard(name: .init("ScriptianTestsNotes"))
        board.declareTypes([PageTextView.fragmentType], owner: nil)
        a.text.setSelectedRange(NSRange(location: 0, length: a.storage.length))
        XCTAssertTrue(a.text.writeSelection(to: board, type: PageTextView.fragmentType))
        a.text.setSelectedRange(NSRange(location: a.storage.length, length: 0))
        XCTAssertTrue(a.text.readSelection(from: board, type: PageTextView.fragmentType))
        XCTAssertEqual(a.comments.count, 6)
        let d = try editor(a.data())
        XCTAssertEqual(d.storage.footnoteMarks().map(\.mark.number), [1, 2, 3, 4])
        XCTAssertEqual(d.comments.count, 6)
    }
}
