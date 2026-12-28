import AppKit
import Metal
import MetalPerformanceShaders
import os
import simd

/// The Pixels style. The desktop gets coarser and coarser until its pixels are cubes, which rise into a small city lit
/// by a slow sun. Tilting the Mac looks at it from the side, and the pointer presses it down. A click blasts out a crater
/// and dragging digs a trench; the cubes fall to the bottom of the screen and break into smaller ones, which pile up there.
/// Positions are in points from the middle of the board, z towards the viewer.
final class Pixels: Painter {
    /// Must match `U` in the shader.
    private struct Uniforms {
        var view = matrix_identity_float4x4
        var size = SIMD2<Float>(), pointer = SIMD2<Float>(repeating: 1e5), burst = SIMD2<Float>()
        var finger = SIMD2<Float>(repeating: 1e5), wind = SIMD2<Float>()
        var grid = SIMD2<UInt32>()
        var cell: Float = 12, eye: Float = 0, time: Float = 0, passed: Float = 0
        var push: Float = 0, press: Float = 0, blast: Float = 0, rise: Float = 0
        var real: Float = 0, block: Float = 0, scale: Float = 2, slap: Float = 0
        var sun = SIMD3<Float>(0, 0, 1), back: Float = 0
        var zoom: Float = 1, sway: Float = 1, home: Float = 0, step: UInt32 = 0
        var walls = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
        var fall = SIMD3<Float>(), shades: UInt32 = 0, stir: UInt32 = 0
    }
    /// Sizes of `Cube` and `Loose` in the shader, and how many loose cubes there can be.
    private static let cubeSize = 32, looseSize = 96, most = 49152

    struct Pipelines {
        let cubes, loose, flat: MTLRenderPipelineState, near: MTLDepthStencilState, plan, spring, move, part, settle: MTLComputePipelineState, device: MTLDevice
        static let shared: Pipelines? = MTLCreateSystemDefaultDevice().flatMap { try? Pipelines($0) }

        init(_ device: MTLDevice) throws {
            self.device = device
            let library = try device.makeLibrary(source: pixelsShader, options: nil)
            func make(_ vertex: String, _ fragment: String, solid: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = .bgra8Unorm
                if solid { d.depthAttachmentPixelFormat = .depth32Float; d.rasterSampleCount = 4 }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            cubes = try make("cubeVertex", "cubeFragment", solid: true)
            loose = try make("looseVertex", "cubeFragment", solid: true)
            flat = try make("fullVertex", "flatFragment", solid: false)
            func compute(_ name: String) throws -> MTLComputePipelineState { try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
            (plan, spring, move, part, settle) = try (compute("plan"), compute("spring"), compute("move"), compute("part"), compute("settle"))
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = .less
            d.isDepthWriteEnabled = true
            near = device.makeDepthStencilState(descriptor: d)!
        }
    }

    let device: MTLDevice, colorSpace: CGColorSpace
    private let queue: MTLCommandQueue, states: Pipelines, cutout: Cutout, picture: MTLTexture
    private let cubes, shade, knock, loose, ahead, first, next, apart, born: MTLBuffer, count: Int
    private var heights: [MTLBuffer], smooth4: MTLTexture?, depth4: MTLTexture?
    private var u = Uniforms(), started = false, lean = SIMD2<Float>(), wasPressed = false, slap: Float = 0, struck = false, dug = SIMD2<Float>()
    /// How much the city and the view sway by themselves: less the more rubble there is, so heaps can come to rest.
    private var life: Float = 1
    /// Where gravity pointed when the heaps last settled: they hold until it turns away.
    private var settled = SIMD2<Float>(0, -2100)
    /// How long the graphics chip took over the last frames, and how many steps a second the loose cubes take.
    private let took = OSAllocatedUnfairLock(initialState: 0.0)
    private var rate: Float = 480
    private var blasted = false, alive = 0   // whether there are loose cubes, and how many at most
    private var restoring: (view: SIMD2<Float>, passed: Float)?
    private let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    /// When the pixels start to grow, when they turn into cubes, and how long the way back takes.
    private static let grows: Float = 0.25, stands: Float = 1.05, takes: Float = 1.5
    /// How far the city leans towards the viewer's side at rest.
    private static let pitch: Float = 0.42

    var gravity = SIMD2<Float>(0, -2100)
    var pointer: (at: SIMD2<Float>, speed: SIMD2<Float>, pressed: Bool)?
    var time: Double { Double(u.time) }
    var landing: Double { Double(Self.grows) }
    var arrival: (Sound.Kind, Double) { (.plop, 0) }
    func bumped() -> Bool { defer { struck = false }; return struck }

    init?(_ still: Still) {
        guard let states = Pipelines.shared, let queue = states.device.makeCommandQueue(), let cutout = Cutout(still, queue),
              let picture = Cutout.mipped(states.device, cutout.picture.width, cutout.picture.height) else { return nil }
        (self.states, self.queue, self.cutout, self.picture, device, colorSpace) = (states, queue, cutout, picture, states.device, cutout.colorSpace)
        u.size = SIMD2(Float(still.size.width), Float(still.size.height))
        u.scale = Float(still.scale)
        u.eye = u.size.x * 1.7
        // Square cells that fill the width; the board goes on beyond the screen, for when it's tilted.
        let across = (u.size.x / 12.3 * (878 / u.size.y).squareRoot() / 2).rounded() * 2, beyond: Float = (across * 0.17 / 2).rounded() * 2
        u.cell = u.size.x / across
        let down = (u.size.y / u.cell / 2).rounded(.up) * 2
        u.grid = SIMD2(UInt32(across + 2 * beyond), UInt32(down + 2 * beyond))
        count = Int(u.grid.x * u.grid.y)
        let most = Self.most
        func room(_ length: Int) -> MTLBuffer? { states.device.makeBuffer(length: length, options: .storageModePrivate) }
        guard let cubes = room(count * Self.cubeSize), let shade = room(count * 4), let knock = room(count * 4), let loose = room(most * Self.looseSize), let ahead = room(most * 16),
              let first = room(256 * 256 * 32 * 4), let next = room(most * 4), let apart = room(most * 32),
              let born = device.makeBuffer(length: 4, options: .storageModeShared) else { return nil }
        (self.cubes, self.shade, self.knock, self.loose, self.ahead, self.first, self.next, self.apart, self.born) = (cubes, shade, knock, loose, ahead, first, next, apart, born)
        let long = count * 8
        heights = (0..<2).compactMap { _ in room(long) }
        guard heights.count == 2, let commands = queue.makeCommandBuffer() else { return nil }
        MPSImageConversion(device: device, srcAlpha: .alphaIsOne, destAlpha: .alphaIsOne, backgroundColor: nil, conversionInfo: nil)
            .encode(commandBuffer: commands, sourceTexture: cutout.picture, destinationTexture: picture)
        guard let mips = commands.makeBlitCommandEncoder() else { return nil }
        mips.generateMipmaps(for: picture)
        mips.endEncoding()
        guard let clear = commands.makeBlitCommandEncoder() else { return nil }
        for buffer in [loose, first, shade, knock, born] { clear.fill(buffer: buffer, range: 0..<buffer.length, value: 0) }
        clear.endEncoding()
        guard let e = commands.makeComputeCommandEncoder() else { return nil }
        e.setComputePipelineState(states.plan)
        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setBuffers([cubes] + heights, offsets: [0, 0, 0], range: 1..<4)
        e.setTextures([picture, cutout.cut], range: 0..<2)
        e.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        e.endEncoding()
        commands.commit()
    }

    func begin() { started = true }

    func restore() -> TimeInterval {
        guard restoring == nil else { return 0 }
        guard u.time > Self.grows else { return 0.05 }
        restoring = (lean, u.time < Self.stands ? 0.9 : 0)   // nothing has risen yet
        pointer = nil
        return Double(Self.takes - restoring!.passed)
    }

    /// A slap: the whole city jumps, and loses a few cubes.
    func jolt(_ strength: Double) { slap = Float(strength) }

    func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    private func turn(_ lean: SIMD2<Float>) -> float4x4 {
        float4x4(simd_quatf(angle: -lean.y, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: lean.x, axis: SIMD3(0, 1, 0)))
    }

    /// The place on the board under a point on the screen, a little above the ground.
    private func board(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let back = u.view.transpose, q = (p - u.size / 2) / u.zoom, a = back * SIMD4(0, 0, u.eye, 0), b = back * SIMD4(q.x, q.y, 0, 0), way = b - a
        let at = a + way * ((30 - a.z) / way.z)
        return SIMD2(at.x, at.y)
    }

    /// Gravity and the edges of the screen, as the board sees them.
    private func enclose() {
        let back = u.view.transpose, deep = -max(300, max(0, 2100 * 2100 - simd_length_squared(gravity)).squareRoot())
        let g = back * SIMD4(gravity.x, gravity.y, deep, 0)
        u.fall = SIMD3(g.x, g.y, g.z)
        func wall(_ x: Float, _ y: Float, _ z: Float, _ off: Float) -> SIMD4<Float> {
            let n = SIMD3(x, y, z), l = simd_length(n), m = back * SIMD4(n / l, 0)
            return SIMD4(m.x, m.y, m.z, off / l)
        }
        let across = 2 * u.eye * u.zoom / u.size.x, up = 2 * u.eye * u.zoom / u.size.y
        // Bottom, left, right, then well above the top, and in front.
        u.walls = (wall(0, up, -1, u.eye), wall(across, 0, -1, u.eye), wall(-across, 0, -1, u.eye), wall(0, -up, -1, u.eye * 1.6), wall(0, 0, -1, 420))
    }

    func draw(into target: MTLTexture, after seconds: Double, _ commands: MTLCommandBuffer) {
        let passed = Float(seconds)
        func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        if started { u.time += passed }
        // Which way it's seen from: with gravity, and swaying slightly.
        let g = gravity / 2100, t = u.time
        life += (exp(-Float(born.contents().load(as: UInt32.self)) / 1500) - life) * (1 - exp(-passed * 1.5))
        let sway: Float = calm ? 0 : life
        u.stir = simd_distance(gravity, settled) > 150 ? 1 : 0   // about four degrees
        if u.stir != 0 { settled = gravity }
        let aim = SIMD2(max(-0.5, min(0.5, g.x * 0.55)) + sway * 0.06 * sin(t * 0.42), Self.pitch * max(-1, min(1, -g.y * 0.35 + 0.65)) + sway * 0.04 * sin(t * 0.31))
        lean += (aim * smooth(Self.stands, Self.stands + 2.2, t) - lean) * (1 - exp(-passed * 5))
        u.sway = sway
        var standing = t >= Self.stands
        u.block = t
        if var way = restoring {
            way.passed += passed
            restoring = way
            let w = way.passed
            lean = way.view * (1 - smooth(0.1, 0.8, w))
            u.rise = max(0, min(u.rise, 2.8 * (1 - smooth(0, 0.55, w))))
            u.real = 1 - smooth(0.45, 0.85, w)
            standing = w < 0.9
            u.block = min(t, Self.stands - (w - 0.9) * 1.75)
            u.back = smooth(1.36, 1.45, w)
            u.home = max(1e-4, min(1, w / 0.82))
        } else {
            u.rise = 2.8 * smooth(Self.stands + 0.1, Self.stands + 3.4, t)
            u.real = smooth(Self.stands, Self.stands + 0.9, t)
        }
        u.view = turn(lean)
        u.zoom = 1 + 0.10 * min(1, simd_length(lean) / 0.42)
        let day = t * 0.16 + 2.2
        u.sun = simd_normalize(SIMD3(cos(day) * 0.95, 0.35 + 0.45 * sin(day), 0.78))

        if standing {
            if let pointer {
                (u.pointer, u.finger, u.wind) = (board(pointer.at), pointer.at - u.size / 2, pointer.speed)
                u.push = min(simd_length(pointer.speed), 3000) * 2.6
                u.press += ((pointer.pressed ? 1 : 0) - u.press) * min(1, passed * 18)
                if pointer.pressed, !wasPressed { (u.blast, u.burst, dug, struck) = (1, u.pointer, u.pointer, true) }
                else if pointer.pressed, simd_distance(u.pointer, dug) > 34 { (u.blast, u.burst, dug) = (0.55, u.pointer, u.pointer) }
                wasPressed = pointer.pressed
            } else { (u.pointer, u.finger, u.press, u.push) = (SIMD2(repeating: 1e5), SIMD2(repeating: 1e5), 0, 0); wasPressed = false }
            (u.slap, slap) = (slap, 0)
            enclose()
            // A few more than there were a moment ago; new ones come from blasts and from cubes that break.
            // Fewer steps on a Mac that can't keep up, rather than dropped frames.
            let busy = Float(took.withLock { $0 })
            if busy > passed * 0.6 { rate = 240 } else if busy < passed * 0.35 { rate = 480 }
            let steps = max(2, Int((passed * rate).rounded()))
            commands.addCompletedHandler { [took] done in took.withLock { $0 += (done.gpuEndTime - done.gpuStartTime - $0) * 0.1 } }
            alive = blasted ? min(Self.most, Int(born.contents().load(as: UInt32.self)) + 8192) : 0
            let kick = (u.blast, u.slap)
            if kick.0 > 0 || kick.1 > 0 { blasted = true }
            if let e = commands.makeComputeCommandEncoder() {
                e.setComputePipelineState(states.spring)
                e.setBuffer(cubes, offset: 0, index: 1)
                e.setBuffers([loose, born, shade, knock], offsets: [0, 0, 0, 0], range: 4..<8)
                for _ in 0..<2 {
                    u.passed = passed / 2
                    e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                    e.setBuffers(heights, offsets: [0, 0], range: 2..<4)
                    e.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                    heights.swapAt(0, 1)
                    (u.blast, u.slap) = (0, 0)
                }
                if alive > 0, restoring == nil {
                    u.passed = passed / Float(steps)
                    (u.blast, u.slap) = kick
                    e.setBuffers([loose, ahead, first, next, apart, heights[0], born, shade, knock], offsets: [Int](repeating: 0, count: 9), range: 1..<10)
                    e.setTexture(picture, index: 0)
                    for n in 1...steps {
                        u.shades = n == steps ? 1 : 0
                        u.step = (u.step + 1) % 65536
                        e.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                        for state in [states.move, states.part, states.settle] {
                            e.setComputePipelineState(state)
                            e.dispatchThreads(MTLSize(width: alive, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
                        }
                        (u.blast, u.slap) = (0, 0)
                    }
                }
                e.endEncoding()
            }
        }
        let long = MemoryLayout<Uniforms>.stride, pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard standing else {
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(states.flat)
            e.setFragmentBytes(&u, length: long, index: 0)
            e.setFragmentTextures([picture, cutout.after], range: 0..<2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            return e.endEncoding()
        }
        if smooth4 == nil {
            func full(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: target.width, height: target.height, mipmapped: false)
                (d.textureType, d.sampleCount, d.usage, d.storageMode) = (.type2DMultisample, 4, .renderTarget, .memoryless)
                return device.makeTexture(descriptor: d)
            }
            (smooth4, depth4) = (full(.bgra8Unorm), full(.depth32Float))
        }
        pass.colorAttachments[0].texture = smooth4
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth4
        pass.depthAttachment.loadAction = .clear
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(states.cubes)
        e.setDepthStencilState(states.near)
        e.setVertexBytes(&u, length: long, index: 0)
        e.setFragmentBytes(&u, length: long, index: 0)
        e.setVertexBuffers([cubes, heights[0]], offsets: [0, 0], range: 1..<3)
        e.setFragmentBuffers([heights[0], shade], offsets: [0, 0], range: 2..<4)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 30, instanceCount: count)
        if alive > 0 {
            e.setRenderPipelineState(states.loose)
            e.setVertexBuffer(loose, offset: 0, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 18, instanceCount: alive)
        }
        e.endEncoding()
    }
}
