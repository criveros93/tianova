import AppKit
import TianovaOOXML

extension NSAttributedString.Key {
    /// String: field instruction, such as "PAGE" or "NUMPAGES". Carried by a single attachment character.
    static let scField = Self("ScriptianField")
}

/// Page number and page count fields, shown as a small tag while editing.
enum PageField {
    static func isSupported(_ instruction: String) -> Bool { ["PAGE", "NUMPAGES"].contains(name(instruction)) }

    private static func name(_ instruction: String) -> String {
        instruction.split(whereSeparator: \.isWhitespace).first.map { $0.uppercased() } ?? ""
    }

    static func make(_ instruction: String, _ attributes: Attributes) -> NSAttributedString {
        let label = name(instruction) == "PAGE" ? "Page #" : "Page count"
        let font = NSFont.systemFont(ofSize: 9, weight: .medium)
        let width = (label as NSString).size(withAttributes: [.font: font]).width + 10
        let tag = NSTextAttachment()
        tag.image = NSImage(size: NSSize(width: width, height: 14), flipped: false) { r in
            NSColor(hex: "DCE6FB")!.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            (label as NSString).draw(at: NSPoint(x: 5, y: 1.5), withAttributes: [.font: font, .foregroundColor: NSColor(hex: Templates.accent)!])
            return true
        }
        tag.image?.accessibilityDescription = label
        tag.bounds = NSRect(x: 0, y: -3, width: width, height: 14)
        var a = attributes
        a[.scField] = instruction
        a[.attachment] = tag
        return NSAttributedString(string: "\u{FFFC}", attributes: a)
    }

    static func value(_ instruction: String, page: Int, count: Int) -> String {
        let n = name(instruction) == "PAGE" ? page : count
        if instruction.contains("ROMAN") { return Numbering.format(n, "upperRoman") }
        if instruction.contains("roman") { return Numbering.format(n, "lowerRoman") }
        return "\(n)"
    }
}

struct HeaderFooterSlot: Hashable {
    enum Kind: String { case header, footer }
    enum Pages: String { case all = "default", first, even }
    var kind: Kind
    var pages: Pages
}

struct HeaderFooterContent {
    var text: NSAttributedString
    var trailing: Attributes
    /// Part of the original package it came from, if any.
    var part: String?
    /// What would be lost if this header were rewritten. Untouched ones are saved verbatim.
    var losses: Set<String> = []
    var edited = false
}

struct HeaderFooters {
    var slots: [HeaderFooterSlot: HeaderFooterContent] = [:]
    var differentFirstPage = false
    var differentEvenPages = false
    var firstNumber = 1

    /// Which header or footer applies to the page at `index`.
    func slot(_ kind: HeaderFooterSlot.Kind, page index: Int) -> HeaderFooterSlot {
        if index == 0, differentFirstPage { return HeaderFooterSlot(kind: kind, pages: .first) }
        if differentEvenPages, (index + firstNumber) % 2 == 0 { return HeaderFooterSlot(kind: kind, pages: .even) }
        return HeaderFooterSlot(kind: kind, pages: .all)
    }

    /// Text for one page, with its fields replaced by numbers.
    func text(_ kind: HeaderFooterSlot.Kind, page index: Int, count: Int) -> NSAttributedString? {
        guard let content = slots[slot(kind, page: index)], content.text.length > 0 else { return nil }
        let s = NSMutableAttributedString(attributedString: content.text)
        s.enumerateAttribute(.scField, in: NSRange(location: 0, length: s.length), options: .reverse) { v, r, _ in
            guard let field = v as? String else { return }
            var a = s.attributes(at: r.location, effectiveRange: nil)
            a[.scField] = nil
            a[.attachment] = nil
            s.replaceCharacters(in: r, with: NSAttributedString(string: PageField.value(field, page: index + firstNumber, count: count), attributes: a))
        }
        return s
    }
}

/// Lays out and draws headers and footers with the same engine as the body.
final class HeaderFooterRenderer {
    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer()

    init() {
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
    }

    private func prepare(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        container.size = NSSize(width: width, height: 10_000)
        storage.setAttributedString(text)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }

    func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat { prepare(text, width: width) }

    func draw(_ text: NSAttributedString, at origin: NSPoint, width: CGFloat) {
        _ = prepare(text, width: width)
        let glyphs = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: glyphs, at: origin)
        layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}
