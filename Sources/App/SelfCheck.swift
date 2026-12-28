import AppKit
import AVFoundation
import simd

/// `Smackintosh --check`: checks what can go wrong without showing, after every build.
func selfCheck() {
    func near(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ what: String) { precondition(simd_distance(a, b) < 0.01, "\(what): \(a)") }
    near(screenGravity([0, 0, -1], lidDegrees: 90), [0, -1], "flat, lid upright: down")
    near(screenGravity([0, 0, -1], lidDegrees: 180), [0, 0], "flat, lid flat: nowhere")
    near(screenGravity([0, 0, 1], lidDegrees: 90), [0, 1], "upside down: towards the menu bar")
    near(screenGravity([1, 0, 0], lidDegrees: 110), [1, 0], "right side down: right")
    near(screenGravity([1, 0, 0], lidDegrees: 110, invertX: true), [-1, 0], "inverted: left")
    near(screenGravity([0, -1, 0], lidDegrees: 180), [0, -1], "opened flat, hinge up: down")

    // Two neighbours with names: each is cut out whole, without parts of the other.
    let context = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for r in [CGRect(x: 60, y: 130, width: 40, height: 40), CGRect(x: 40, y: 100, width: 80, height: 12),
              CGRect(x: 180, y: 130, width: 40, height: 40)] { context.fill(r) }
    let frames = [CGRect(x: 50, y: 20, width: 60, height: 60), CGRect(x: 170, y: 20, width: 60, height: 60)]
    let icons = Desktop.cut(context.makeImage()!, frames, scale: 1).compactMap { $0 }
    precondition(icons.count == 2)
    precondition(icons[0].frame == CGRect(x: 40, y: 30, width: 80, height: 70), "\(icons[0].frame)")
    precondition(icons[0].solids.count == 2 && icons[1].solids.count == 1)
    precondition(icons[1].frame == CGRect(x: 180, y: 30, width: 40, height: 40), "\(icons[1].frame)")
    precondition(AlphaMap(context.makeImage()!).glyphs(gap: 10) == [CGRect(x: 40, y: 30, width: 80, height: 70), CGRect(x: 180, y: 30, width: 40, height: 40)])
    // The sounds heard often are short and soft, and end in silence, so cutting one off never clicks.
    for takes in Sound().buffers[Sound.Kind.tap.rawValue...Sound.Kind.knock.rawValue] {
        precondition(takes.count >= 3)
        for take in takes {
            let wave = UnsafeBufferPointer(start: take.floatChannelData![0], count: Int(take.frameLength))
            precondition(wave.count < 11025 && wave.map(abs).max()! < 0.9 && wave.suffix(22).map(abs).max()! < 0.07 && wave.prefix(2205).map(abs).max()! > 0.2)
        }
    }
    // Water: nothing at rest, louder the more it moves, never too loud, and gone soon after it stops.
    var water = Water()
    func flow(_ level: Float, drain: Float = 0) -> (peak: Float, loud: Float) {   // over a second
        var left = [Float](repeating: 0, count: 44100), right = left
        _ = water.render(left: &left, right: &right, count: 44100, level: level, pan: 0, drain: drain)
        let all = left + right
        precondition(all.allSatisfy(\.isFinite))
        return (all.map(abs).max()!, (all.reduce(0) { $0 + $1 * $1 } / Float(all.count)).squareRoot())
    }
    precondition(flow(0).peak == 0)
    let some = flow(0.4), full = flow(1)   // at 0.4 a second without a single bubble doesn't happen
    _ = flow(0)
    precondition(some.loud > 0 && full.loud > 2 * some.loud && full.peak < 0.9 && flow(0).peak == 0, "water: \(some), \(full)")
    let gone = flow(0, drain: 0.5)
    _ = flow(0)
    precondition(gone.loud > 0.005 && gone.peak < 0.6 && flow(0).peak == 0, "drain: \(gone)")
    // Lifting an icon off the end of the Dock leaves its rounded corner.
    let bar = CGContext(data: nil, width: 400, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bar.setFillColor(gray: 0.3, alpha: 0.6)
    bar.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 400, height: 80), cornerWidth: 30, cornerHeight: 30, transform: nil))
    bar.fillPath()
    bar.setFillColor(gray: 1, alpha: 1)
    for x in [20, 90, 160] { bar.fill(CGRect(x: x, y: 20, width: 50, height: 40)) }
    let parts = Desktop.takeApart(bar.makeImage()!, slab: CGRect(x: 0, y: 0, width: 400, height: 80), tiles: [10, 80, 150].map { CGRect(x: $0, y: 0, width: 70, height: 80) }, scale: 1)!
    precondition(parts.tiles.allSatisfy { $0 != nil } && abs(AlphaMap(parts.slab).corner - 30) < 1.5, "Dock corner: \(AlphaMap(parts.slab).corner)")
    // Tilting and typing aren't knocks; a slap is exactly one.
    var knock = Knock(), felt: [Double] = []
    for i in 0..<50 { felt += [knock.feel([sin(Double(i) / 32) , 0.02 * Double(i % 2), -cos(Double(i) / 32)])].compactMap { $0 } }
    precondition(felt.isEmpty)
    for i in 0..<20 { felt += [knock.feel([1, i % 2 == 0 ? 0.3 : -0.3, 0])].compactMap { $0 } }
    precondition(felt.count == 1 && (1...2.5).contains(felt[0]), "\(felt)")

    // Ignores shaking hands but follows a tilt within a second.
    var calm = Calm(), most = 0.0
    for i in 0..<360 { most = max(most, abs(calm.feel([0.3 * sin(Double(i) / 120 * 2 * .pi * 4), -1], after: 1 / 120).x)) }
    precondition(most < 0.03, "shaking gets through: \(most)")
    var tilted = 0.0
    for _ in 0..<150 { tilted = calm.feel([0.5, -0.86], after: 1 / 120).x }
    precondition(abs(tilted - 0.5 * Calm.sideways) < 0.03, "a tilt doesn't: \(tilted)")

    // A Dock with three icons and a running dot: icons come off whole, the dot stays.
    context.clear(CGRect(x: 0, y: 0, width: 400, height: 200))
    context.setFillColor(CGColor(gray: 0.1, alpha: 1))
    context.fill(CGRect(x: 100, y: 0, width: 200, height: 60))
    context.setFillColor(CGColor(gray: 0.8, alpha: 1))
    for x in [115, 175, 235] { context.fill(CGRect(x: x, y: 15, width: 40, height: 40)) }
    context.fill(CGRect(x: 133, y: 5, width: 4, height: 4))
    let dock = Desktop.takeApart(context.makeImage()!, slab: CGRect(x: 100, y: 140, width: 200, height: 60),
                                 tiles: [105, 165, 225].map { CGRect(x: $0, y: 142, width: 60, height: 56) }, scale: 1)!
    precondition(dock.tiles.map { $0?.frame.minX } == [115, 175, 235] && dock.tiles[0]!.frame.size == CGSize(width: 40, height: 40))
    precondition(dock.slabFrame == CGRect(x: 100, y: 140, width: 200, height: 60) && !AlphaMap(dock.slab).isLight)
    // A shader that doesn't compile would turn its style into Break.
    precondition(Style.allCases.allSatisfy(\.works), "a shader doesn't compile")
    print("ok")
}
