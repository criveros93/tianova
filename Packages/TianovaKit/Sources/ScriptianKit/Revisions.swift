import AppKit
import TianovaOOXML

extension NSAttributedString.Key {
    /// Revision: tracked insertion or deletion.
    static let scRevision = Self("ScriptianRevision")
}

/// Who made a tracked change and when. The date stays as written in the file.
struct RevisionMark: Hashable {
    var author: String
    var date: String

    init(author: String, date: String) { self.author = author; self.date = date }
    init(_ e: XMLElement) { author = e.attr("author") ?? ""; date = e.attr("date") ?? "" }

    static func now(_ author: String) -> RevisionMark { RevisionMark(author: author, date: CommentXML.string(Date())) }

    func xml(_ tag: String, id: Int, closed: Bool) -> String {
        "<w:\(tag) w:id=\"\(id)\" w:author=\"\(author.xmlEscaped)\"" + (date.isEmpty ? "" : " w:date=\"\(date.xmlEscaped)\"") + (closed ? "/>" : ">")
    }
}

/// Text can be inserted by one person and then deleted by another before either change is accepted.
struct Revision: Hashable {
    var inserted: RevisionMark?
    var deleted: RevisionMark?

    /// What remains of the text after deciding on the change: nil to remove it, or its new state.
    func resolved(accept: Bool, all: Bool) -> Revision? {
        if deleted != nil {
            if accept { return nil }
            return inserted == nil ? Revision() : all ? nil : Revision(inserted: inserted)
        }
        return accept ? Revision() : nil
    }
    var isEmpty: Bool { inserted == nil && deleted == nil }
}

struct ChangeItem: Identifiable, Equatable {
    var range: NSRange
    var mark: RevisionMark
    var isDeletion: Bool
    var quote: String
    var id: Int { range.location }
}

extension Editor {
    // MARK: Recording

    /// Decides on an edit made through the text view while changes are being tracked.
    /// Returns true to let it proceed.
    func trackEdit(_ ranges: [NSRange], _ strings: [String]?) -> Bool {
        guard isTracking, !isApplying, let strings, !undoManager.isUndoing, !undoManager.isRedoing else { return true }
        if ranges.count == 1, let r = ranges.first, r.length == 0 || ownInsertion(r) && !strings[0].isEmpty {
            markNextInsertion = true
            return true
        }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping() }
        // From the end, so earlier ranges stay valid.
        for (r, s) in zip(ranges, strings).sorted(by: { $0.0.location > $1.0.location }) {
            // Find and Replace works far from the insertion point: the new text looks like what it replaces.
            var look = r.length > 0 ? storage.attributes(at: r.location, effectiveRange: nil) : text.typingAttributes
            for k in [NSAttributedString.Key.attachment, .scField, .scImageAlt, .scSection, .scSymbol, .scTab] { look[k] = nil }
            let end = r.length > 0 ? trackedDelete(r) : r.location
            text.setSelectedRange(NSRange(location: s.isEmpty && !deletesForward ? r.location : end, length: 0))
            if !s.isEmpty { insertText(NSAttributedString(string: s, attributes: look), "Typing") }
        }
        return false
    }

    /// Marks the selection as deleted and leaves the insertion point after it, ready for new content.
    func trackSelectionRemoval() {
        guard isTracking, selection.length > 0 else { return }
        text.setSelectedRange(NSRange(location: trackedDelete(selection), length: 0))
    }

    private func ownInsertion(_ r: NSRange) -> Bool {
        var own = true
        storage.enumerateAttribute(.scRevision, in: r) { v, _, stop in
            let rev = v as? Revision
            if rev?.inserted?.author != author || rev?.deleted != nil { own = false; stop.pointee = true }
        }
        return own
    }

    /// The paragraph mark that closes a table cell cannot go away without breaking the table.
    private func closesCell(_ i: Int) -> Bool {
        guard (storage.string as NSString).character(at: i) == 0x0A, let cell = storage.attributes(at: i, effectiveRange: nil).cell else { return false }
        return i + 1 >= storage.length || storage.attributes(at: i + 1, effectiveRange: nil).cell !== cell
    }

    /// Rebuilds `range` deciding piece by piece: nil removes the text, an empty revision clears the mark.
    @discardableResult
    private func rewrite(_ range: NSRange, _ name: String, _ decide: (Revision?) -> Revision?) -> Int {
        let out = NSMutableAttributedString()
        storage.enumerateAttribute(.scRevision, in: range) { v, r, _ in
            let result = decide(v as? Revision)
            let append = { [storage] (r: NSRange, rev: Revision?) in
                let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
                let whole = NSRange(location: 0, length: piece.length)
                piece.removeAttribute(.scRevision, range: whole)
                if let rev, !rev.isEmpty { piece.addAttribute(.scRevision, value: rev, range: whole) }
                out.append(piece)
            }
            if let result { return append(r, result) }
            for i in r.location..<NSMaxRange(r) where closesCell(i) { append(NSRange(location: i, length: 1), nil) }
        }
        edit(range, name, replacement: out)
        return range.location + out.length
    }

    private func trackedDelete(_ range: NSRange) -> Int {
        let mark = RevisionMark.now(author)
        return rewrite(range, "Delete") { old in
            if old?.deleted != nil { return old }
            if old?.inserted?.author == author { return nil }
            return Revision(inserted: old?.inserted, deleted: mark)
        }
    }

    // MARK: Review

    func findChanges() -> [ChangeItem] {
        var out: [ChangeItem] = []
        storage.enumerateAttribute(.scRevision, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            guard let rev = v as? Revision, let mark = rev.deleted ?? rev.inserted else { return }
            let deletion = rev.deleted != nil
            if let last = out.last, NSMaxRange(last.range) == r.location, last.isDeletion == deletion, last.mark.author == mark.author {
                out[out.count - 1].range.length += r.length
            } else { out.append(ChangeItem(range: r, mark: mark, isDeletion: deletion, quote: "")) }
        }
        for i in out.indices {
            let r = out[i].range
            let s = storage.quote(NSRange(location: r.location, length: min(r.length, 160)), object: "[object]")
            let shown = s.replacingOccurrences(of: "\n", with: "¶ ")
            out[i].quote = shown.trimmingCharacters(in: .whitespaces).isEmpty ? "(space)" : shown
        }
        return out
    }

    func resolve(_ item: ChangeItem, accept: Bool) {
        guard NSMaxRange(item.range) <= storage.length else { return }
        rewrite(item.range, accept ? "Accept Change" : "Reject Change") { $0.map { $0.resolved(accept: accept, all: false) } ?? Revision() }
        text.setSelectedRange(NSRange(location: min(item.range.location, storage.length), length: 0))
    }

    func resolveAll(accept: Bool) {
        guard let first = changes.first, let last = changes.last else { return }
        let range = NSUnionRange(first.range, last.range)
        rewrite(range, accept ? "Accept All Changes" : "Reject All Changes") { $0.map { $0.resolved(accept: accept, all: true) } ?? Revision() }
        text.setSelectedRange(NSRange(location: min(range.location, storage.length), length: 0))
    }

    /// The change at the insertion point or touching the selection.
    var currentChange: ChangeItem? {
        let s = selection
        return changes.first { s.location <= NSMaxRange($0.range) && NSMaxRange(s) >= $0.range.location }
    }

    func selectNextChange(_ step: Int) {
        guard !changes.isEmpty else { return NSSound.beep() }
        let s = selection
        let next = step > 0 ? changes.first { $0.range.location >= NSMaxRange(s) && $0.range != s } ?? changes[0]
            : changes.last { NSMaxRange($0.range) <= s.location && $0.range != s } ?? changes[changes.count - 1]
        select(next.range)
    }

    // MARK: Drawing

    private static let palette = ["B3261E", "1E4FB8", "1E7A3C", "8A4B00", "6C3FC5"]
    static func color(for author: String) -> NSColor {
        // Stable between launches, unlike hashValue.
        NSColor(hex: palette[author.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % palette.count])!
    }

    /// Underlines insertions and strikes out deletions, also on paper: deleted text must never pass for final text.
    func drawRevisions(in view: PageTextView, dirty: NSRect) {
        guard !changes.isEmpty, let c = view.textContainer else { return }
        let chars = layout.characterRange(forGlyphRange: layout.glyphRange(for: c), actualGlyphRange: nil)
        storage.enumerateAttribute(.scRevision, in: chars) { v, r, _ in
            guard let rev = v as? Revision, let mark = rev.deleted ?? rev.inserted else { return }
            let glyphs = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil), color = Self.color(for: mark.author)
            layout.enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
                let part = NSIntersectionRange(glyphs, lineGlyphs)
                guard part.length > 0, line.intersects(dirty) else { return }
                let at = self.layout.characterIndexForGlyph(at: part.location)
                let font = self.storage.attribute(.font, at: at, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 11)
                let box = self.layout.boundingRect(forGlyphRange: part, in: c)
                let baseline = line.minY + self.layout.location(forGlyphAt: part.location).y
                color.setFill()
                let last = self.layout.characterIndexForGlyph(at: NSMaxRange(part) - 1)
                var width = box.width
                if (self.storage.string as NSString).character(at: last) == 0x0A {
                    // A changed paragraph mark is invisible on its own.
                    let x = self.layout.location(forGlyphAt: NSMaxRange(part) - 1).x + line.minX
                    ("¶" as NSString).draw(at: NSPoint(x: x + 1, y: baseline - font.ascender), withAttributes: [.font: font, .foregroundColor: color])
                    width = x - box.minX + ("¶" as NSString).size(withAttributes: [.font: font]).width + 1
                }
                if rev.inserted != nil { NSRect(x: box.minX, y: baseline + 1.5, width: width, height: 1).fill() }
                if rev.deleted != nil { NSRect(x: box.minX, y: baseline - font.xHeight / 2 - 0.5, width: width, height: 1).fill() }
            }
        }
    }
}
