import Metal
import os
import simd

/// A sheet of paper being crushed into a ball, simulated ahead of time and stored as a film at 60 frames a second.
/// Played backwards, it unfolds into the original sheet. Positions are in points from the middle of the sheet, z
/// towards the viewer.
final class Crumple: @unchecked Sendable {
    static let across = 121, down = 79, count = across * down, frames = 170, rate: Float = 60
    let size: SIMD2<Float>, radius: Float
    /// Position of each corner; w: how creased it is.
    let film: MTLBuffer
    private let done = OSAllocatedUnfairLock(initialState: 1)
    /// Frames that can be shown so far.
    var ready: Int { done.withLock { $0 } }

    /// The middle of the finished ball.
    var middle: SIMD3<Float> {
        let last = film.contents().advanced(by: (Self.frames - 1) * Self.count * 16).bindMemory(to: SIMD4<Float>.self, capacity: Self.count)
        let (low, high) = (1..<Self.count).reduce((last[0], last[0])) { (simd_min($0.0, last[$1]), simd_max($0.1, last[$1])) }
        let middle = (low + high) / 2
        return SIMD3(middle.x, middle.y, middle.z)
    }

    /// The last film shown, and the next one, made in the background. If that isn't ready, the last is reused.
    private static let kept = OSAllocatedUnfairLock<(last: Crumple?, next: Crumple?)>(initialState: (nil, nil))
    static func prepare(_ device: MTLDevice, _ size: SIMD2<Float>) {
        guard kept.withLock({ $0.next?.size != size }), let new = Crumple(device, size) else { return }
        kept.withLock { $0.next = new }
    }
    static func forget() { kept.withLock { $0 = (nil, nil) } }
    /// Waits for the finished ball, which the print needs from the start: a few seconds, the first time only.
    static func wait(_ device: MTLDevice, _ size: SIMD2<Float>) {
        prepare(device, size)
        let most = Date(timeIntervalSinceNow: 12)
        while Date() < most, kept.withLock({ $0.last?.size != size && ($0.next?.ready ?? frames) < frames }) { Thread.sleep(forTimeInterval: 0.01) }
    }
    static func take(_ device: MTLDevice, _ size: SIMD2<Float>) -> Crumple? {
        prepare(device, size)
        return kept.withLock { kept in
            if let last = kept.last, last.size == size, let next = kept.next, next.ready < frames { return last }
            kept = (kept.next, nil)
            return kept.last
        }
    }

    init?(_ device: MTLDevice, _ size: SIMD2<Float>) {
        guard let film = device.makeBuffer(length: Self.count * Self.frames * 16, options: .storageModeShared) else { return nil }
        (self.film, self.size, radius) = (film, size, simd_length(size) * 0.105)
        let flat = film.contents().bindMemory(to: SIMD4<Float>.self, capacity: Self.count * Self.frames)
        let cell = size / SIMD2(Float(Self.across - 1), Float(Self.down - 1))
        for y in 0..<Self.down {
            for x in 0..<Self.across {
                // Jittered, or folds would follow the grid.
                let inside = x > 0 && y > 0 && x < Self.across - 1 && y < Self.down - 1
                let off = inside ? SIMD2<Float>(.random(in: -0.3...0.3), .random(in: -0.3...0.3)) : .zero
                let p = (SIMD2(Float(x), Float(y)) + off) * cell - size / 2
                flat[y * Self.across + x] = SIMD4(p.x, p.y, 0, 0)
            }
        }
        let thread = Thread { [self] in crush() }
        thread.qualityOfService = .userInitiated   // the user may be waiting
        thread.start()
    }

    private struct Link { var a, b: Int32, rest, first, stiff: Float }   // stiff: resistance to bending, or 0 for links that can't stretch

    /// How far the hands have closed, from 0 to 1, in three squeezes.
    private static func closed(_ t: Float) -> Float {
        func ease(_ a: Float, _ b: Float) -> Float { let x = min(1, max(0, (t - a) / (b - a))); return x * x * (3 - 2 * x) }
        return 0.50 * ease(0.1, 0.95) + 0.32 * ease(0.95, 1.6) + 0.18 * ease(1.6, 2.2)
    }

    private func crush() {
        let n = Self.count, wide = Self.across, film = film.contents().bindMemory(to: SIMD4<Float>.self, capacity: n * Self.frames)
        let p = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: n), v = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: n)
        let was = UnsafeMutablePointer<SIMD3<Float>>.allocate(capacity: n), worn = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { p.deallocate(); v.deallocate(); was.deallocate(); worn.deallocate() }
        for i in 0..<n { p[i] = SIMD3(film[i].x, film[i].y, 0); v[i] = .zero; worn[i] = 0 }

        var links: [Link] = []
        func link(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, stiff: Float = 0) {
            guard x + dx < wide, x + dx >= 0, y + dy < Self.down else { return }
            let a = y * wide + x, b = (y + dy) * wide + x + dx, d = simd_distance(p[a], p[b])
            links.append(Link(a: Int32(a), b: Int32(b), rest: d, first: d, stiff: stiff))
        }
        for y in 0..<Self.down { for x in 0..<wide { link(x, y, 1, 0); link(x, y, 0, 1); link(x, y, 1, 1); link(x, y, -1, 1) } }
        for y in 0..<Self.down { for x in 0..<wide {
            for (far, stiff) in [(2, Float(0.12)), (4, 0.09), (9, 0.02)] { link(x, y, far, 0, stiff: stiff); link(x, y, 0, far, stiff: stiff) }
        } }
        links.shuffle()   // avoids bias to one side

        // Uneven radii keep layers from showing through each other.
        let waves = (0..<5).map { _ in SIMD4<Float>(.random(in: -1...1), .random(in: -1...1), .random(in: 0...6), 0) }
        let depth = (0..<n).map { i -> Float in
            waves.reduce(Float(0.89)) { $0 + 0.036 * sin((film[i].x * $1.x + film[i].y * $1.y) / 34 + $1.z) }
        }
        // 0 in the middle of the sheet, 1 towards its corners and edges, some sides sooner than others.
        let uneven = (1...3).map { _ in SIMD2(Float.random(in: 0...0.13), .random(in: 0...6.3)) }, centre = SIMD2(Float.random(in: -0.09...0.09), .random(in: -0.09...0.09))
        let edge = (0..<n).map { i -> Float in
            let q = SIMD2(film[i].x, film[i].y) / size - centre, a = atan2(q.y, q.x)
            let more = uneven.enumerated().reduce(Float(1)) { $0 + $1.element.x * sin(Float($1.offset + 1) * a + $1.element.y) }
            let e = min(1, max(0, (simd_length(q) * 2 * more - 0.35) / 0.7))
            return e * e * (3 - 2 * e)
        }
        // The hands close from a slant, one side first.
        let slant = Float.random(in: 0.25...0.9) * (Bool.random() ? 1 : -1), early = Float.random(in: 0.16...0.26) * (Bool.random() ? 1 : -1)
        let drift = SIMD2(Float.random(in: 60...130) * (Bool.random() ? 1 : -1), .random(in: 40...80) * (Bool.random() ? 1 : -1))
        // Soft bumps where the sheet first gives, and flat-sided hands, so no two balls are alike.
        let bumps = (0..<8).map { _ in (at: SIMD2(Float.random(in: -0.36...0.36), .random(in: -0.36...0.36)) * size, wide: Float.random(in: 80...240), up: Float.random(in: 0.3...1)) }
        let sides = (0..<14).map { i -> SIMD4<Float> in
            let z = 1 - 2 * (Float(i) + 0.5) / 14, a = Float(i) * 2.39996 + .random(in: -0.3...0.3), r = (1 - z * z).squareRoot()
            return SIMD4(r * cos(a), r * sin(a), z, .random(in: 0.74...1.04))
        }
        let steps = 10, h = 1 / Self.rate / Float(steps), start = size * 0.7072 * 1.02
        let layers = Layers()
        links.withUnsafeMutableBufferPointer { links in
            for frame in 1..<Self.frames {
                for step in 0..<steps {
                    let t = (Float(frame - 1) + Float(step) / Float(steps)) / Self.rate, shut = Self.closed(t), loose: Float = t > 2.3 ? 1.07 : 1
                    let up = radius
                    let one = min(1, max(0, shut + early * shut * (1 - shut) * 4)), two = min(1, max(0, shut - early * shut * (1 - shut) * 4))
                    let axes = SIMD3(start.x + (radius - start.x) * one, start.y + (radius - start.y) * two, radius * (0.9 + 0.8 * shut * (1 - shut))) * loose
                    let away = drift * sin(.pi * min(1, shut * 1.15)), angle = slant * min(1, shut * 1.4), c = cos(angle), s = sin(angle)
                    let middle = SIMD3<Float>(away.x, away.y, up * min(1, shut * 1.5))
                    let arch = min(1, t / 0.5) * max(0, min(1, (0.93 - shut) / 0.2)), top = middle.z + 0.75 * axes.z, squeezed = max(0, shut - 0.55) / 0.45
                    for i in 0..<n {
                        if arch > 0 {   // the middle arches up and the edges tuck in under it, so the blank side ends up inside
                            var push: Float = 0
                            if t < 0.75 { for b in bumps { let d = simd_length_squared(SIMD2(p[i].x, p[i].y) - b.at) / (b.wide * b.wide); push += b.up * exp(-d) } }
                            v[i].z += (push * 1600 * (1 - edge[i]) + 500 + (top + (-60 - top) * edge[i] - p[i].z) * 60) * arch * h
                        }
                        v[i].z -= 500 * h
                        v[i] += (p[i] - middle) * (2 * squeezed * h * 60)   // damping from trapped air and friction
                        v[i] *= 1 - 2.5 * h
                        was[i] = p[i]
                        p[i] += v[i] * h
                    }
                    for k in 0..<links.count {
                        let l = links[k], a = Int(l.a), b = Int(l.b), d = p[b] - p[a], long = simd_length(d)
                        guard long > 1e-4 else { continue }
                        if l.stiff > 0 {   // stiff until creased, then creased for good
                            guard long < l.rest else { continue }
                            let push = d * ((l.rest - long) / long * l.stiff)
                            p[a] -= push; p[b] += push
                            if long < l.rest * 0.86 {
                                links[k].rest += (long - l.rest) * 0.05
                                let bent = 1 - links[k].rest / l.first
                                worn[a] = max(worn[a], bent); worn[b] = max(worn[b], bent)
                            }
                        } else {
                            let push = d * ((long - l.rest) / long * 0.5)
                            p[a] += push; p[b] -= push
                        }
                    }
                    if shut > 0.25, step % 3 == 0 { layers.part(p, by: 9.5) }
                    for i in 0..<n {
                        var q = p[i] - middle
                        let turned = SIMD3(q.x * c + q.y * s, q.y * c - q.x * s, q.z), out = simd_length(turned / axes)
                        if out > 1 { q /= out; q += (was[i] - middle - q) * 0.02 }
                        if squeezed > 0 {
                            for side in sides {
                                let normal = SIMD3(side.x, side.y, side.z), over = simd_dot(q, normal) - radius * loose * (side.w * depth[i] * 1.12 + 0.6 * (1 - squeezed))
                                if over > 0 { q -= normal * over }
                            }
                        }
                        p[i] = q + middle
                        if p[i].z < -60 { p[i].z = -60 }   // room for corners underneath
                        v[i] = (p[i] - was[i]) / h
                        let fast = simd_length(v[i])
                        if fast > 4000 { v[i] *= 4000 / fast }
                    }
                }
                for i in 0..<n { film[frame * n + i] = SIMD4(p[i], min(1, worn[i] * 2.2)) }
                done.withLock { $0 = frame + 1 }
            }
        }
    }
}

/// Keeps layers of paper apart: corners that come too close are pushed away from each other. Uses a spatial hash.
private final class Layers {
    private let first = UnsafeMutablePointer<Int32>.allocate(capacity: boxes + 1), order = UnsafeMutablePointer<Int32>.allocate(capacity: Crumple.count)
    private let box = UnsafeMutablePointer<Int32>.allocate(capacity: Crumple.count)
    private static let boxes = 1 << 15
    private static let half: [SIMD3<Int32>] = [.zero, [1, 0, 0]] + (-1...1).map { [$0, 1, 0] } + (-1...1).flatMap { y in (-1...1).map { [$0, y, 1] } }
    deinit { first.deallocate(); order.deallocate(); box.deallocate() }

    @inline(__always) private func number(_ x: Int32, _ y: Int32, _ z: Int32) -> Int {
        Int((x &* 73856093) ^ (y &* 19349663) ^ (z &* 83492791)) & (Self.boxes - 1)
    }

    func part(_ p: UnsafeMutablePointer<SIMD3<Float>>, by gap: Float) {
        let n = Crumple.count, wide = Crumple.across
        @inline(__always) func cell(_ q: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>((q / gap).rounded(.down)) }
        first.update(repeating: 0, count: Self.boxes + 1)
        for i in 0..<n { let c = cell(p[i]), k = number(c.x, c.y, c.z); box[i] = Int32(k); first[k + 1] += 1 }
        for k in 0..<Self.boxes { first[k + 1] += first[k] }
        for i in (0..<n).reversed() { let k = Int(box[i]); first[k + 1] -= 1; order[Int(first[k + 1])] = Int32(i) }
        // `first[k + 1]` is where box k begins, and box k + 1 begins where it ends.
        for i in 0..<n {
            let c = cell(p[i])
            for way in Self.half {   // the other half checks this one
                let (dx, dy, dz) = (way.x, way.y, way.z), same = way == .zero
                let k = number(c.x + dx, c.y + dy, c.z + dz)
                var s = Int(first[k + 1])
                let end = k + 2 <= Self.boxes ? Int(first[k + 2]) : n
                while s < end {
                    let j = Int(order[s])
                    s += 1
                    guard !same || j > i else { continue }
                    let d = p[j] - p[i], far = simd_length_squared(d)
                    guard far < gap * gap, far > 1e-6 else { continue }
                    guard abs(i % wide - j % wide) > 2 || abs(i / wide - j / wide) > 2 else { continue }
                    let long = far.squareRoot(), push = d * ((gap - long) / long * 0.35)
                    p[i] -= push
                    p[j] += push
                }
            }
        }
    }
}
