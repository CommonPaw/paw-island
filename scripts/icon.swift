// Draws the app icon: swift scripts/icon.swift && iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns
import AppKit
let out = URL(fileURLWithPath: "AppIcon.iconset", isDirectory: true)
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let t = NSAffineTransform(); t.scale(by: s); t.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(colors: [NSColor(srgbRed: 0.36, green: 0.30, blue: 0.62, alpha: 1), NSColor(srgbRed: 0.09, green: 0.12, blue: 0.32, alpha: 1)])!.draw(in: tile, angle: -90)
    tile.addClip()  // the flares of the island stay inside the tile
    NSColor.black.setFill()
    let island = NSBezierPath()
    island.move(to: NSPoint(x: 210, y: 924))
    island.curve(to: NSPoint(x: 250, y: 884), controlPoint1: NSPoint(x: 240, y: 924), controlPoint2: NSPoint(x: 250, y: 914))
    island.line(to: NSPoint(x: 250, y: 700))
    island.curve(to: NSPoint(x: 340, y: 610), controlPoint1: NSPoint(x: 250, y: 640), controlPoint2: NSPoint(x: 280, y: 610))
    island.line(to: NSPoint(x: 684, y: 610))
    island.curve(to: NSPoint(x: 774, y: 700), controlPoint1: NSPoint(x: 744, y: 610), controlPoint2: NSPoint(x: 774, y: 640))
    island.line(to: NSPoint(x: 774, y: 884))
    island.curve(to: NSPoint(x: 814, y: 924), controlPoint1: NSPoint(x: 774, y: 914), controlPoint2: NSPoint(x: 784, y: 924))
    island.close()
    island.fill()
    NSColor(srgbRed: 0.95, green: 0.64, blue: 0.24, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 320, y: 700, width: 90, height: 90)).fill()
    NSColor.white.setFill()
    for (i, h) in [60.0, 120, 80, 100].enumerated() {
        NSBezierPath(roundedRect: NSRect(x: 560 + Double(i) * 42, y: 745 - h / 2, width: 24, height: h), xRadius: 12, yRadius: 12).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
