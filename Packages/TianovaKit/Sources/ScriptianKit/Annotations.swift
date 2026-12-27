import AppKit
import TianovaOOXML

extension NSAttributedString.Key {
    /// [Int]: ids of the comments attached to the text, sorted.
    static let scComments = Self("ScriptianComments")
}

struct Footnote {
    var text: NSAttributedString
    var trailing: Attributes
    /// What would be lost if this note were rewritten. Untouched ones are saved verbatim.
    var losses: Set<String> = []
    var edited = false
    var isOriginal = false
}

struct Comment: Equatable {
    var author: String
    var date: Date?
    var text: String
    var edited = false
    var isOriginal = false
}

/// Footnote reference inside the text. Its number depends on its position in the document.
final class FootnoteMark: NSTextAttachment {
    private(set) var id = 0
    private(set) var isEndnote = false
    fileprivate(set) var number = 0
    fileprivate(set) var label = "0"
    fileprivate(set) var font = NSFont.systemFont(ofSize: 7)
    fileprivate(set) var raise: CGFloat = 4

    static func make(id: Int, isEndnote: Bool = false) -> FootnoteMark {
        let m = FootnoteMark(data: nil, ofType: nil)
        m.id = id
        m.isEndnote = isEndnote
        m.attachmentCell = FootnoteMarkCell(textCell: "")
        return m
    }

    /// Returns true if the space it takes up may have changed.
    func update(number: Int, format: String = "decimal", attributes: Attributes) -> Bool {
        let p = RunProps(attributes), size = p.size ?? 11
        let base = attributes[.font] as? NSFont ?? .systemFont(ofSize: size)
        let font = NSFont(descriptor: base.fontDescriptor, size: size * 0.65) ?? base
        let label = Numbering.format(number, format)
        if label == self.label, font == self.font { return false }
        self.label = label
        self.number = number; self.font = font
        // The superscript attribute already raises the attachment.
        raise = attributes[.superscript] == nil ? size * 0.35 : 0
        return true
    }
}

private final class FootnoteMarkCell: NSTextAttachmentCell {
    private var mark: FootnoteMark? { attachment as? FootnoteMark }
    private var label: NSAttributedString {
        NSAttributedString(string: mark?.label ?? "", attributes: [.font: mark?.font ?? .systemFont(ofSize: 7), .foregroundColor: NSColor.black])
    }
    nonisolated override func cellSize() -> NSSize {
        MainActor.assumeIsolated { NSSize(width: ceil(label.size().width) + 0.5, height: ceil(mark?.font.ascender ?? 7)) }
    }
    nonisolated override func cellBaselineOffset() -> NSPoint { MainActor.assumeIsolated { NSPoint(x: 0, y: mark?.raise ?? 4) } }
    override func draw(withFrame frame: NSRect, in view: NSView?) {
        // The frame's bottom edge sits on the raised baseline.
        let font = mark?.font ?? .systemFont(ofSize: 7)
        label.draw(at: NSPoint(x: frame.minX, y: frame.maxY - font.ascender))
    }
    override func draw(withFrame frame: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) { draw(withFrame: frame, in: view) }
    override func wantsToTrackMouse() -> Bool { true }
}

extension NSAttributedString {
    /// Notes start with a space between the number and the text.
    var trimmingLeadingSpace: NSAttributedString {
        string.hasPrefix(" ") || string.hasPrefix("\t") ? attributedSubstring(from: NSRange(location: 1, length: length - 1)) : self
    }

    /// Footnote or endnote references in document order.
    func footnoteMarks(in range: NSRange? = nil, endnotes: Bool = false) -> [(mark: FootnoteMark, location: Int)] {
        var out: [(FootnoteMark, Int)] = []
        enumerateAttribute(.attachment, in: range ?? NSRange(location: 0, length: length)) { v, r, _ in
            if let m = v as? FootnoteMark, m.isEndnote == endnotes { out.append((m, r.location)) }
        }
        return out
    }

    /// Whole extent of each comment, in order of appearance.
    func commentRanges() -> [(id: Int, range: NSRange)] {
        var out: [(id: Int, range: NSRange)] = [], index: [Int: Int] = [:]
        enumerateAttribute(.scComments, in: NSRange(location: 0, length: length)) { v, r, _ in
            for id in v as? [Int] ?? [] {
                if let i = index[id] { out[i].range = NSUnionRange(out[i].range, r) } else { index[id] = out.count; out.append((id, r)) }
            }
        }
        return out
    }
}

/// Footnotes and comments of a document. Entries are only ever added or replaced:
/// what is saved is whatever the text still refers to, so undo needs no special handling.
struct Annotations {
    var footnotes: [Int: Footnote] = [:]
    /// Displayed but not editable.
    var endnotes: [Int: Footnote] = [:]
    var comments: [Int: Comment] = [:]

    mutating func add(_ n: Footnote) -> Int {
        let id = max(0, footnotes.keys.max() ?? 0) + 1
        footnotes[id] = n
        return id
    }
    mutating func add(_ c: Comment) -> Int {
        let id = (comments.keys.max() ?? -1) + 1
        comments[id] = c
        return id
    }
}

// MARK: - XML

enum CommentXML {
    private static let format: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func string(_ d: Date) -> String { format.string(from: d) }
    static func date(_ raw: String) -> Date? { format.date(from: raw) ?? format.date(from: raw + "Z") }

    static func read(_ e: XMLElement) -> Comment {
        let text = e.descendants("p").map { p in
            p.descendants("r").flatMap(\.elements).map { x in
                switch x.localName {
                case "t": return x.text
                case "tab": return "\t"
                case "br", "cr": return "\n"
                default: return ""
                }
            }.joined()
        }.joined(separator: "\n")
        return Comment(author: e.attr("author") ?? "", date: date(e.attr("date") ?? ""), text: text, isOriginal: true)
    }

    private static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map {
            "<w:p><w:r><w:t xml:space=\"preserve\">\($0.xmlEscaped)</w:t></w:r></w:p>"
        }
    }

    static func make(_ id: Int, _ c: Comment) -> XMLElement {
        let initials = c.author.split(separator: " ").compactMap(\.first).map(String.init).joined()
        let date = c.date.map { " w:date=\"\(format.string(from: $0))\"" } ?? ""
        return Templates.fragment("<w:comment w:id=\"\(id)\" w:author=\"\(c.author.xmlEscaped)\"\(date) w:initials=\"\(initials.xmlEscaped)\">\(paragraphs(c.text).joined())</w:comment>")
    }

    /// Replaces the text. The last paragraph keeps its attributes: Word links replies through its id.
    static func replaceText(of e: XMLElement, with text: String) {
        let old = e.all("p").last
        e.setChildren(nil)
        for p in paragraphs(text) { e.addChild(Templates.fragment(p)) }
        guard let old, let last = e.all("p").last else { return }
        for a in old.attributes ?? [] { a.detach(); last.addAttribute(a) }
    }
}
