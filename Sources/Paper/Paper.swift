import AppKit
import Metal
import simd

/// The Paper style. Everything but the wallpaper is crumpled into a ball, to be rolled, popped or thrown into a giant
/// Trash. Positions are in points from the middle of the screen, y up, z towards the viewer.
final class Paper: Painter {
    /// Must match `U` in the shader.
    private struct Uniforms {
        var turn = matrix_identity_float4x4
        var size = SIMD2<Float>(), frame: UInt32 = 0, part: Float = 0
        var at = SIMD4<Float>(), from = SIMD4<Float>()   // the ball's middle, now and in the film; w: how round it is, and its radius
        var can = SIMD4<Float>()                         // the Trash picture's middle, angle and depth
        var scale: Float = 2, same: Float = 1, back: Float = 0, eye: Float = 0
        var creased: Float = 0, paper: Float = 0, tight: Float = 1, there: Float = 0   // paper: opacity between the printed things
        var trash: Float = 0, printed: Float = 0, filled: Float = 0, core = SIMD3<Float>()
    }

    struct Pipelines {
        let desk, sheet, can, end: MTLRenderPipelineState, shadow: MTLRenderPipelineState, near, any: MTLDepthStencilState, crease, collage: MTLComputePipelineState, device: MTLDevice
        static let shared: Pipelines? = MTLCreateSystemDefaultDevice().flatMap { try? Pipelines($0) }

        init(_ device: MTLDevice) throws {
            self.device = device
            let library = try device.makeLibrary(source: paperShader, options: nil)
            func make(_ vertex: String, _ fragment: String?) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = fragment.flatMap { library.makeFunction(name: $0) }
                d.depthAttachmentPixelFormat = .depth32Float
                if fragment != nil {
                    let c = d.colorAttachments[0]!
                    c.pixelFormat = .bgra8Unorm
                    d.rasterSampleCount = 4
                    c.isBlendingEnabled = true   // premultiplied
                    c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            desk = try make("fullVertex", "deskFragment")
            sheet = try make("sheetVertex", "sheetFragment")
            can = try make("canVertex", "canFragment")
            end = try make("fullVertex", "endFragment")
            shadow = try make("shadowVertex", nil)
            crease = try device.makeComputePipelineState(function: library.makeFunction(name: "crease")!)
            collage = try device.makeComputePipelineState(function: library.makeFunction(name: "collage")!)
            func depth(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
                let d = MTLDepthStencilDescriptor()
                d.depthCompareFunction = compare
                d.isDepthWriteEnabled = write
                return device.makeDepthStencilState(descriptor: d)!
            }
            near = depth(.lessEqual, true)
            any = depth(.always, false)
        }
    }

    let device: MTLDevice, colorSpace: CGColorSpace
    private let queue: MTLCommandQueue, states: Pipelines, cutout: Cutout, trash: MTLTexture
    private let film: Crumple, corners: MTLBuffer, cornerCount: Int, shade, creases, collage: MTLTexture
    private var u = Uniforms(), smooth4: MTLTexture?, depth4: MTLTexture?
    private var clock: Float = 0, shown: Float = 0, started = false
    /// When the ball was last heard: its taps keep apart.
    private var heard: Float = 0
    private var offered = false
    private var ball: Ball?, middle = SIMD3<Float>(), can: Can?, balled: Float = 0, scored = false
    /// Where the ball was when the Trash was emptied, and how long ago.
    private var emptied: (at: SIMD3<Float>, turn: simd_quatf, passed: Float)?, emptying = false
    private var restoring: (shown: Float, at: SIMD3<Float>, turn: simd_quatf, creased: Float, takes: Float, passed: Float)?

    private static let begins: Float = 0.25
    /// Final size of the ball against the film, so it fits the can.
    private static let tight: Float = 0.55
    /// The ball and the can are simulated at their size on a 1352 by 878 screen, then scaled to the screen.
    private static let modelRadius: Float = 169.27
    private var unit: Float { film.radius / Self.modelRadius }
    /// Size of the Trash picture in those units, and where the can's base is in it, from the top.
    private static let trashSize: Float = 455, trashBase: Float = 0.903

    var gravity = SIMD2<Float>(0, -2100)
    var pointer: (at: SIMD2<Float>, speed: SIMD2<Float>, pressed: Bool)?
    var time: Double { Double(clock) }
    var landing: Double { Double(Self.begins) }
    var arrival: (Sound.Kind, Double) { (.crumple, 0) }
    func bumped() -> Bool {
        defer { ball?.hit = false }
        return ball?.hit ?? false
    }

    func sounds() -> [Sound.Cue] {
        defer { (scored, emptying) = (false, false); ball?.struck = (0, false) }
        var cues = (scored ? [Sound.Cue(kind: .bin)] : []) + (emptying ? [Sound.Cue(kind: .empty)] : [])
        if scored { heard = clock + 0.5 }   // the bin's sound has its own knocks
        // The ball is heard softly whenever it runs into something, louder the harder.
        if let ball, ball.struck.speed > 200, clock - heard > 0.12 {
            heard = clock
            cues.append(Sound.Cue(kind: ball.struck.can ? .knock : .tap, pan: Double(ball.at.x * unit / (u.size.x / 2)), volume: Double(min(1, pow(ball.struck.speed / 1800, 0.8)))))
        }
        return cues
    }

    static func prepare(_ size: CGSize, waiting: Bool = false) {
        guard let device = Pipelines.shared?.device else { return }
        (waiting ? Crumple.wait : Crumple.prepare)(device, SIMD2(Float(size.width), Float(size.height)))
    }

    init?(_ still: Still) {
        let size = SIMD2(Float(still.size.width), Float(still.size.height))
        guard let states = Pipelines.shared, let queue = states.device.makeCommandQueue(), let cutout = Cutout(still, queue, plainDock: true),
              let film = Crumple.take(states.device, size), let trash = Self.trash(queue) else { return nil }
        (self.states, self.queue, self.cutout, self.film, self.trash, device, colorSpace) = (states, queue, cutout, film, trash, states.device, cutout.colorSpace)

        // Two triangles per cell, with varied diagonals.
        var list: [UInt32] = []
        let wide = UInt32(Crumple.across)
        for y in 0..<UInt32(Crumple.down - 1) {
            for x in 0..<wide - 1 {
                let a = y * wide + x, b = a + 1, c = a + wide, d = c + 1
                list += (x * 7 + y * 13) % 5 < 2 ? [a, b, d, a, d, c] : [a, b, c, b, d, c]
            }
        }
        cornerCount = list.count
        let s = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
        s.usage = [.renderTarget, .shaderRead]
        s.storageMode = .private
        let c4 = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.x * Self.fine), height: Int(size.y * Self.fine), mipmapped: true)
        c4.usage = [.shaderRead, .shaderWrite]
        guard let corners = device.makeBuffer(bytes: list, length: list.count * 4), let shade = device.makeTexture(descriptor: s),
              let creases = device.makeTexture(descriptor: c4),
              let commands = queue.makeCommandBuffer(), let e = commands.makeComputeCommandEncoder() else { return nil }
        e.setComputePipelineState(states.crease)
        var folds = Self.folds(size), count = UInt32(folds.count), fine = Self.fine
        e.setTexture(creases, index: 0)
        e.setBytes(&folds, length: folds.count * MemoryLayout<Fold>.stride, index: 0)
        e.setBytes(&count, length: 4, index: 1)
        e.setBytes(&fine, length: 4, index: 2)
        e.dispatchThreads(MTLSize(width: creases.width, height: creases.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: creases)
        blit.endEncoding()
        guard let collage = Collage.texture(still, radius: film.radius * Self.tight, cutout.cut, states.collage, commands) else { return nil }
        commands.commit()
        (self.corners, self.shade, self.creases, self.collage) = (corners, shade, creases, collage)

        u.size = size
        u.scale = Float(still.scale)
        u.eye = size.x * 1.6
        u.at.w = 0
        u.from.w = film.radius
    }

    /// Must match `Fold` in the shader.
    private struct Fold { var line: SIMD3<Float>, warp, high, wide: Float }
    /// Texels of the creases for each point.
    private static let fine: Float = 1.5

    /// Folds the sheet over and over, each time through the middle of what's left, like a fist does.
    private static func folds(_ size: SIMD2<Float>) -> [Fold] {
        var points = (0..<600).map { _ in SIMD2(Float.random(in: 0...size.x), .random(in: 0...size.y)) }
        return (0..<11).map { k in
            let middle = points.reduce(.zero, +) / Float(points.count), spread = (points.reduce(0) { $0 + simd_length_squared($1 - middle) } / Float(points.count)).squareRoot()
            let a = Float.random(in: 0...(2 * .pi)), n = SIMD2(cos(a), sin(a)), offset = simd_dot(middle, n) + spread * .random(in: -0.5...0.5)
            for i in points.indices { points[i] -= 2 * max(0, simd_dot(points[i], n) - offset) * n }
            return Fold(line: SIMD3(n.x, n.y, offset), warp: k == 0 ? 0 : spread * 0.3, high: .random(in: 0.22...0.42) * (k < 7 ? 1 : 0.55), wide: max(14, min(55, spread * 0.5)))
        }
    }

    /// The Trash icon of this version of macOS.
    private static func trash(_ queue: MTLCommandQueue) -> MTLTexture? {
        let side = 1024
        var box = CGRect(x: 0, y: 0, width: side, height: side)
        guard let image = NSImage(named: NSImage.trashEmptyName)?.cgImage(forProposedRect: &box, context: nil, hints: nil),
              let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let texture = Cutout.mipped(queue.device, side, side), let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        c.draw(image, in: box)
        texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: c.data!, bytesPerRow: side * 4)
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
        return texture
    }

    func begin() { started = true }

    func restore() -> TimeInterval {
        guard restoring == nil else { return 0 }
        let takes = emptied == nil ? 0.7 + 1.5 * shown / Float(Crumple.frames) : 1.1
        restoring = (shown, (ball?.at ?? .zero) * unit, ball?.turn ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), u.creased, takes, 0)
        pointer = nil
        return Double(takes)
    }

    func grabs(at p: SIMD2<Float>) -> Bool? { ball?.reaches((p - u.size / 2) / unit) ?? false }

    func trash(at p: SIMD2<Float>) -> Bool? {
        guard let can, emptied == nil, restoring == nil else { return nil }
        let eye = u.eye / unit, q = can.local((p - u.size / 2) / unit * (eye - can.depth) / eye)
        return abs(q.x) < Can.top && q.y > 0 && q.y < Can.height ? can.full : nil
    }

    /// The ball has been in it for five seconds: where to offer emptying it. Once each time it goes in.
    func offerEmptying() -> SIMD2<Float>? {
        guard let can, emptied == nil, restoring == nil, can.held > 5 else { offered = false; return nil }
        guard !offered else { return nil }
        offered = true
        let eye = u.eye / unit
        return can.place(SIMD2(0, Can.height * 0.6)) * eye / (eye - can.depth) * unit + u.size / 2
    }

    /// Only the paper ball goes; the Mac's real Trash is never touched.
    func emptyTrash() {
        guard let old = ball, can?.full == true, restoring == nil else { return }
        (emptied, emptying, ball) = ((old.at, old.turn, 0), true, nil)
        can?.rock(1.1)
    }
    var finished: Bool { (emptied?.passed ?? 0) > 1.3 }

    /// A slap: the ball jumps.
    func jolt(_ strength: Double) { ball?.kick(Float(strength), gravity) }

    func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    func draw(into target: MTLTexture, after seconds: Double, _ commands: MTLCommandBuffer) {
        let passed = Float(seconds), last = Float(Crumple.frames - 1)
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        func tight() -> Float { 1 + (Self.tight - 1) * smooth(105, 165, shown) }
        var at = SIMD3<Float>(), turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        emptied?.passed += passed
        if var way = restoring, emptied != nil {   // no paper left to unfold: the Trash leaves and the desktop fades in
            way.passed = min(way.takes, way.passed + passed)
            restoring = way
            can?.leaving = true
            _ = can?.move(passed, SIMD2(0, -2100), ball: .zero, held: true)
            u.back = smooth(0.35, 1, way.passed / way.takes)
        } else if var way = restoring {
            way.passed = min(way.takes, way.passed + passed)
            restoring = way
            let part = way.passed / way.takes, home = smooth(0, 0.6, part)
            shown = way.shown * (1 - part) * (1 - part) * (1 + 2 * part)   // ease in and out
            at = simd_mix(way.at, middle * tight(), SIMD3(repeating: home)) + SIMD3(0, 0, 140 * sin(.pi * home) * (way.shown / last))
            turn = simd_slerp(way.turn, turn, home)
            // Creases go last.
            u.creased = way.creased * (1 - smooth(0.82, 0.97, part))
            u.back = smooth(0.94, 1, part)
            can?.leaving = true
            _ = can?.move(passed, SIMD2(0, -2100), ball: .zero, held: true)
            if part > 0.5 { u.there = 0 }
        } else if started {
            clock += passed
            if clock > Self.begins {
                // If playback catches up with the simulation, it slows down rather than stutter.
                let left = Float(film.ready - 1) - shown
                shown += min(left, passed * Crumple.rate * (film.ready < Crumple.frames ? min(1, left / 15) : 1))
            }
            u.creased = smooth(6, 70, shown)
            if emptied != nil {
                _ = can?.move(passed, SIMD2(0, -2100), ball: .zero, held: true)
            } else if shown >= last {
                if ball == nil { ball = Ball(film, tight: Self.tight, unit: unit, eye: u.eye / unit); middle = ball!.at * unit / Self.tight }
                balled += passed
                if can == nil, balled > 0.35 {   // on the emptier side
                    can = Can(on: ball!.at.x > 60 ? -1 : 1, size: u.size / unit, eye: u.eye / unit, depth: Self.modelRadius * Self.tight)
                    u.there = 1
                }
                if ball!.move(passed, gravity, pointer.map { (($0.at - u.size / 2) / unit, $0.pressed) }, &can) { (scored, ball!.hit) = (true, true) }
                (at, turn) = (ball!.at * unit, ball!.turn)
            }
        }
        if ball == nil { at = .zero }
        var left: Float = 1   // of the ball
        if let emptied {   // it's crushed to nothing at the bottom of the can
            left = 1 - smooth(0, 0.4, emptied.passed)
            (at, turn) = (emptied.at * unit, emptied.turn)
            if let can { at.y += (can.place(SIMD2(0, 20)).y * unit - at.y) * (1 - left) }
        }
        if let can {
            let middle = can.place(SIMD2(0, (Self.trashBase - 0.5) * Self.trashSize)) * unit
            u.can = SIMD4(middle.x, middle.y, can.angle, can.depth * unit)
            u.trash = Self.trashSize * unit
        }
        // Needs the finished ball, which may still be being worked out.
        if u.core == .zero, film.ready == Crumple.frames { u.core = film.middle }
        let printed = u.core == .zero ? 0 : smooth(14, 54, shown)   // from the first wrinkles, or a blank window would leave a white ball
        u.printed += max(-9 * passed, min(3 * passed, printed - u.printed))
        if u.core != .zero { u.filled = min(1, u.filled + 3 * passed) }
        u.paper = smooth(14, 62, shown) * u.filled   // see-through until there's something to print on it
        u.tight = tight() * left
        u.frame = UInt32(min(shown, last - 1))
        u.part = shown - Float(u.frame)
        u.turn = simd_float4x4(turn)
        u.at = SIMD4(at, smooth(60, 130, shown))
        u.from = SIMD4(middle, film.radius * u.tight)
        u.same = started && clock > 0 && restoring == nil ? 1 - smooth(0, Self.begins, clock) : (restoring == nil ? 1 : 0)

        if smooth4 == nil {
            func full(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: target.width, height: target.height, mipmapped: false)
                (d.textureType, d.sampleCount, d.usage, d.storageMode) = (.type2DMultisample, 4, .renderTarget, .memoryless)
                return device.makeTexture(descriptor: d)
            }
            (smooth4, depth4) = (full(.bgra8Unorm), full(.depth32Float))
        }
        let long = MemoryLayout<Uniforms>.stride
        func paint(_ pass: MTLRenderPassDescriptor, _ draw: (MTLRenderCommandEncoder) -> Void) {
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setVertexBytes(&u, length: long, index: 0)
            e.setFragmentBytes(&u, length: long, index: 0)
            e.setVertexBuffer(film.film, offset: 0, index: 1)
            draw(e)
            e.endEncoding()
        }
        func sheet(_ e: MTLRenderCommandEncoder, _ state: MTLRenderPipelineState) {
            guard left > 0 else { return }
            e.setRenderPipelineState(state)
            e.setFrontFacing(.counterClockwise)
            e.setDepthStencilState(states.near)
            e.drawIndexedPrimitives(type: .triangle, indexCount: cornerCount, indexType: .uint32, indexBuffer: corners, indexBufferOffset: 0)
        }
        let under = MTLRenderPassDescriptor()
        under.depthAttachment.texture = shade
        under.depthAttachment.loadAction = .clear
        under.depthAttachment.storeAction = .store
        paint(under) { sheet($0, states.shadow) }

        let over = MTLRenderPassDescriptor()
        over.colorAttachments[0].texture = smooth4
        over.colorAttachments[0].resolveTexture = target
        over.colorAttachments[0].storeAction = .multisampleResolve
        over.depthAttachment.texture = depth4
        over.depthAttachment.loadAction = .clear
        paint(over) { e in
            e.setFragmentTextures([cutout.cut, shade, cutout.picture, cutout.after, creases, cutout.wallpaper, trash, collage], range: 0..<8)
            func can(_ parts: Range<Int>) {
                guard u.there > 0 else { return }
                e.setDepthStencilState(states.any)
                e.setRenderPipelineState(states.can)
                for var part in parts.map(UInt32.init) {
                    e.setVertexBytes(&part, length: 4, index: 2)
                    e.setFragmentBytes(&part, length: 4, index: 2)
                    e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                }
            }
            e.setDepthStencilState(states.any)
            e.setRenderPipelineState(states.desk)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            can(0..<2)   // shadow and inside; then the ball, then the front of the can
            sheet(e, states.sheet)
            can(2..<3)
            guard u.same > 0 || u.back > 0 else { return }
            e.setDepthStencilState(states.any)
            e.setRenderPipelineState(states.end)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}
