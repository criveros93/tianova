import AppKit
import TianovaOOXML
import XCTest
@testable import ScriptianKit

@MainActor
final class RevisionTests: XCTestCase {
    private var undo = UndoManager()
    private func editor(_ body: String? = nil, tracking: Bool = false) throws -> Editor {
        undo = UndoManager()
        let e = Editor(document: try body.map { try DocxDocument(data: makeDocx($0)) } ?? .blank(), undoManager: undo)
        e.author = "Test Author"
        e.setTracking(tracking)
        return e
    }
    /// Editor over plain text, tracking from here on.
    private func tracked(_ text: String) throws -> Editor {
        let e = try editor(text.components(separatedBy: "\n").map { "<w:p><w:r><w:t xml:space=\"preserve\">\($0)</w:t></w:r></w:p>" }.joined(), tracking: true)
        e.text.setSelectedRange(NSRange(location: e.storage.length, length: 0))
        return e
    }
    private func select(_ e: Editor, _ s: String) { e.text.setSelectedRange((e.storage.string as NSString).range(of: s)) }
    /// "+x" inserted, "-x" deleted.
    private func summary(_ e: Editor) -> [String] { e.changes.map { ($0.isDeletion ? "-" : "+") + $0.quote.trimmingCharacters(in: .whitespaces) } }

    private let who = "w:author=\"Ana\" w:date=\"2026-01-02T03:04:05Z\""
    private var wordBody: String {
        "<w:p><w:pPr><w:rPr><w:ins w:id=\"9\" \(who)/><w:b/></w:rPr></w:pPr><w:r><w:t xml:space=\"preserve\">Keep </w:t></w:r><w:ins w:id=\"1\" \(who)><w:r><w:t xml:space=\"preserve\">new </w:t></w:r><w:del w:id=\"2\" w:author=\"Luis\"><w:r><w:delText xml:space=\"preserve\">both </w:delText></w:r></w:del></w:ins><w:del w:id=\"3\" \(who)><w:r><w:delText>old</w:delText><w:tab/></w:r></w:del><w:r><w:rPr><w:i/><w:rPrChange w:id=\"4\" \(who)><w:rPr/></w:rPrChange></w:rPr><w:t>end</w:t></w:r></w:p><w:p><w:moveFrom w:id=\"5\" \(who)><w:r><w:t>moved</w:t></w:r></w:moveFrom><w:r><w:t>last</w:t></w:r></w:p>"
    }

    func testReadsAndWritesWordRevisions() throws {
        let e = try editor(wordBody)
        XCTAssertTrue(e.document.losses.isEmpty, "\(e.document.losses)")
        XCTAssertEqual(e.storage.string, "Keep new both old\tend\nmovedlast")
        XCTAssertEqual(summary(e), ["+new", "-both", "-old", "+¶", "-moved"])
        let xml = try bodyXML(e.data())
        for s in ["<w:delText xml:space=\"preserve\">old</w:delText>", "w:author=\"Luis\"", "<w:rPrChange", "2026-01-02T03:04:05Z"] { XCTAssertTrue(xml.contains(s), s) }
        XCTAssertNotNil(xml.range(of: "<w:rPr><w:ins [^>]*/><w:b", options: .regularExpression), "the mark goes first in rPr")
        XCTAssertNotNil(xml.range(of: "<w:ins [^>]*><w:del [^>]*><w:r>", options: .regularExpression))
        XCTAssertEqual(try bodyXML(DocxDocument(data: e.data()).resaved()), xml)
    }

    func testAcceptAndRejectAll() throws {
        let a = try editor(wordBody)
        a.resolveAll(accept: true)
        XCTAssertEqual(a.storage.string, "Keep new end\nlast")
        XCTAssertTrue(a.changes.isEmpty)
        undo.undo()
        XCTAssertEqual(a.changes.count, 5)
        a.resolveAll(accept: false)
        XCTAssertEqual(a.storage.string, "Keep old\tendmovedlast")
        XCTAssertNil(try bodyXML(a.data()).range(of: "<w:(ins|del) ", options: .regularExpression))
    }

    func testResolveOne() throws {
        let e = try editor(wordBody)
        e.resolve(e.changes[1], accept: false)   // Luis's deletion inside Ana's insertion
        XCTAssertEqual(summary(e).first, "+new both")
        e.resolve(e.changes[0], accept: true)
        XCTAssertTrue(e.storage.string.hasPrefix("Keep new both old"))
        XCTAssertEqual(e.changes.count, 3)
    }

    func testTypingAndDeleting() throws {
        let e = try tracked("one two three")
        for c in " four" { e.text.insertText(String(c), replacementRange: e.selection) }
        XCTAssertEqual(summary(e), ["+four"])
        // Deleting one's own insertion removes it for real.
        for _ in 0..<5 { e.text.deleteBackward(nil) }
        XCTAssertEqual(e.storage.string, "one two three")
        XCTAssertEqual(summary(e), [])
        // Original text stays, marked, and the insertion point moves past it.
        for _ in 0..<5 { e.text.deleteBackward(nil) }
        XCTAssertEqual(e.storage.string, "one two three")
        XCTAssertEqual(summary(e), ["-three"])
        XCTAssertEqual(e.selection, NSRange(location: 8, length: 0))
        e.text.setSelectedRange(NSRange(location: 0, length: 0))
        for _ in 0..<3 { e.text.deleteForward(nil) }
        XCTAssertEqual(summary(e), ["-one", "-three"])
        XCTAssertEqual(e.selection.location, 3)
        XCTAssertEqual(e.changes[0].mark.author, "Test Author")
        e.resolveAll(accept: true)
        XCTAssertEqual(e.storage.string, " two ")
    }

    func testReplacingASelectionAndUndo() throws {
        let e = try tracked("one two three")
        select(e, "two")
        e.text.insertText("2", replacementRange: e.selection)
        XCTAssertEqual(e.storage.string, "one two2 three")
        XCTAssertEqual(summary(e), ["-two", "+2"])
        e.text.insertText("!", replacementRange: e.selection)
        XCTAssertEqual(summary(e), ["-two", "+2!"])
        while undo.canUndo { undo.undo() }
        XCTAssertEqual(e.storage.string, "one two three")
        XCTAssertEqual(summary(e), [])
        while undo.canRedo { undo.redo() }
        XCTAssertEqual(summary(e), ["-two", "+2!"])
    }

    func testAccentsComposedOverASelection() throws {
        let e = try tracked("one two three")
        select(e, "two")
        e.text.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        e.text.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(e.storage.string, "one twoé three")
        XCTAssertEqual(summary(e), ["-two", "+é"])
    }

    func testParagraphMarks() throws {
        let e = try tracked("one\ntwo")
        e.text.insertNewline(nil)
        e.text.insertText("three", replacementRange: e.selection)
        XCTAssertEqual(e.storage.string, "one\ntwo\nthree")
        XCTAssertEqual(summary(e), ["+¶ three"])
        e.text.setSelectedRange(NSRange(location: 4, length: 0))
        e.text.deleteBackward(nil)
        XCTAssertEqual(e.storage.string, "one\ntwo\nthree")
        XCTAssertEqual(summary(e), ["-¶", "+¶ three"])
        let again = Editor(document: try DocxDocument(data: e.data()), undoManager: UndoManager())
        XCTAssertEqual(summary(again), ["-¶", "+¶ three"])
        XCTAssertTrue(again.isTracking, "the setting travels with the document")
        again.resolveAll(accept: true)
        XCTAssertEqual(again.storage.string, "onetwo\nthree")
    }

    func testCellsSurviveDeletion() throws {
        let e = try editor()
        e.insertTable(rows: 1, columns: 2)
        e.text.insertText("left", replacementRange: e.selection)
        e.setTracking(true)
        e.text.setSelectedRange(NSRange(location: 0, length: 6))
        e.text.deleteBackward(nil)
        e.resolveAll(accept: true)
        XCTAssertEqual(e.storage.string, "\n\n")
        XCTAssertEqual(e.storage.attributes(at: 0, effectiveRange: nil).cell?.table.numberOfColumns, 2)
    }

    func testPasteAndCopy() throws {
        let e = try tracked("one two three"), board = NSPasteboard(name: .init("ScriptianTestsRevisions"))
        select(e, "two")
        e.text.deleteBackward(nil)
        board.declareTypes([PageTextView.fragmentType], owner: nil)
        e.text.setSelectedRange(NSRange(location: 0, length: e.storage.length))
        XCTAssertTrue(e.text.writeSelection(to: board, type: PageTextView.fragmentType))
        e.text.setSelectedRange(NSRange(location: e.storage.length, length: 0))
        XCTAssertTrue(e.text.readSelection(from: board, type: PageTextView.fragmentType))
        XCTAssertEqual(summary(e), ["-two", "+one  three"])
        board.declareTypes([.string], owner: nil)
        board.setString("plain", forType: .string)
        select(e, "three")
        XCTAssertTrue(e.text.readSelection(from: board, type: .string))
        XCTAssertTrue(e.storage.string.hasPrefix("one two threeplain"), e.storage.string)
        XCTAssertEqual(summary(e), ["-two", "-three", "+plainone  three"])
    }

    func testReplaceAllIsTracked() throws {
        let e = try tracked("a b a")
        let ranges = [NSRange(location: 0, length: 1), NSRange(location: 4, length: 1)]
        XCTAssertFalse(e.text.shouldChangeText(inRanges: ranges.map { NSValue(range: $0) }, replacementStrings: ["X", "Y"]))
        XCTAssertEqual(e.storage.string, "aX b aY")
        XCTAssertEqual(summary(e), ["-a", "+X", "-a", "+Y"])
    }

    func testNotTracking() throws {
        let e = try editor(wordBody)
        select(e, "new")
        e.text.setSelectedRange(NSRange(location: e.selection.location + 1, length: 0))
        e.text.insertText("Z", replacementRange: e.selection)
        XCTAssertNil(e.storage.attribute(.scRevision, at: e.selection.location - 1, effectiveRange: nil))
        // Turning tracking on creates the setting; settings.xml did not exist.
        XCTAssertNil(try OOXMLPackage(data: e.data()).zip["word/settings.xml"])
        e.setTracking(true)
        XCTAssertNotNil(try OOXMLPackage(data: e.data()).zip["word/settings.xml"])
        XCTAssertTrue(try DocxDocument(data: e.data()).trackChanges)
    }
}
