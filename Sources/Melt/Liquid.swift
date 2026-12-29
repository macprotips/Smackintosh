import AppKit
import Metal
import MetalPerformanceShaders
import simd

/// The Melt style. Each icon, window and menu melts on its own and falls into a clear liquid; some icons fall in whole
/// and dissolve as they move. At the end a whirlpool drains it through the floor. Colours from the picture are carried as
/// ink in a separate texture. The fluid is an MLS-MPM simulation (Hu et al. 2018). Positions are in points with a
/// bottom-left origin; grid speeds are in cells per second.
final class Liquid: Painter {
    /// Seconds until it has drained, and until the desktop is back. Must match the shader.
    static let drainTime: Float = 2.2, restoreTime = 2.8
    private static let cell: Float = 8, pad = 3, step: Float = 0.00068, most = 48_000
    /// Share of the screen the settled liquid fills.
    private static let fill: Float = 0.3
    /// Drip strength of words, which is also how the shader recognises them.
    private static let words: Float = 0.01

    /// Must match `U` in the shader.
    private struct Uniforms {
        var size = SIMD2<Float>(), grid = SIMD2<Float>()
        var gravity = SIMD2<Float>(), spare2 = SIMD2<Float>()
        var pointer = SIMD2<Float>(), pointerSpeed = SIMD2<Float>()
        var notch = SIMD4<Float>()
        var cell = Liquid.cell, dt = Liquid.step, time: Float = 0, landing: Float = 0
        var loose: Float = 0, dense: Float = 0, restoring: Float = -1, stopped: Float = 1e9
        var press: Float = 0, kick: Float = 0, scale: Float = 2, passed: Float = 0
        var last: Float = 0, pieces: Float = 0, spare4 = SIMD2<Float>()
    }

    let device: MTLDevice, colorSpace: CGColorSpace
    /// An icon that falls in whole. `docked` ones have their own picture.
    private struct Piece { var middle: SIMD2<Float>, half: SIMD2<Float>, start: Float, docked: Float }
    private let piece: MTLBuffer, drift: MTLBuffer, tray: MTLTexture
    private let queue: MTLCommandQueue
    private let states: Pipelines
    private var u = Uniforms()
    private let count: Int
    private let place: MTLBuffer, motion: MTLBuffer, home: MTLBuffer, density: MTLBuffer, sums: MTLBuffer, grid: MTLBuffer
    private let picture, after, wallpaper, cut, ink, when: MTLTexture
    private var targets: [MTLTexture] = [], dye: [MTLTexture]   // double-buffered
    private let blur, wideBlur, skin: MPSImageGaussianBlur
    private var owed: Float = 0, started = false
    /// What's heard of the water: how much it moves (0 to 1), where, and when that was last worked out.
    private var heard = (level: Float(0), pan: Float(0), time: Float(0))

    /// In points, y up.
    var gravity = SIMD2<Float>(0, -2100)
    var pointer: (at: SIMD2<Float>, speed: SIMD2<Float>, pressed: Bool)?
    private var kick: Float = 0
    var time: Double { Double(u.time) }
    /// When melting starts.
    var landing: Double { Double(u.landing) }
    var arrival: (Sound.Kind, Double) { (.plop, 0.7) }

    // MARK: Setting up

    struct Pipelines {
        let device: MTLDevice
        let kernels: [String: MTLComputePipelineState]
        let drops, stamp, whole, screen: MTLRenderPipelineState

        /// Compiled once, ahead of time.
        static let shared: Pipelines? = MTLCreateSystemDefaultDevice().flatMap { try? Pipelines($0) }

        init(_ device: MTLDevice) throws {
            self.device = device
            let library = try device.makeLibrary(source: liquidShader, options: nil)
            var kernels: [String: MTLComputePipelineState] = [:]
            for name in ["wipe", "scatter", "solve", "gather", "outline", "inkOut", "flow", "shrink", "even", "plan", "float_"] {
                kernels[name] = try device.makeComputePipelineState(function: library.makeFunction(name: name)!)
            }
            self.kernels = kernels
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "dropVertex")
            d.fragmentFunction = library.makeFunction(name: "dropFragment")
            for (i, format) in [MTLPixelFormat.rgba16Float, .rg16Float].enumerated() {   // additive
                let c = d.colorAttachments[i]!
                c.pixelFormat = format
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            }
            drops = try device.makeRenderPipelineState(descriptor: d)
            let k = MTLRenderPipelineDescriptor()
            k.vertexFunction = library.makeFunction(name: "stampVertex")
            k.fragmentFunction = library.makeFunction(name: "stampFragment")
            let c = k.colorAttachments[0]!
            c.pixelFormat = .rgba16Float
            c.isBlendingEnabled = true   // normal blending
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            stamp = try device.makeRenderPipelineState(descriptor: k)
            k.fragmentFunction = library.makeFunction(name: "wholeFragment")
            c.pixelFormat = .rgba8Unorm
            whole = try device.makeRenderPipelineState(descriptor: k)
            let s = MTLRenderPipelineDescriptor()
            s.vertexFunction = library.makeFunction(name: "screenVertex")
            s.fragmentFunction = library.makeFunction(name: "screenFragment")
            s.colorAttachments[0].pixelFormat = .bgra8Unorm
            screen = try device.makeRenderPipelineState(descriptor: s)
        }
    }

    init?(_ still: Still, notch: CGRect?) throws {
        guard let states = Pipelines.shared, let queue = states.device.makeCommandQueue() else { return nil }
        let device = states.device
        self.states = states
        self.device = device
        self.queue = queue
        guard let cutout = Cutout(still, queue), let ink = Cutout.mipped(device, still.picture.width, still.picture.height) else { return nil }
        (picture, after, wallpaper, cut, colorSpace, self.ink) = (cutout.picture, cutout.after, cutout.wallpaper, cutout.cut, cutout.colorSpace, ink)
        let ca = cut, width = ink.width, height = ink.height

        let size = SIMD2(Float(still.size.width), Float(still.size.height)), cell = Self.cell
        func flip(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), size.y - Float(r.maxY), Float(r.width), Float(r.height)) }
        u.size = size
        u.scale = Float(still.scale)
        u.grid = SIMD2((size.x / cell).rounded(.up), (size.y / cell).rounded(.up)) + Float(2 * Self.pad + 1)
        u.notch = notch.map(flip) ?? .zero
        u.landing = 0.3   // a moment of plain desktop first

        // Measures what there is to melt.
        guard let first = queue.makeCommandBuffer() else { return nil }
        guard let i = first.makeComputeCommandEncoder() else { return nil }
        i.setComputePipelineState(states.kernels["inkOut"]!)
        i.setTextures([ca, ink], range: 0..<2)
        i.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        i.endEncoding()
        guard let more = first.makeBlitCommandEncoder() else { return nil }
        more.generateMipmaps(for: ink)
        more.endEncoding()
        first.commit()
        first.waitUntilCompleted()

        let level = 3, mw = max(1, width >> level), mh = max(1, height >> level)
        var small = [UInt8](repeating: 0, count: mw * mh * 4)
        ca.getBytes(&small, bytesPerRow: mw * 4, from: MTLRegionMake2D(0, 0, mw, mh), mipmapLevel: level)
        let block = size.x * size.y / Float(mw * mh)
        let area = max(1, stride(from: 3, to: small.count, by: 4).reduce(Float(0)) { $0 + Float(small[$1]) / 255 } * block)
        let loose = min(6, max(2.1, (area / Float(Self.most)).squareRoot()))
        let icons = still.docked.map { flip($0.frame) } + still.icons.map(flip), solids = still.solids.map(flip)
        // Picks a share of each kind. Dock tiles that couldn't be lifted off melt with the Dock.
        func overlap(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Bool { a.x < b.x + b.z && b.x < a.x + a.z && a.y < b.y + b.w && b.y < a.y + a.w }
        let free = icons.indices.filter { i in
            max(icons[i].z, icons[i].w) < 130 && !(i >= still.docked.count && solids.contains { overlap($0, icons[i]) })
        }
        let whole = [free.filter { $0 < still.docked.count }, free.filter { $0 >= still.docked.count }].flatMap { $0.shuffled().prefix(min(12, ($0.count * 2 + 4) / 5)) }
        guard let (when, last, starts) = Self.order(small, mw, mh, size: size, solids: solids, icons: icons, whole: Set(whole), device) else { return nil }
        let landing = u.landing, found = whole.map { i -> Piece in
            let middle = SIMD2(icons[i].x + icons[i].z / 2, icons[i].y + icons[i].w / 2), half = SIMD2(icons[i].z, icons[i].w) / 2
            let docked = i < still.docked.count
            return Piece(middle: middle, half: half, start: landing + starts[i], docked: docked ? 1 : 0)
        }
        u.pieces = Float(found.count)
        // The Dock's icons on their own, in place.
        guard let tray = Cutout.mipped(device, width, height), let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cutout.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), let pixels = c.data else { return nil }
        for i in whole where i < still.docked.count {
            let r = CGRect(x: CGFloat(icons[i].x), y: CGFloat(icons[i].y), width: CGFloat(icons[i].z), height: CGFloat(icons[i].w))
            c.draw(still.docked[i].image, in: r.scaled(still.scale))
        }
        tray.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        self.tray = tray
        guard let piece = device.makeBuffer(bytes: found + [Piece(middle: .zero, half: .zero, start: 1e9, docked: 0)], length: (found.count + 1) * MemoryLayout<Piece>.stride),
              let drift = device.makeBuffer(bytes: found.flatMap {
                  [SIMD4($0.middle.x, $0.middle.y, 0, 0), SIMD4(0, .random(in: -1.6...1.6), 0, 0), SIMD4(.random(in: 0...400), 0, 0, 0)]
              } + [.zero, .zero, .zero],
                                            length: (found.count + 1) * 48) else { return nil }
        (self.piece, self.drift) = (piece, drift)
        self.when = when
        u.last = last
        var homes: [SIMD2<Float>] = []
        homes.reserveCapacity(Self.most)
        var seed = SystemRandomNumberGenerator()
        for row in 0..<Int(size.y / loose) {
            for column in 0..<Int(size.x / loose) {
                let p = SIMD2((Float(column) + .random(in: 0.2...0.8, using: &seed)) * loose, (Float(row) + .random(in: 0.2...0.8, using: &seed)) * loose)
                let mx = min(mw - 1, Int(p.x / size.x * Float(mw))), my = min(mh - 1, Int((1 - p.y / size.y) * Float(mh)))
                if small[(my * mw + mx) * 4 + 3] > 70 { homes.append(p) }
            }
        }
        guard !homes.isEmpty else { throw StyleFailure.nothingToMelt }
        count = homes.count
        u.loose = loose
        let share = min(1.6, Self.fill * size.x * size.y / area)   // limits how much a screen full of windows adds
        u.dense = loose * share.squareRoot()

        let cells = Int(u.grid.x * u.grid.y)
        func buffer(_ length: Int) -> MTLBuffer? { device.makeBuffer(length: length, options: .storageModePrivate) }
        // w: the piece a drop belongs to, from 1.
        let resting = homes.map { p in SIMD4(p.x, p.y, 0, Float((found.firstIndex { abs(p.x - $0.middle.x) < $0.half.x && abs(p.y - $0.middle.y) < $0.half.y } ?? -1) + 1)) }
        guard let place = device.makeBuffer(bytes: resting, length: count * 16), let home = device.makeBuffer(bytes: resting, length: count * 16),
              let motion = device.makeBuffer(length: count * 16), let density = device.makeBuffer(length: count * 4),
              let sums = buffer(cells * 16), let grid = buffer(cells * 16) else { return nil }
        (self.place, self.home, self.motion, self.density, self.sums, self.grid) = (place, home, motion, density, sums, grid)
        blur = MPSImageGaussianBlur(device: device, sigma: 13 / 2)   // on a half-size picture
        blur.edgeMode = .clamp
        wideBlur = MPSImageGaussianBlur(device: device, sigma: 26)
        wideBlur.edgeMode = .clamp
        skin = MPSImageGaussianBlur(device: device, sigma: 2.4 * Float(still.scale))   // on a quarter-size picture
        skin.edgeMode = .clamp
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.x * 1.5), height: Int(size.y * 1.5), mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        dye = (0..<2).compactMap { _ in device.makeTexture(descriptor: d) }
        guard dye.count == 2, let clean = queue.makeCommandBuffer(), let e = clean.makeComputeCommandEncoder() else { return nil }
        e.setComputePipelineState(states.kernels["plan"]!)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setBuffer(home, offset: 0, index: 3)
        e.setBuffer(piece, offset: 0, index: 7)
        e.setTexture(when, index: 0)
        e.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        e.endEncoding()
        if let mips = clean.makeBlitCommandEncoder() { mips.generateMipmaps(for: tray); mips.endEncoding() }
        for texture in dye {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            clean.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
        clean.commit()
    }

    /// When each place melts (red, in seconds) and how unevenly it drips (green). `mask` is what isn't wallpaper. Low,
    /// small things go first, menus last, and windows melt from the bottom up.
    private static func order(_ mask: [UInt8], _ w: Int, _ h: Int, size: SIMD2<Float>,
                              solids: [SIMD4<Float>], icons: [SIMD4<Float>], whole: Set<Int>, _ device: MTLDevice) -> (MTLTexture, Float, starts: [Float])? {
        let cell = size.x / Float(w)
        var times = [SIMD2<Float>](repeating: SIMD2(-1, 0), count: w * h), last: Float = 0
        typealias Time = (start: Float, climb: Float, drip: Float)
        var windows: [(box: SIMD4<Float>, time: Time)] = []
        func things(_ box: SIMD4<Float>) -> Time {
            let low = (box.y + box.w / 2) / size.y
            if box.w > 130 { return (.random(in: 0.1...0.25), min(0.4, box.w / 1400), 0.25) }
            // Things above or beside a window wait for it, or it would tear them.
            let wait = windows.filter { box.y > $0.box.y && box.x < $0.box.x + $0.box.z + 8 && box.x + box.z > $0.box.x - 8 }
                .map { $0.time.start + $0.time.climb + 0.08 }.max() ?? 0
            if box.z > 260 { return (max(wait, 0.55 * low), 0.08, 0.2) }   // a bar sags in waves
            return (max(wait + .random(in: 0...0.25), 0.6 * (0.4 * low + 0.6 * .random(in: 0...1))), 0.06 * min(1, box.w / 60), 0.03)
        }
        windows = solids.filter { $0.w > 130 }.map { ($0, things($0)) }
        func melt(_ at: Int, _ box: SIMD4<Float>, _ t: (start: Float, climb: Float, drip: Float)) {
            let up = max(0, min(1, (size.y - (Float(at / w) + 0.5) * cell - box.y) / max(box.w, 1)))
            times[at] = SIMD2(t.start + t.climb * up, t.drip)
            last = max(last, times[at].x + t.drip)
        }
        var starts: [Float] = []
        for (i, box) in (icons + solids).enumerated() {   // the front one wins
            var t = windows.first { $0.box == box }?.time ?? things(box)
            if whole.contains(i) { t = (t.start, 0, 0) }   // falls in one piece
            starts.append(t.start)
            let grown = box + SIMD4(-3, -3, 6, 6)
            // Clamped, as things may hang over the edge of the screen.
            for y in (Int((size.y - grown.y - grown.w) / cell)..<Int((size.y - grown.y) / cell) + 1).clamped(to: 0..<h) {
                for x in (Int(grown.x / cell)..<Int((grown.x + grown.z) / cell) + 1).clamped(to: 0..<w) where times[y * w + x].x < 0 { melt(y * w + x, box, t) }
            }
        }
        // The rest, such as menu bar words: nearby pixels form one thing.
        var open = (0..<w * h).map { mask[$0 * 4 + 3] > 40 && times[$0].x < 0 }
        for start in open.indices where open[start] {
            var todo = [start], all: [Int] = [], x0 = w, x1 = 0, y0 = h, y1 = 0
            open[start] = false
            while let at = todo.popLast() {
                let x = at % w, y = at / w
                all.append(at)
                (x0, x1, y0, y1) = (min(x0, x), max(x1, x), min(y0, y), max(y1, y))
                for j in max(0, y - 1)...min(h - 1, y + 1) { for i in max(0, x - 1)...min(w - 1, x + 1) where open[j * w + i] { open[j * w + i] = false; todo.append(j * w + i) } }
            }
            let box = SIMD4(Float(x0) * cell, size.y - Float(y1 + 1) * cell, Float(x1 - x0 + 1) * cell, Float(y1 - y0 + 1) * cell)
            var t = things(box)
            if t.drip < 0.1 { t.drip = Self.words }   // e.g. an icon's name
            for at in all { melt(at, box, t) }
        }
        // Everywhere else copies the nearest thing, so edges get the right time on both sides.
        var edge = times.indices.filter { times[$0].x >= 0 }
        while !edge.isEmpty {
            var next: [Int] = []
            for at in edge {
                let x = at % w, y = at / w
                for (i, j) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where i >= 0 && j >= 0 && i < w && j < h && times[j * w + i].x < 0 {
                    times[j * w + i] = times[at]
                    next.append(j * w + i)
                }
            }
            edge = next
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
        guard let picture = device.makeTexture(descriptor: d) else { return nil }
        picture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: times.map { SIMD2(Float16($0.x), Float16($0.y)) }, bytesPerRow: w * 4)
        return (picture, last, starts)
    }

    // MARK: Running

    func begin() { started = true }

    /// Drains the liquid, then fades back to the desktop. Returns how long that takes.
    func restore() -> TimeInterval {
        guard u.restoring < 0 else { return 0 }
        u.restoring = 0   // unmelted things keep melting
        if u.time < u.landing { (u.restoring, u.stopped) = (Self.drainTime, u.time) }   // nothing to drain yet
        pointer = nil
        return Self.restoreTime - Double(u.restoring)
    }

    /// A slap: throws the liquid up.
    func jolt(_ strength: Double) { kick = Float(strength) * 380 }

    /// Water is loud where its surface breaks and swallows air, not where it only moves, so this measures how fast the
    /// liquid is torn or squeezed along its surface. The graphics chip may be writing meanwhile, which is fine for a sum.
    func sounds() -> [Sound.Cue] {
        let place = place.contents().assumingMemoryBound(to: SIMD4<Float>.self), motion = motion.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let home = home.contents().assumingMemoryBound(to: SIMD4<Float>.self), density = density.contents().assumingMemoryBound(to: Float.self)
        var torn: Float = 0, struck: Float = 0, moved: Float = 0, side: Float = 0, all: Float = 0
        let every = max(1, count / 5000)
        for i in stride(from: 0, to: count, by: every) where u.time >= home[i].z && home[i].z <= u.stopped && place[i].y >= 0 {
            let p = place[i], rate = density[i] < 0.7 ? simd_length_squared(motion[i]) : 0
            // Running into a wall or the floor, faster than it does by just lying there.
            let into = max(p.x < 40 ? -p.z : 0, u.size.x - p.x < 40 ? p.z : 0, p.y < 40 ? -p.w : 0, u.size.y - p.y < 40 ? p.w : 0) - 120
            let hit = into > 0 ? into * into / 900 : 0
            torn += rate
            struck += hit
            if density[i] >= 0.7 { moved += p.z * p.z + p.w * p.w }
            side += (rate + hit) * p.x
            all += rate + hit
        }
        let samples = Float((count - 1) / every + 1), much = min(1, Float(count) * u.dense * u.dense / (Self.fill * u.size.x * u.size.y))
        func level(_ sum: Float, from least: Float, to most: Float) -> Float {
            let x = min(1, max(0, ((sum / samples * much).squareRoot() - least) / (most - least)))
            return x * (2 - x)
        }
        // Soft while it glides, clear where the surface breaks, and loudest when a wave meets a wall.
        let draining = u.restoring >= 0
        var to = min(1, 0.12 * level(moved, from: 120, to: 600) + 0.55 * level(torn, from: 0.3, to: 4.5) + 0.6 * level(struck, from: 0.3, to: 3))
        if draining { to *= 0.35 }   // the drain itself is heard instead
        let passed = u.time - heard.time
        heard.time = u.time
        heard.level += (to - heard.level) * (1 - exp(-passed / (to > heard.level ? 0.02 : 0.25)))
        if to == 0, heard.level < 0.01 { heard.level = 0 }
        if all > 0 { heard.pan += (side / all / u.size.x * 2 - 1 - heard.pan) * (1 - exp(-passed / 0.1)) }
        let water = Sound.Cue(kind: .water, pan: Double(heard.pan), volume: Double(heard.level))
        return draining ? [water, Sound.Cue(kind: .drain, volume: Double(u.restoring < Self.drainTime ? u.restoring / Self.drainTime : 0))] : [water]
    }

    func draw(into target: MTLTexture, after seconds: Double, _ commands: MTLCommandBuffer) {
        let restoring = u.restoring >= 0
        if started { u.time += Float(seconds) }
        if restoring { u.restoring += Float(seconds) }
        // It always drains through the bottom, whichever way the Mac is held.
        u.gravity = restoring ? simd_mix(gravity, SIMD2(0, -3000), SIMD2(repeating: min(1, u.restoring / 0.25))) : gravity
        u.pointer = pointer?.at ?? SIMD2(-1000, -1000)
        u.pointerSpeed = pointer?.speed ?? .zero
        u.press = pointer?.pressed == true ? 1 : 0

        let width = MTLSize(width: 256, height: 1, depth: 1), particles = MTLSize(width: count, height: 1, depth: 1)
        let cells = MTLSize(width: Int(u.grid.x * u.grid.y), height: 1, depth: 1)
        if u.time >= u.landing, let e = commands.makeComputeCommandEncoder() {
            e.setBuffers([place, motion, home, density, sums, grid, piece, drift], offsets: [Int](repeating: 0, count: 8), range: 1..<9)
            func run(_ name: String, _ size: MTLSize) {
                e.setComputePipelineState(states.kernels[name]!)
                e.dispatchThreads(size, threadsPerThreadgroup: width)
            }
            func share() { e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0) }
            let now = u.time
            share()
            // If it's further behind than this, it slows down instead.
            owed = min(owed + Float(seconds), 28 * Self.step)
            var left = Int(owed / Self.step)
            owed -= Float(left) * Self.step
            u.passed = Float(left) * Self.step
            let hit = left > 0 ? kick : 0
            while left > 0 {
                u.time = now - Float(left) * Self.step
                u.kick = kick
                kick = 0
                share()
                run("wipe", cells); run("scatter", particles); run("solve", cells); run("gather", particles)
                left -= 1
            }
            u.kick = hit * 0.6   // the icons jump with the liquid, not out of it
            u.time = now
            share()
            if u.pieces > 0 { run("float_", MTLSize(width: Int(u.pieces), height: 1, depth: 1)) }
            run("even", cells)   // `sums` is reused for the ink's currents
            e.setComputePipelineState(states.kernels["flow"]!)
            e.setTextures([dye[0], ink, dye[1], when], range: 0..<4)
            e.dispatchThreads(MTLSize(width: dye[0].width, height: dye[0].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            dye.swapAt(0, 1)
            e.endEncoding()
        }

        if targets.isEmpty { targets = makeTargets(target.width, target.height) }
        guard targets.count == 10 else { return }
        // Pieces release some of their colour, and are drawn whole into their own texture.
        for (texture, state, fresh) in [(dye[0], states.stamp, false), (targets[9], states.whole, true)] {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = fresh ? .clear : .load
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor()
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { continue }
            if u.pieces > 0, u.time >= u.landing {
                e.setRenderPipelineState(state)
                e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                e.setVertexBuffers([piece, drift], offsets: [0, 0], range: 1..<3)
                e.setFragmentTextures([cut, tray], range: 0..<2)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(u.pieces))
            }
            e.endEncoding()
        }
        // Drops: colour, amount and wetness, added up. Fresh ones are drawn at full size, the rest at half size.
        for crisp in [true, false] {
            let pass = MTLRenderPassDescriptor()
            for i in 0..<2 {
                pass.colorAttachments[i].texture = targets[(crisp ? 0 : 7) + i]
                pass.colorAttachments[i].loadAction = .clear
                pass.colorAttachments[i].storeAction = .store
                pass.colorAttachments[i].clearColor = MTLClearColor()
            }
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { continue }
            if u.time >= u.landing - 0.2 {
                var crisp = crisp
                e.setRenderPipelineState(states.drops)
                e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                e.setVertexBuffers([place, motion, home, density], offsets: [0, 0, 0, 0], range: 1..<5)
                e.setVertexBytes(&crisp, length: 1, index: 5)
                e.setVertexBuffer(drift, offset: 0, index: 8)
                e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                e.setFragmentTexture(cut, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
            e.endEncoding()
        }
        if let e = commands.makeComputeCommandEncoder() {
            e.setComputePipelineState(states.kernels["outline"]!)
            e.setTextures([targets[1], targets[2], targets[8]], range: 0..<3)
            e.dispatchThreads(MTLSize(width: targets[2].width, height: targets[2].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            e.setComputePipelineState(states.kernels["shrink"]!)
            e.setTexture(targets[5], index: 1)
            e.dispatchThreads(MTLSize(width: targets[5].width, height: targets[5].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            e.endEncoding()
        }
        blur.encode(commandBuffer: commands, sourceTexture: targets[2], destinationTexture: targets[3])
        wideBlur.encode(commandBuffer: commands, sourceTexture: targets[3], destinationTexture: targets[4])
        skin.encode(commandBuffer: commands, sourceTexture: targets[5], destinationTexture: targets[6])

        let last = MTLRenderPassDescriptor()
        last.colorAttachments[0].texture = target
        last.colorAttachments[0].loadAction = .dontCare
        last.colorAttachments[0].storeAction = .store
        if let e = commands.makeRenderCommandEncoder(descriptor: last) {
            e.setRenderPipelineState(states.screen)
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setVertexTexture(targets[3], index: 0)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.setFragmentTextures([picture, after, wallpaper, cut, targets[0], targets[1], targets[3], targets[4],
                                   dye[0], targets[6], when, targets[7], targets[8], targets[9]], range: 0..<14)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
    }

    func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    private func makeTargets(_ width: Int, _ height: Int) -> [MTLTexture] {
        let small = max(1, Int(u.scale * 2))
        return [(MTLPixelFormat.rgba16Float, 1), (.rg16Float, 1), (.rg16Float, small), (.rg16Float, small), (.rg16Float, small),
                (.rg16Float, 2), (.rg16Float, 2), (.rgba16Float, 2), (.rg16Float, 2), (.rgba8Unorm, 1)].compactMap { format, by in
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width / by, height: height / by, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
    }
}
