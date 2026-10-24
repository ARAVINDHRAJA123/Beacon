// Draws the app icon: a glowing progress arc on a deep glass tile. Writes an .iconset folder.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let tile = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let path = NSBezierPath(roundedRect: tile, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.07, green: 0.10, blue: 0.20, alpha: 1), NSColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 1)])!.draw(in: path, angle: -90)
    let c = NSPoint(x: s / 2, y: s / 2), r = s * 0.24
    let track = NSBezierPath(); track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360); track.lineWidth = s * 0.06
    NSColor(white: 1, alpha: 0.12).setStroke(); track.stroke()
    let arc = NSBezierPath(); arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 250, clockwise: true)
    arc.lineWidth = s * 0.06; arc.lineCapStyle = .round
    let sh = NSShadow(); sh.shadowColor = NSColor(red: 0.3, green: 0.75, blue: 1, alpha: 0.9); sh.shadowBlurRadius = s * 0.05; sh.set()
    NSColor(red: 0.35, green: 0.78, blue: 1, alpha: 1).setStroke(); arc.stroke()
    let dot = NSBezierPath(ovalIn: NSRect(x: c.x - s * 0.045, y: c.y - s * 0.045, width: s * 0.09, height: s * 0.09))
    NSColor(red: 0.45, green: 0.95, blue: 0.75, alpha: 1).setFill(); dot.fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (n, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(n).png"))
}
