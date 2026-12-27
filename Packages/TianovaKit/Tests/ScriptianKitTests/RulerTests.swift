import AppKit
import XCTest
@testable import ScriptianKit

@MainActor
final class RulerTests: XCTestCase {
    private var controller: DocumentWindowController!
    private var undo = UndoManager()
    private var e: Editor { controller.editor }

    private func open(_ body: String = "<w:p><w:r><w:t>Some text</w:t></w:r></w:p>") throws {
        undo = UndoManager()
        controller = DocumentWindowController(editor: Editor(document: try DocxDocument(data: makeDocx(body)), undoManager: undo))
        if controller.rulers[0].isHidden { controller.toggleRulers(nil) }
        controller.window!.setContentSize(NSSize(width: 1100, height: 1000))
        controller.window!.contentView!.layoutSubtreeIfNeeded()
    }

    /// Drags on a ruler from one distance to another, both from the edge of the paper. `y` is the depth into the ruler.
    private func drag(_ r: Int, from a: CGFloat, to b: CGFloat, y: CGFloat = 10, endY: CGFloat? = nil, nudge: CGFloat = 0) throws {
        let ruler = controller.rulers[r]
        func event(_ t: NSEvent.EventType, _ d: CGFloat, _ y: CGFloat, _ nudge: CGFloat = 0) throws -> NSEvent {
            let at = ruler.position(d) + nudge, p = ruler.convert(r == 0 ? NSPoint(x: at, y: y) : NSPoint(x: y, y: at), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: t, location: p, modifierFlags: .option, timestamp: 0, windowNumber: controller.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        ruler.mouseDown(with: try event(.leftMouseDown, a, y, nudge))
        ruler.mouseDragged(with: try event(.leftMouseDragged, b, endY ?? y))
        ruler.mouseUp(with: try event(.leftMouseUp, b, endY ?? y))
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    func testMargins() throws {
        try open()
        let before = e.document.page
        try drag(0, from: before.left, to: 100, nudge: -3)
        XCTAssertEqual(e.document.page.left, 100, accuracy: 0.6)
        try drag(0, from: before.width - before.right, to: before.width - 50, nudge: 3)
        XCTAssertEqual(e.document.page.right, 50, accuracy: 0.6)
        try drag(1, from: before.top, to: 120)
        XCTAssertEqual(e.document.page.top, 120, accuracy: 0.6)
        try drag(1, from: before.height - before.bottom, to: before.height - 30)
        XCTAssertEqual(e.document.page.bottom, 30, accuracy: 0.6)
        XCTAssertEqual(e.text.frame.minX, e.pagesView.pageRect(0).minX + e.document.page.left)
        let saved = try DocxDocument(data: e.data()).page
        XCTAssertEqual(saved.left, 100, accuracy: 0.6)
        XCTAssertNil(e.pagesView.guide)
        while undo.canUndo { undo.undo() }
        XCTAssertEqual(e.document.page, before)
        // The margins always leave room for text.
        try drag(0, from: before.left, to: 2000, nudge: -3)
        XCTAssertGreaterThanOrEqual(e.document.page.content.width, 71.9)
    }

    func testIndents() throws {
        try open()
        let left = e.document.page.left, right = e.document.page.width - e.document.page.right
        try drag(0, from: left, to: left + 40, y: 4)
        XCTAssertEqual(e.status.para.firstLine!, 40, accuracy: 0.6)
        XCTAssertEqual(e.status.para.left!, 0, accuracy: 0.1)
        // The bottom marker moves the other lines and leaves the first where it is.
        try drag(0, from: left, to: left + 60, y: 14)
        XCTAssertEqual(e.status.para.left!, 60, accuracy: 0.6)
        XCTAssertEqual(e.status.para.firstLine!, -20, accuracy: 0.6)
        // The box moves both.
        try drag(0, from: left + 60, to: left + 80, y: 21)
        XCTAssertEqual(e.status.para.left!, 80, accuracy: 0.6)
        XCTAssertEqual(e.status.para.firstLine!, -20, accuracy: 0.6)
        try drag(0, from: right, to: right - 50, y: 15)
        XCTAssertEqual(e.status.para.right!, 50, accuracy: 0.6)
        XCTAssertEqual(e.document.page, DocxDocument.blank().page, "the margins stay")
        XCTAssertTrue(try bodyXML(e.data()).contains("w:hanging="))
    }

    func testTabs() throws {
        try open()
        let left = e.document.page.left
        try drag(0, from: left + 100, to: left + 100, y: 15)
        try drag(0, from: left + 200, to: left + 200, y: 15)
        XCTAssertEqual(e.status.para.tabs!.map(\.kind), ["left", "left"])
        try drag(0, from: left + 200, to: left + 250, y: 15)
        XCTAssertEqual(e.status.para.tabs![1].position, 250, accuracy: 0.6)
        let first = e.status.para.tabs![0].position
        try drag(0, from: left + first, to: left + first, y: 15, endY: 80)
        XCTAssertEqual(e.status.para.tabs!.count, 1)
        undo.undo()
        XCTAssertEqual(e.status.para.tabs!.count, 2)
    }

    func testIndentsInsideACellAreMeasuredFromIt() throws {
        let cell = "<w:tc><w:p><w:r><w:t>x</w:t></w:r></w:p></w:tc>"
        try open("<w:tbl><w:tblGrid><w:gridCol w:w=\"3000\"/><w:gridCol w:w=\"3000\"/></w:tblGrid><w:tr>\(cell)\(cell)</w:tr></w:tbl><w:p/>")
        e.text.setSelectedRange(NSRange(location: 2, length: 0))
        let start = e.document.page.left + 150 + DocxCell.paddingX
        try drag(0, from: start, to: start + 20, y: 21)
        XCTAssertEqual(e.status.para.left!, 20, accuracy: 0.6)
    }

    func testMarginsOutOfView() throws {
        try open()
        controller.window!.setContentSize(NSSize(width: 420, height: 320))
        controller.window!.contentView!.layoutSubtreeIfNeeded()
        let clip = controller.rulers[0].superview!.subviews.compactMap { $0 as? NSScrollView }.first!.contentView
        for y in [0, 300, 700] as [CGFloat] {
            clip.scroll(to: NSPoint(x: 0, y: y))
            let hidden = controller.rulers.filter { r in [0, 72, 540, 770].contains { !(0...max(r.bounds.width, r.bounds.height)).contains(r.position($0)) } }
            XCTAssertFalse(hidden.isEmpty)
            controller.rulers.forEach { $0.resetCursorRects() }
        }
    }
}
