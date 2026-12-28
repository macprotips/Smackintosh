import SpriteKit
import simd

/// Real windows opened in front of the pieces. They're solid: pieces land on them, slide off and get pushed around.
extension CollapseScene {
    /// Where the windows are now, from the bottom left. Called every frame.
    func hold(_ frames: [CGWindowID: CGRect]) {
        for (id, block) in blocks where frames[id] == nil {
            block.removeFromParent()
            blocks[id] = nil
            stir()
        }
        for (id, frame) in frames {
            if let copy = copies.removeValue(forKey: id) { remove(copy) }   // the real one is back
            if blocks[id]?.size != frame.size {
                blocks[id]?.removeFromParent()
                let block = SKSpriteNode(color: .clear, size: frame.size), body = SKPhysicsBody(rectangleOf: frame.size)
                tune(body, Category.guest, hits: 0)   // nothing moves it
                body.isDynamic = true
                body.affectedByGravity = false
                body.allowsRotation = false
                body.linearDamping = 0
                block.position = frame.center
                block.physicsBody = body
                addChild(block)
                blocks[id] = block
                stir()
            }
            aims[id] = frame.center
        }
    }

    /// Carries the windows' bodies along, and decides which pieces they touch.
    func moveGuests(after passed: TimeInterval) {
        guard !blocks.isEmpty || touching else { return }
        for (id, block) in blocks {
            guard let spot = aims[id] else { continue }
            let off = CGVector(dx: spot.x - block.position.x, dy: spot.y - block.position.y)
            if hypot(off.dx, off.dy) > 400 { block.position = spot }
            // Moved by its speed, so it pushes pieces instead of appearing inside them.
            let v = 1 / max(passed, 1 / 120)
            block.physicsBody?.velocity = hypot(off.dx, off.dy) > 400 ? .zero : CGVector(dx: off.dx * v, dy: off.dy * v)
            if hypot(off.dx, off.dy) > 0.5 { stir() }
        }
        touching = false
        for node in loose {
            guard let body = node.physicsBody, body.isDynamic, body.collisionBitMask & Category.wall != 0, body.joints.isEmpty else { continue }
            let touches = body.collisionBitMask & Category.guest != 0
            // What a window opens on top of stays behind it until it's clear; so does what gets squeezed into it.
            let should = !blocks.isEmpty && !blocks.values.contains { block in
                touches ? block.frame.insetBy(dx: 12, dy: 12).contains(node.position) : overlaps(node, block)
            }
            if should { touching = true }
            guard touches != should else { continue }
            body.collisionBitMask = should ? body.collisionBitMask | Category.guest : body.collisionBitMask & ~Category.guest
            renew(node)
        }
    }

    /// Like an icon bouncing in the Dock.
    func hop() {
        guard let waiting, !calm, now > nextHop, waiting !== drag?.node, let body = waiting.physicsBody, body.isDynamic else { return }
        nextHop = now + 0.75
        body.isResting = false
        let up = -lastGravity / max(simd_length(lastGravity), 0.3)
        body.velocity = CGVector(dx: up.x * 430, dy: up.y * 430)
    }

    /// Takes a piece out for good.
    func remove(_ node: SKSpriteNode) {
        if drag?.node === node { letGo() }
        if selected === node { select(nil) }
        for list in [\CollapseScene.icons, \.kept, \.windows, \.fresh, \.tiles] { self[keyPath: list].removeAll { $0 === node } }
        homes.removeAll { $0.node === node }
        elements[node] = nil
        node.physicsBody = nil
        node.removeAllActions()
        node.run(.sequence([.group([.fadeOut(withDuration: 0.2), .scale(to: 0.94, duration: 0.2)]), .removeFromParent()]))
    }

    /// Wakes the pile.
    private func stir() { for node in loose { node.physicsBody?.isResting = false } }
}
