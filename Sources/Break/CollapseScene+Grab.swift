import AppKit
import SpriteKit

/// Picking up, dragging and throwing pieces.
extension CollapseScene {
    /// Change of speed at which a dragged piece gives haptic feedback.
    static let bump = 150.0

    /// The front piece here that can be picked up. A bar half on its hinge can't.
    func piece(at p: CGPoint) -> SKSpriteNode? {
        loose.filter { node in
            guard let body = node.physicsBody, body.isDynamic, body.collisionBitMask & Category.wall != 0 else { return false }
            return hit(node, node.convert(p, from: self))
        }.max { $0.zPosition < $1.zPosition }
    }

    /// Shows an open hand over anything that can be picked up.
    func hover() {
        guard let view, let window = view.window else { return }
        let over = !window.ignoresMouseEvents && piece(at: convertPoint(fromView: view.convert(window.mouseLocationOutsideOfEventStream, from: nil))) != nil
        guard over != hovering else { return }
        hovering = over
        (over ? NSCursor.openHand : .arrow).set()
    }

    func grab(at p: CGPoint) {
        guard !restoring, let node = piece(at: p) else { return select(nil) }
        select(icons.contains(node) ? node : nil)
        drag = (node, node.convert(p, from: self), p)
        node.physicsBody?.angularDamping = 5   // less spin while held
        node.physicsBody?.contactTestBitMask = Category.solid
        NSCursor.closedHand.set()
    }

    func moveGrab(to p: CGPoint) { drag?.target = p }

    /// Lets go; the piece keeps its speed.
    @discardableResult func letGo() -> SKSpriteNode? {
        guard let drag else { return nil }
        self.drag = nil
        drag.node.physicsBody?.angularDamping = 0.25
        if collapsed, shards[drag.node] == nil, !bars.contains(drag.node) { drag.node.physicsBody?.contactTestBitMask = 0 }   // the apple still has to report its landing
        hovering = false
        NSCursor.arrow.set()
        return drag.node
    }

    /// A damped pull on the point where the piece was picked up. Limited, so it can't force through walls or crush the
    /// pile.
    func pull(_ node: SKSpriteNode, by grip: CGPoint, to target: CGPoint) {
        guard let body = node.physicsBody else { return }
        body.isResting = false
        let at = convert(grip, from: node)
        let arm = CGVector(dx: at.x - node.position.x, dy: at.y - node.position.y)
        // Effective mass at that point; off-centre pulls turn it more than they move it.
        let size = node.size, inertia = (size.width * size.width + size.height * size.height) / 12
        let mass = body.mass / (1 + (arm.dx * arm.dx + arm.dy * arm.dy) / inertia)
        let speed = CGVector(dx: body.velocity.dx - body.angularVelocity * arm.dy, dy: body.velocity.dy + body.angularVelocity * arm.dx)
        var wanted = CGVector(dx: (target.x - at.x) * 26, dy: (target.y - at.y) * 26)
        let slow = min(1, 3200 / max(hypot(wanted.dx, wanted.dy), 1))
        wanted.dx *= slow; wanted.dy *= slow
        // Forces are in points, gravity in metres of 150 points.
        var push = CGVector(dx: (wanted.dx - speed.dx) * 60, dy: (wanted.dy - speed.dy) * 60)
        let limit = min(1, 45000 / max(hypot(push.dx, push.dy), 1))
        push.dx = (push.dx * limit - physicsWorld.gravity.dx * 150) * mass
        push.dy = (push.dy * limit - physicsWorld.gravity.dy * 150) * mass
        body.applyForce(push, at: at)
    }

    /// Hit test in the piece's own space, with a minimum size for small pieces.
    func hit(_ node: SKSpriteNode, _ q: CGPoint) -> Bool { abs(q.x) < max(node.size.width / 2, 11) && abs(q.y) < max(node.size.height / 2, 11) }

    func select(_ node: SKSpriteNode?) {
        selected?.colorBlendFactor = 0
        node?.color = .black
        node?.colorBlendFactor = 0.35
        selected = node
    }
}
