// Dibuja el icono de Scriptian según resources/logos/all_logos.png.
// Uso: swift scripts/make-icon.swift Apps/Scriptian/Scriptian/Assets.xcassets/AppIcon.appiconset
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func draw() {   // lienzo de 1024; el icono ocupa 824, como marca la plantilla de macOS
    let box = NSRect(x: 100, y: 100, width: 824, height: 824), k = box.width / 164
    // Coordenadas del logotipo original: 164 × 164, origen arriba a la izquierda.
    func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: box.minX + x * k, y: box.maxY - y * k) }
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(origin: pt(x, y + h), size: NSSize(width: w * k, height: h * k)) }

    let tile = NSBezierPath(roundedRect: box, xRadius: 36 * k, yRadius: 36 * k)
    NSGradient(colors: [color(0x4F8AF5), color(0x1F55C6), color(0x15348F)])!.draw(in: tile, angle: -55)

    color(0xFFFFFF, 0.38).setFill()
    NSBezierPath(roundedRect: rect(39, 39, 72, 92), xRadius: 5 * k, yRadius: 5 * k).fill()

    let page = NSBezierPath()
    page.move(to: pt(98, 29))
    page.line(to: pt(120, 51))
    page.appendArc(from: pt(120, 127), to: pt(110, 127), radius: 5 * k)
    page.appendArc(from: pt(48, 127), to: pt(48, 100), radius: 5 * k)
    page.appendArc(from: pt(48, 29), to: pt(60, 29), radius: 5 * k)
    page.close()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x0A1E5C, 0.45)
    shadow.shadowBlurRadius = 5 * k
    shadow.shadowOffset = NSSize(width: 0, height: -2 * k)
    shadow.set()
    NSColor.white.setFill()
    page.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: .white, ending: color(0xE4ECF6))!.draw(in: page, angle: -60)

    let fold = NSBezierPath()
    fold.move(to: pt(98, 29))
    fold.line(to: pt(120, 51))
    fold.appendArc(from: pt(98, 51), to: pt(98, 29), radius: 5 * k)
    fold.close()
    color(0xBCCAEC).setFill()
    fold.fill()

    color(0x1A409F).setStroke()
    for (y, x) in [(65, 100), (75.5, 106), (85.5, 106), (95.5, 93)] as [(CGFloat, CGFloat)] {
        let l = NSBezierPath()
        l.lineWidth = 3.2 * k
        l.lineCapStyle = .round
        l.move(to: pt(61.5, y))
        l.line(to: pt(x, y))
        l.stroke()
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
var images: [String] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale, name = "icon_\(size)@\(scale)x.png"
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let t = NSAffineTransform()
        t.scale(by: CGFloat(px) / 1024)
        t.concat()
        draw()
        try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
        images.append("{\"idiom\":\"mac\",\"size\":\"\(size)x\(size)\",\"scale\":\"\(scale)x\",\"filename\":\"\(name)\"}")
    }
}
try "{\"images\":[\n\(images.joined(separator: ",\n"))\n],\"info\":{\"author\":\"xcode\",\"version\":1}}\n"
    .write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
