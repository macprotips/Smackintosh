// Films a style off screen on a made-up desktop, for the website: film <style|still> <seconds>. Writes .build/film-<style>.mp4.
// Seconds used: break 11 (cut to start at 1.85), hole 46, melt 9, paper 6, pixels 10.
import AppKit
import Metal
import SpriteKit
import UniformTypeIdentifiers

let size = CGSize(width: 1280, height: 800), scale: CGFloat = 2, wide = Int(size.width * scale), high = Int(size.height * scale)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// Draws with the origin at the top left, in points.
func draw(_ s: CGSize, _ body: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: Int(s.width * scale), height: Int(s.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: s.height * scale); c.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    body(c)
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()!
}
func color(_ hex: Int, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) }
func text(_ s: String, _ p: CGPoint, _ size: CGFloat, _ c: NSColor, _ w: NSFont.Weight = .regular, shadow: Bool = false, centred: Bool = false) {
    var a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: w), .foregroundColor: c]
    if shadow { let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowOffset = .init(width: 0, height: -1); s.shadowColor = .black.withAlphaComponent(0.6); a[.shadow] = s }
    let t = NSAttributedString(string: s, attributes: a)
    t.draw(at: CGPoint(x: centred ? p.x - t.size().width / 2 : p.x, y: p.y))
}
func put(_ i: CGImage, _ r: CGRect) {
    NSImage(cgImage: i, size: r.size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
}
func put(_ i: NSImage, _ r: CGRect) { i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue]) }

// MARK: The desktop

/// Dusk over the hills.
let wallpaper = draw(size) { c in
    NSGradient(colorsAndLocations: (color(0x2B3A78), 0), (color(0x8A5A9C), 0.4), (color(0xF08A6C), 0.72), (color(0xFFD08A), 1))!
        .draw(in: CGRect(x: 0, y: 0, width: size.width, height: 620), angle: 90)
    NSGradient(starting: color(0xFFF3C9), ending: color(0xFFC36B, 0))!.draw(fromCenter: CGPoint(x: 820, y: 455), radius: 40, toCenter: CGPoint(x: 820, y: 455), radius: 330, options: [])
    color(0xFFF6DC).setFill(); NSBezierPath(ovalIn: CGRect(x: 776, y: 411, width: 88, height: 88)).fill()
    for (y, tall, long, shift, top, bottom) in [(500.0, 46.0, 210.0, 0.4, 0xC9708A, 0xA95C88), (570, 54, 260, 2.2, 0x8A4C86, 0x643C7C), (650, 48, 320, 4.0, 0x4E3272, 0x35265E), (725, 34, 380, 1.0, 0x261D4C, 0x171334)] {
        let p = NSBezierPath(); p.move(to: CGPoint(x: 0, y: size.height))
        for x in stride(from: 0.0, through: size.width, by: 4) { p.line(to: CGPoint(x: x, y: y - tall * sin(x / long + shift) - tall * 0.35 * sin(x / long * 2.7 + shift * 3))) }
        p.line(to: CGPoint(x: size.width, y: size.height)); p.close()
        NSGradient(starting: color(top), ending: color(bottom))!.draw(in: p, angle: 90)
    }
}

let folder = NSWorkspace.shared.icon(for: .folder), page = NSWorkspace.shared.icon(for: .plainText), photo = NSWorkspace.shared.icon(for: .jpeg), film = NSWorkspace.shared.icon(for: .movie)
let files: [(String, NSImage)] = [("Holiday", folder), ("Taxes", folder), ("Old Mac", folder), ("Really Old Mac", folder), ("To do.txt", page), ("IMG_1984.jpg", photo),
                                  ("Projects", folder), ("New Projects", folder), ("Newer Projects", folder), ("Recipes", folder), ("final.txt", page), ("final final.txt", page),
                                  ("Music", folder), ("Cat.mov", film), ("Cats", folder), ("More Cats", folder), ("untitled folder", folder), ("Screenshot.jpg", photo)]
let icons: [Desktop.Icon] = files.enumerated().map { n, file in
    let r = CGRect(x: size.width - 104 - CGFloat(n / 6) * 100, y: 44 + CGFloat(n % 6) * 100, width: 92, height: 84)
    let image = draw(r.size) { _ in
        put(file.1, CGRect(x: 16, y: 0, width: 60, height: 60))
        text(file.0, CGPoint(x: 46, y: 63), 11.5, .white, .medium, shadow: true, centred: true)
    }
    return Desktop.Icon(image: image, frame: r, solids: [CGRect(x: r.minX + 18, y: r.minY + 5, width: 56, height: 50), CGRect(x: r.minX + 10, y: r.minY + 63, width: 72, height: 14)])
}

func window(_ r: CGRect, _ title: String, _ paper: Int, _ body: @escaping () -> Void) -> Desktop.Window {
    Desktop.Window(image: draw(r.size) { _ in
        let all = CGRect(origin: .zero, size: r.size)
        NSBezierPath(roundedRect: all, xRadius: 12, yRadius: 12).addClip()
        color(paper).setFill(); all.fill()
        color(0x000000, 0.06).setFill(); CGRect(x: 0, y: 0, width: r.width, height: 38).fill()
        for (i, k) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() { color(k).setFill(); NSBezierPath(ovalIn: CGRect(x: 14 + CGFloat(i) * 20, y: 13, width: 12, height: 12)).fill() }
        text(title, CGPoint(x: r.width / 2, y: 11), 13, color(0x333333), .semibold, centred: true)
        body()
    }, frame: r)
}
let windows = [
    window(CGRect(x: 90, y: 300, width: 400, height: 270), "To do", 0xFFF7D6) {
        for (i, line) in ["Back up the Mac", "Water the plants", "Reply to Mum", "Tidy the desktop", "Do NOT touch the menu bar"].enumerated() {
            color(0xE0A800).setStroke(); let o = NSBezierPath(ovalIn: CGRect(x: 26, y: 62 + CGFloat(i) * 38, width: 17, height: 17)); o.lineWidth = 1.6; o.stroke()
            if i < 1 { color(0xE0A800).setFill(); NSBezierPath(ovalIn: CGRect(x: 29.5, y: 65.5, width: 10, height: 10)).fill() }
            text(line, CGPoint(x: 56, y: 60 + CGFloat(i) * 38), 16, color(0x3A3320))
        }
    },
    window(CGRect(x: 330, y: 92, width: 540, height: 350), "Holiday", 0xFFFFFF) {
        for i in 0..<6 {
            let r = CGRect(x: 22 + CGFloat(i % 3) * 169, y: 58 + CGFloat(i / 3) * 142, width: 158, height: 128), p = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
            let (sky, land) = [(0x8FD3F4, 0x2E8B8B), (0xFFB199, 0xC2475A), (0xB8E986, 0x3F7D3A), (0xFFE29A, 0xE08E45), (0xA8B8F8, 0x46529C), (0xF6C1E0, 0x9B4F96)][i]
            NSGraphicsContext.saveGraphicsState(); p.addClip()
            NSGradient(starting: color(sky), ending: .white)!.draw(in: r, angle: 90)
            color(0xFFFFFF, 0.9).setFill(); NSBezierPath(ovalIn: CGRect(x: r.minX + 20 + CGFloat(i * 37 % 90), y: r.minY + 20, width: 24, height: 24)).fill()
            for (k, a) in [(0.0, 0.55), (1.0, 1.0)] {
                let m = NSBezierPath(); m.move(to: CGPoint(x: r.minX, y: r.maxY))
                for x in stride(from: 0.0, through: 160, by: 4) { m.line(to: CGPoint(x: r.minX + x, y: r.minY + 78 + k * 20 - 16 * sin(x / 26 + Double(i) * 1.7 + k * 2))) }
                m.line(to: CGPoint(x: r.maxX, y: r.maxY)); color(land, a).setFill(); m.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }]

let barHeight: CGFloat = 30, appleBox = CGRect(x: 18, y: 6, width: 15, height: 18)
let bar = draw(CGSize(width: size.width, height: barHeight)) { _ in
    text("\u{F8FF}", CGPoint(x: 18, y: 5), 16, .white)
    var x: CGFloat = 50
    for (i, s) in ["Finder", "File", "Edit", "View", "Go", "Window", "Help"].enumerated() {
        text(s, CGPoint(x: x, y: 7), 13, .white, i == 0 ? .bold : .medium)
        x += NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: i == 0 ? .bold : .medium)]).size().width + 20
    }
    x = size.width - 16 - 122; text("Tue 24 Jan  9:41 AM", CGPoint(x: x, y: 7), 13, .white, .medium)
    for s in ["switch.2", "magnifyingglass", "wifi", "battery.75percent", "speaker.wave.2.fill"] {
        let i = NSImage(systemSymbolName: s, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 14, weight: .medium).applying(.init(paletteColors: [.white])))!
        x -= i.size.width + 17; put(i, CGRect(x: x, y: 15 - i.size.height / 2, width: i.size.width, height: i.size.height))
    }
}

let apps = ["/System/Library/CoreServices/Finder.app"] + ["Launchpad", "Apps", "Messages", "Mail", "Maps", "Photos", "FaceTime", "Calendar", "Notes", "Reminders", "Music", "Podcasts", "TV", "Calculator", "Chess", "App Store", "System Settings"]
    .map { "/System/Applications/\($0).app" }.filter { FileManager.default.fileExists(atPath: $0) }
let dockIcon: CGFloat = 46, step: CGFloat = 54, dockWide = CGFloat(apps.count) * step + 16
let dockBox = CGRect(x: ((size.width - dockWide) / 2).rounded(), y: size.height - 72, width: dockWide, height: 64)
let tiles: [Desktop.Icon] = apps.enumerated().map { n, path in
    let r = CGRect(x: dockBox.minX + 12 + CGFloat(n) * step, y: dockBox.minY + 9, width: dockIcon, height: dockIcon)
    return Desktop.Icon(image: draw(r.size) { _ in put(NSWorkspace.shared.icon(forFile: path), CGRect(origin: .zero, size: r.size)) }, frame: r, solids: [r.insetBy(dx: 3, dy: 3)])
}
let slab = draw(dockBox.size) { _ in
    let p = NSBezierPath(roundedRect: CGRect(origin: .zero, size: dockBox.size).insetBy(dx: 0.5, dy: 0.5), xRadius: 20, yRadius: 20)
    color(0xFFFFFF, 0.22).setFill(); p.fill(); color(0xFFFFFF, 0.4).setStroke(); p.lineWidth = 1; p.stroke()
}
let picture = draw(size) { c in
    put(wallpaper, CGRect(origin: .zero, size: size))
    for i in icons { put(i.image, i.frame) }
    for w in windows.reversed() {
        c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 40 * scale, color: CGColor(gray: 0, alpha: 0.5))
        put(w.image, w.frame); c.restoreGState()
    }
    put(bar, CGRect(x: 0, y: 0, width: size.width, height: barHeight))
    put(slab, dockBox); for t in tiles { put(t.image, t.frame) }
}

// MARK: Filming

let style = CommandLine.arguments[1], seconds = CommandLine.arguments.count > 2 ? Double(CommandLine.arguments[2])! : 0
if style == "still" { try! NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/film-still.png")); exit(0) }

let opaque = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
func flat(_ i: CGImage) -> CGImage {
    let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)); return c.makeImage()!
}
let ffmpeg = Process(), pipe = Pipe()
ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
ffmpeg.arguments = "-loglevel error -y -f rawvideo -pix_fmt bgra -s \(wide)x\(high) -r 60 -i - -vf scale=1280:-2:flags=lanczos -c:v h264_videotoolbox -b:v 30M -pix_fmt yuv420p .build/film-\(style).mp4".split(separator: " ").map(String.init)
ffmpeg.standardInput = pipe
try! ffmpeg.run()
func film(_ target: MTLTexture) {
    var b = Data(count: wide * high * 4)
    b.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: wide * 4, from: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0) }
    try! pipe.fileHandleForWriting.write(contentsOf: b)
}
func texture(_ device: MTLDevice, _ format: MTLPixelFormat, _ use: MTLTextureUsage, _ mode: MTLStorageMode) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: wide, height: high, mipmapped: false)
    d.usage = use; d.storageMode = mode
    return device.makeTexture(descriptor: d)!
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    if style == "break" {
        let sound = Sound(); sound.enabled = false
        let desk = Desktop(size: size, scale: scale, wallpaper: flat(wallpaper), icons: icons, windows: windows,
                           menuBar: .init(image: bar, height: barHeight, lightText: true, apple: appleBox),
                           dock: .init(still: nil, frame: dockBox, tiles: tiles, slab: slab, slabFrame: dockBox), picture: flat(picture))
        let scene = CollapseScene(desktop: desk, notch: nil, sound: sound), device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!, renderer = SKRenderer(device: device)
        var t = 0.0, end = Double.infinity
        scene.gravitySource = { t < 6 ? SIMD2(0, -1) : SIMD2(0.75 * sin((t - 6) * 1.7), -0.75) }
        renderer.scene = scene; renderer.ignoresSiblingOrder = true
        let target = texture(device, .bgra8Unorm, [.renderTarget, .shaderRead], .shared), stencil = texture(device, .stencil8, .renderTarget, .private)
        while t < end {
            renderer.update(atTime: 100 + t)
            if t == 0 { scene.begin() }
            if end == .infinity, t >= seconds { end = t + scene.restore() + 0.1 }
            if Int((t * 120).rounded()) % 2 == 0 {
                let pass = MTLRenderPassDescriptor(), c = queue.makeCommandBuffer()!
                pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
                pass.stencilAttachment.texture = stencil
                renderer.render(withViewport: CGRect(x: 0, y: 0, width: wide, height: high), commandBuffer: c, renderPassDescriptor: pass)
                c.commit(); c.waitUntilCompleted()
                film(target)
            }
            t += 1 / 120.0
        }
        return
    }
    let whole = flat(picture)
    let still = Still(size: size, scale: scale, wallpaper: flat(wallpaper), picture: whole, after: whole, solids: [dockBox] + windows.map(\.frame),
                      icons: icons.map { $0.solids[0] }.filter { i in !windows.contains { $0.frame.intersects(i) } } + tiles.map(\.frame), docked: tiles.map { ($0.frame, $0.image) }, glass: (dockBox, slab))
    if style == "paper" { Paper.prepare(size, waiting: true) }
    let painter = try! Style(rawValue: style)!.painter(still, notch: nil)
    let target = texture(painter.device, .bgra8Unorm, [.renderTarget, .shaderRead], .shared), s = SIMD2(Float(size.width), Float(size.height)), down = SIMD2<Float>(0, -2100)
    func ball() -> SIMD2<Float>? {
        var sum = SIMD2<Float>(), n: Float = 0
        for y in stride(from: Float(0), to: s.y, by: 12) { for x in stride(from: Float(0), to: s.x, by: 12) where painter.grabs(at: [x, y]) == true { sum += [x, y]; n += 1 } }
        return n > 0 ? sum / n : nil
    }
    var t = 0.0, ready: Double? = style == "paper" ? nil : 0, grip: SIMD2<Float>?, home: Double?
    while home == nil || t < home! + 0.05 {
        let now = ready.map { t - $0 } ?? -1
        switch style {
        case "melt": painter.gravity = now < 5 ? down : [Float(1300 * sin((now - 5) * 2.2)), -1900]
        case "paper":
            painter.gravity = (0.8..<1.5).contains(now) ? [-500, -2000] : down
            if now >= 2.6, grip == nil { grip = ball().map { $0 + SIMD2(-30, -20) } }
            if let grip { painter.pointer = (grip, .zero, now < 2.68) }
        case "pixels":
            let hits = [SIMD2<Float>(0.3, 0.55), SIMD2(0.68, 0.6), SIMD2(0.5, 0.4)], n = Int((now - 4) / 0.9)
            painter.pointer = now < 4 || n > 2 ? nil : (s * hits[max(0, min(2, n))], .zero, (now - 4).truncatingRemainder(dividingBy: 0.9) < 0.1)
            painter.gravity = now < 7.2 ? down : [Float(1300 * sin((now - 7.2) * 1.6)), -1800]
        default: break
        }
        let c = painter.commands()!
        if t == 0 { painter.begin() }
        if home == nil, now >= seconds { home = t + painter.restore() }
        painter.draw(into: target, after: 1 / 60.0, c); c.commit(); c.waitUntilCompleted()
        _ = painter.sounds()
        film(target)
        t += 1 / 60.0
        if ready == nil { if ball() != nil { ready = t; print("ball at", t) } else { usleep(8000) } }
    }
    print(style, "lasts", t)
}
try! pipe.fileHandleForWriting.close()
ffmpeg.waitUntilExit()
