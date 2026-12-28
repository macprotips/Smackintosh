// Draws the app icon: `swift icon.swift out.png`. Run by build.sh.
import AppKit
let s = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(colors: [NSColor(srgbRed: 0.42, green: 0.80, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.10, green: 0.38, blue: 0.86, alpha: 1)])!.draw(in: tile, angle: -90)
tile.addClip()
// light from above
NSGradient(colors: [NSColor(white: 1, alpha: 0.30), NSColor(white: 1, alpha: 0)])!.draw(in: NSRect(x: 100, y: 520, width: 824, height: 404), angle: -90)
func shadow(_ alpha: Double, _ blur: Double, _ down: Double, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow(); s.shadowColor = NSColor(srgbRed: 0.02, green: 0.10, blue: 0.34, alpha: alpha); s.shadowBlurRadius = blur; s.shadowOffset = NSSize(width: 0, height: -down); s.set()
    draw(); NSGraphicsContext.restoreGraphicsState()
}
func turned(_ x: Double, _ y: Double, _ degrees: Double, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let t = NSAffineTransform(); t.translateX(by: x, yBy: y); t.rotate(byDegrees: degrees); t.concat()
    draw(); NSGraphicsContext.restoreGraphicsState()
}
// a snapped menu bar
for (x, y, degrees, sign) in [(100.0, 800.0, -17.0, 1.0), (924.0, 800.0, 11.0, -1.0)] {
    turned(x, y, degrees) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: -120 * sign, y: 0))
        for (i, tooth) in [0.0, 26, 6, 34, 0].enumerated() { p.line(to: NSPoint(x: (400 - tooth) * sign, y: Double(i) * 22)) }
        p.line(to: NSPoint(x: -120 * sign, y: 88)); p.close()
        shadow(0.38, 34, 16) { NSColor.white.setFill(); p.fill() }
        NSGradient(colors: [.white, NSColor(srgbRed: 0.84, green: 0.92, blue: 1, alpha: 1)])!.draw(in: p, angle: -90)
    }
}
// the apple, with a trail that fades upwards
for (x, top, alpha) in [(424.0, 735.0, 0.42), (497, 700, 0.55), (570, 750, 0.34)] {
    NSGradient(colors: [NSColor(white: 1, alpha: alpha), NSColor(white: 1, alpha: 0)])!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: x, y: 520, width: 30, height: top - 520), xRadius: 15, yRadius: 15), angle: 90)
}
turned(512, 382, -14) {
    let red = NSBezierPath()
    red.move(to: NSPoint(x: 0, y: 118))
    red.curve(to: NSPoint(x: 195, y: 10), controlPoint1: NSPoint(x: 92, y: 182), controlPoint2: NSPoint(x: 200, y: 132))
    red.curve(to: NSPoint(x: 0, y: -186), controlPoint1: NSPoint(x: 190, y: -124), controlPoint2: NSPoint(x: 94, y: -226))
    red.curve(to: NSPoint(x: -195, y: 10), controlPoint1: NSPoint(x: -94, y: -226), controlPoint2: NSPoint(x: -190, y: -124))
    red.curve(to: NSPoint(x: 0, y: 118), controlPoint1: NSPoint(x: -200, y: 132), controlPoint2: NSPoint(x: -92, y: 182))
    shadow(0.55, 60, 34) { NSColor.red.setFill(); red.fill() }
    NSGraphicsContext.saveGraphicsState()
    red.addClip()
    NSGradient(colorsAndLocations: (NSColor(srgbRed: 1, green: 0.47, blue: 0.40, alpha: 1), 0), (NSColor(srgbRed: 0.93, green: 0.17, blue: 0.19, alpha: 1), 0.5),
               (NSColor(srgbRed: 0.62, green: 0.03, blue: 0.12, alpha: 1), 1))!
        .draw(fromCenter: NSPoint(x: -70, y: 80), radius: 0, toCenter: NSPoint(x: -20, y: 10), radius: 260, options: .drawsAfterEndingLocation)
    // the dip around the stem, and light bounced up from below
    NSGradient(colors: [NSColor(srgbRed: 0.45, green: 0, blue: 0.06, alpha: 0.6), NSColor(srgbRed: 0.45, green: 0, blue: 0.06, alpha: 0)])!
        .draw(fromCenter: NSPoint(x: 0, y: 128), radius: 0, toCenter: NSPoint(x: 0, y: 122), radius: 74, options: [])
    NSGradient(colors: [NSColor(srgbRed: 1, green: 0.62, blue: 0.60, alpha: 0), NSColor(srgbRed: 1, green: 0.62, blue: 0.60, alpha: 0.5)])!
        .draw(fromCenter: NSPoint(x: -10, y: 26), radius: 196, toCenter: NSPoint(x: -10, y: 26), radius: 238, options: [])
    NSGraphicsContext.restoreGraphicsState()
    let stem = NSBezierPath(); stem.lineWidth = 20; stem.lineCapStyle = .round
    stem.move(to: NSPoint(x: 0, y: 108)); stem.curve(to: NSPoint(x: 26, y: 206), controlPoint1: NSPoint(x: 0, y: 150), controlPoint2: NSPoint(x: 8, y: 180))
    NSColor(srgbRed: 0.33, green: 0.18, blue: 0.09, alpha: 1).setStroke(); stem.stroke()
    let leaf = NSBezierPath(); leaf.move(to: NSPoint(x: 20, y: 158))
    leaf.curve(to: NSPoint(x: 158, y: 214), controlPoint1: NSPoint(x: 44, y: 222), controlPoint2: NSPoint(x: 108, y: 232))
    leaf.curve(to: NSPoint(x: 20, y: 158), controlPoint1: NSPoint(x: 136, y: 150), controlPoint2: NSPoint(x: 70, y: 134))
    shadow(0.3, 18, 8) { NSColor.green.setFill(); leaf.fill() }
    NSGradient(colors: [NSColor(srgbRed: 0.62, green: 0.90, blue: 0.34, alpha: 1), NSColor(srgbRed: 0.24, green: 0.62, blue: 0.18, alpha: 1)])!.draw(in: leaf, angle: -70)
    // a soft highlight
    turned(-102, 52, 32) {
        NSGradient(colors: [NSColor(white: 1, alpha: 0.78), NSColor(white: 1, alpha: 0.10)])!.draw(in: NSBezierPath(ovalIn: NSRect(x: -27, y: -56, width: 54, height: 112)), angle: -90)
    }
}
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
