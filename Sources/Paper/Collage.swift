import AppKit
import Metal
import simd

/// What's printed on the finished ball: the windows, icons, Dock and menu bar, spread over all of it. The crumpled sheet
/// alone would show whatever happened to end up outside, which is mostly blank.
struct Collage {
    /// Must match `Print` in the shader. `from`: corner and size in the picture, from 0 to 1. `half_`: half its size on a ball of radius 1.
    private struct Print { var from: SIMD4<Float>, middle: SIMD3<Float>, half: SIMD2<Float>, turn: Float, detail: Float }

    /// `radius`: of the ball, in points.
    static func texture(_ still: Still, radius: Float, _ cut: MTLTexture, _ kernel: MTLComputePipelineState, _ commands: MTLCommandBuffer) -> MTLTexture? {
        let side = min(1024, Int(radius * Float(still.scale) * 2.6)), d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba8Unorm, size: side, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        var prints = arrange(still, radius: radius, side: Float(side)), count = UInt32(prints.count)
        if prints.isEmpty { prints = [Print(from: .zero, middle: .zero, half: .zero, turn: 0, detail: 0)] }
        guard let ball = cut.device.makeTexture(descriptor: d), let list = cut.device.makeBuffer(bytes: prints, length: prints.count * MemoryLayout<Print>.stride),
              let e = commands.makeComputeCommandEncoder() else { return nil }
        e.setComputePipelineState(kernel)
        e.setBuffer(list, offset: 0, index: 0)
        e.setBytes(&count, length: 4, index: 1)
        e.setTextures([cut, ball], range: 0..<2)
        e.dispatchThreads(MTLSize(width: side, height: side, depth: 6), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
        guard let mips = commands.makeBlitCommandEncoder() else { return nil }
        mips.generateMipmaps(for: ball)
        mips.endEncoding()
        return ball
    }

    private struct Thing { let box: CGRect, half: SIMD2<Float>, tilt: Float, opaque: Bool }

    /// First the main things, each where there's most room left. Then more of them underneath, until hardly any blank paper shows.
    private static func arrange(_ still: Still, radius: Float, side: Float) -> [Print] {
        let screen = CGRect(origin: .zero, size: still.size), unit = Float(still.size.width) / 1352, busy = Busy(still.picture, still.size)
        /// `most`: its longest side on the ball, against the radius.
        func thing(_ box: CGRect, shrink: Float, most: Float, tilt: Float, opaque: Bool = true) -> Thing? {
            let box = box.intersection(screen), size = SIMD2(Float(box.width), Float(box.height))
            guard box.width > 8, box.height > 8 else { return nil }
            return Thing(box: box, half: size * min(shrink / radius, most / max(size.x, size.y)) / 2, tilt: tilt, opaque: opaque)
        }
        let strips = still.solids.filter { $0.height < 130 * CGFloat(unit) || $0.width < 130 * CGFloat(unit) }   // the Dock
        var windows: [CGRect] = []
        for window in still.solids where !strips.contains(window) && windows.count < 5 {
            let shown = window.intersection(screen)
            // Covered windows would only show what's in front of them.
            if !windows.contains(where: { $0.contains(CGPoint(x: shown.midX, y: shown.midY)) }) { windows.append(shown) }
        }
        // The busiest parts of the windows, as close-ups. Empty ones are left out.
        var parts: [(box: CGRect, busy: Float)] = []
        for window in windows {
            let wide = min(window.width, max(window.width / 3, 260 * CGFloat(unit))), high = min(window.height, max(window.height / 3, 190 * CGFloat(unit)))
            let across = max(1, Int((window.width / wide).rounded())), down = max(1, Int((window.height / high).rounded()))
            for y in 0..<down { for x in 0..<across {
                let part = CGRect(x: window.minX + (window.width - wide) * CGFloat(x) / CGFloat(max(1, across - 1)),
                                  y: window.minY + (window.height - high) * CGFloat(y) / CGFloat(max(1, down - 1)), width: wide, height: high)
                parts.append((part, busy.share(part)))
            } }
        }
        parts = parts.sorted { $0.busy > $1.busy }.filter { $0.busy > max(0.05, 0.35 * parts.map(\.busy).max()!) }

        let icons = still.icons.shuffled(), docked = icons.filter { icon in strips.contains { $0.intersects(icon) } }, loose = icons.filter { !docked.contains($0) }
        let bar = 30 * CGFloat(unit), quiet = windows.first.map { busy.share($0) < 0.06 } ?? true
        var things: [Thing?] = []
        if let window = windows.first, !quiet { things.append(thing(window, shrink: 0.55, most: 1.6, tilt: 0.15)) }
        for window in windows.dropFirst() where busy.share(window) > 0.06 { things.append(thing(window, shrink: 0.55, most: 1.1, tilt: 0.2)) }
        for dock in strips.prefix(1) { things.append(thing(dock, shrink: 0.85, most: 5, tilt: 0.1)) }
        things.append(thing(CGRect(x: 0, y: 0, width: screen.width * 0.36, height: bar), shrink: 0.7, most: 3, tilt: 0.1))
        things.append(thing(CGRect(x: screen.width * 0.72, y: 0, width: screen.width * 0.28, height: bar), shrink: 0.7, most: 2.4, tilt: 0.1))
        for icon in loose.prefix(24) {   // with their names
            things.append(thing(CGRect(x: icon.minX - icon.width * 0.2, y: icon.minY, width: icon.width * 1.4, height: icon.height * 1.4), shrink: 0.9, most: 0.85, tilt: 0.4, opaque: false))
        }

        let spots = (0..<600).map { i -> SIMD3<Float> in
            let z = 1 - 2 * (Float(i) + 0.5) / 600, a = Float(i) * 2.39996, r = (1 - z * z).squareRoot()
            return SIMD3(r * cos(a), r * sin(a), z)
        }
        var prints: [Print] = [], taken: [(at: SIMD3<Float>, wide: Float)] = [], bare = [Bool](repeating: true, count: spots.count)
        func put(_ thing: Thing, _ middle: SIMD3<Float>, _ turn: Float) {
            let from = SIMD4(Float(thing.box.minX / screen.width), Float(thing.box.minY / screen.height), Float(thing.box.width / screen.width), Float(thing.box.height / screen.height))
            // Texels of the picture for each on the ball.
            let detail = log2(max(1, Float(thing.box.width * still.scale) / (thing.half.x * 2) * (.pi / 2) / side))
            prints.append(Print(from: from, middle: middle, half: thing.half, turn: turn, detail: detail))
            guard thing.opaque else { return }
            let (x, y) = axes(middle, turn)
            for (i, d) in spots.enumerated() where bare[i] {
                bare[i] = abs(atan2(simd_dot(d, x), simd_dot(d, middle))) > thing.half.x || abs(asin(max(-1, min(1, simd_dot(d, y))))) > thing.half.y
            }
        }
        for (i, thing) in things.compactMap({ $0 }).enumerated() {
            // Long strips are followed along their length by a row of spots.
            let short = min(thing.half.x, thing.half.y), long = max(thing.half.x, thing.half.y), beads = max(1, Int((long / max(short, 0.12)).rounded()))
            let wide = beads == 1 ? (short * long).squareRoot() * 1.1 : max(short, 0.12)
            func row(_ middle: SIMD3<Float>, _ turn: Float) -> [SIMD3<Float>] {
                let (x, y) = axes(middle, turn), along = thing.half.x >= thing.half.y ? x : y
                return (0..<beads).map { k in
                    let a = beads == 1 ? 0 : (2 * (Float(k) + 0.5) / Float(beads) - 1) * long
                    return middle * cos(a) + along * sin(a)
                }
            }
            var best: (room: Float, middle: SIMD3<Float>, turn: Float)?
            for spot in i == 0 ? [simd_normalize(SIMD3(-0.12, 0.2, 1))] : spots where abs(spot.y) < 0.93 {
                let turn = Float.random(in: -thing.tilt...thing.tilt)
                let room = row(spot, turn).map { bead in taken.map { acos(max(-1, min(1, simd_dot($0.at, bead)))) - $0.wide - wide }.min() ?? 9 }.min()!
                if room > best?.room ?? -9 { best = (room, spot, turn) }
            }
            guard let best, i < 4 || best.room > -0.12 else { continue }
            taken += row(best.middle, best.turn).map { ($0, wide) }
            put(thing, best.middle, best.turn)
        }

        // Shown behind what's there already, so nothing gets covered.
        let tiles = (docked.isEmpty ? loose : docked).compactMap { thing($0.insetBy(dx: $0.width * 0.1, dy: $0.height * 0.1), shrink: 1.4, most: 0.62, tilt: 0.5) }
        let closeUps = parts.prefix(12).compactMap { thing($0.box, shrink: 0.7, most: 1.15, tilt: 0.35) }
        let fill = (0..<max(tiles.count, closeUps.count)).flatMap { i in [closeUps, tiles].compactMap { $0.isEmpty ? nil : $0[i % $0.count] } }
        guard !fill.isEmpty else { return prints }
        for i in 0..<90 {
            // In the middle of the largest blank patch.
            let blank = spots.indices.filter { bare[$0] && abs(spots[$0].y) < 0.97 }
            guard blank.count > 12, let spot = blank.max(by: { a, b in
                func room(_ k: Int) -> Int { blank.reduce(0) { $0 + (simd_dot(spots[$1], spots[k]) > 0.95 ? 1 : 0) } }
                return room(a) < room(b)
            }) else { break }
            let thing = fill[i % fill.count]
            put(thing, spots[spot], .random(in: -thing.tilt...thing.tilt))
        }
        return prints
    }

    /// Tells parts of the screen with something on them from empty ones.
    private struct Busy {
        private var sums: [Float], wide = 0, high = 0, scale: CGFloat = 1

        init(_ picture: CGImage, _ size: CGSize) {
            scale = 480 / size.width
            (wide, high) = (480, Int(size.height * scale))
            sums = [Float](repeating: 0, count: (wide + 1) * (high + 1))
            guard let c = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            c.interpolationQuality = .medium
            c.draw(picture, in: CGRect(x: 0, y: 0, width: wide, height: high))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<high {
                var row: Float = 0
                for x in 0..<wide {
                    let i = (y * wide + x) * 4, right = x + 1 < wide ? i + 4 : i, below = y + 1 < high ? i + wide * 4 : i
                    let step = max(abs(Int(p[i + 1]) - Int(p[right + 1])), abs(Int(p[i + 1]) - Int(p[below + 1])))
                    let colour = Int(max(p[i], p[i + 1], p[i + 2])) - Int(min(p[i], p[i + 1], p[i + 2]))
                    row += step > 14 || colour > 70 ? 1 : 0
                    sums[(y + 1) * (wide + 1) + x + 1] = sums[y * (wide + 1) + x + 1] + row
                }
            }
        }

        /// From 0 to 1.
        func share(_ box: CGRect) -> Float {
            let b = box.insetBy(dx: 4, dy: 4).scaled(scale).integral.intersection(CGRect(x: 0, y: 0, width: wide, height: high))   // without its outline
            guard b.width > 1, b.height > 1 else { return 0 }
            func sum(_ x: CGFloat, _ y: CGFloat) -> Float { sums[Int(y) * (wide + 1) + Int(x)] }
            return (sum(b.maxX, b.maxY) - sum(b.minX, b.maxY) - sum(b.maxX, b.minY) + sum(b.minX, b.minY)) / Float(b.width * b.height)
        }
    }

    private static func axes(_ n: SIMD3<Float>, _ turn: Float) -> (SIMD3<Float>, SIMD3<Float>) {
        let x = simd_normalize(simd_cross(SIMD3(0, 1, 0), n)), y = simd_cross(n, x)
        return (x * cos(turn) + y * sin(turn), y * cos(turn) - x * sin(turn))
    }
}
