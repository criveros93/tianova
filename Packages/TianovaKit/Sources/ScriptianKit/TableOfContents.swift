import AppKit
import TianovaOOXML

/// What a TOC field instruction asks for.
struct ContentsOptions {
    static let standard = " TOC \\o \"1-3\" \\h \\z "
    var levels = 1...3
    var customStyles: [String: Int] = [:]
    var showsPages = true

    /// nil if it is not a table of contents, or is one of a kind Scriptian can't build.
    init?(_ instruction: String) {
        let words = instruction.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.first?.uppercased() == "TOC" else { return nil }
        // Tables of figures, of marked entries, of one bookmark, and combinations by sequence.
        if words.contains(where: { ["\\c", "\\a", "\\f", "\\b", "\\s", "\\l"].contains($0.lowercased()) }) { return nil }
        func argument(_ flag: String) -> String? {
            guard let r = instruction.range(of: "\\\\\(flag)\\s+\"([^\"]*)\"", options: .regularExpression) else { return nil }
            return instruction[r].split(separator: "\"", omittingEmptySubsequences: false).dropFirst().first.map(String.init)
        }
        if let ends = argument("o")?.split(separator: "-").compactMap({ Int($0) }), ends.count == 2, ends[0] >= 1, ends[0] <= ends[1] {
            levels = ends[0]...min(9, ends[1])
        } else if argument("t") != nil, !words.contains("\\o") { levels = 0...0 }
        let pairs = (argument("t") ?? "").split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }
        for i in stride(from: 0, to: pairs.count - 1, by: 2) { customStyles[pairs[i].lowercased()] = Int(pairs[i + 1]) }
        showsPages = !words.contains("\\n")
    }

    func level(ofStyleNamed name: String) -> Int? {
        let name = name.lowercased()
        if let own = customStyles[name] { return own }
        guard name.hasPrefix("heading "), let n = Int(name.dropFirst(8)), levels.contains(n) else { return nil }
        return n
    }
}

extension Editor {
    private struct Heading { var text: String; var level: Int; var bookmark: String; var location: Int }

    /// Ranges of the tables of contents, both marks included.
    private func contentsFields() -> [(range: NSRange, options: ContentsOptions)] {
        var out: [(NSRange, ContentsOptions)] = [], open: [Int: (Int, ContentsOptions)] = [:]
        for (m, at) in storage.opaqueMarks() {
            if m.role == .open(.field), let o = ContentsOptions(m.name) { open[m.group] = (at, o) }
            if m.role == .close(.field), let (start, o) = open.removeValue(forKey: m.group) { out.append((NSRange(location: start, length: at + 1 - start), o)) }
        }
        return out
    }

    var hasTableOfContents: Bool { !contentsFields().isEmpty }

    func insertTableOfContents() {
        guard currentAttributes.cell == nil else { return NSSound.beep() }
        let paragraph = (storage.string as NSString).paragraphRange(for: NSRange(location: selection.location, length: 0)).location
        // Inside another table of contents there is nothing sensible to do but update it.
        if contentsFields().contains(where: { NSLocationInRange(paragraph, $0.range) }) { return updateTablesOfContents() }
        let xml = Reader.fieldRuns(ContentsOptions.standard), group = OpaqueMark.newGroup()
        let base = document.attributes(style: document.styles.defaultParagraphID)
        func mark(_ raw: String, _ role: OpaqueMark.Role) -> NSAttributedString {
            var a = base
            a[.attachment] = OpaqueMark.make(raw, role, group: group, name: ContentsOptions.standard)
            return NSAttributedString(string: "\u{FFFC}", attributes: a)
        }
        let s = NSMutableAttributedString(attributedString: mark(xml.open, .open(.field)))
        s.append(NSAttributedString(string: "\n", attributes: base))
        s.append(mark(xml.close, .close(.field)))
        s.append(NSAttributedString(string: "\n", attributes: base))
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping(); undoManager.setActionName("Insert Table of Contents") }
        guard edit(NSRange(location: paragraph, length: 0), "Insert Table of Contents", replacement: s) else { return }
        rebuildContents()
        if let field = contentsFields().first(where: { $0.range.location == paragraph }) {
            text.setSelectedRange(NSRange(location: min(storage.length, NSMaxRange(field.range) + 1), length: 0))
        }
    }

    func updateTablesOfContents() {
        guard hasTableOfContents else { return NSSound.beep() }
        undoManager.beginUndoGrouping()
        defer { undoManager.endUndoGrouping(); undoManager.setActionName("Update Table of Contents") }
        rebuildContents()
    }

    private func rebuildContents() {
        bookmarkHeadings()
        // The table itself can push the headings to other pages.
        for _ in 0..<4 {
            var changed = false
            for i in contentsFields().indices {
                let (range, options) = contentsFields()[i]
                let new = contents(options, replacing: range)
                if new.string == storage.attributedSubstring(from: NSRange(location: range.location, length: range.length - 1)).string { continue }
                edit(NSRange(location: range.location, length: range.length - 1), "Update Table of Contents", replacement: new)
                changed = true
            }
            if !changed { break }
        }
        refresh()
    }

    private func headings(_ level: (String) -> Int?) -> [(range: NSRange, level: Int)] {
        let ns = storage.string as NSString, tables = contentsFields().map(\.range)
        var out: [(NSRange, Int)] = []
        storage.enumerateAttribute(.scParagraphStyle, in: NSRange(location: 0, length: ns.length)) { v, r, _ in
            guard let name = (v as? String).flatMap({ document.styles.styles[$0]?.name }), let n = level(name) else { return }
            ns.enumerateSubstrings(in: r, options: .byParagraphs) { _, body, _, _ in
                // The page a heading is on is the one after its page break.
                var body = body
                while body.length > 0, ns.character(at: body.location) == 0x0C { body.location += 1; body.length -= 1 }
                guard !tables.contains(where: { NSLocationInRange(body.location, $0) }) else { return }
                if !self.plainText(body).isEmpty { out.append((body, n)) }
            }
        }
        return out
    }

    /// Heading text as it goes in the table: no marks, objects, breaks or deleted text.
    private func plainText(_ range: NSRange) -> String {
        var s = ""
        storage.enumerateAttribute(.scRevision, in: range) { v, r, _ in
            if (v as? Revision)?.deleted == nil { s += storage.quote(r) }
        }
        return s.components(separatedBy: CharacterSet(charactersIn: "\t\u{2028}\u{0B}\u{0C}")).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private func contentsBookmark(in range: NSRange) -> String? {
        storage.opaqueMarks(in: range).first { $0.mark.role == .open(.bookmark) && $0.mark.name.hasPrefix("_Toc") }?.mark.name
    }

    private func bookmarkHeadings() {
        let options = contentsFields().map(\.options)
        let found = headings { name in options.lazy.compactMap { $0.level(ofStyleNamed: name) }.first }
        var names = Set<String>(), lastID = 0
        for (m, _) in storage.opaqueMarks() where m.role == .open(.bookmark) {
            names.insert(m.name)
            if let r = m.raw.range(of: "w:id=\"\\d+", options: .regularExpression), let n = Int(m.raw[r].dropFirst(6)) { lastID = max(lastID, n) }
        }
        var number = 100_000_000
        // From the end, so earlier ranges stay valid.
        for (r, _) in found.reversed() where contentsBookmark(in: r) == nil {
            repeat { number += 1 } while names.contains("_Toc\(number)")
            lastID += 1
            let group = OpaqueMark.newGroup(), name = "_Toc\(number)"
            func mark(_ raw: String, _ role: OpaqueMark.Role, _ at: Int) -> NSAttributedString {
                var a = storage.attributes(at: at, effectiveRange: nil)
                a[.link] = nil; a[.scRevision] = nil; a[.scComments] = nil; a[.scImageAlt] = nil
                a[.attachment] = OpaqueMark.make(raw, role, group: group, name: name)
                return NSAttributedString(string: "\u{FFFC}", attributes: a)
            }
            let s = NSMutableAttributedString(attributedString: mark("<w:bookmarkStart w:id=\"\(lastID)\" w:name=\"\(name)\"/>", .open(.bookmark), r.location))
            s.append(storage.attributedSubstring(from: r))
            s.append(mark("<w:bookmarkEnd w:id=\"\(lastID)\"/>", .close(.bookmark), NSMaxRange(r) - 1))
            edit(r, "Update Table of Contents", replacement: s)
        }
    }

    private func contents(_ options: ContentsOptions, replacing range: NSRange) -> NSAttributedString {
        let markers = document.numbering.markers(in: storage, trailing: nil), ns = storage.string as NSString
        let found = headings(options.level).map { r, level in
            let number = markers[ns.paragraphRange(for: r).location].map { $0 + "  " } ?? ""
            return Heading(text: number + plainText(r), level: level, bookmark: contentsBookmark(in: r) ?? "", location: r.location)
        }
        let out = NSMutableAttributedString()
        func add(_ s: String, _ a: Attributes, _ mark: OpaqueMark? = nil) {
            var a = a
            a[.attachment] = mark
            out.append(NSAttributedString(string: s, attributes: a))
        }
        let open = storage.opaque(at: range.location)
        guard !found.isEmpty else {
            let a = document.attributes(style: document.styles.defaultParagraphID)
            add("\u{FFFC}", a, open)
            add("No headings found.\n", a)
            return out
        }
        for (i, h) in found.enumerated() {
            var a = document.attributes(style: document.styles.contentsStyle(level: min(9, max(1, h.level))))
            var p = ParaProps(a)
            p.tabs = [TabStop(position: document.page.content.width, kind: "right", leader: "dot")]
            p.apply(to: &a)
            if i == 0 { add("\u{FFFC}", a, open) }
            var linked = a
            linked[.link] = "#" + h.bookmark
            add(h.text, linked)
            if options.showsPages {
                let instruction = " PAGEREF \(h.bookmark) \\h ", xml = Reader.fieldRuns(instruction), group = OpaqueMark.newGroup()
                add("\t", linked)
                add("\u{FFFC}", linked, .make(xml.open, .open(.field), group: group, name: instruction))
                add("\(pageIndex(at: h.location) + document.headerFooters.firstNumber)", linked)
                add("\u{FFFC}", linked, .make(xml.close, .close(.field), group: group))
            }
            add("\n", a)
        }
        return out
    }

    // MARK: Drawing

    /// Fills tabs with the dots or dashes their tab stop asks for.
    func drawLeaders(in view: PageTextView, dirty: NSRect) {
        guard let c = view.textContainer else { return }
        let ns = storage.string as NSString
        let page = layout.characterRange(forGlyphRange: layout.glyphRange(for: c), actualGlyphRange: nil)
        var rest = page
        while rest.length > 0, case let tab = ns.range(of: "\t", range: rest), tab.length > 0 {
            rest = NSRange(location: NSMaxRange(tab), length: NSMaxRange(page) - NSMaxRange(tab))
            let a = storage.attributes(at: tab.location, effectiveRange: nil)
            guard let stops = (a[.paragraphStyle] as? NSParagraphStyle)?.tabStops, stops.contains(where: { $0.options[ParaProps.leaderKey] != nil }) else { continue }
            let g = layout.glyphIndexForCharacter(at: tab.location)
            var glyphs = NSRange()
            let line = layout.lineFragmentRect(forGlyphAt: g, effectiveRange: &glyphs)
            guard line.intersects(dirty) else { continue }
            let from = layout.location(forGlyphAt: g).x, to = layout.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: c).maxX - line.minX
            guard let leader = stops.first(where: { $0.location > from + 0.5 })?.options[ParaProps.leaderKey] as? String,
                  let sign = ["dot": ".", "hyphen": "-", "underscore": "_", "heavy": "_", "middleDot": "·"][leader] else { continue }
            var look: Attributes = [.font: a[.font] ?? NSFont.systemFont(ofSize: 11)]
            look[.foregroundColor] = a[.foregroundColor]
            let width = (sign as NSString).size(withAttributes: look).width, font = look[.font] as! NSFont
            // Measured from the edge of the page, so the dots of consecutive lines are aligned.
            let first = ceil((from + 2) / width), count = Int(floor((to - 2) / width) - first)
            guard width > 0, count > 0 else { continue }
            let y = line.minY + layout.location(forGlyphAt: g).y - font.ascender
            (String(repeating: sign, count: count) as NSString).draw(at: NSPoint(x: line.minX + first * width, y: y), withAttributes: look)
        }
    }
}

extension StyleSheet {
    /// Id of Word's "toc 1"… "toc 9" styles; creates it if the document lacks it.
    func contentsStyle(level: Int) -> String {
        if let id = id(named: "toc \(level)") { return id }
        let id = styles["TOC\(level)"] == nil ? "TOC\(level)" : "TOC\(level)Tianova"
        return add(xml: "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"toc \(level)\"/><w:basedOn w:val=\"\(defaultParagraphID.xmlEscaped)\"/><w:next w:val=\"\(defaultParagraphID.xmlEscaped)\"/><w:uiPriority w:val=\"39\"/><w:unhideWhenUsed/><w:pPr><w:spacing w:after=\"100\"/><w:ind w:left=\"\((level - 1) * 220)\"/></w:pPr></w:style>")
    }
}
