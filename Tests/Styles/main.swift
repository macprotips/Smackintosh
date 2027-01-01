import AppKit
import Metal
import SpriteKit

/// Runs a Metal style off screen and checks it.
///
///     styles <style> <icons|light|dark|big> <none|pop|empty|tip|throw|tilt|flip|slap|clicks|dig> <seconds> [pictures at, …]
///     styles ball <width> <height>    drops the paper ball into the can on a screen of that size
///     styles menu                     prints the menu
///     styles hint                     draws the steering hints
///     styles intro                    draws the intro window in every state
///     styles safety                   checks when a drop may start and must end, and what a click opens
///     styles tilt                      checks that the real sensor wakes, and what happens if it does not
///     styles message                  checks what's said when a style can't start
///
/// Seconds count from when the style is ready for input. Exits with 1 if a check fails.
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
var failed = false
func check(_ ok: Bool, _ what: String) { print(ok ? "ok    " : "FAILED", what); if !ok { failed = true } }

switch arguments.dropFirst().first {
case "ball": dropBall(SIMD2(Float(arguments[2])!, Float(arguments[3])!))
case "menu": MainActor.assumeIsolated { printMenu() }
case "hint": MainActor.assumeIsolated { drawHints() }
case "intro": MainActor.assumeIsolated { drawIntro() }
case "message": MainActor.assumeIsolated { explainFailures() }
case "safety": MainActor.assumeIsolated { checkSafety() }
case "tilt": MainActor.assumeIsolated { checkTilt() }
default: run(arguments[1], arguments[2], arguments[3], seconds: Double(arguments[4])!,
             shots: arguments.count > 5 ? arguments[5].split(separator: ",").map { Double($0)! } : [])
}
exit(failed ? 1 : 0)

// MARK: Safety

/// Uses the real sensor, for a few seconds.
@MainActor func checkTilt() {
    final class Stage: Show {
        var gravitySource: () -> SIMD2<Double> = { .zero }, hint: CollapseScene.Steering? = .tilt
        var onEscape: (() -> Void)?, onFirstFrame: (() -> Void)?, onBump: (() -> Void)?, isDragging = false, frameTimes: [Double] = []
        func begin() {}
        func jolt(_ strength: Double) {}
        func restore() -> TimeInterval { 0 }
    }
    let tilt = Tilt(), silent = Stage(), pointed = SIMD2(0.6, -0.2)
    let steer = App.tiltGravity(tilt, silent, invert: false) { pointed }
    check((1..<120).allSatisfy { _ in steer() == SIMD2(0, -1) } && silent.hint == .tilt, "things fall straight down until the sensor wakes")
    check(steer() == pointed && silent.hint == .pointer, "the pointer steers if it never does")
    let surprise = Stage()
    surprise.hint = nil
    let quiet = App.tiltGravity(tilt, surprise, invert: false) { pointed }
    for _ in 0..<130 { _ = quiet() }
    check(surprise.hint == nil, "without a hint in a surprise")

    guard tilt.available else { return print("no sensor on this Mac") }
    let before = Tilt.interval
    for round in 1...3 {
        tilt.start()
        let started = Date()
        while tilt.reading == nil, Date().timeIntervalSince(started) < 2 { RunLoop.main.run(until: Date() + 0.01) }
        check(tilt.reading.map { (0.7...1.3).contains(simd_length($0)) } == true, String(format: "the sensor feels gravity after %.2f s (round \(round), interval was \(before ?? -1))", Date().timeIntervalSince(started)))
        let scene = Stage(), real = App.tiltGravity(tilt, scene, invert: false) { [9, 9] }
        check((0..<200).allSatisfy { _ in real().x < 2 } && scene.hint == .tilt, "and steers")
        tilt.stop()
        check(Tilt.interval == before, "it's left as it was")
    }
}

@MainActor func checkSafety() {
    check(App.time(60, surprise: true) == 60 && App.time(0, surprise: true) == 180 && App.time(0, surprise: false) == 1800, "every drop ends by itself")
    let window = Overlay(contentRect: .init(x: 0, y: 0, width: 50, height: 50), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    var ended = 0
    window.onAnyKey = { ended += 1 }
    func press() { window.sendEvent(.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!) }
    press()
    check(ended == 0, "a key does nothing in a drop that was asked for")
    window.anyKeyAfter = Date(timeIntervalSinceNow: 5)
    press()
    check(ended == 0, "nor in the first moments of a surprise")
    window.anyKeyAfter = Date(timeIntervalSinceNow: -1)
    press()
    check(ended == 1, "then any key ends a surprise")
    print("microphone in use:", App.isListening)

    // A surprise waits for a good moment.
    check(App.Moment().isGood, "a surprise starts when nothing is in the way")
    for (bad, why) in [(App.Moment(locked: true), "a locked screen"), (.init(listening: true), "a call"), (.init(pressed: true), "a drag"), (.init(showing: false), "a full-screen app"), (.init(asking: true), "a question")] {
        check(!bad.isGood, "it waits for \(why)")
    }
    func windows(_ owner: String, _ alpha: Double = 1) -> [[String: Any]] { [["kCGWindowOwnerName": "Finder"], ["kCGWindowOwnerName": owner, "kCGWindowAlpha": alpha]] }
    check(["SecurityAgent", "UserNotificationCenter", "CoreServicesUIAgent"].allSatisfy { App.hasQuestion(windows($0)) }, "the system's questions are noticed")
    check(!App.hasQuestion(windows("Safari")) && !App.hasQuestion(windows("SecurityAgent", 0)) && !App.hasQuestion([]), "other windows, or unseen ones, aren't questions")

    // What's dragged out of a window can't be dropped behind the picture.
    var inWindow = false
    func through(_ over: Bool, _ pressed: Bool) -> Bool { Guest.goesThrough(over: over, pressed: pressed, &inWindow) }
    check(through(true, false) && through(true, true) && !through(false, true), "a drag stops at the window's edge")
    check(through(true, true) && !through(false, false) && !through(true, true), "and one from the picture doesn't enter a window")

    // The Dock is called from its own edge, beside it and away from the corners.
    let screen = CGSize(width: 1352, height: 878)
    for (dock, edge) in [(CGRect(x: 200, y: 810, width: 950, height: 60), CGPoint(x: 160, y: 877)), (CGRect(x: 0, y: 810, width: 1352, height: 60), CGPoint(x: 20, y: 877)),
                         (CGRect(x: 4, y: 140, width: 60, height: 600), CGPoint(x: 0, y: 100)), (CGRect(x: 1288, y: 10, width: 60, height: 860), CGPoint(x: 1351, y: 60))] {
        let spot = DockCall.spot(beside: dock, in: screen)
        check(spot == edge && CGRect(origin: .zero, size: screen).contains(spot) && !dock.contains(spot), "a hidden Dock is called at \(spot)")
    }

    // What an icon opens. Nothing is opened here.
    let element = AXUIElementCreateApplication(getpid()), files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent("smackintosh-\(getpid())")
    try! files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    let note = folder.appendingPathComponent("note.txt"), alias = folder.appendingPathComponent("link"), finder = "/System/Library/CoreServices/Finder.app"
    try! Data("x".utf8).write(to: note)
    try! files.createSymbolicLink(at: alias, withDestinationURL: note)
    check(App.target(element, nil, folder).map { $0.app.path == finder && !$0.isDockFolder } == true, "a folder opens in Finder")
    check(App.target(element, "AXFolderDockItem", folder)?.isDockFolder == true, "one in the Dock is told apart")
    check(App.target(element, nil, note).map { $0.app.pathExtension == "app" && $0.app.path != finder && $0.url?.lastPathComponent == "note.txt" } == true, "a file opens in its app")
    check(App.target(element, nil, alias)?.url?.lastPathComponent == "note.txt", "an alias leads to its file")
    check(App.target(element, nil, URL(fileURLWithPath: "/System/Applications/Calculator.app"))?.app.lastPathComponent == "Calculator.app", "an app opens itself")
    check(App.target(element, nil, folder.appendingPathComponent("gone")) == nil, "a file that's gone opens nothing")
    check(!App.isGone(note) && App.isGone(folder.appendingPathComponent("gone")), "only a file that's gone counts as gone")

    // Which menu bar item is under the pointer.
    func item(_ x: CGFloat, _ width: CGFloat) -> App.MenuItem { .init(frame: CGRect(x: x, y: 0, width: width, height: 24), element: element, isExtra: false) }
    let items = [item(0, 300), item(100, 40), item(400, 40)]
    check(App.item(at: 110, in: items)?.frame.minX == 100 && App.item(at: 50, in: items)?.frame.minX == 0 && App.item(at: 350, in: items) == nil, "a click finds the menu under it, or none")
}

// MARK: Styles

func load(_ name: String) -> CGImage {
    CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(URL(fileURLWithPath: "Pictures/" + name) as CFURL, nil)!, 0, nil)!
}

func opaque(_ image: CGImage) -> CGImage {
    let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return c.makeImage()!
}

/// The saved pictures have no window shadows, but the real desktop does.
func shaded(_ image: CGImage, around window: CGRect, _ scale: CGFloat) -> CGImage {
    let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!, all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let r = CGRect(x: window.minX * scale, y: all.height - window.maxY * scale, width: window.width * scale, height: window.height * scale)
    c.draw(image, in: all)
    let shape = CGPath(roundedRect: r, cornerWidth: 11 * scale, cornerHeight: 11 * scale, transform: nil)
    c.addRect(all); c.addPath(shape); c.clip(using: .evenOdd)
    c.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 50 * scale, color: CGColor(gray: 0, alpha: 0.6))
    c.addPath(shape); c.fillPath()
    return c.makeImage()!
}

/// The saved desktop, as the app would have captured it.
func desktop(_ scene: String) -> Still {
    let light = scene == "light", size = scene == "big" ? CGSize(width: 2560, height: 1440) : CGSize(width: 1352, height: 878)
    var picture = opaque(load(light ? "SL.png" : scene == "dark" ? "SD.png" : "S1.jpg")), wallpaper = opaque(load(light ? "WL.png" : "W.png"))
    var solids = [CGRect(x: 0, y: 29, width: 1352, height: 849)], icons: [CGRect] = [], docked: [(frame: CGRect, image: CGImage)] = [], glass: (frame: CGRect, image: CGImage)?
    if light {
        solids = [CGRect(x: 180, y: 90, width: 900, height: 640)]
        picture = shaded(picture, around: solids[0], CGFloat(picture.width) / size.width)
    }
    if scene == "icons" {
        let all = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "Pictures/desk/d.json"))) as! [String: Any], dock = all["dock"] as! [String: Any]
        func rect(_ a: Any) -> CGRect { let v = a as! [Double]; return CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) }
        let window = CGRect(x: 200, y: 120, width: 800, height: 500), tiles = (dock["tiles"] as! [Any]).map(rect)
        solids = [rect(dock["sf"]!), window]
        icons = (all["icons"] as! [[String: Any]]).map { rect(($0["s"] as! [Any])[0]) }.filter { !window.intersects($0) } + tiles
        glass = (rect(dock["sf"]!), load("desk/slab.png"))
        docked = tiles.enumerated().filter { $0.1.width > 18 }.map { ($0.1, load("desk/tile\($0.0).png")) }
    }
    return Still(size: size, scale: CGFloat(picture.width) / size.width, wallpaper: wallpaper, picture: picture, after: picture, solids: solids, icons: icons, docked: docked, glass: glass)
}

func run(_ style: String, _ scene: String, _ input: String, seconds: Double, shots: [Double]) {
    let still = desktop(scene), size = SIMD2(Float(still.size.width), Float(still.size.height)), width = still.picture.width, height = still.picture.height
    if style == "paper", still.glass != nil { checkDock(still) }
    if style == "paper" { for _ in 0..<(input == "fold" ? 6 : 1) { Paper.prepare(still.size, waiting: true) } }   // each waits up to 12 s
    guard let painter = try? Style(rawValue: style)!.painter(still, notch: CGRect(x: 592, y: 0, width: 168, height: 32)) else { return check(false, "\(style) starts") }

    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    d.usage = [.renderTarget, .shaderRead]
    let target = painter.device.makeTexture(descriptor: d)!, row = width * 4
    let layout = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue, space = still.picture.colorSpace!
    var wanted = [UInt8](repeating: 0, count: row * height)
    CGContext(data: &wanted, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: space, bitmapInfo: layout)!
        .draw(still.picture, in: CGRect(x: 0, y: 0, width: width, height: height))
    func pixels() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: row * height)
        target.getBytes(&b, bytesPerRow: row, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return b
    }
    /// The largest difference from the real desktop, out of 255.
    func difference() -> Int { let b = pixels(); return b.indices.lazy.filter { $0 % 4 != 3 }.map { abs(Int(b[$0]) - Int(wanted[$0])) }.max()! }
    func save(_ name: String) {
        var b = pixels()
        let image = CGContext(data: &b, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: space, bitmapInfo: layout)!.makeImage()!
        try! NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])!.write(to: URL(fileURLWithPath: ".build/\(name).jpg"))
    }
    /// The middle of the paper ball, found by feeling for it.
    func ball() -> SIMD2<Float>? {
        var sum = SIMD2<Float>(), count: Float = 0
        for y in stride(from: Float(0), to: size.y, by: 12) { for x in stride(from: Float(0), to: size.x, by: 12) where painter.grabs(at: [x, y]) == true { sum += [x, y]; count += 1 } }
        return count > 0 ? sum / count : nil
    }

    let step = style == "melt" ? 1 / 120.0 : 1 / 60.0, started = Date(), unit = size.x / 1352, down = SIMD2<Float>(0, -2100)
    var t = 0.0, ready: Double? = style == "paper" && input != "fold" ? nil : 0, whitest = 0.0, home: Double?, shot = 0, gpu: [Double] = [], scored = false, slapped = false, again = false, emptied = false, looked = false, rested = false, tipped = false, heap: [UInt8]?, taps: [(Double, Sound.Kind, Double)] = [], water: [(time: Double, level: Double, pan: Double)] = [], drained: [(Double, Double)] = [], offers = 0, grip: SIMD2<Float>?
    while true {
        let now = ready.map { t - $0 } ?? -1
        switch input {
        case "pop", "empty":   // roll it left, then click its left side, and again if it rolled too far away and fell short
            painter.gravity = (0.8..<1.5).contains(now) ? [-500, -2000] : down
            if now >= 3, grip == nil { grip = ball().map { $0 + SIMD2(-30, -20) * unit } }
            if now >= 5.5, !again, !scored { again = true; grip = ball().map { $0 + SIMD2(-30, -20) * unit } }
            if let grip { painter.pointer = (grip, .zero, now < 3.08 || again && now < 5.58) }
        case "throw":
            if now >= 1, grip == nil { grip = ball() }
            if let grip { let far = Float(min(1, max(0, (now - 1.3) / 0.5))); painter.pointer = (grip + (SIMD2(1000, 650) * unit - grip) * far, .zero, now < 1.8) }
        case "tip":   // away from the can until it falls over, then towards it
            painter.gravity = (1..<4).contains(now) ? [-900, -1900] : (4..<7).contains(now) ? [900, -1900] : down
        case "tilt": painter.gravity = now < 4 ? down : [Float(1500 * sin((now - 4) * 2.4)), -1900]
        case "flip": painter.gravity = (2.5..<3.5).contains(now) ? [0, 2100] : down   // upside down for a second
        case "clicks": painter.pointer = now < 4 ? nil : (size * (now < 5 ? SIMD2(0.35, 0.55) : SIMD2(0.72, 0.6)), .zero, (4..<4.1).contains(now) || (5..<5.1).contains(now))
        case "dig":   // twelve craters, a rest, then tilting
            let n = Int((now - 4) / 0.4)
            painter.pointer = now < 4 || n > 11 ? nil : (size * SIMD2(0.12 + 0.07 * Float(n), 0.35 + 0.25 * Float(n % 3)), .zero, (now - 4).truncatingRemainder(dividingBy: 0.4) < 0.1)
            painter.gravity = now < 14 ? down : [Float(1300 * sin((now - 14) * 1.6)), -1800]
        case "slap": if now >= 4, !slapped { slapped = true; painter.jolt(1.6) }
        default: break
        }
        guard let commands = painter.commands() else { return check(false, "draws") }
        if t == 0 { painter.begin() }
        if home == nil, now >= seconds { home = t + painter.restore() }
        painter.draw(into: target, after: step, commands)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { return check(false, "draws: \(error)") }
        gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
        if t == 0 { let off = difference(); check(off <= 3, "starts as the desktop (off by \(off) of 255)") }
        if let at = painter.offerEmptying() { offers += 1; check(painter.trash(at: at) == true, String(format: "offers to empty the Trash, on the Trash, at %.1f s", now)) }
        for cue in painter.sounds() {
            if cue.kind == .bin { scored = true }
            if cue.kind == .tap || cue.kind == .knock { taps.append((now, cue.kind, cue.volume)) }
            if cue.kind == .water { water.append((now, cue.volume, cue.pan)) }
            if cue.kind == .drain { drained.append((now, cue.volume)) }
        }
        if input == "empty", !emptied, now >= seconds - 1.6 {   // empties the can, wherever it is
            let spots = stride(from: Float(10), to: size.x, by: 20).flatMap { x in stride(from: Float(10), to: size.y, by: 20).map { SIMD2(x, $0) } }
            emptied = true
            check(spots.contains { painter.trash(at: $0) == true } && painter.trash(at: size * SIMD2(0.5, 0.95)) == nil, "the Trash has something in it")
            painter.emptyTrash()
            check(!spots.contains { painter.trash(at: $0) != nil } && ball() == nil, "it's emptied")
        }
        if input == "empty", emptied, now >= seconds - 0.1, home == nil, !painter.finished { check(false, "it finishes") }
        if input == "fold", home == nil, Int(t * 60) % 4 == 0 {   // how much bare paper shows
            let b = pixels(), white = stride(from: 0, to: b.count, by: 28).lazy.filter { i in
                func bare(_ p: [UInt8]) -> Bool { let c = (p[i], p[i + 1], p[i + 2]); return min(c.0, c.1, c.2) > 130 && max(c.0, c.1, c.2) - min(c.0, c.1, c.2) < 28 }
                return bare(b) && !bare(wanted)
            }.count
            whitest = max(whitest, Double(white) * 2800 / Double(b.count))
        }
        if input == "dig", home == nil {   // the rubble at the bottom of the screen comes to rest
            func bottom() -> [UInt8] { Array(pixels()[(height * 9 / 10 * row)...]) }
            if heap == nil, now >= 13.2 { heap = bottom() }
            if let was = heap, !rested, now >= 13.8 {
                rested = true
                let b = bottom(), moved = stride(from: 1, to: b.count, by: 4).lazy.filter { abs(Int(b[$0]) - Int(was[$0])) > 40 }.count
                let share = Double(moved) * 400 / Double(b.count), lit = stride(from: 1, to: b.count, by: 4).lazy.filter { b[$0] > 150 }.count * 400 / b.count
                check(share < 1 && lit > 25, String(format: "the heap lies still (%.2f%% of it changed in half a second; %d%% of the strip is rubble)", share, lit))
                heap = b
            }
            if let was = heap, rested, !tipped, now >= 15.6 {
                tipped = true
                let b = bottom(), share = Double(stride(from: 1, to: b.count, by: 4).lazy.filter { abs(Int(b[$0]) - Int(was[$0])) > 40 }.count) * 400 / Double(b.count)
                check(share > 6, String(format: "tipping the Mac sets the heap sliding (%.1f%% of it changed)", share))
            }
        }
        if input == "end", home == nil, now >= seconds - step * 1.5, !looked {   // the hole stays, alone
            looked = true
            let b = pixels(), lit = stride(from: 1, to: b.count, by: 4).lazy.filter { b[$0] > 60 }.count, middle = b[height / 2 * row + width / 2 * 4 + 1]
            check(lit > width * height / 100 && middle < 12 && !painter.finished, "the hole is still there (\(lit * 100 / (width * height))% lit, middle \(middle))")
        }
        if style == "melt", input == "none" || input == "flip", home == nil, now >= seconds - step * 1.5, !looked {   // the top 30 points are bare wallpaper
            looked = true
            var bare = [UInt8](repeating: 0, count: row * height)
            CGContext(data: &bare, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: space, bitmapInfo: layout)!
                .draw(still.wallpaper, in: CGRect(x: 0, y: 0, width: width, height: height))
            let b = pixels(), strip = Int(30 * still.scale) * row
            let share = Double(stride(from: 0, to: strip, by: 4).lazy.filter { i in (0..<3).contains { abs(Int(b[i + $0]) - Int(bare[i + $0])) > 24 } }.count) * 400 / Double(strip)
            check(share < 0.02, String(format: "nothing hangs at the top (%.2f%% of the strip isn't wallpaper)", share))
        }
        if shot < shots.count, now >= shots[shot] { save("\(style)-\(scene)-\(input)\(shot)"); shot += 1 }
        t += step
        if ready == nil {   // the ball is still being worked out
            if ball() != nil { ready = t } else { usleep(8000) }
            if Date().timeIntervalSince(started) > 90 { return check(false, "a ball forms") }
        }
        if let home, t > home + 0.05 { break }
    }
    let off = difference()
    if input == "fold" { check(whitest < 5, String(format: "hardly any bare paper while it folds (at most %.1f%% of the screen)", whitest)) }
    check(off == 0, "ends as the desktop (off by \(off) of 255)")
    if ["pop", "empty", "tip", "throw"].contains(input) { check(scored, "the ball goes in") }
    if input == "pop", seconds > 12 { check(offers == 1, "it offers once (\(offers))") }
    if style == "paper" { print("taps:", taps.map { String(format: "%.2f \($0.1) %.2f", $0.0, $0.2) }.joined(separator: ", ")) }
    if style == "paper", input == "pop" {   // the ball is heard when it runs into something: softly, louder the harder, and not in a rattle
        let apart = zip(taps, taps.dropFirst()).map { $1.0 - $0.0 }.min() ?? 1, loud = taps.map(\.2)
        check((loud.max() ?? 0) > 0.3 && loud.allSatisfy { $0 > 0.05 && $0 <= 1 } && apart >= 0.085,
              String(format: "the ball is heard when it hits something (%d times, volume %.2f to %.2f, at least %.2f s apart)", taps.count, loud.min() ?? 0, loud.max() ?? 0, apart))
    }
    if style == "melt" {
        print("water every 0.25 s:", stride(from: 0, to: water.count, by: 30).map { String(format: "%.2f", water[$0].level) }.joined(separator: " "))
        // For listening to: level, pan and drain, frame by frame.
        let from = drained.first?.0 ?? .infinity
        try! water.enumerated().map { i, w in "\(w.level) \(w.pan) \(w.time < from ? 0 : drained[min(drained.count - 1, i - water.count + drained.count)].1)" }
            .joined(separator: "\n").write(toFile: ".build/water-\(input).txt", atomically: true, encoding: .utf8)
        func levels(_ from: Double, _ to: Double) -> [Double] { water.filter { $0.time >= from && $0.time < to }.map(\.level) }
        if input == "none" {
            let rest = levels(seconds - 0.5, seconds).max()!, drain = drained.filter { $0.0 >= seconds + 0.4 && $0.0 < seconds + 2 }.map(\.1).min() ?? 0
            check(rest == 0, String(format: "the water is quiet at rest (%.2f)", rest))
            check(drain > 0.1 && drained.last!.1 == 0, "the drain is heard, and stops")
        }
        if input == "tilt" {
            let waves = levels(4.5, seconds), most = waves.max()!, least = waves.min()!
            check(most > 0.4 && least < most / 2, String(format: "it's heard when it sloshes (%.2f to %.2f)", least, most))
        }
    }
    gpu.sort()
    print(String(format: "GPU per frame: median %.2f, 99%% under %.2f, worst %.2f ms", gpu[gpu.count / 2], gpu[gpu.count * 99 / 100], gpu.last!))
}

// MARK: The ball and the menu

func dropBall(_ size: SIMD2<Float>) {
    let film = Crumple(MTLCreateSystemDefaultDevice()!, size)!, until = Date(timeIntervalSinceNow: 80)
    while film.ready < Crumple.frames, Date() < until { usleep(5000) }
    // The same scaling as in Paper.
    let model: Float = 169.27, unit = film.radius / model, eye = size.x * 1.6 / unit
    var ball = Ball(film, tight: 0.55, unit: unit, eye: eye), can: Can? = Can(on: 1, size: size / unit, eye: eye, depth: model * 0.55)
    for _ in 0..<120 { _ = can!.move(1 / 120, [0, -2100], ball: [-9999, 0], held: false) }
    let rim = can!.place([0, Can.height])
    ball.at = SIMD3(rim.x, rim.y + 260, model * 0.55)
    var scored = false
    for _ in 0..<480 where ball.move(1 / 120, [0, -2100], nil, &can) { scored = true }
    check(scored, "the ball fits the can at \(Int(size.x)) by \(Int(size.y))")
    for _ in 0..<720 { _ = ball.move(1 / 120, [0, -2100], nil, &can) }
    check(can!.held > 5, "it counts how long the ball is in")
    // Dragged hard at the can's sides from outside, the ball never comes through.
    var through = 0
    func inside(_ q: SIMD2<Float>) -> Bool { q.y > 0 && q.y < Can.height && abs(q.x) < 122 + 43 * q.y / Can.height }
    for x in [Float(-300), -260, 215, 240, 270] { for y in [Float(80), 160, 240] { for hold in [true, false] {
        var ball = Ball(film, tight: 0.55, unit: unit, eye: eye), can: Can? = Can(on: 1, size: size / unit, eye: eye, depth: model * 0.55)
        for _ in 0..<120 { _ = can!.move(1 / 120, [0, -2100], ball: [-9999, 0], held: false) }
        let from = can!.place([x, y]), goal = can!.place([-x, y])
        ball.at = SIMD3(from.x, from.y, model * 0.55)
        let seen = eye / (eye - model * 0.55)
        var was = can!.local(from)
        for i in 0..<180 {
            let pull: SIMD2<Float> = hold ? .zero : [x < 0 ? 9000 : -9000, -2100]
            _ = ball.move(1 / 120, hold ? [0, -2100] : pull, hold ? (at: (from + (goal - from) * min(1, Float(i) / 12)) * seen, pressed: true) : nil, &can)
            let q = can!.local([ball.at.x, ball.at.y])
            if inside(q), !inside(was), was.y < Can.height - 5 { through += 1 }
            was = q
        }
    } } }
    check(through == 0, "the can's sides hold (\(through) of 30 came through)")
}

@MainActor func printMenu() {
    _ = NSApplication.shared
    UserDefaults.standard.removeObject(forKey: "style")
    defer { UserDefaults.standard.removeObject(forKey: "style") }
    func show(_ menu: NSMenu, _ indent: String) {
        for item in menu.items {
            print(indent + (item.isSeparatorItem ? "—" : (item.state == .on ? "✓ " : "  ") + item.title))
            if let sub = item.submenu { show(sub, indent + "      ") }
        }
        check(menu.items.allSatisfy { $0.isSeparatorItem || !$0.title.isEmpty }, "every item has a title")
    }
    let menu = NSMenu()
    let app = App()
    app.menuNeedsUpdate(menu)
    show(menu, "")
    check(menu.items.filter { !$0.isSeparatorItem }.count <= 9, "the menu is short")

    // Clicking a style only moves the checkmark; the menu stays open because the row handles the click itself.
    let rows = menu.items.filter { $0.view is StayingRow }
    check(rows.map(\.title) == Style.allCases.map(\.title), "every style has a row that stays")
    check(rows.first?.title == "Break" && rows.dropFirst().map(\.title) == rows.dropFirst().map(\.title).sorted(), "Break is first, then the rest in alphabetical order")
    for row in rows.reversed() {
        let click = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 20, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        row.view!.mouseUp(with: click)
        app.menu(menu, willHighlight: row)
        check(rows.filter { $0.state == .on } == [row] && app.style.title == row.title && rows.filter { ($0.view as! StayingRow).lit } == [row], "a click picks \(row.title)")
    }
}

// MARK: When a style can't start

@MainActor func explainFailures() {
    _ = NSApplication.shared
    // Nothing but wallpaper: Melt says so, the others still run.
    let full = desktop("dark"), bare = Still(size: full.size, scale: full.scale, wallpaper: full.wallpaper, picture: full.wallpaper, after: full.wallpaper, solids: [], icons: [], docked: [])
    Paper.prepare(bare.size, waiting: true)
    for style in Style.allCases where style != .break {
        do { _ = try style.painter(bare, notch: nil); check(style != .melt, "\(style.title) starts on an empty desktop") }
        catch StyleFailure.nothingToMelt { check(style == .melt, "\(style.title) finds nothing to melt") }
        catch { check(false, "\(style.title) on an empty desktop: \(error)") }
    }
    for failure in [StyleFailure.nothingToMelt, .graphics(.hole), .memory(.paper)] {
        let alert = NSAlert(error: failure)
        check(alert.messageText.hasPrefix("Break ran instead of ") && alert.informativeText == failure.recoverySuggestion, "\(alert.messageText): \(alert.informativeText)")
    }
}

// MARK: The Dock in Paper

/// No wallpaper shows through it: between its edge and its icons, every pixel along the bar is alike.
func checkDock(_ still: Still) {
    let slab = still.solids[0], y = Int((slab.minY + 3) * still.scale), from = Int((slab.minX + 20) * still.scale), count = Int((slab.width - 40) * still.scale)
    func spread(plain: Bool) -> Int {
        guard let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue(), let cut = Cutout(still, queue, plainDock: plain)?.cut else { return 255 }
        var row = [UInt8](repeating: 0, count: count * 4)
        cut.getBytes(&row, bytesPerRow: count * 4, from: MTLRegionMake2D(from, y, count, 1), mipmapLevel: 0)
        let clear = (0..<count).filter { x in !still.docked.contains { $0.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: CGFloat(from + x) / still.scale, y: slab.minY + 3)) } }
        return (0..<3).map { k in let v = clear.map { Int(row[$0 * 4 + k]) }; return v.max()! - v.min()! }.max()!
    }
    let before = spread(plain: false), after = spread(plain: true)
    check(after <= 3 && before > after, "no wallpaper shows in the Dock (varies by \(after) of 255, \(before) with it)")
}

// MARK: The intro window

/// Every state of the intro in light and dark, and the apple's fall, as pictures; and that no text is cut off.
@MainActor func drawIntro() {
    _ = NSApplication.shared
    func png(_ rep: NSBitmapImageRep, _ name: String) { try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/intro-\(name).png")) }
    func shot(_ view: NSView, _ look: NSAppearance) -> NSBitmapImageRep {   // on the window's own background
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        look.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); view.bounds.fill() }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
    let states: [(String, Welcome.State, String, String)] = [
        ("first", .init(), "Allow Accessibility…", "Not Now"), ("half", .init(icons: true), "Allow Screen Recording…", "Not Now"),
        ("asked", .init(icons: true, asked: true), "Open System Settings…", "Not Now"),
        ("ready", .init(icons: true, screen: true, asked: true), "Launch Now", "Not Now"),
        ("about", .init(icons: true, screen: true, asked: true, welcomed: true), "Launch Now", "Close"),
        ("pointer", .init(icons: true, screen: true, welcomed: true, tilts: false, seconds: 300), "Launch Now", "Close"),
    ]
    for (name, state, next, later) in states {
        for dark in [false, true] {
            let window = Welcome(state, version: "1.45"), look = NSAppearance(named: dark ? .darkAqua : .aqua)!
            window.appearance = look
            window.layoutIfNeeded()
            let view = window.contentView!
            png(shot(view, look), name + (dark ? "-dark" : ""))
            guard !dark else { continue }
            func all(_ v: NSView) -> [NSView] { [v] + v.subviews.filter { !$0.isHiddenOrHasHiddenAncestor }.flatMap(all) }
            let views = all(view), labels = views.compactMap { $0 as? NSTextField }, buttons = views.compactMap { $0 as? NSButton }
            let cut = labels.filter { l in
                let needs = l.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: l.frame.width, height: 10000))
                return needs.height > l.frame.height + 0.5 || needs.width > l.frame.width + 0.5 || !view.bounds.contains(l.convert(l.bounds, to: view))
            }
            check(cut.isEmpty && labels.count >= 9, "\(name): none of its \(labels.count) texts is cut off\(cut.map { " (" + $0.stringValue.prefix(24) + ")" }.joined())")
            check(buttons.map(\.title) == [later, next] && buttons.allSatisfy { $0.frame.width >= $0.intrinsicContentSize.width }, "\(name): its buttons say \(later) and \(next)")
            check(view.bounds.width == 440 && view.bounds.height < 720, "\(name): it fits a small screen (\(Int(view.bounds.height)) points high)")
            check(window.step == (next == "Launch Now" ? .start : state.icons ? .screen : .icons), "\(name): the button takes the next step")
            var closed = 0
            window.onClose = { closed += 1 }
            window.close()
            check(closed == 1, "\(name): closing it is noticed")
        }
    }
    // The apple's fall, one moment after another: it comes in whole and ends as the menu bar's cracked apple, inside its frame.
    let moments = [0.05, 0.2, 0.32, 0.41, 0.44, 0.48, 0.54, 0.62, 0.75, 0.95, 1.5], apple = FallingApple(frame: NSRect(x: 0, y: 0, width: 96, height: 112))
    let light = NSAppearance(named: .aqua)!, size = apple.bounds.size
    apple.appearance = light
    let frames = moments.map { t -> NSBitmapImageRep in apple.moment = t; return shot(apple, light) }
    let sheet = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: frames[0].pixelsWide * moments.count, pixelsHigh: frames[0].pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    sheet.size = NSSize(width: size.width * CGFloat(moments.count), height: size.height)
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: sheet)
    for (i, frame) in frames.enumerated() { frame.draw(in: NSRect(x: size.width * CGFloat(i), y: 0, width: size.width, height: size.height)) }
    png(sheet, "apple")
    // Dark pixels: how much of it is drawn, and whether any touches the frame's edge.
    func ink(_ rep: NSBitmapImageRep) -> (all: Int, edge: Int) {
        var all = 0, edge = 0
        for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 {
            all += 1
            if x == 0 || y == 0 || x == rep.pixelsWide - 1 || y == rep.pixelsHigh - 1 { edge += 1 }
        } }
        return (all, edge)
    }
    let start = ink(frames[0]), landing = ink(frames[3]), end = ink(frames.last!)
    check(start.all == 0 && landing.all > 3000 && end.all > 3000 && end.all < landing.all && end.edge == 0,
          "the apple drops in whole and cracks (ink: \(start.all) at first, \(landing.all) landing, \(end.all) cracked, \(end.edge) on the edge)")
}

// MARK: Steering hints

/// One row of moments for each hint.
@MainActor func drawHints() {
    let cell = CGSize(width: 260, height: 200), moments = [0.6, 1.1, 1.5, 2.0, 2.5], scale = 2
    let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
    let width = Int(cell.width) * scale, height = Int(cell.height) * scale
    let sheet = CGContext(data: nil, width: width * moments.count, height: height * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (row, steering) in [CollapseScene.Steering.tilt, .pointer].enumerated() {
        let scene = SKScene(size: cell), plate = CollapseScene.glyph(steering, scale: 2), renderer = SKRenderer(device: device)
        scene.backgroundColor = NSColor(red: 0.35, green: 0.5, blue: 0.65, alpha: 1)
        plate.position = CGPoint(x: cell.width / 2, y: cell.height / 2)
        scene.addChild(plate)
        renderer.scene = scene
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        let target = device.makeTexture(descriptor: d)!, pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        var t = 0.0, next = 0
        while t < 5 {
            renderer.update(atTime: 100 + t)
            if next < moments.count, t >= moments[next] {
                let commands = queue.makeCommandBuffer()!
                renderer.render(withViewport: CGRect(x: 0, y: 0, width: width, height: height), commandBuffer: commands, renderPassDescriptor: pass)
                commands.commit(); commands.waitUntilCompleted()
                var b = [UInt8](repeating: 0, count: width * height * 4)
                target.getBytes(&b, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
                let image = CGContext(data: &b, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: sheet.colorSpace!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
                sheet.draw(image, in: CGRect(x: next * width, y: (1 - row) * height, width: width, height: height))
                next += 1
            }
            t += 1 / 60
        }
        check(plate.parent == nil, "the \(steering) hint goes away by itself")
    }
    try! NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/hints.png"))
}
