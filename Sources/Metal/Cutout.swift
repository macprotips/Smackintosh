import AppKit
import Metal
import simd

/// The pictures as textures, and everything that isn't wallpaper cut out of them.
struct Cutout {
    /// The wallpaper's alpha is how much of it shows through the windows' shadows.
    let picture, after, wallpaper, cut: MTLTexture
    let colorSpace: CGColorSpace

    private static let kernel: MTLComputePipelineState? = MTLCreateSystemDefaultDevice().flatMap { device in
        (try? device.makeLibrary(source: shader, options: nil)).flatMap { $0.makeFunction(name: "cutOut") }.flatMap { try? device.makeComputePipelineState(function: $0) }
    }
    /// Compiles the shader; false if it can't.
    static var works: Bool { kernel != nil }

    /// A mipmapped texture for reading and writing.
    static func mipped(_ device: MTLDevice, _ width: Int, _ height: Int, _ format: MTLPixelFormat = .rgba8Unorm) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite]
        return device.makeTexture(descriptor: d)
    }

    /// `plainDock`: one colour in place of the wallpaper seen through the Dock's glass.
    init?(_ still: Still, _ queue: MTLCommandQueue, plainDock: Bool = false) {
        let device = queue.device, width = still.picture.width, height = still.picture.height
        let space = still.picture.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // In the display's own colour space, so the copy matches exactly.
        func texture(_ draw: (CGContext) -> Void) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            guard let t = device.makeTexture(descriptor: d),
                  let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            draw(c)
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: c.data!, bytesPerRow: width * 4)
            return t
        }
        func whole(_ image: CGImage) -> MTLTexture? { texture { $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) } }
        let dock = plainDock ? still.glass : nil
        guard let kernel = Self.kernel, let a = whole(still.picture), let b = whole(still.after), let bare = whole(still.wallpaper),
              let plain = texture({ if let dock { Self.drawDock(still, dock, $0) } }),
              let w = Self.mipped(device, width, height, .bgra8Unorm), let ca = Self.mipped(device, width, height),
              let commands = queue.makeCommandBuffer(), let e = commands.makeComputeCommandEncoder() else { return nil }
        (picture, after, wallpaper, cut, colorSpace) = (a, b, w, ca, space)

        var screen = SIMD4(Float(still.size.width), Float(still.size.height), Float(still.scale), dock == nil ? 0 : 1)
        var solids = still.solids.prefix(64).map { SIMD4(Float($0.minX), Float(still.size.height - $0.maxY), Float($0.width), Float($0.height)) }
        var number = UInt32(solids.count)
        if solids.isEmpty { solids = [.zero] }
        e.setComputePipelineState(kernel)
        e.setBytes(&screen, length: 16, index: 0)
        e.setBytes(solids, length: solids.count * 16, index: 1)
        e.setBytes(&number, length: 4, index: 2)
        e.setTextures([a, bare, ca, w, plain], range: 0..<5)
        e.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        e.endEncoding()
        guard let mips = commands.makeBlitCommandEncoder() else { return nil }
        mips.generateMipmaps(for: ca)
        mips.generateMipmaps(for: w)
        mips.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
    }

    /// The Dock by itself: its icons, on its glass, on the average colour of the wallpaper behind it.
    private static func drawDock(_ still: Still, _ dock: (frame: CGRect, image: CGImage), _ c: CGContext) {
        func place(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: still.size.height - r.maxY, width: r.width, height: r.height).scaled(still.scale) }
        let box = place(dock.frame).integral.intersection(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        guard !box.isEmpty, let behind = still.wallpaper.cropping(to: dock.frame.scaled(still.scale)), let space = c.colorSpace,
              let small = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: space, bitmapInfo: c.bitmapInfo.rawValue) else { return }
        small.interpolationQuality = .high
        small.draw(behind, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let few = small.data!.assumingMemoryBound(to: UInt8.self)
        let tone = (0..<3).map { k in (0..<256).reduce(0) { $0 + Int(few[$1 * 4 + k]) } / 256 }

        c.draw(dock.image, in: place(dock.frame))
        let p = c.data!.assumingMemoryBound(to: UInt8.self), top = c.height - Int(box.maxY), row = c.bytesPerRow
        let full = max(1, Int(p[(top + Int(box.height) / 2) * row + Int(box.midX) * 4 + 3]))   // the glass's opacity away from its edges
        for y in top..<top + Int(box.height) {
            for x in Int(box.minX)..<Int(box.maxX) {
                let i = y * row + x * 4, own = Int(p[i + 3]), solid = min(255, own * 255 / full)
                for k in 0..<3 { p[i + k] = UInt8(min(solid, Int(p[i + k]) + tone[k] * (solid - own) / 255)) }
                p[i + 3] = UInt8(solid)
            }
        }
        for icon in still.docked { c.draw(icon.image, in: place(icon.frame)) }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    /// Cuts out what isn't wallpaper: the given windows, and anything that differs. `screen`: width, height, scale, how many windows to leave to `dock`.
    kernel void cutOut(texture2d<float> picture [[texture(0)]], texture2d<float> wallpaper [[texture(1)]], texture2d<float, access::write> out [[texture(2)]], texture2d<float, access::write> wall [[texture(3)]], texture2d<float> dock [[texture(4)]],
                       constant float4 &screen [[buffer(0)]], constant float4 *solids [[buffer(1)]], constant uint &count [[buffer(2)]], uint2 at [[thread_position_in_grid]]) {
        float3 s = picture.read(at).rgb, w = wallpaper.read(at).rgb;
        float2 p = float2(at.x + 0.5, 0.0) / screen.z;
        p.y = screen.y - (at.y + 0.5) / screen.z;
        float inside = 0.0, near = 1e6;
        for (uint i = 0; i < count; i++) {
            float2 half_ = solids[i].zw * 0.5, q = abs(p - solids[i].xy - half_) - half_ + 11.0;
            float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 11.0;
            if (i >= uint(screen.w)) { inside = max(inside, saturate(0.5 - d * screen.z)); }
            near = min(near, d);
        }
        float3 off = abs(s - w);
        float k = 1.0;
        if (near < 90.0) {   // a window's shadow is just darker wallpaper
            k = clamp(dot(s, w) / max(dot(w, w), 1e-4), 0.35, 1.0);
            off = abs(s - w * k);
        }
        float a = max(inside, smoothstep(0.025, 0.09, max(off.r, max(off.g, off.b))));
        float4 over = dock.read(at);   // opaque wherever the Dock is
        out.write(over + float4(s * a, a) * (1.0 - over.a), at);
        a = max(a, over.a);
        wall.write(float4(w, mix(k, 1.0, a)), at);
    }
    """
}
