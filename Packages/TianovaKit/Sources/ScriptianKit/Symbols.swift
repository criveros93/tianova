import AppKit

extension NSAttributedString.Key {
    /// SymbolRef: a character of a symbol font, shown as another one.
    static let scSymbol = Self("ScriptianSymbol")
}

/// Symbol fonts place their pictures on top of ordinary letters, so what the file says is not what should be seen.
struct SymbolRef: Hashable {
    var shown: String
    /// What the file has: a w:sym element, or a plain character.
    var xml: String?
    var text = ""

    static let fonts: Set<String> = ["Symbol", "Wingdings", "Wingdings 2", "Wingdings 3", "Webdings"]

    /// What to show for a character of a symbol font, or nil if it can be shown as it is.
    static func display(_ u: UnicodeScalar, font: String) -> String? {
        guard fonts.contains(font) else { return nil }
        let code = (0xF000...0xF0FF).contains(u.value) ? u.value - 0xF000 : u.value
        guard code > 0x20, code <= 0xFF else { return nil }
        // The dingbat fonts on the Mac answer to the private codes; its Symbol font, to the real characters.
        return font == "Symbol" ? symbol[code] : UnicodeScalar(0xF000 + code).map(String.init)
    }

    private static let symbol: [UInt32: String] = {
        var t: [UInt32: String] = [:]
        func add(_ from: UInt32, _ s: String) { for (i, c) in s.enumerated() where c != " " { t[from + UInt32(i)] = String(c) } }
        add(0x21, "!∀#∃%&∋()∗+,−./0123456789:;<=>?≅ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ[∴]⊥_‾αβχδεφγηιϕκλμνοπθρστυϖωξψζ{|}∼")
        add(0xA0, "€ϒ′≤⁄∞ƒ♣♦♥♠↔←↑→↓°±″≥×∝∂•÷≠≡≈…⏐⎯↵ℵℑℜ℘⊗⊕∅∩∪⊃⊇⊄⊂⊆∈∉∠∇®©™∏√⋅¬∧∨⇔⇐⇑⇒⇓◊〈®©™∑⎛⎜⎝⎡⎢⎣⎧⎨⎩⎪ 〉∫⌠⎮⌡⎞⎟⎠⎤⎥⎦⎫⎬⎭")
        return t
    }()

    /// Symbols offered by the picker.
    static let palette: [(String, String)] = [
        ("Common", "©®™§¶†‡•…–—°№€£¥¢¿¡«»“”‘’"),
        ("Arrows", "←→↑↓↔↕⇐⇒⇑⇓⇔↩↪➔➢"),
        ("Math", "±×÷=≠≈≡≤≥<>∞√∑∏∫∂∆∇∈∉∩∪⊂⊆∀∃¬∧∨½¼¾²³"),
        ("Greek", "αβγδεζηθικλμνξοπρστυφχψωΓΔΘΛΞΠΣΦΨΩ"),
        ("Shapes", "■□▪▫●○◆◇▲△▼▽★☆✓✔✗✘☐☑☒♠♣♥♦"),
        ("Lines", "─━│┃┄┅═║╌╍▬▁▔"),
    ]
}
