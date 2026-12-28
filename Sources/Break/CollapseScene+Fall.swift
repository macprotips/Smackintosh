import AppKit
import SpriteKit

/// The apple, the crash, and the way back.
extension CollapseScene {
    /// Seconds after impact by which the remaining windows are clear of each other.
    private static let windowsSpread = 1.35

    /// The menu bar's apple falls, and its landing brings everything else down.
    func begin() {
        cover?.run(.sequence([.fadeOut(withDuration: 0.4), .removeFromParent()]))
        cover = nil
        let fallback = SKAction.run { [weak self] in self?.collapse(from: nil) }
        guard let apple else { return run(.sequence([.wait(forDuration: 0.6), fallback])) }

        let wobble = SKAction.sequence([10, -10, 14, -14, 18, -8].map { .rotate(toAngle: $0 * .pi / 180, duration: 0.13) })
        apple.run(.sequence([.wait(forDuration: 0.5), wobble, .run { [weak self] in self?.releaseApple() }]))
        run(.sequence([.wait(forDuration: 4), fallback]))   // in case it never lands, e.g. upside down
    }

    private func releaseApple() {
        guard let apple, !restoring else { return }
        let body = SKPhysicsBody(circleOfRadius: apple.size.width * 0.44)
        tune(body, Category.apple, hits: Category.wall | Category.piece | Category.fresh | Category.slab)
        body.contactTestBitMask = Category.wall | Category.fresh | Category.slab
        body.isDynamic = true
        body.restitution = 0.45
        body.density = 3
        apple.physicsBody = body
        body.angularVelocity = -4
    }

    func collapse(from impact: CGPoint?) {
        guard !collapsed, !restoring else { return }
        collapsed = true
        collapsedAt = now
        let origin = impact ?? CGPoint(x: size.width / 2, y: 0)
        sound.play(.thud, pan: pan(origin.x))
        if !calm { shake() }

        // The Dock holds until something falls on it. With nothing to fall, or a Mac on its side, it goes by itself.
        let up = CGVector(dx: -lastGravity.x, dy: -lastGravity.y)
        run(.sequence([.wait(forDuration: icons.isEmpty && kept.isEmpty && windows.isEmpty ? 0.3 : 1.5), .run { [weak self] in self?.breakDock(at: origin) }]))
        // Windows follow a little later, once the icons are out of the way.
        for node in kept {
            guard let spot = spotFor[node] else { continue }
            let delay = 0.55 + min(0.25, hypot(node.position.x - origin.x, node.position.y - origin.y) / 5000)
            let time = Self.windowsSpread - delay
            if !calm {
                let rattle = [0.008, -0.007, 0.005, -0.004, 0].map { SKAction.rotate(toAngle: $0, duration: 0.05) }
                node.run(.sequence([.wait(forDuration: delay * 0.12)] + rattle))
            }
            node.run(.sequence([.wait(forDuration: delay), .run { [weak self, weak node] in
                guard let node else { return }
                node.physicsBody?.isDynamic = true
                self?.toss(node, to: spot, in: time)
            }]))
        }
        // The shock spreads out from the impact.
        for (i, window) in windows.enumerated() {
            release(window, after: 0.1 + Double(i) * min(0.09, 1 / Double(windows.count)), spin: .random(in: -0.5...0.5))
            window.run(.sequence([.wait(forDuration: 2.5), .fadeOut(withDuration: 0.4)]))   // a flat Mac has no "down" to slide to
        }
        let start = windows.isEmpty && kept.isEmpty ? 0.1 : 0.4
        for icon in icons {
            let distance = hypot(icon.position.x - origin.x, icon.position.y - origin.y)
            // A random lift and push, or they'd stack up like crates.
            let side: CGFloat = (icon.position.x - origin.x) * up.dy - (icon.position.y - origin.y) * up.dx < 0 ? -1 : 1
            let v = CGFloat.random(in: 60...170), s = CGFloat.random(in: -50...130) * side
            release(icon, after: start + distance / 2600 + .random(in: 0...0.12), spin: .random(in: -2.8...2.8),
                    velocity: CGVector(dx: up.dx * v + up.dy * s, dy: up.dy * v - up.dx * s))
        }
        run(.sequence([.wait(forDuration: kept.isEmpty ? start + 0.75 : Self.windowsSpread + 0.3), .run { [weak self] in self?.snapMenuBar() }]))
        run(.sequence([.wait(forDuration: 3.4), .run { [weak self] in if let self, let hint { show(hint) } }]))
    }

    /// Throws a piece so that it passes `spot` after `time`, whatever the gravity.
    private func toss(_ node: SKNode, to spot: CGPoint, in time: Double) {
        let g = physicsWorld.gravity, half = CGFloat(time / 2 * 150)
        node.physicsBody?.velocity = CGVector(dx: (spot.x - node.position.x) / time - g.dx * half, dy: (spot.y - node.position.y) / time - g.dy * half)
        node.physicsBody?.angularVelocity = -node.zRotation / time + .random(in: -0.03...0.03)
        tossed[node, default: 0] += 1
    }

    func release(_ node: SKNode, after delay: TimeInterval, spin: CGFloat, velocity: CGVector = .zero) {
        node.run(.sequence([.wait(forDuration: delay), .run { [weak node] in
            node?.physicsBody?.isDynamic = true
            node?.physicsBody?.angularVelocity = spin
            node?.physicsBody?.velocity = velocity
        }]))
    }

    func shake() {
        let steps = (0..<7).map { i -> SKAction in
            let size = 7 * (1 - CGFloat(i) / 7)
            return .move(to: CGPoint(x: .random(in: -size...size), y: .random(in: -size...size)), duration: 0.035)
        }
        world.run(.sequence(steps + [.move(to: .zero, duration: 0.03)]))
    }

    /// A slap on the Mac: everything jumps. `strength` runs from 1 to 2.5.
    func jolt(_ strength: Double) {
        // Not during the first crash, nor from a trackpad click.
        guard collapsed, !restoring, now - collapsedAt > 1, now - lastTouch > 0.15 else { return }
        if !calm { shake() }
        let up = CGVector(dx: -lastGravity.x, dy: -lastGravity.y)
        for node in loose where node !== drag?.node {
            guard let body = node.physicsBody, body.isDynamic else { continue }
            let v = strength * .random(in: 260...420), s = strength * .random(in: -110...110), spin = strength * min(1.8, 120 / hypot(node.size.width, node.size.height))
            body.velocity.dx += up.dx * v - up.dy * s
            body.velocity.dy += up.dy * v + up.dx * s
            body.angularVelocity += .random(in: -spin...spin)
        }
    }

    /// Sends everything home. Returns how long that takes.
    func restore() -> TimeInterval {
        guard !restoring else { return 0 }
        restoring = true
        drag = nil
        NSCursor.arrow.set()
        select(nil)
        light(nil)
        removeAllActions()
        physicsWorld.removeAllJoints()
        if let plate = childNode(withName: "hint") {
            plate.removeAllActions()   // it may still be fading in
            plate.run(.fadeOut(withDuration: 0.15))
        }
        world.removeAllActions()
        world.position = .zero

        func fly(_ node: SKNode, to position: CGPoint, after delay: TimeInterval) {
            node.removeAllActions()
            node.physicsBody = nil
            let move = SKAction.move(to: position, duration: 0.6), turn = SKAction.rotate(toAngle: 0, duration: 0.6, shortestUnitArc: true)
            for action in [move, turn] {   // slight overshoot
                action.timingFunction = { t in let u = t - 1; return 1 + 2.2 * u * u * u + 1.2 * u * u }
            }
            node.run(.sequence([.wait(forDuration: delay), .group([move, turn, .fadeIn(withDuration: 0.25)])]))
        }
        for home in homes { fly(home.node, to: home.position, after: .random(in: 0...0.22)) }
        dockStill?.run(desktop.dock?.hides == true ? .fadeOut(withDuration: 0.2) : .sequence([.wait(forDuration: 0.65), .fadeIn(withDuration: 0.2)]))
        for bar in bars { bar.childNode(withName: "backing")?.run(.sequence([.wait(forDuration: 0.65), .fadeOut(withDuration: 0.2)])) }
        return 0.95
    }

    // MARK: Settling

    /// Makes each window and Dock piece solid once it's clear of what it started on.
    func settle() {
        guard collapsed, !fresh.isEmpty else { return }
        let age = now - collapsedAt
        let waiting = Set(fresh), windows = Set(kept)
        var solidWindows = kept.filter { !waiting.contains($0) }, solidTiles = tiles.filter { !waiting.contains($0) }
        let icons = self.icons + bars
        fresh.removeAll { node in
            guard let body = node.physicsBody, body.isDynamic, age > Self.windowsSpread - 0.03 || !windows.contains(node) else { return false }
            let isSlab = body.categoryBitMask == Category.slab, isWindow = windows.contains(node)
            let others = icons + solidWindows + (isSlab ? [] : slabs + solidTiles) + (isWindow ? [apple].compactMap { $0 } : [])
            if isWindow {   // on its spot: stop moving sideways
                let g = lastGravity / max(simd_length(lastGravity), 0.3), down = body.velocity.dx * g.x + body.velocity.dy * g.y
                body.velocity = CGVector(dx: body.velocity.dx * 0.8 + g.x * down * 0.2, dy: body.velocity.dy * 0.8 + g.y * down * 0.2)
            }
            let stuck = isWindow && !frame.insetBy(dx: -4, dy: -4).contains(node.frame) || others.contains { overlaps(node, $0) }
            if stuck, isWindow || age < 3 {   // a window that never clears falls off the screen
                // Its spot was taken: throw it again.
                if isWindow, tossed[node]! < 3, let spot = spotFor[node], hypot(node.position.x - spot.x, node.position.y - spot.y) > size.height * 0.4 {
                    toss(node, to: spot, in: 0.75)
                }
                // It fell back before it was clear: another hop.
                if !isSlab, !isWindow, age > 0.5, abs(body.velocity.dx) + abs(body.velocity.dy) < 60, node !== drag?.node {
                    body.velocity = CGVector(dx: -lastGravity.x * 620 + .random(in: -90...90), dy: -lastGravity.y * 620)
                }
                return false
            }
            if isWindow { solidWindows.append(node) } else if !isSlab { solidTiles.append(node) }
            if isWindow {
                body.linearDamping = 0.1
                body.angularVelocity += .random(in: -0.5...0.5)   // avoids tidy columns
            }
            harden(node, isSlab ? Category.slab : Category.piece)
            return true
        }
    }

    func overlaps(_ a: SKSpriteNode, _ b: SKSpriteNode) -> Bool {
        guard a.frame.intersects(b.frame) else { return false }
        func reaches(_ a: SKSpriteNode, into b: SKSpriteNode) -> Bool {
            let s = a.size, t = b.size
            for u in [-0.45, 0, 0.45] {
                for v in [-0.45, 0, 0.45] {
                    let p = b.convert(CGPoint(x: s.width * u, y: s.height * v), from: a)
                    if abs(p.x) < t.width / 2 - 1, abs(p.y) < t.height / 2 - 1 { return true }
                }
            }
            return false
        }
        return reaches(a, into: b) || reaches(b, into: a)
    }

    /// Makes a piece collide with everything.
    func harden(_ node: SKNode, _ category: UInt32) {
        node.physicsBody?.categoryBitMask = category
        node.physicsBody?.collisionBitMask = Category.solid
        renew(node)
    }

    /// Takes the body off and puts it back, because one in contact ignores changed masks.
    func renew(_ node: SKNode) {
        guard let body = node.physicsBody else { return }
        let velocity = body.velocity, spin = body.angularVelocity
        node.physicsBody = nil
        node.physicsBody = body
        body.velocity = velocity
        body.angularVelocity = spin
    }
}
