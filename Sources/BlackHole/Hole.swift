import AppKit
import Metal
import MetalPerformanceShaders
import simd

/// The Black Hole style. A hole opens in the middle and swallows the desktop, the wallpaper last; then it
/// turns on alone in the dark. Paths are functions of time, so the way back is time running backwards. Windows and wallpaper are sheets of rings around the hole; icons fall one by one. Near the hole,
/// paths tip into a disc seen almost edge-on, with light from behind bent over the top. Positions are in points,
/// bottom-left origin.
final class Hole: Painter {
    /// Must match `U` in the shader.
    private struct Uniforms {
        var size = SIMD2<Float>(), middle = SIMD2<Float>()
        var time: Float = 0, clock: Float = 0, scale: Float = 2, reach: Float = 0
        var hole: Float = 0, bend: Float = 0, tilt: Float = 1.31, roll: Float = 0
        var glow: Float = 0, dark: Float = 0, same: Float = 1, back: Float = 0
        var waves = SIMD4<Float>(-9, 0, -9, 0)   // up to two waves: start time and strength
        var pass: Float = 0, layer: Float = 0, edge: Float = 0, gone: Float = 0   // layer: 1 wallpaper, 0 windows, -1 icons
        var fed: Float = 0, shadows: Float = 0, spare = SIMD2<Float>()   // fed: when it last swallowed something
    }
    /// A small square of an icon.
    private struct Tile { var at: SIMD2<Float>, middle: SIMD2<Float>, start: Float, seed: Float }

    struct Pipelines {
        let sheet, tiles, disc, ring, screen: MTLRenderPipelineState, shrink: MTLComputePipelineState, device: MTLDevice
        static let shared: Pipelines? = MTLCreateSystemDefaultDevice().flatMap { try? Pipelines($0) }

        init(_ device: MTLDevice) throws {
            self.device = device
            let library = try device.makeLibrary(source: holeShader, options: nil)
            func make(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, over: MTLBlendFactor?) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                let c = d.colorAttachments[0]!
                c.pixelFormat = format
                if let over {
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = over
                    c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = over
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            sheet = try make("sheetVertex", "tileFragment", .rgba16Float, over: .oneMinusSourceAlpha)
            ring = try make("fullVertex", "ringFragment", .rgba16Float, over: .oneMinusSourceAlpha)
            tiles = try make("tileVertex", "tileFragment", .rgba16Float, over: .oneMinusSourceAlpha)
            disc = try make("discVertex", "discFragment", .rgba16Float, over: .oneMinusSourceAlpha)
            screen = try make("fullVertex", "holeFragment", .bgra8Unorm, over: nil)
            shrink = try device.makeComputePipelineState(function: library.makeFunction(name: "bright")!)
        }
    }

    let device: MTLDevice, colorSpace: CGColorSpace
    private let queue: MTLCommandQueue, states: Pipelines, cutout: Cutout
    private let tiles: MTLBuffer, count: Int, pulled: Int, tray: MTLTexture, flat: MTLTexture, diet: MTLTexture, sheet: MTLTexture   // everything but icons and wallpaper
    /// Share swallowed over time, from 0 to 1, in steps of `beat`.
    private var eaten = [Float](repeating: 0, count: Hole.beats)
    private let blur, wideBlur: MPSImageGaussianBlur
    private var targets: [MTLTexture] = []
    private var u = Uniforms(), started = false, restoring: (from: Float, takes: Float, passed: Float)?
    private var lean = SIMD2<Float>(0, -1), pull = SIMD2<Float>(), nextWave = 0

    private static let tile: Float = 4, beats = 128, beat: Float = 0.35, opens: Float = 0.25, pulls: Float = 1   // when space starts to bend, and when things start to fall
    /// When everything is gone, and when the wallpaper starts to go.
    private static let end = start(1, wallpaper: true) + lasts(1), second = start(0, wallpaper: true)
    private let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var gravity = SIMD2<Float>(0, -2100)
    var pointer: (at: SIMD2<Float>, speed: SIMD2<Float>, pressed: Bool)?
    var time: Double { Double(u.time) }
    var landing: Double { Double(Self.opens) }
    var arrival: (Sound.Kind, Double) { (.rumble, 0) }

    init?(_ still: Still) {
        guard let states = Pipelines.shared, let queue = states.device.makeCommandQueue(), let cutout = Cutout(still, queue) else { return nil }
        (self.states, self.queue, self.cutout, device, colorSpace) = (states, queue, cutout, states.device, cutout.colorSpace)
        let size = SIMD2(Float(still.size.width), Float(still.size.height)), tile = Self.tile
        u.size = size
        u.middle = size / 2
        u.scale = Float(still.scale)
        let reach = simd_length(size) / 2
        u.reach = reach

        func flip(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), size.y - Float(r.maxY), Float(r.width), Float(r.height)) }
        func inside(_ p: SIMD2<Float>, _ r: SIMD4<Float>) -> Bool { p.x > r.x && p.y > r.y && p.x < r.x + r.z && p.y < r.y + r.w }
        let solids = still.solids.map(flip)
        // Icons with the names below them.
        let lifted = still.docked.map { flip($0.frame) }
        let icons = still.icons.map(flip).filter { r in
            !lifted.contains { inside(SIMD2($0.x + $0.z / 2, $0.y + $0.w / 2), r) }
        }.map { r -> (box: SIMD4<Float>, docked: Bool, middle: SIMD2<Float>, start: Float, seed: Float) in
            let middle = SIMD2(r.x + r.z / 2, r.y + r.w / 2), docked = solids.contains { $0.x < r.x + r.z && r.x < $0.x + $0.z && $0.y < r.y + r.w && r.y < $0.y + $0.w }
            let box = docked ? SIMD4(r.x - 2, r.y - 2, r.z + 4, r.w + 4) : SIMD4(r.x - 16, r.y - 46, r.z + 32, r.w + 50)
            return (box, docked, middle, max(Self.pulls, Self.start(simd_distance(middle, size / 2) / reach) + .random(in: -1.2...2)), .random(in: 0...1))
        }.sorted { $0.docked && !$1.docked }   // magnified ones reach over the desktop

        let level = Int(log2(Float(still.scale) * tile).rounded()), w = max(1, cutout.cut.width >> level), h = max(1, cutout.cut.height >> level)
        var small = [UInt8](repeating: 0, count: w * h * 4)
        cutout.cut.getBytes(&small, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level)
        var behind = [UInt8](repeating: 0, count: w * h * 4)
        cutout.wallpaper.getBytes(&behind, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: level)
        let width = cutout.cut.width, height = cutout.cut.height, whole = MTLRegionMake2D(0, 0, width, height)
        var rest = [UInt8](repeating: 0, count: width * height * 4)   // the picture without its icons
        cutout.cut.getBytes(&rest, bytesPerRow: width * 4, from: whole, mipmapLevel: 0)
        var flat = cutout.cut   // everything except the lifted Dock icons
        if let slab = solids.first, !lifted.isEmpty, let t = Cutout.mipped(device, width, height) {
            let scale = u.scale
            Self.bare(&rest, width, height, slab: slab * scale, icons: lifted.map { $0 * scale })
            t.replace(region: whole, mipmapLevel: 0, withBytes: rest, bytesPerRow: width * 4)
            flat = t
        }
        self.flat = flat

        var found: [Tile] = [], meals = [SIMD4<Float>](repeating: .zero, count: Self.beats), gone = eaten, all: Float = 0
        /// Records when something is swallowed, and its colour; vivid ones count for more.
        func meal(_ c: SIMD3<Float>, at time: Float) {
            let vivid = c.max() - c.min(), beat = min(Self.beats - 1, Int(time / Self.beat))
            meals[beat] += SIMD4(c * (0.04 + vivid), 0.04 + vivid)
            gone[beat] += 1
            all += 1
        }
        for y in 0..<Int((size.y / tile).rounded(.up)) {
            for x in 0..<Int((size.x / tile).rounded(.up)) {
                let at = SIMD2(Float(x), Float(y)) * tile, p = at + tile / 2, out = simd_distance(p, size / 2) / reach
                let i = (min(h - 1, max(0, Int((size.y - p.y) / size.y * Float(h)))) * w + min(w - 1, Int(p.x / size.x * Float(w)))) * 4
                meal(SIMD3(Float(behind[i + 2]), Float(behind[i + 1]), Float(behind[i])) / 255, at: Self.start(out, wallpaper: true) + Self.lasts(out))
                guard small[i + 3] > 0 else { continue }
                let color = SIMD3(Float(small[i]), Float(small[i + 1]), Float(small[i + 2])) / 255
                let covered = solids.contains { inside(p, $0) }
                guard let icon = icons.first(where: { ($0.docked || !covered) && inside(p, $0.box) }) else {
                    meal(color, at: Self.start(out) + Self.lasts(out))
                    continue
                }
                found.append(Tile(at: at, middle: icon.middle, start: icon.start, seed: icon.seed))
                meal(color, at: icon.start + Self.lasts(simd_distance(icon.middle, size / 2) / reach))
                let x0 = Int(at.x * u.scale), x1 = min(width, Int((at.x + tile) * u.scale)), y1 = height - Int(at.y * u.scale), y0 = max(0, height - Int((at.y + tile) * u.scale))
                for row in y0..<max(y0, y1) where x1 > x0 { rest.replaceSubrange((row * width + x0) * 4..<(row * width + x1) * 4, with: repeatElement(0, count: (x1 - x0) * 4)) }
            }
        }
        count = found.count
        guard let tray = Cutout.mipped(device, width, height), let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cutout.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), let pixels = c.data else { return nil }
        for (icon, r) in zip(still.docked, lifted) {
            c.draw(icon.image, in: CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.z), height: CGFloat(r.w)).scaled(still.scale))
            // Dock icons go before the Dock.
            let middle = SIMD2(r.x + r.z / 2, r.y + r.w / 2), seed = Float.random(in: 0...1)
            let start = max(Self.pulls, Self.start(simd_distance(middle, size / 2) / reach) + .random(in: -2.6 ... -0.6))
            for y in stride(from: r.y - 1, to: r.y + r.w + 1, by: tile) {
                for x in stride(from: r.x - 1, to: r.x + r.z + 1, by: tile) {
                    found.append(Tile(at: SIMD2(x, y), middle: middle, start: start, seed: seed + 2))
                }
            }
        }
        tray.replace(region: whole, mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        self.tray = tray
        pulled = found.count - count
        guard let buffer = device.makeBuffer(bytes: found + [Tile(at: .zero, middle: .zero, start: 0, seed: 0)], length: (found.count + 1) * MemoryLayout<Tile>.stride),
              let sheet = Cutout.mipped(device, width, height), let commands = queue.makeCommandBuffer(), let mips = commands.makeBlitCommandEncoder() else { return nil }
        sheet.replace(region: whole, mipmapLevel: 0, withBytes: rest, bytesPerRow: width * 4)
        mips.generateMipmaps(for: sheet)
        mips.generateMipmaps(for: tray)
        mips.generateMipmaps(for: flat)
        mips.endEncoding()
        commands.commit()
        (tiles, self.sheet) = (buffer, sheet)
        for i in 1..<Self.beats { gone[i] += gone[i - 1] }
        eaten = gone.map { $0 / all }
        // Disc colours from what falls in, fading slowly.
        var plate = SIMD4<Float>(0.5, 0.3, 0.15, 0.5), dishes: [SIMD4<Float>] = []
        for meal in meals { plate = plate * 0.8 + meal / all * 60; dishes.append(SIMD4(plate.x, plate.y, plate.z, 0) / max(plate.w, 1e-4)) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: Self.beats, height: 1, mipmapped: false)
        guard let diet = device.makeTexture(descriptor: d) else { return nil }
        diet.replace(region: MTLRegionMake2D(0, 0, Self.beats, 1), mipmapLevel: 0, withBytes: dishes, bytesPerRow: Self.beats * 16)
        self.diet = diet
        blur = MPSImageGaussianBlur(device: device, sigma: 5)
        wideBlur = MPSImageGaussianBlur(device: device, sigma: 26)
        blur.edgeMode = .clamp
        wideBlur.edgeMode = .clamp
    }

    /// Fills in the Dock behind its icons from either side of them. In pixels.
    private static func bare(_ image: inout [UInt8], _ width: Int, _ height: Int, slab: SIMD4<Float>, icons: [SIMD4<Float>]) {
        let upright = slab.w > slab.z, (long, across) = upright ? (height, width) : (width, height)
        func span(_ r: SIMD4<Float>, _ along: Bool, _ more: Float, _ most: Int) -> Range<Int> {   // rows count from the top
            let (a, b) = along != upright ? (r.x, r.x + r.z) : (Float(height) - r.y - r.w, Float(height) - r.y)
            let low = min(most, max(0, Int(a - more)))
            return low..<max(low, min(most, Int(b + more)))
        }
        let bar = span(slab, false, 0, across)
        var runs: [Range<Int>] = []
        for r in icons.map({ span($0, true, 3, long) }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let end = runs.last, r.lowerBound <= end.upperBound + 2 { runs[runs.count - 1] = end.lowerBound..<max(end.upperBound, r.upperBound) } else { runs.append(r) }
        }
        func place(_ i: Int, _ line: Int) -> Int { (upright ? i * width + line : line * width + i) * 4 }
        for run in runs {
            for line in bar {
                let a = place(max(0, run.lowerBound - 1), line), b = place(min(long - 1, run.upperBound), line)
                for i in run {
                    for k in 0..<4 {
                        let blend = Int(image[a + k]) * (run.upperBound - i) + Int(image[b + k]) * (i - run.lowerBound)
                        image[place(i, line) + k] = UInt8(blend / max(1, run.count))
                    }
                }
            }
        }
        for r in icons {
            for line in span(r, false, 2, across) where !bar.contains(line) {
                for i in span(r, true, 2, long) { for k in 0..<4 { image[place(i, line) + k] = 0 } }
            }
        }
    }

    /// Start and duration of a fall by distance; 1 is the corner. Must match the shader.
    private static func start(_ far: Float, wallpaper: Bool = false) -> Float { wallpaper ? 13 + 8 * far : pulls + 9 * far * (0.4 + 0.6 * far) }
    private static func lasts(_ far: Float) -> Float { let t = 5 + 15 * far; return (t + (t * t + 6 * t).squareRoot()) / 2 }

    /// The radius swallowed by a time.
    private static func gone(_ time: Float, wallpaper: Bool) -> Float {
        var (low, high) = (Float(0), Float(1))
        for _ in 0..<20 { let far = (low + high) / 2; if time > start(far, wallpaper: wallpaper) + lasts(far) { low = far } else { high = far } }
        return low
    }

    func begin() { started = true }

    func restore() -> TimeInterval {
        guard restoring == nil else { return 0 }
        let from = min(u.time, Self.end), takes = 1.1 + 1.9 * min(1, from / 25)
        restoring = (from, takes, 0)
        pointer = nil
        return Double(takes)
    }

    func jolt(_ strength: Double) { wave(Float(strength) * 9) }

    private func wave(_ strength: Float) {
        guard !still else { return }
        if nextWave == 0 { u.waves.x = u.clock; u.waves.y = strength } else { u.waves.z = u.clock; u.waves.w = strength }
        nextWave = 1 - nextWave
    }

    func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    func draw(into target: MTLTexture, after seconds: Double, _ commands: MTLCommandBuffer) {
        let passed = Float(seconds)
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        if var way = restoring {
            way.passed += passed
            restoring = way
            let left = max(0, 1 - way.passed / way.takes)
            u.time = way.from * left * left
            u.clock -= passed * 5 * left
            u.back = smooth(0.8, 0.98, 1 - left)
        } else if started {
            u.time += passed
            u.clock += passed
        }

        // Opening: the light dims, space is drawn in, the black opens, and the disc lights up. The hole then grows
        // with what it swallows.
        let t = u.time, unit = min(u.size.x, u.size.y) / 878
        let at = min(Float(Self.beats) - 1.001, t / Self.beat), i = Int(at), full = eaten[i] + (eaten[i + 1] - eaten[i]) * (at - Float(i))
        u.hole = unit * (30 * smooth(0.8, 4.4, t) + 80 * full.squareRoot())
        u.bend = u.hole * 1.47 + unit * 24 * smooth(Self.opens, 2, t) * (1 - smooth(2, 5, t))
        u.glow = smooth(2.6, 8, t) * (0.45 + 0.55 * smooth(0, 0.25, full))
        u.fed = min(t, Self.end - 1.5)   // the last of it colours the disc from then on
        u.dark = smooth(0.2, 4, t)
        u.same = 1 - smooth(0, Self.opens, t)
        u.shadows = 1 - smooth(Self.opens, Self.pulls + 1, t)   // the windows', gone as they lift

        // The disc stays level however the Mac is held.
        let g = gravity / 2100
        if simd_length(g) > 0.25 { lean += (simd_normalize(g) - lean) * (1 - exp(-passed * 2.5)) }
        u.roll = atan2(lean.x, -lean.y) - 0.2 + 0.04 * sin(u.clock * 0.31)
        u.tilt = 1.31 + 0.07 * sin(u.clock * 0.23)
        // While pressed it follows the pointer slowly; then it drifts back.
        let aim = pointer.map { $0.pressed && restoring == nil ? $0.at - u.size / 2 : .zero } ?? .zero
        pull += (aim - pull) * (1 - exp(-passed * (restoring == nil ? 1.6 : 6)))
        u.middle = u.size / 2 + pull * smooth(0, 3, t)

        if targets.isEmpty { targets = makeTargets(target.width, target.height) }
        guard targets.count == 5 else { return }
        func render(_ texture: MTLTexture, _ draw: (MTLRenderCommandEncoder) -> Void) {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear   // black
            pass.colorAttachments[0].storeAction = .store
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            draw(e)
            e.endEncoding()
        }
        let uniforms = MemoryLayout<Uniforms>.stride
        render(targets[0]) { e in
            // Back to front: mirror images, things behind the hole, things in front.
            for pass in [Float(-1), 0, 1] where pass == 0 || t > Self.opens {
                u.pass = pass
                /// Edges fade in as things start to fall, or the first would vanish at once.
                func share(_ layer: Float) {
                    u.layer = layer
                    u.gone = Self.gone(t, wallpaper: layer == 1) * u.reach
                    u.edge = u.hole * (layer < 0 ? 2.4 : 1.5) * smooth(0, 3, t - (layer == 1 ? Self.second : Self.pulls))
                    e.setVertexBytes(&u, length: uniforms, index: 0)
                    e.setFragmentBytes(&u, length: uniforms, index: 0)
                }
                func lay(_ texture: MTLTexture, layer: Float) {
                    share(layer)
                    e.setRenderPipelineState(states.sheet)
                    e.setFragmentTexture(texture, index: 0)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * 361, instanceCount: 240)
                }
                if t < Self.end { lay(cutout.wallpaper, layer: 1) }
                if t < Self.start(1) + Self.lasts(1) + 2 {
                    lay(sheet, layer: 0)
                    share(-1)
                    e.setRenderPipelineState(states.tiles)
                    e.setVertexBuffer(tiles, offset: 0, index: 1)
                    e.setFragmentTexture(flat, index: 0)
                    if count > 0 { e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count) }
                    e.setFragmentTexture(tray, index: 0)
                    if pulled > 0 { e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pulled, baseInstance: count) }
                }
                share(0)
                if t > Self.opens, pass >= 0 {
                    e.setRenderPipelineState(states.disc)
                    e.setFragmentTexture(diet, index: 0)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * 241, instanceCount: 20)
                }
                if pass == 0, t > Self.opens {
                    e.setRenderPipelineState(states.ring)
                    e.setFragmentTexture(diet, index: 0)
                    e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            }
        }
        if let e = commands.makeComputeCommandEncoder() {
            e.setComputePipelineState(states.shrink)
            e.setTextures([targets[0], targets[1]], range: 0..<2)
            e.dispatchThreads(MTLSize(width: targets[1].width, height: targets[1].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            e.endEncoding()
        }
        blur.encode(commandBuffer: commands, sourceTexture: targets[1], destinationTexture: targets[2])
        wideBlur.encode(commandBuffer: commands, sourceTexture: targets[2], destinationTexture: targets[3])
        render(target) { e in
            e.setRenderPipelineState(states.screen)
            e.setFragmentBytes(&u, length: uniforms, index: 0)
            e.setFragmentTextures([targets[0], targets[2], targets[3], cutout.picture, cutout.after], range: 0..<5)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    private func makeTargets(_ width: Int, _ height: Int) -> [MTLTexture] {
        let small = max(1, Int(u.scale * 2))
        return [1, small, small, small, small].compactMap { by in
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width / by, height: height / by, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
    }
}
