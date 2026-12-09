import AppKit

// The disk image window's background: Rota on the left, an arrow, Applications
// on the right (scripts/dmg-settings.py places the icons on this layout).
// Writes background.png (660×400) and background@2x.png into the folder given.
// Finder draws icon names in black over a custom background, even in Dark Mode,
// so the background stays light.
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let size = NSSize(width: 660, height: 400)
// Icon centres in Finder's top-left coordinates; keep in sync with dmg-settings.py.
let rotaIcon = NSPoint(x: 170, y: 205), applicationsIcon = NSPoint(x: 490, y: 205)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}
func flipped(_ point: NSPoint) -> NSPoint { NSPoint(x: point.x, y: size.height - point.y) }

func centered(_ text: String, font: NSFont, color: NSColor, top: CGFloat) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let measured = (text as NSString).size(withAttributes: attributes)
    (text as NSString).draw(at: NSPoint(x: (size.width - measured.width) / 2, y: size.height - top - measured.height),
                            withAttributes: attributes)
}

func draw() {
    let bounds = NSRect(origin: .zero, size: size)
    NSGradient(starting: color(0xf7f8f9), ending: color(0xe9ecee))!.draw(in: bounds, angle: -90)
    // A soft teal glow behind the arrow.
    let glow = NSGradient(colors: [color(0x0a8794, 0.10), color(0x0a8794, 0)])!
    glow.draw(fromCenter: flipped(NSPoint(x: 330, y: 205)), radius: 0, toCenter: flipped(NSPoint(x: 330, y: 205)), radius: 210, options: [])

    centered("Install Rota", font: .systemFont(ofSize: 24, weight: .semibold), color: color(0x1d1d1f), top: 38)
    centered("Drag Rota into the Applications folder.", font: .systemFont(ofSize: 14), color: color(0x5d5d62), top: 74)

    // Arrow between the icons: a line with a rounded chevron head.
    let y = size.height - rotaIcon.y
    let start = rotaIcon.x + 92, end = applicationsIcon.x - 92
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: start, y: y))
    shaft.line(to: NSPoint(x: end - 4, y: y))
    shaft.lineWidth = 5
    shaft.lineCapStyle = .round
    color(0x0a8794).setStroke()
    shaft.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: end - 20, y: y + 17))
    head.line(to: NSPoint(x: end, y: y))
    head.line(to: NSPoint(x: end - 20, y: y - 17))
    head.lineWidth = 5
    head.lineCapStyle = .round
    head.lineJoinStyle = .round
    head.stroke()

    centered("Then open Rota from Applications.", font: .systemFont(ofSize: 12), color: color(0x6a6a6f), top: 350)
}

try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for (name, scale) in [("background.png", 1), ("background@2x.png", 2)] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size   // points, so the 2× image carries 144 dpi for tiffutil -cathidpicheck
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}
