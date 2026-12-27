import AppKit
import SwiftUI

/// Barra de formato sobre el documento.
struct FormatBar: View {
    @ObservedObject var editor: Editor
    let commands: DocumentCommands
    @State private var showTable = false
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
                    toggle("bold", "Negrita (⌘B)", s.run.bold == true) { editor.toggle(\.bold, "Negrita") }
                    toggle("italic", "Cursiva (⌘I)", s.run.italic == true) { editor.toggle(\.italic, "Cursiva") }
                    toggle("underline", "Subrayado (⌘U)", s.run.underline != "none") { editor.toggleUnderline() }
                    toggle("strikethrough", "Tachado", s.run.strike == true) { editor.toggle(\.strike, "Tachado") }
                    colorMenu
                    highlightMenu
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    align("text.alignleft", "Alinear a la izquierda", "left")
                    align("text.aligncenter", "Centrar", "center")
                    align("text.alignright", "Alinear a la derecha", "right")
                    align("text.justify", "Justificar", "both")
                    spacingMenu
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    toggle("list.bullet", "Viñetas", s.list == .bullet) { editor.toggleList(.bullet) }
                    toggle("list.number", "Numeración", s.list == .number) { editor.toggleList(.number) }
                    button("decrease.indent", "Reducir sangría") { editor.indent(-1) }
                    button("increase.indent", "Aumentar sangría") { editor.indent(1) }
                }
                Divider().frame(height: 20)
                HStack(spacing: 2) {
                    button("photo", "Insertar imagen") { commands.insertImage(nil) }
                    button("tablecells", "Insertar tabla") { showTable = true }
                        .disabled(s.inTable)
                        .popover(isPresented: $showTable, arrowEdge: .bottom) {
                            TablePicker { r, c in showTable = false; editor.insertTable(rows: r, columns: c); commands.focusText() }
                        }
                    button("link", "Vínculo (⌘K)") { commands.editLink(nil) }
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
        .help("Estilo de párrafo")
        .accessibilityLabel("Estilo de párrafo")
    }

    private var fontControls: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(Self.families, id: \.self) { f in
                    Button(f) { editor.formatRuns("Fuente") { $0.fontName = f } }
                }
            } label: { menuLabel(s.run.fontName ?? "", 116) }
            .fixedSize()
            .help("Fuente")
            .accessibilityLabel("Fuente")
            Menu {
                ForEach(Self.sizes, id: \.self) { v in
                    Button("\(Int(v))") { editor.formatRuns("Tamaño") { $0.size = v } }
                }
            } label: { menuLabel(sizeLabel, 26) }
            .fixedSize()
            .help("Tamaño de fuente")
            .accessibilityLabel("Tamaño de fuente")
        }
    }

    /// NSPopUpButton ignora los marcos de SwiftUI: el ancho fijo se consigue con una imagen de texto.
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
        paletteMenu("character", "Color de texto", current: s.run.color, [
            ("Automático", "auto"), ("Azul Scriptian", Templates.accent), ("Gris", "5A6B7B"), ("Rojo", "C0392B"),
            ("Naranja", "D35400"), ("Verde", "1E8449"), ("Turquesa", "148F77"), ("Morado", "6C3FC5"), ("Blanco", "FFFFFF"),
        ]) { c in editor.formatRuns("Color de texto") { $0.color = c } }
    }

    private var highlightMenu: some View {
        paletteMenu("highlighter", "Resaltado", current: s.run.background, [
            ("Ninguno", "none"), ("Amarillo", "FFFF00"), ("Verde", "00FF00"), ("Celeste", "00FFFF"), ("Rosa", "FF00FF"), ("Gris", "C0C0C0"),
        ]) { c in editor.formatRuns("Resaltado") { $0.background = c } }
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
                Button(Double(v).formatted()) { editor.setParagraph("Interlineado") { $0.line = v; $0.lineRule = "auto" } }
            }
            Divider()
            Button("Sin espacio tras el párrafo") { editor.setParagraph("Espaciado") { $0.after = 0 } }
            Button("Con espacio tras el párrafo") { editor.setParagraph("Espaciado") { $0.after = 8 } }
        } label: { Image(systemName: "arrow.up.and.down.text.horizontal") }
            .menuStyle(.borderlessButton)
            .frame(width: 38)
            .help("Interlineado y espaciado")
            .accessibilityLabel("Interlineado y espaciado")
    }

    private func align(_ icon: String, _ help: String, _ v: String) -> some View {
        toggle(icon, help, s.para.alignment == v) { editor.setParagraph("Alineación") { $0.alignment = v } }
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
    /// Azul del logotipo, más claro en modo oscuro para mantener el contraste.
    static let scriptian = Color(nsColor: NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: "7FA8FF")! : NSColor(hex: Templates.accent)!
    })
}

/// Cuadrícula para elegir el tamaño de una tabla nueva.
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
                Stepper("Filas: \(rows)", value: $rows, in: 1...100)
                Stepper("Columnas: \(columns)", value: $columns, in: 1...20)
            }
            Button("Insertar tabla de \(rows) × \(columns)") { pick(rows, columns) }.keyboardShortcut(.defaultAction)
        }
        .padding(12)
    }
}

struct StatusBar: View {
    @ObservedObject var editor: Editor
    @ObservedObject var zoom: ZoomModel

    var body: some View {
        HStack(spacing: 16) {
            Text("Página \(editor.status.page) de \(editor.status.pages)")
            Text(editor.status.words == 1 ? "1 palabra" : "\(editor.status.words) palabras")
            Spacer()
            Slider(value: Binding(get: { zoom.value }, set: { zoom.set($0) }), in: 0.5...3).frame(width: 140)
                .controlSize(.mini).accessibilityLabel("Zoom")
            Button("\(Int((zoom.value * 100).rounded())) %") { zoom.set(1) }
                .buttonStyle(.plain).frame(width: 48, alignment: .trailing).help("Tamaño real")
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

/// Hoja «Configurar página».
struct PageSetupSheet: View {
    @State var page: PageSetup
    let done: (PageSetup?) -> Void
    private static let papers: [(String, CGFloat, CGFloat)] = [("A4", 595.3, 841.9), ("Carta", 612, 792), ("Oficio (Legal)", 612, 1008), ("A5", 419.55, 595.3)]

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
            Text("Configurar página").font(.headline)
            Form {
                Picker("Papel:", selection: Binding(get: { paper }, set: { set($0, landscape) })) {
                    ForEach(Self.papers.indices, id: \.self) { Text(Self.papers[$0].0).tag($0) }
                    if paper < 0 { Text("Personalizado").tag(-1) }
                }
                Picker("Orientación:", selection: Binding(get: { landscape }, set: { set(paper, $0) })) {
                    Text("Vertical").tag(false)
                    Text("Horizontal").tag(true)
                }
                .pickerStyle(.segmented)
                margin("Margen superior (cm):", \.top)
                margin("Margen inferior (cm):", \.bottom)
                margin("Margen izquierdo (cm):", \.left)
                margin("Margen derecho (cm):", \.right)
            }
            if !valid { Text("Los márgenes no dejan espacio para el texto.").font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Aceptar") { done(page) }.keyboardShortcut(.defaultAction).disabled(!valid)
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
