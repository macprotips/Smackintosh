import simd

/// The giant Trash, in the plane the ball rolls in. It falls over when the Mac is tipped away from it, and gets up
/// once the ball is inside.
struct Can {
    static let height: Float = 330
    static let top: Float = 165
    private static let base: Float = 122, floor: Float = 10
    /// Its angle when it lies on its side.
    private static let lying = Float.pi / 2 - atan2(top - base, height)

    /// 1 on the right of the screen, -1 on the left.
    let side: Float
    let depth: Float
    private let foot: SIMD2<Float>
    private(set) var lean: Float = 0, sunk: Float = 1
    private var turning: Float = 0, rising: Float = 0, fallen = false, tipped: Float = 0, idle: Float = 0
    private(set) var full = false
    /// How long the ball has been in it.
    private(set) var held: Float = 0
    var leaving = false

    init(on side: Float, size: SIMD2<Float>, eye: Float, depth: Float) {
        (self.side, self.depth) = (side, depth)
        let seen = (eye - depth) / eye * size / 2
        foot = SIMD2(side * (seen.x - Self.top - 30), 2 - seen.y)
    }

    var angle: Float { side * lean }
    /// It turns about its inner bottom corner.
    private var corner: SIMD2<Float> { SIMD2(-side * Self.base, 0) }
    private var pivot: SIMD2<Float> { foot + corner - SIMD2(0, sunk * (Self.height + 60)) }
    var isUpright: Bool { lean < 0.15 && sunk < 0.05 }

    private static func turn(_ p: SIMD2<Float>, _ a: Float) -> SIMD2<Float> { SIMD2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) }
    /// Converts from its own space (origin at the middle of its base) to the screen's, and back.
    func place(_ p: SIMD2<Float>) -> SIMD2<Float> { pivot + Self.turn(p - corner, angle) }
    func local(_ p: SIMD2<Float>) -> SIMD2<Float> { Self.turn(p - pivot, -angle) + corner }
    func speed(at p: SIMD2<Float>) -> SIMD2<Float> {
        let arm = p - pivot
        return side * turning * SIMD2(-arm.y, arm.x) - SIMD2(0, rising * (Self.height + 60))
    }

    /// Its sides and floor, in its own space.
    private static let outline: [(SIMD2<Float>, SIMD2<Float>)] = [
        (SIMD2(-base, 0), SIMD2(-top, height)), (SIMD2(base, 0), SIMD2(top, height)), (SIMD2(-base, floor), SIMD2(base, floor))]
    var walls: [(SIMD2<Float>, SIMD2<Float>)] { Self.outline.map { (place($0), place($1)) } }

    /// Keeps the ball on its own side of the thin walls however hard it's pulled. `was` and `q`: its middle a step ago and
    /// now, in the can's space. Returns where it may be, and which way it was pushed.
    func keepOut(_ was: SIMD2<Float>, _ q: SIMD2<Float>, _ radius: Float) -> (at: SIMD2<Float>, push: SIMD2<Float>)? {
        var at = q, push = SIMD2<Float>()
        for (a, b) in Self.outline {
            let along = simd_normalize(b - a), n = SIMD2(-along.y, along.x), length = simd_distance(a, b)
            let reach = simd_dot(at - a, along), least = radius * 0.85
            var way = n * (simd_dot(was - a, n) < 0 ? -1 : 1), off = simd_dot(at - a, way)
            if reach < 0 || reach > length {   // past its end, such as over the rim
                let end = at - (reach < 0 ? a : b)
                off = simd_length(end)
                way = end / max(off, 1e-3)
            }
            guard off < least else { continue }
            at += way * (least - off)
            push += way
        }
        return simd_length(push) < 1e-3 ? nil : (at, Self.turn(simd_normalize(push), angle))
    }

    func holds(_ p: SIMD2<Float>) -> Bool {
        let q = local(p)
        return abs(q.x) < Self.top && q.y > 0 && q.y < Self.height * 0.62
    }

    /// Sideways acceleration that guides a falling ball into the opening.
    func help(_ p: SIMD2<Float>, _ speed: SIMD2<Float>) -> Float {
        guard isUpright, speed.y < 0 else { return 0 }
        let q = local(p)
        guard abs(q.x) < Self.top, q.y > Self.height, q.y < Self.height + 150 else { return 0 }
        return -q.x * 14 - speed.x * 2
    }

    /// Returns true when the ball has just gone in.
    mutating func move(_ h: Float, _ gravity: SIMD2<Float>, ball: SIMD2<Float>, held: Bool) -> Bool {
        rising += ((leaving ? 1 : 0) - sunk) * 130 * h - rising * 15 * h
        sunk += rising * h

        let inside = !held && holds(ball), away = -side * gravity.x / max(simd_length(gravity), 1)
        tipped = away > 0.26 && !inside ? tipped + h : 0
        idle = fallen && abs(away) < 0.15 ? idle + h : 0
        if tipped > 0.15, sunk < 0.05 { fallen = true }
        if inside && lean > 0.9 || idle > 5 { fallen = false }

        if fallen {
            turning += 16 * (sin(lean) + 0.1) * h
            lean += turning * h
            if lean > Self.lying { lean = Self.lying; turning = turning > 0.8 ? -0.3 * turning : 0 }
        } else {
            turning += (-55 * lean - 9 * turning) * h
            lean += turning * h
            if lean < 0 { lean = 0; turning = turning < -0.3 ? -0.4 * turning : 0 }
        }
        self.held = inside ? self.held + h : 0
        defer { full = inside }
        return inside && !full
    }

    /// A knock: it rocks on its base.
    mutating func rock(_ strength: Float) { if !fallen { turning += strength } }
}

/// The ball as a rigid body that rests and tumbles on its actual corners.
struct Ball {
    var at: SIMD3<Float>, turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// It was dragged into something.
    var hit = false
    /// The hardest it has run into anything since this was last cleared, and whether that was the can.
    var struck: (speed: Float, can: Bool) = (0, false)
    private var speed = SIMD3<Float>(), spin = SIMD3<Float>()
    private var held: SIMD3<Float>?, pressed = false, press = (at: SIMD2<Float>(), off: SIMD2<Float>(), for: Float(0)), aimed = false
    private let knobs: [SIMD3<Float>], radius: Float, walls: [SIMD4<Float>], eye: Float
    private var inertia: Float { 0.42 * radius * radius }

    /// `tight`: its size against the film. `unit`: points per unit of length.
    init(_ film: Crumple, tight: Float, unit: Float, eye: Float) {
        self.eye = eye
        radius = film.radius * tight / unit
        let last = film.film.contents().advanced(by: (Crumple.frames - 1) * Crumple.count * 16).bindMemory(to: SIMD4<Float>.self, capacity: Crumple.count)
        let all = (0..<Crumple.count).map { SIMD3(last[$0].x, last[$0].y, last[$0].z) * (tight / unit) }
        let middle = (all.reduce(all[0]) { simd_min($0, $1) } + all.reduce(all[0]) { simd_max($0, $1) }) / 2
        at = middle
        // Only outermost corners can touch anything.
        var found = Set<Int>()
        for i in 0..<220 {
            let z = 1 - 2 * (Float(i) + 0.5) / 220, a = Float(i) * 2.39996, r = (1 - z * z).squareRoot(), way = SIMD3(r * cos(a), r * sin(a), z)
            found.insert(all.indices.max { simd_dot(all[$0], way) < simd_dot(all[$1], way) }!)
        }
        knobs = found.map { all[$0] - middle }
        // The wallpaper and the screen's edges, as planes through the viewer's eye, so the ball stays visible.
        let half = film.size / unit / 2
        walls = [SIMD4(0, 0, 1, 0)] + [SIMD3<Float>(-eye, 0, -half.x), SIMD3(eye, 0, -half.x), SIMD3(0, -eye, -half.y), SIMD3(0, eye, -half.y)].enumerated().map { i, n in
            let edge = SIMD3<Float>(i == 0 ? half.x : i == 1 ? -half.x : 0, i == 2 ? half.y : i == 3 ? -half.y : 0, 0), n = simd_normalize(n)
            return SIMD4(n, -simd_dot(n, edge))
        }
    }

    /// A slap on the Mac.
    mutating func kick(_ strength: Float, _ gravity: SIMD2<Float>) {
        let up = simd_length(gravity) > 1 ? -simd_normalize(gravity) : .zero
        speed += SIMD3(up.x, up.y, 0) * 900 * strength + SIMD3(0, 0, 200 * strength)
        spin += SIMD3(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1)) * 5 * strength
    }

    /// A click: it pops up, away from where it was touched. Shots close enough to the can go in.
    private mutating func pop(_ off: SIMD2<Float>, _ gravity: SIMD2<Float>, _ can: Can?) {
        let g = max(simd_length(gravity), 900), up = simd_length(gravity) > 1 ? -simd_normalize(gravity) : SIMD2(0, 1)
        let rise = (1.1 * g * 1150).squareRoot(), across = -off.x / radius * 800
        speed = SIMD3(up.x * rise + up.y * across, up.y * rise - up.x * across, 0)
        if let can, can.holds(SIMD2(at.x, at.y)) {
            speed.x = -can.side * 330
        } else if let can, can.isUpright, let need = reach(can, gravity) {
            aimed = abs(across - need) < max(180, 0.4 * abs(need))
        }
        spin = SIMD3(.random(in: -3...3), .random(in: -3...3), -across / radius * 0.8)
    }

    /// The sideways speed that would land it in the can from here.
    private func reach(_ can: Can, _ gravity: SIMD2<Float>) -> Float? {
        let goal = can.place(SIMD2(0, Can.height)), g = -gravity.y, under = speed.y * speed.y - 2 * g * (goal.y - at.y)
        guard g > 300, under > 0 else { return nil }
        let time = (speed.y + under.squareRoot()) / g
        return time > 0.03 ? (goal.x - at.x) / time - gravity.x * time / 2 : nil
    }

    /// Steers a good shot over the rim, then in.
    private mutating func guide(_ can: Can, _ gravity: SIMD2<Float>, _ h: Float) {
        let q = can.local(SIMD2(at.x, at.y))
        guard can.isUpright, let need = reach(can, gravity) else { aimed = false; return }
        let beside = q.y < Can.height + radius * 0.9 && q.x * -can.side < Can.top + radius + 25
        speed.x += ((beside ? 0 : need) - speed.x) * min(1, 9 * h)
    }

    /// Where `p` touches it, from its middle.
    private func offset(_ p: SIMD2<Float>) -> SIMD2<Float> { p * (eye - at.z) / eye - SIMD2(at.x, at.y) }
    func reaches(_ p: SIMD2<Float>) -> Bool { simd_length(offset(p)) < radius * 1.15 }

    private mutating func grab(_ pointer: (at: SIMD2<Float>, pressed: Bool)?, _ seconds: Float, _ gravity: SIMD2<Float>, _ can: Can?) {
        let down = pointer?.pressed ?? false
        press.for += seconds
        if down, !pressed, let p = pointer?.at {
            // Held where it was touched, on the side facing the viewer.
            let off = offset(p)
            if reaches(p) {
                held = turn.inverse.act(SIMD3(off.x, off.y, max(0, radius * radius * 0.8 - simd_length_squared(off)).squareRoot()))
                press = (p, off, 0)
                aimed = false
            }
        }
        if !down, held != nil {
            held = nil
            if press.for < 0.25, let p = pointer?.at, simd_distance(p, press.at) < 12 { pop(press.off, gravity, can) }
        }
        pressed = down
    }

    /// Resolves a contact at `arm`. Returns the impact speed.
    @discardableResult private mutating func touch(_ arm: SIMD3<Float>, _ n: SIMD3<Float>, gap: Float, moving: SIMD3<Float> = .zero, bounce: Float, _ h: Float) -> Float {
        let v = speed + simd_cross(spin, arm) - moving, into = simd_dot(v, n)
        let push = min(240, -gap * 0.12 / h), c = simd_cross(arm, n)
        let j = max(0, -(1 + (into < -160 ? bounce : 0)) * into + push) / (1 + simd_length_squared(c) / inertia)
        guard j > 0 else { return 0 }
        speed += n * j
        spin += c * j / inertia
        let slide = v - n * into, fast = simd_length(slide)   // friction
        guard fast > 1 else { return -into }
        let way = slide / fast, e = simd_cross(arm, way), f = min(0.55 * j, fast / (1 + simd_length_squared(e) / inertia))
        speed -= way * f
        spin -= e * f / inertia
        return -into
    }

    /// Returns true when it has just gone into the can.
    mutating func move(_ seconds: Float, _ gravity: SIMD2<Float>, _ pointer: (at: SIMD2<Float>, pressed: Bool)?, _ can: inout Can?) -> Bool {
        grab(pointer, seconds, gravity, can)
        let steps = 4, h = seconds / Float(steps)
        guard h > 0 else { return false }
        var scored = false
        for _ in 0..<steps {
            speed += SIMD3(gravity.x, gravity.y, -900) * h
            if let held, let p = pointer?.at {
                let arm = turn.act(held), grip = at + arm, z = radius * 1.5
                let aim = SIMD3(p.x * (eye - z) / eye, p.y * (eye - z) / eye, z)
                let pull = (aim - grip) * 260 - (speed + simd_cross(spin, arm)) * 26 - SIMD3(gravity.x, gravity.y, -900)
                speed += pull * h
                spin += simd_cross(arm, pull) * h / inertia * 0.6
                spin *= 1 - 3 * h
            }
            // Helps it off its flat sides, or it may sit still however far the Mac is tipped.
            if held == nil { spin.z -= gravity.x / radius * max(0, 1 - abs(speed.x) / 600) * h }
            speed *= 1 - 0.12 * h
            spin *= 1 - 0.9 * h
            if let can, held == nil {
                if aimed { guide(can, gravity, h) } else { speed.x += can.help(SIMD2(at.x, at.y), SIMD2(speed.x, speed.y)) * h }
            }

            let arms = knobs.map { turn.act($0) }
            for round in 0..<4 {
                for wall in walls {
                    let n = SIMD3(wall.x, wall.y, wall.z), off = simd_dot(n, at) + wall.w
                    guard off < radius * 1.6 else { continue }
                    for arm in arms where off + simd_dot(n, arm) < 0 {
                        let into = touch(arm, n, gap: off + simd_dot(n, arm), bounce: round == 0 ? 0.38 : 0, h)
                        if into > struck.speed { struck = (into, false) }
                        if held != nil, wall.z < 0.9, into > 500 { hit = true }
                    }
                }
                // Treated as a sphere here, or corners could slip through the can's thin walls.
                guard let c = can else { continue }
                for (a, b) in c.walls {
                    let p = SIMD2(at.x, at.y), along = b - a, near = a + along * min(1, max(0, simd_dot(p - a, along) / simd_length_squared(along)))
                    let away = p - near, far = simd_length(away)
                    guard far < radius, far > 1 else { continue }
                    let n = SIMD3(away / far, 0), into = touch(-n * far, n, gap: far - radius, moving: SIMD3(c.speed(at: near), 0), bounce: round == 0 ? 0.3 : 0, h)
                    if into > struck.speed { struck = (into, true) }
                    if into > 250 { can?.rock(min(1.6, into / 1100)) }
                    if held != nil, into > 500 { hit = true }
                }
            }
            let fast = simd_length(speed), whirl = simd_length(spin)
            if fast > 5000 { speed *= 5000 / fast }
            if whirl > 30 { spin *= 30 / whirl }
            let was = can?.local(SIMD2(at.x, at.y))
            at += speed * h
            if whirl > 1e-4 { turn = (simd_quatf(angle: min(whirl, 30) * h, axis: spin / whirl) * turn).normalized }
            if can?.move(h, gravity, ball: SIMD2(at.x, at.y), held: held != nil) == true { scored = true }
            if let c = can, let was, let (to, n) = c.keepOut(was, c.local(SIMD2(at.x, at.y)), radius) {
                let p = c.place(to), into = simd_dot(SIMD2(speed.x, speed.y) - c.speed(at: p), n)
                (at.x, at.y) = (p.x, p.y)
                if into < 0 { speed -= SIMD3(n * into, 0) }
            }
        }
        return scored
    }
}
