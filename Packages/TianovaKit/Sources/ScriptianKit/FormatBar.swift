import AppKit
import SwiftUI

/// Formatting bar above the document.
struct FormatBar: View {
    @ObservedObject var editor: Editor
    let commands: DocumentCommands
    @State private var showTable = false
    @State private var showSymbols = false
    private static let families = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
    private static let sizes: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 36, 48, 72]

    private var s: EditorStatus { editor.status }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                styleMenu
                fontControls
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    toggle("bold", "Bold (⌘B)", s.run.bold == true) { editor.toggle(\.bold, "Bold") }
                    toggle("italic", "Italic (⌘I)", s.run.italic == true) { editor.toggle(\.italic, "Italic") }
                    toggle("underline", "Underline (⌘U)", s.run.underline != "none") { editor.toggleUnderline() }
                    toggle("strikethrough", "Strikethrough", s.run.strike == true) { editor.toggle(\.strike, "Strikethrough") }
                    colorMenu
                    highlightMenu
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    align("text.alignleft", "Align Left", "left")
                    align("text.aligncenter", "Center", "center")
                    align("text.alignright", "Align Right", "right")
                    align("text.justify", "Justify", "both")
                    spacingMenu
                    bordersMenu
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    toggle("list.bullet", "Bullets", s.list == .bullet) { editor.toggleList(.bullet) }
                    toggle("list.number", "Numbering", s.list == .number) { editor.toggleList(.number) }
                    button("decrease.indent", "Decrease Indent") { editor.indent(-1) }
                    button("increase.indent", "Increase Indent") { editor.indent(1) }
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    button("photo", "Insert Image") { commands.insertImage(nil) }
                    button("tablecells", "Insert Table") { showTable = true }
                        .disabled(s.inTable)
                        .popover(isPresented: $showTable, arrowEdge: .bottom) {
                            TablePicker { r, c in showTable = false; editor.insertTable(rows: r, columns: c); commands.focusText() }
                        }
                    button("link", "Link (⌘K)") { commands.editLink(nil) }
                    button("sum", "Insert Symbol") { showSymbols = true }
                        .popover(isPresented: $showSymbols, arrowEdge: .bottom) { SymbolPicker { editor.insertSymbol($0) } }
                    button("text.bubble", "Comment (⌥⌘M)") { commands.insertComment(nil) }
                    Menu {
                        Button("Footnote…") { commands.insertFootnote(nil) }
                        Divider()
                        Button("Header…") { commands.editHeader(nil) }
                        Button("Footer…") { commands.editFooter(nil) }
                        Divider()
                        Button("Page Number, Bottom Center") { editor.insertPageNumber(.footer, alignment: "center") }
                        Button("Page Number, Bottom Right") { editor.insertPageNumber(.footer, alignment: "right") }
                        Button("Page Number, Top Right") { editor.insertPageNumber(.header, alignment: "right") }
                    } label: { Image(systemName: "number.square") }
                        .menuStyle(.borderlessButton)
                        .frame(width: 38)
                        .help("Footnote, Header, Footer and Page Number")
                        .accessibilityLabel("Footnote, Header, Footer and Page Number")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var styleMenu: some View {
        Menu {
            ForEach(Array(editor.document.styles.menu.enumerated()), id: \.offset) { _, item in
                Button(item.label) { editor.applyStyle(item.id ?? editor.document.styles.id(for: item.builtin!)) }
            }
        } label: { menuLabel(s.styleLabel, 96) }
        .fixedSize()
        .help("Paragraph Style")
        .accessibilityLabel("Paragraph Style")
    }

    private var fontControls: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(Self.families, id: \.self) { f in
                    Button(f) { editor.formatRuns("Font") { $0.fontName = f } }
                }
            } label: { menuLabel(s.run.fontName ?? "", 116) }
            .fixedSize()
            .help("Font")
            .accessibilityLabel("Font")
            Menu {
                ForEach(Self.sizes, id: \.self) { v in
                    Button("\(Int(v))") { editor.formatRuns("Size") { $0.size = v } }
                }
            } label: { menuLabel(sizeLabel, 26) }
            .fixedSize()
            .help("Font Size")
            .accessibilityLabel("Font Size")
        }
    }

    /// NSPopUpButton ignores SwiftUI frames, so the fixed width comes from an image of the text.
    private func menuLabel(_ text: String, _ width: CGFloat) -> some View {
        Image(nsImage: Self.label(text, width)).renderingMode(.template)
    }

    private static func label(_ text: String, _ width: CGFloat) -> NSImage {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let i = NSImage(size: NSSize(width: width, height: 16), flipped: false) { r in
            (text as NSString).draw(in: r, withAttributes: [.font: NSFont.systemFont(ofSize: 13), .paragraphStyle: p])
            return true
        }
        i.isTemplate = true
        i.accessibilityDescription = text
        return i
    }

    private var sizeLabel: String { Double(s.run.size ?? 11).formatted(.number.precision(.fractionLength(0...1))) }

    private var colorMenu: some View {
        paletteMenu("character", "Text Color", current: s.run.color, [
            ("Automatic", "auto"), ("Scriptian Blue", Templates.accent), ("Gray", "5A6B7B"), ("Red", "C0392B"),
            ("Orange", "D35400"), ("Green", "1E8449"), ("Teal", "148F77"), ("Purple", "6C3FC5"), ("White", "FFFFFF"),
        ]) { c in editor.formatRuns("Text Color") { $0.color = c } }
    }

    private var highlightMenu: some View {
        paletteMenu("highlighter", "Highlight", current: s.run.background, [
            ("None", "none"), ("Yellow", "FFFF00"), ("Green", "00FF00"), ("Cyan", "00FFFF"), ("Pink", "FF00FF"), ("Gray", "C0C0C0"),
        ]) { c in editor.formatRuns("Highlight") { $0.background = c } }
    }

    private func paletteMenu(_ icon: String, _ help: String, current: String?, _ colors: [(String, String)], _ pick: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(colors, id: \.1) { name, hex in
                Button { pick(hex) } label: {
                    if let c = NSColor(hex: hex) { Image(nsImage: Self.swatch(c)) }
                    Text(name)
                }
            }
        } label: {
            Image(systemName: icon)
        }
        .menuStyle(.borderlessButton)
        .tint(current.flatMap { NSColor(hex: $0) }.map { Color(nsColor: $0) } ?? .primary)
        .frame(width: 38)
        .help(help)
        .accessibilityLabel(help)
    }

    private static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            c.setFill()
            let p = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            p.fill()
            NSColor.gray.setStroke()
            p.stroke()
            return true
        }
    }

    private var spacingMenu: some View {
        Menu {
            ForEach([1, 1.15, 1.5, 2], id: \.self) { (v: CGFloat) in
                Button(Double(v).formatted()) { editor.setParagraph("Line Spacing") { $0.line = v; $0.lineRule = "auto" } }
            }
            Divider()
            Button("No Space After Paragraph") { editor.setParagraph("Spacing") { $0.after = 0 } }
            Button("Add Space After Paragraph") { editor.setParagraph("Spacing") { $0.after = 8 } }
        } label: { Image(systemName: "arrow.up.and.down.text.horizontal") }
            .menuStyle(.borderlessButton)
            .frame(width: 38)
            .help("Line and Paragraph Spacing")
            .accessibilityLabel("Line and Paragraph Spacing")
    }

    private var bordersMenu: some View {
        Menu {
            Button("Horizontal Line") { editor.insertHorizontalLine() }
            Divider()
            Button("Bottom Border") { editor.setParagraph("Borders") { $0.borders = .below } }
            Button("Top Border") { editor.setParagraph("Borders") { $0.borders = .above } }
            Button("Box") { editor.setParagraph("Borders") { $0.borders = .box } }
            Button("No Border") { editor.setParagraph("Borders") { $0.borders = Borders() } }
            Divider()
            Menu("Shading") {
                ForEach(Self.shades, id: \.1) { name, hex in
                    Button { editor.setParagraph("Shading") { $0.shading = hex } } label: {
                        if let c = NSColor(hex: hex) { Image(nsImage: Self.swatch(c)) }
                        Text(name)
                    }
                }
            }
        } label: { Image(systemName: "square.split.1x2") }
            .menuStyle(.borderlessButton)
            .frame(width: 38)
            .help("Borders and Shading")
            .accessibilityLabel("Borders and Shading")
    }
    private static let shades = [("None", "none"), ("Light Blue", "DCE6FB"), ("Light Gray", "EDEFF2"), ("Light Yellow", "FFF2CC"), ("Light Green", "E2F0D9"), ("Light Red", "FBE3E0")]

    private func align(_ icon: String, _ help: String, _ v: String) -> some View {
        toggle(icon, help, s.para.alignment == v) { editor.setParagraph("Alignment") { $0.alignment = v } }
    }

    private func button(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        toggle(icon, help, false, action)
    }

    private func toggle(_ icon: String, _ help: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 28, height: 26)
                .foregroundStyle(on ? Color.scriptian : .primary)
                .background(on ? Color.scriptian.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension Color {
    /// Logo blue, lighter in dark mode to keep enough contrast.
    static let scriptian = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: "7FA8FF")! : NSColor(hex: Templates.accent)!
    })
}

/// Symbols by group; stays open to insert several.
private struct SymbolPicker: View {
    let pick: (String) -> Void
    @State private var group = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Group", selection: $group) {
                ForEach(SymbolRef.palette.indices, id: \.self) { Text(SymbolRef.palette[$0].0).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 11), alignment: .leading, spacing: 4) {
                ForEach(Array(SymbolRef.palette[group].1.map(String.init).enumerated()), id: \.offset) { _, s in
                    Button { pick(s) } label: {
                        Text(s).font(.system(size: 17)).frame(width: 32, height: 30)
                            .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(s.unicodeScalars.first?.properties.name?.capitalized ?? s)
                    .help(s.unicodeScalars.first?.properties.name?.capitalized ?? s)
                }
            }
            .frame(minHeight: 132, alignment: .top)
            Button("More Symbols…") { NSApp.orderFrontCharacterPalette(nil) }
        }
        .padding(14)
        .frame(width: 424)
    }
}

/// List of headings to move around the document.
struct NavigatorPanel: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Navigator").font(.headline).padding(12)
            if editor.outline.isEmpty {
                Text("Use the Title and Heading styles to see the structure of your document here.")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(editor.outline) { item in
                            Button { editor.select(NSRange(location: item.range.location, length: 0)) } label: {
                                Text(item.text).font(item.level == 1 ? .body.weight(.medium) : .callout).lineLimit(2)
                                    .padding(.leading, CGFloat(min(item.level, 6) - 1) * 14)
                                    .padding(.vertical, 5).padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(current == item.id ? Color.scriptian.opacity(0.16) : .clear)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(current == item.id ? .isSelected : [])
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.bar)
        .overlay(alignment: .trailing) { Rectangle().fill(.separator).frame(width: 1) }
    }

    /// The heading the insertion point is under.
    private var current: Int? {
        editor.outline.last { $0.range.location <= editor.status.location }?.id
    }
}

/// "Image Size" sheet.
struct ImageSizeSheet: View {
    @State var size: NSSize
    let original: NSSize
    let done: (NSSize?) -> Void
    @State private var locked = true

    private func field(_ label: String, _ get: @escaping () -> CGFloat, _ set: @escaping (CGFloat) -> Void) -> some View {
        TextField(label, value: Binding(get: { Double(get()) / 72 * 2.54 }, set: { set(CGFloat($0) / 2.54 * 72) }), format: .number.precision(.fractionLength(0...2)))
    }
    private var valid: Bool { size.width >= 4 && size.height >= 4 && size.width <= 1584 && size.height <= 1584 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Image Size").font(.headline)
            Form {
                field("Width (cm):", { size.width }) { w in size = NSSize(width: w, height: locked ? size.height * w / max(1, size.width) : size.height) }
                field("Height (cm):", { size.height }) { h in size = NSSize(width: locked ? size.width * h / max(1, size.height) : size.width, height: h) }
                Toggle("Keep proportions", isOn: $locked)
            }
            if !valid { Text("Enter a size between 0.15 and 55 cm.").font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Original Size") { size = original }
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("OK") { done(size) }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

/// Grid for choosing the size of a new table.
private struct TablePicker: View {
    let pick: (Int, Int) -> Void
    @State private var rows = 3
    @State private var columns = 3

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 3) {
                ForEach(1...8, id: \.self) { r in
                    HStack(spacing: 3) {
                        ForEach(1...8, id: \.self) { c in
                            Rectangle()
                                .fill(r <= rows && c <= columns ? Color.scriptian.opacity(0.35) : Color.gray.opacity(0.12))
                                .border(Color.gray.opacity(0.5), width: 0.5)
                                .frame(width: 18, height: 18)
                                .onHover { if $0 { rows = r; columns = c } }
                                .onTapGesture { pick(r, c) }
                        }
                    }
                }
            }
            .accessibilityHidden(true)
            HStack {
                Stepper("Rows: \(rows)", value: $rows, in: 1...100)
                Stepper("Columns: \(columns)", value: $columns, in: 1...20)
            }
            Button("Insert \(rows) × \(columns) Table") { pick(rows, columns) }.keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }
}

struct StatusBar: View {
    @ObservedObject var editor: Editor
    @ObservedObject var zoom: ZoomModel

    var body: some View {
        HStack(spacing: 16) {
            Text("Page \(editor.status.page) of \(editor.status.pages)")
            if editor.isTracking {
                Button { editor.setTracking(false) } label: { Label("Tracking changes", systemImage: "record.circle").foregroundStyle(Color.scriptian) }
                    .buttonStyle(.plain).help("Stop tracking changes")
            }
            Text(editor.status.words == 1 ? "1 word" : "\(editor.status.words) words")
            Spacer()
            Slider(value: Binding(get: { zoom.value }, set: { zoom.set($0) }), in: 0.5...3).frame(width: 140)
                .controlSize(.mini).accessibilityLabel("Zoom")
            Button("\(Int((zoom.value * 100).rounded()))%") { zoom.set(1) }
                .buttonStyle(.plain).frame(width: 48, alignment: .trailing).help("Actual Size")
        }
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

final class ZoomModel: ObservableObject {
    @Published var value: CGFloat = 1
    weak var scroll: NSScrollView?

    func set(_ v: CGFloat) {
        guard let scroll else { return }
        let b = scroll.contentView.bounds
        scroll.setMagnification(min(3, max(0.5, v)), centeredAt: NSPoint(x: b.midX, y: b.midY))
        value = scroll.magnification
    }
}

/// "Page Setup" sheet.
struct PageSetupSheet: View {
    @State var page: PageSetup
    let done: (PageSetup?) -> Void
    private static let papers: [(String, CGFloat, CGFloat)] = [("A4", 595.3, 841.9), ("Letter", 612, 792), ("Legal", 612, 1008), ("A5", 419.55, 595.3)]

    private var landscape: Bool { page.width > page.height }
    private var paper: Int {
        let short = min(page.width, page.height), long = max(page.width, page.height)
        return Self.papers.firstIndex { abs($0.1 - short) < 2 && abs($0.2 - long) < 2 } ?? -1
    }
    private func set(_ i: Int, _ land: Bool) {
        let (w, h) = i >= 0 ? (Self.papers[i].1, Self.papers[i].2) : (min(page.width, page.height), max(page.width, page.height))
        page.width = land ? h : w
        page.height = land ? w : h
    }
    private var valid: Bool {
        [page.top, page.bottom, page.left, page.right].allSatisfy { $0 >= 0 }
            && page.width - page.left - page.right >= 72 && page.height - page.top - page.bottom >= 72
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Page Setup").font(.headline)
            Form {
                Picker("Paper:", selection: Binding(get: { paper }, set: { set($0, landscape) })) {
                    ForEach(Self.papers.indices, id: \.self) { Text(Self.papers[$0].0).tag($0) }
                    if paper < 0 { Text("Custom").tag(-1) }
                }
                Picker("Orientation:", selection: Binding(get: { landscape }, set: { set(paper, $0) })) {
                    Text("Portrait").tag(false)
                    Text("Landscape").tag(true)
                }
                .pickerStyle(.segmented)
                margin("Top margin (cm):", \.top)
                margin("Bottom margin (cm):", \.bottom)
                margin("Left margin (cm):", \.left)
                margin("Right margin (cm):", \.right)
            }
            if !valid { Text("The margins leave no room for text.").font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("OK") { done(page) }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func margin(_ label: String, _ k: WritableKeyPath<PageSetup, CGFloat>) -> some View {
        TextField(label, value: Binding(get: { Double(page[keyPath: k]) / 72 * 2.54 }, set: { page[keyPath: k] = CGFloat($0) / 2.54 * 72 }),
                  format: .number.precision(.fractionLength(0...2)))
    }
}
