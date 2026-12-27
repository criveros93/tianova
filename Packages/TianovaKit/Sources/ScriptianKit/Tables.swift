import AppKit
import TianovaOOXML

/// Table that keeps Word's original properties, so they are written back untouched.
final class DocxTable: NSTextTable {
    var rawProperties: String?
    var columnWidths: [CGFloat] = []
}

final class DocxCell: NSTextTableBlock {
    var rawExtras: [String] = []
    var rowProperties: String?
    /// Content control around the whole cell, and the text it held.
    var control: (raw: String, text: String)?

    static let edges: [NSRectEdge] = [.minX, .minY, .maxX, .maxY]
    static let paddingX: CGFloat = 5.4

    convenience init(table: DocxTable, row: Int, rowSpan: Int = 1, column: Int, columnSpan: Int = 1) {
        self.init(table: table, startingRow: row, rowSpan: rowSpan, startingColumn: column, columnSpan: columnSpan)
        let width = table.columnWidths.dropFirst(column).prefix(columnSpan).reduce(0, +)
        setContentWidth(max(8, width - 2 * Self.paddingX - 1), type: .absoluteValueType)
        for e in [NSRectEdge.minX, .maxX] { setWidth(Self.paddingX, type: .absoluteValueType, for: .padding, edge: e) }
        for e in [NSRectEdge.minY, .maxY] { setWidth(2, type: .absoluteValueType, for: .padding, edge: e) }
        verticalAlignment = .topAlignment
    }

    func setBorder(_ width: CGFloat, _ color: NSColor, _ edge: NSRectEdge) {
        setWidth(width, type: .absoluteValueType, for: .border, edge: edge)
        setBorderColor(color, for: edge)
    }

    func copyLook(from o: NSTextTableBlock) {
        for e in Self.edges { setBorder(o.width(for: .border, edge: e), o.borderColor(for: e) ?? .black, e) }
        backgroundColor = o.backgroundColor
        verticalAlignment = o.verticalAlignment
        guard let o = o as? DocxCell else { return }
        rawExtras = o.rawExtras; rowProperties = o.rowProperties
    }
}

extension DocxTable {
    static let gridColor = NSColor(hex: "8A97A3")!

    static func make(columns: Int, widths: [CGFloat], raw: String?) -> DocxTable {
        let t = DocxTable()
        t.numberOfColumns = columns
        t.layoutAlgorithm = .fixedLayoutAlgorithm
        t.collapsesBorders = true
        t.columnWidths = widths
        t.rawProperties = raw
        return t
    }

    static let defaultProperties: String = {
        let b = ["top", "left", "bottom", "right", "insideH", "insideV"]
            .map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"8A97A3\"/>" }.joined()
        return "<w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblBorders>\(b)</w:tblBorders><w:tblLayout w:type=\"fixed\"/></w:tblPr>"
    }()
}

extension Dictionary where Key == NSAttributedString.Key, Value == Any {
    var cell: NSTextTableBlock? {
        (self[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.first { $0 is NSTextTableBlock } as? NSTextTableBlock
    }
    mutating func setBlocks(_ blocks: [NSTextBlock]) {
        let p = ((self[.paragraphStyle] as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
        p.textBlocks = blocks
        self[.paragraphStyle] = p
    }
}

extension NSAttributedString {
    var isLastParagraphEmpty: Bool { length == 0 || (string as NSString).paragraphRange(for: NSRange(location: length, length: 0)).length == 0 }

    /// Copy in which every paragraph belongs to `blocks`.
    func settingBlocks(_ blocks: [NSTextBlock]) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: self)
        m.enumerateAttributes(in: NSRange(location: 0, length: m.length)) { a, r, _ in
            var a = a
            a.setBlocks(blocks)
            m.setAttributes(a, range: r)
        }
        return m
    }
}
