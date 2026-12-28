import AppKit
import SpriteKit

/// The Dock: it breaks into pieces, which crack and split when hit hard enough.
extension CollapseScene {
    /// A piece of the Dock between two breaks. `middle` is its centre along the Dock, `place` where it was built,
    /// `harm` the hits it has taken, and `crack` its next break, `run` of the way across.
    struct Shard {
        let left: Crack?, right: Crack?, middle: CGFloat, place: CGPoint
        var harm: CGFloat = 0, crack: Crack?, run: CGFloat = 0, fromTop = Bool.random()
    }

    /// Dock damage: the smallest hit that counts, the totals that crack and split a piece, and the most pieces.
    static let blow: CGFloat = 180, cracks: CGFloat = 450, splits: CGFloat = 1500, mostSlabs = 16

    func buildDock() {
        guard let dock = desktop.dock else { return }
        for tile in dock.tiles {
            let node = sprite(tile.image, tile.frame, z: 16)
            let body = SKPhysicsBody(rectangleOf: tile.solids[0].size)
            tune(body, Category.fresh, hits: Category.wall | Category.apple)
            node.physicsBody = body
            elements[node] = tile.element
            tiles.append(node)
        }
        // `a` runs along the Dock, `c` across it.
        let f = dock.slabFrame, upright = f.height > f.width
        let length = upright ? f.height : f.width, thickness = upright ? f.width : f.height
        let count = min(5, max(2, Int((length / 260).rounded()))), forked = Int.random(in: 1..<count)
        var cracks: [Crack] = []
        for i in 1..<count {
            let crack = Crack(at: length * (CGFloat(i) + .random(in: -0.22...0.22)) / CGFloat(count), lean: thickness * .random(in: 0.2...0.75) * (Bool.random() ? 1 : -1))
            cracks.append(crack)
            guard i == forked || Int.random(in: 0..<3) == 0 else { continue }
            // Forked breaks share one edge and leave a splinter between them.
            let part = thickness * .random(in: 0.4...0.8), side: CGFloat = Bool.random() ? 1 : -1
            cracks.append(Crack(at: crack.at + part / 2, lean: crack.lean + side * part, bow: crack.bow))
        }
        slabs = zip([nil] + cracks, cracks + [nil]).compactMap { shard(from: $0, to: $1) }
        if let still = dock.still {   // covers the breaks until the Dock falls
            dockStill = sprite(still, dock.frame, z: 17)
        }
        fresh += tiles + slabs
    }

    /// Builds the piece between two breaks, in its original place.
    private func shard(from left: Crack?, to right: Crack?) -> SKSpriteNode? {
        guard let dock = desktop.dock else { return nil }
        let f = dock.slabFrame, upright = f.height > f.width, length = upright ? f.height : f.width, thickness = upright ? f.width : f.height
        let start = max(0, (left?.reach.lowerBound ?? 0) - 1), end = min(length, (right?.reach.upperBound ?? length) + 1), middle = (start + end) / 2
        let frame = upright ? CGRect(x: f.minX, y: f.minY + start, width: thickness, height: end - start)
                            : CGRect(x: f.minX + start, y: f.minY, width: end - start, height: thickness)
        let image = render(frame.size) { context in
            context.draw(dock.slab, in: upright ? CGRect(x: 0, y: frame.height + start - length, width: thickness, height: length)
                                                : CGRect(x: -start, y: 0, width: length, height: thickness))
        }
        // Only the visible part is solid, and slightly short, or the pieces jam between the walls.
        let edge = upright ? size.height : size.width, origin = upright ? f.minY : f.minX
        var corners: [CGPoint] = []
        for c in [CGFloat(1), 0] {
            let a = max((left?.place(c) ?? 0) + 1, 2 - origin), b = min((right?.place(c) ?? length) - 1, edge - origin - 2)
            let ends = b - a > 2 ? [a, b] : [(a + b) / 2]   // the tip of a splinter
            corners += (c == 1 ? ends : ends.reversed()).map { a in
                let across = (c - 0.5) * (thickness - 2)
                return upright ? CGPoint(x: across, y: middle - a) : CGPoint(x: a - middle, y: -across)
            }
        }
        if upright { corners.reverse() }   // must be anticlockwise
        guard let image, corners.count > 2 else { return nil }
        let outline = CGMutablePath()
        outline.addLines(between: corners)
        outline.closeSubpath()
        let node = sprite(image, frame, z: 15)
        node.shader = glass
        node.setValue(SKAttributeValue(vectorFloat2: SIMD2(Float(frame.width), Float(frame.height))), forAttribute: "a_size")
        for (crack, name) in [(left, "a_left"), (right, "a_right")] {
            let c = crack ?? Crack(at: name == "a_left" ? -1e4 : 1e4, lean: 0, bow: 0)
            node.setValue(SKAttributeValue(vectorFloat4: SIMD4(Float(c.at - middle), Float(c.lean), Float(c.bow), Float(c.seed))), forAttribute: name)
        }
        node.setValue(SKAttributeValue(float: 0), forAttribute: "a_run")
        let body = SKPhysicsBody(polygonFrom: outline)
        tune(body, Category.slab, hits: Category.wall | Category.slab | Category.apple)
        node.physicsBody = body
        shards[node] = Shard(left: left, right: right, middle: middle, place: node.position)
        return node
    }

    // MARK: Breaking

    /// Breaks the Dock where the first falling icon or window is about to land on it.
    func strikeDock(within passed: Double) {
        guard collapsed, !dockBroken, let f = desktop.dock?.slabFrame else { return }
        let dock = flip(f).insetBy(dx: -3, dy: -3), ahead = CGFloat(min(passed, 0.03) * 1.5)
        for node in icons + kept + windows {
            guard let body = node.physicsBody, body.isDynamic else { continue }
            let v = body.velocity, down = v.dx * lastGravity.x + v.dy * lastGravity.y
            let next = node.frame.offsetBy(dx: v.dx * ahead, dy: v.dy * ahead).insetBy(dx: 2, dy: 2), hit = next.intersection(dock)
            if down > 250, !hit.isEmpty { return breakDock(at: hit.center) }
        }
    }

    /// It cracks first, most of all at `hit`, and comes apart from there a moment later, its icons thrown up.
    func breakDock(at hit: CGPoint) {
        guard !dockBroken, !restoring, !slabs.isEmpty else { return }
        dockBroken = true
        dockStill?.run(.fadeOut(withDuration: 0.06))
        lastSnap = now + 0.3   // the first split belongs to this crack
        sound.play(.crack, pan: pan(hit.x))
        func far(_ node: SKNode) -> CGFloat { hypot(node.position.x - hit.x, node.position.y - hit.y) }
        for slab in slabs { slab.physicsBody?.contactTestBitMask = Category.solid }
        if let slab = slabs.min(by: { distance(from: hit, to: $0.frame) < distance(from: hit, to: $1.frame) }) { blows.append((slab, hit, Self.splits)) }
        let up = CGVector(dx: -lastGravity.x, dy: -lastGravity.y)
        for (nodes, speed, sideways, spin, wait) in [(slabs, 10.0...90, 50.0, 0.6, 0.16), (tiles, 540...800, 150, 5, 0.1)] {
            for node in nodes {
                let v = CGFloat(Double.random(in: speed)), s = CGFloat(Double.random(in: -sideways...sideways))
                release(node, after: wait + far(node) / 2600, spin: CGFloat(Double.random(in: -spin...spin)),
                        velocity: CGVector(dx: up.dx * v - up.dy * s, dy: up.dy * v + up.dx * s))
            }
        }
    }

    private func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }

    // MARK: Damage

    /// Hits add up: a piece cracks first, the crack grows, and then it splits there.
    func damage() {
        defer { blows = [] }
        for (slab, at, force) in blows {
            guard var shard = shards[slab], let f = desktop.dock?.slabFrame else { continue }
            shard.harm += force
            if shard.crack == nil, shard.harm > Self.cracks {
                let q = slab.convert(at, from: self)
                shard.crack = weakSpot(shard, near: shard.middle + (f.height > f.width ? -q.y : q.x), across: min(f.width, f.height))
            }
            shards[slab] = shard
        }
        for slab in slabs {
            guard var shard = shards[slab], shard.crack != nil else { continue }
            let far = min(1, 0.3 + 0.7 * (shard.harm - Self.cracks) / (Self.splits - Self.cracks))
            guard far - shard.run > 0.004 else { continue }
            shard.run = min(far, shard.run + max(0.012, (far - shard.run) * 0.3))   // grow over a few frames
            if shard.run >= 0.99 { split(slab, shard); continue }
            shards[slab] = shard
            show(shard, on: slab)
        }
    }

    private func show(_ shard: Shard, on slab: SKSpriteNode) {
        guard let c = shard.crack else { return }
        slab.setValue(SKAttributeValue(vectorFloat4: SIMD4(Float(c.at - shard.middle), Float(c.lean), Float(c.bow), Float(c.seed))), forAttribute: "a_crack")
        slab.setValue(SKAttributeValue(float: Float(shard.fromTop ? shard.run : -shard.run)), forAttribute: "a_run")
    }

    /// Where a piece hit at `a` would break, clear of its ends. Nil if it's too small.
    private func weakSpot(_ shard: Shard, near a: CGFloat, across: CGFloat) -> Crack? {
        guard slabs.count < Self.mostSlabs, let f = desktop.dock?.slabFrame else { return nil }
        let least = across * 0.4, sides = [CGFloat(0), 0.25, 0.5, 0.75, 1]
        let lows = sides.map { (shard.left?.place($0) ?? 0) + least }, highs = sides.map { (shard.right?.place($0) ?? max(f.width, f.height)) - least }
        for pull in stride(from: CGFloat(0), to: 1, by: 0.08) {   // too close to an end: move inwards
            let near = min(max(a, lows.max()!), max(highs.min()!, lows.max()!)), at = near + ((lows.max()! + highs.min()!) / 2 - near) * pull
            let crack = Crack(at: at + .random(in: -0.15...0.15) * across, lean: across * .random(in: -0.7...0.7))
            if sides.indices.allSatisfy({ (lows[$0]...max(lows[$0], highs[$0])).contains(crack.place(sides[$0])) }) { return crack }
        }
        return nil
    }

    /// Replaces a piece with its two halves, in the same place and motion.
    private func split(_ slab: SKSpriteNode, _ shard: Shard) {
        let halves = [self.shard(from: shard.left, to: shard.crack), self.shard(from: shard.crack, to: shard.right)].compactMap { $0 }
        guard halves.count == 2, let old = slab.physicsBody, let home = homes.firstIndex(where: { $0.node === slab }) else {
            for node in halves { node.removeFromParent(); shards[node] = nil }
            return
        }
        let back = homes.remove(at: home).position, c = cos(slab.zRotation), s = sin(slab.zRotation), wasFresh = fresh.contains(slab)
        for (node, way) in zip(halves, [-1.0, 1]) {
            let off = CGVector(dx: node.position.x - shard.place.x, dy: node.position.y - shard.place.y)
            let turned = CGVector(dx: c * off.dx - s * off.dy, dy: s * off.dx + c * off.dy), far = max(hypot(off.dx, off.dy), 1)
            homes.append(Home(node: node, position: CGPoint(x: back.x + off.dx, y: back.y + off.dy)))
            node.position = CGPoint(x: slab.position.x + turned.dx, y: slab.position.y + turned.dy)
            node.zRotation = slab.zRotation
            guard let body = node.physicsBody else { continue }
            (body.categoryBitMask, body.collisionBitMask, body.contactTestBitMask) = (old.categoryBitMask, old.collisionBitMask, Category.solid)
            body.isDynamic = true
            body.velocity = CGVector(dx: old.velocity.dx - old.angularVelocity * turned.dy + turned.dx / far * 35,
                                     dy: old.velocity.dy + old.angularVelocity * turned.dx + turned.dy / far * 35)
            body.angularVelocity = old.angularVelocity + way * .random(in: -0.2...0.7)
            slabs.append(node)
            if wasFresh { fresh.append(node) }
        }
        if let held = drag, held.node === slab {   // keep hold of the nearer half
            let p = convert(held.grip, from: slab)
            func distance(_ node: SKSpriteNode) -> CGFloat { let q = node.convert(p, from: self); return abs(q.x) + abs(q.y) }
            let node = distance(halves[0]) < distance(halves[1]) ? halves[0] : halves[1]
            drag = (node, node.convert(p, from: self), held.target)
            node.physicsBody?.angularDamping = 5
        }
        slabs.removeAll { $0 === slab }
        fresh.removeAll { $0 === slab }
        shards[slab] = nil
        slab.removeFromParent()
        if now - lastSnap > 0.15 { lastSnap = now; sound.play(.crack, pan: pan(slab.position.x)) }
    }
}
