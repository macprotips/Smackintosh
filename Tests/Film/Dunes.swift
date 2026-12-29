// The made-up desktop's wallpaper and holiday photos: sand dunes, traced ray by ray.
import CoreGraphics
import Metal

/// Where a photo is taken from. Metres and radians; `sun` is the way it lies and its height.
struct DuneView {
    var from: SIMD2<Float>, above: Float, facing: Float, pitch: Float, zoom: Float, sun: SIMD2<Float>, warmth: Float
}

func dunes(_ size: CGSize, _ view: DuneView) -> CGImage {
    let device = MTLCreateSystemDefaultDevice()!, w = Int(size.width), h = Int(size.height)
    let pipe = try! device.makeComputePipelineState(function: device.makeLibrary(source: duneShader, options: nil).makeFunction(name: "dunes")!)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
    d.usage = .shaderWrite; d.storageMode = .shared
    let out = device.makeTexture(descriptor: d)!, c = device.makeCommandQueue()!.makeCommandBuffer()!, e = c.makeComputeCommandEncoder()!
    var v = view
    e.setComputePipelineState(pipe); e.setTexture(out, index: 0); e.setBytes(&v, length: MemoryLayout<DuneView>.stride, index: 0)
    e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    e.endEncoding(); c.commit(); c.waitUntilCompleted()
    let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    out.getBytes(g.data!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    return g.makeImage()!
}

private let duneShader = """
#include <metal_stdlib>
using namespace metal;
struct View { float2 from; float above, facing, pitch, zoom; float2 sun; float warmth; };

float hash(float2 p) { p = fract(p * float2(0.1031, 0.1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
float noise(float2 p) {
    float2 i = floor(p), f = p - i; f = f * f * f * (f * (f * 6 - 15) + 10);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y) * 2 - 1;
}
/// One dune after another: a long climb up the windward side, a knife edge, then a slope of loose sand.
float ridge(float u) {
    float t = fract(u), k = 0.7;
    float a = t < k ? t / k : (1 - t) / (1 - k);
    return t < k ? a * a * (1.9 - 0.9 * a) : a * (0.55 + 0.45 * a);
}
float height(float2 p) {
    float2 bend = float2(noise(p / 210 + 3.1), noise(p / 170 + 8.7));
    float2 q = p + bend * 62 + 11 * noise(p / 58 + 21.0);
    float big = ridge(q.y / 175 + q.x / 900) * (25 + 15 * noise(p / 260 + 40.0));
    float2 r = p + 26 * float2(noise(p / 95 + 60.0), noise(p / 80 + 70.0));
    float mid = ridge(r.y / 66 - r.x / 210 + 0.3) * (4.2 + 3.6 * noise(p / 120 + 90.0));
    return big + mid * (0.35 + 0.65 * smoothstep(26.0, 6.0, big)) + 5 * noise(p / 420);
}
float3 up(float2 p, float e) {
    return normalize(float3(height(p - float2(e, 0)) - height(p + float2(e, 0)), 2 * e, height(p - float2(0, e)) - height(p + float2(0, e))));
}
float3 sky(float3 ray, float3 sun, float warmth) {
    float y = max(ray.y, 0.0), s = max(dot(ray, sun), 0.0);
    float3 c = mix(mix(float3(0.52, 0.68, 0.84), float3(0.86, 0.60, 0.42), warmth), mix(float3(0.05, 0.17, 0.42), float3(0.10, 0.17, 0.34), warmth), 1 - exp(-y * 7.5));
    return c + mix(float3(0.9, 0.8, 0.62), float3(1.0, 0.55, 0.25), warmth) * (0.22 * pow(s, 6.0) + 0.3 * pow(s, 60.0)) * (0.5 + 0.5 * exp(-y * 4));
}
float3 look(float2 at, constant View &v, float3 sun) {
    float3 eye = float3(v.from.x, height(v.from) + v.above, v.from.y), ray = normalize(float3(at, v.zoom));
    float a = v.pitch; ray.yz = float2(ray.y * cos(a) + ray.z * sin(a), ray.z * cos(a) - ray.y * sin(a));
    a = v.facing; ray.xz = float2(ray.x * cos(a) + ray.z * sin(a), ray.z * cos(a) - ray.x * sin(a));
    float t = 0.5, last = 0, far = 4200; bool hit = false;
    for (int i = 0; i < 700 && t < far; i++) {
        float3 p = eye + ray * t; float gap = p.y - height(p.xz);
        if (gap < 0) { hit = true; break; }
        if (p.y > 75 && ray.y > 0) break;
        last = t; t += max(gap * 0.32, 0.0012 * t + 0.02);
    }
    float3 air = sky(ray, sun, v.warmth);
    if (!hit) return air;
    for (int i = 0; i < 12; i++) { float m = (last + t) / 2; float3 p = eye + ray * m; if (p.y < height(p.xz)) t = m; else last = m; }
    float3 p = eye + ray * t, n = up(p.xz, max(0.12, t * 0.0009));
    // Wind ripples, on the packed sand only, too small to see from afar
    float packed = smoothstep(0.80, 0.90, n.y), near = exp(-t / 95);
    float2 q = p.xz + 1.1 * float2(noise(p.xz / 9), noise(p.xz / 7 + 9.0)) + 0.09 * noise(p.xz / 0.9);
    float wave = q.y * 9 + q.x * 1.6, tilt = (cos(wave) + 0.35 * cos(wave * 2 + 0.8)) * 0.20 * packed * near * (0.65 + 0.35 * noise(p.xz / 7 + 4.0));
    n = normalize(n + float3(0.17, 0, 1) * tilt + 0.035 * float3(noise(p.xz * 6), 0, noise(p.xz * 6 + 50.0)) * near);
    float lit = 1;
    float s = 0.4 + t * 0.002;
    for (int i = 0; i < 110 && lit > 0; i++) {
        float3 b = p + sun * s; float gap = b.y - height(b.xz);
        lit = min(lit, 0.5 + 0.5 * gap / (0.009 * s + 0.02)); s += clamp(gap * 0.5, 0.25 + s * 0.012, 14.0);
        if (b.y > 75) break;
    }
    lit = smoothstep(0.0, 1.0, saturate(lit));
    float open = saturate(0.5 + 0.5 * n.y) * (0.72 + 0.28 * smoothstep(-8.0, 14.0, p.y - (height(p.xz + 14) + height(p.xz - 14) + height(p.xz + float2(14, -14)) + height(p.xz + float2(-14, 14))) / 4 + 6));
    float3 sand = mix(float3(0.60, 0.315, 0.135), float3(0.68, 0.40, 0.19), 0.5 + 0.5 * noise(p.xz / 45 + 30.0)) * (1 + 0.05 * noise(p.xz / 3));
    float3 glow = mix(float3(3.0, 2.62, 2.1), float3(3.3, 2.05, 1.15), v.warmth);
    float3 c = sand * (glow * lit * max(dot(n, sun), 0.0) + open * mix(float3(0.30, 0.40, 0.56), float3(0.34, 0.36, 0.50), v.warmth)
                       + float3(0.16, 0.10, 0.055) * (1 - 0.6 * n.y));
    float haze = 1 - exp(-pow(t / 2300, 1.25));
    return mix(c, sky(normalize(float3(ray.x, 0.012, ray.z)), sun, v.warmth), haze);
}
kernel void dunes(texture2d<float, access::write> out [[texture(0)]], constant View &v [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height());
    float3 sun = float3(sin(v.sun.x) * cos(v.sun.y), sin(v.sun.y), cos(v.sun.x) * cos(v.sun.y)), c = 0;
    for (int i = 0; i < 9; i++) {
        float2 p = (float2(at) + (float2(i % 3, i / 3) + 0.5) / 3 - size / 2) / size.x * 2;
        c += min(look(float2(p.x, -p.y), v, sun), 4.0);
    }
    c /= 9;
    float2 r = (float2(at) / size - 0.5); c *= 1 - 0.32 * dot(r, r);
    c *= 0.5; c = saturate(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14));   // film curve
    c = select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
    out.write(float4(c + (hash(float2(at) + 0.5) - 0.5) * 0.012, 1), at);
}
"""
