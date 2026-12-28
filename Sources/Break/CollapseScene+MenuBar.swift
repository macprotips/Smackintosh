import AppKit
import SpriteKit

/// The menu bar: it snaps in two, and hits knock its items off.
extension CollapseScene {
    /// The smallest hit that shakes a bar's items; less is just a bar settling.
    static let knock: CGFloat = 90

    func buildMenuBar(_ notch: CGRect?) {
        guard let bar = desktop.menuBar else { return }
        let s = desktop.scale, logo = bar.apple?.insetBy(dx: -1, dy: -1).scaled(s)
        // A very long "item" is a menu bar with its own background, which stays whole.
        let whole = CGRect(x: 0, y: 0, width: bar.image.width, height: bar.image.height)
        let glyphs = AlphaMap(bar.image).glyphs(gap: Int(8 * s)).map { $0.insetBy(dx: -s, dy: -s).intersection(whole) }
            .filter { $0.width < size.width * s / 4 && logo?.intersects($0) != true }
        let gap = notch.map { ($0.minX, $0.maxX) } ?? (size.width / 2, size.width / 2)
        let crack = Crack(at: 0, lean: bar.height * .random(in: 0.3...0.6) * (.random() ? 1 : -1))
        for (x0, x1, isLeft) in [(CGFloat(0), gap.0, true), (gap.1, size.width, false)] {
            let frame = CGRect(x: x0, y: 0, width: x1 - x0, height: bar.height)
            guard let image = render(frame.size, { context in
                context.draw(bar.image, in: CGRect(x: -x0, y: 0, width: self.size.width, height: bar.height))
                if isLeft, let a = bar.apple {   // the apple is its own piece
                    context.clear(CGRect(x: a.minX - 1, y: bar.height - a.maxY - 1, width: a.width + 2, height: a.height + 2))
                }
                for g in glyphs.map({ $0.scaled(1 / s) }) { context.clear(CGRect(x: g.minX - x0, y: bar.height - g.maxY, width: g.width, height: g.height)) }
            }) else { continue }
            let node = sprite(image, frame, z: 20)
            if let slab = slab(frame.size, dark: bar.lightText, crack, brokenEdgeOnRight: isLeft) {
                let backing = SKSpriteNode(texture: SKTexture(cgImage: slab), size: frame.size)
                backing.name = "backing"
                backing.zPosition = -0.5
                backing.alpha = 0   // invisible until it breaks
                node.addChild(backing)
            }
            let body = SKPhysicsBody(rectangleOf: CGSize(width: frame.width - 4, height: frame.height - 2))
            // Until it's off its hinge it ignores the walls and the apple.
            tune(body, Category.bar, hits: Category.piece | Category.slab | Category.bar)
            body.density = 0.7
            node.physicsBody = body
            bars.append(node)
            for g in glyphs where frame.contains(g.scaled(1 / s).center) {
                guard let image = bar.image.cropping(to: g) else { continue }
                let item = SKSpriteNode(texture: SKTexture(cgImage: image), size: g.scaled(1 / s).size)
                item.position = CGPoint(x: g.midX / s - frame.midX, y: frame.midY - g.midY / s)
                item.zPosition = 0.5
                node.addChild(item)
                grip[item] = .random(in: 80...900)
            }
        }
        if let a = bar.apple?.insetBy(dx: -1, dy: -1), let glyph = bar.image.cropping(to: a.scaled(desktop.scale).integral) {
            apple = sprite(glyph, a.scaled(desktop.scale).integral.scaled(1 / desktop.scale), z: 30)
        }
    }

    /// One half of the broken menu bar, with its jagged end.
    func slab(_ s: CGSize, dark: Bool, _ crack: Crack, brokenEdgeOnRight right: Bool) -> CGImage? {
        render(s) { context in
            let path = CGMutablePath(), reach = crack.reach
            path.move(to: CGPoint(x: right ? 0 : s.width, y: 0))
            for c in stride(from: CGFloat(0), through: 1, by: 0.02) {
                path.addLine(to: CGPoint(x: right ? s.width + crack.place(c) - reach.upperBound : crack.place(c) - reach.lowerBound, y: s.height * c))
            }
            path.addLine(to: CGPoint(x: right ? 0 : s.width, y: s.height))
            path.closeSubpath()
            context.addPath(path)
            context.clip()
            let tones: [CGFloat] = dark ? [0.27, 0.13] : [0.99, 0.84]
            let colors = tones.map { CGColor(srgbRed: $0, green: $0, blue: $0 + 0.01, alpha: 0.94) } as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s.height), end: .zero, options: [])
            }
            context.addPath(path)
            context.setStrokeColor(CGColor(gray: 1, alpha: dark ? 0.28 : 0.9))
            context.setLineWidth(1.5)
            context.strokePath()
        }
    }

    /// The bar snaps in the middle, swings from its outer corners, then lets go one side at a time.
    func snapMenuBar() {
        guard !bars.isEmpty, !restoring else { return }
        // Wait for windows that are still finding their place.
        if now - collapsedAt < 4, kept.contains(where: { fresh.contains($0) && frame.intersects($0.frame) }) {
            return run(.sequence([.wait(forDuration: 0.15), .run { [weak self] in self?.snapMenuBar() }]))
        }
        sound.play(.crack)
        for (i, bar) in bars.enumerated() {
            guard let body = bar.physicsBody else { continue }
            bar.childNode(withName: "backing")?.run(.fadeIn(withDuration: 0.06))
            let isLeft = bar.position.x < size.width / 2
            // Inset, so the corner clears the side of the screen.
            let hinge = CGPoint(x: isLeft ? 30 : size.width - 30, y: bar.position.y)
            body.isDynamic = true
            body.contactTestBitMask = Category.solid | Category.guest
            let joint = SKPhysicsJointPin.joint(withBodyA: physicsBody!, bodyB: body, anchor: hinge)
            joint.frictionTorque = 0.05
            physicsWorld.add(joint)
            run(.sequence([.wait(forDuration: 0.9 + Double(i) * 0.65), .run { [weak self] in
                guard let self, !self.restoring else { return }
                self.physicsWorld.remove(joint)
                body.collisionBitMask = Category.solid
                self.apple?.physicsBody?.collisionBitMask = Category.solid | Category.fresh
            }]))
        }
    }

    /// A hit knocks items off a bar, most of all those near it. A bar's first one always gets the nearest.
    func shed() {
        defer { knocks = [] }
        var jumps: [SKSpriteNode: CGFloat] = [:]   // how much each bar's motion changed; none if it's only squeezed by the pile
        for bar in bars {
            guard let body = bar.physicsBody else { continue }
            let motion = SIMD3(body.velocity.dx, body.velocity.dy, body.angularVelocity * bar.size.width / 2)   // the last at its ends
            jumps[bar] = motions[bar].map { simd_length(motion - $0) } ?? 0
            motions[bar] = motion
        }
        for (bar, at, impulse) in knocks {
            let force = min(impulse, jumps[bar] ?? 0, 450)   // one slam doesn't strip a bar bare
            guard force > Self.knock else { continue }
            let x = bar.convert(at, from: self).x, hanging = grip.keys.filter { $0.parent === bar }
            if !shaken.contains(bar), let nearest = hanging.min(by: { abs($0.position.x - x) < abs($1.position.x - x) }) { grip[nearest] = 0 }
            shaken.insert(bar)
            for item in hanging {
                grip[item]! -= force * max(0.2, 1 - abs(item.position.x - x) / 300)
                if grip[item]! <= 0 { drop(item, from: bar, by: force) }
            }
        }
    }

    /// Makes fallen items solid once they're clear of the bars.
    func clear() {
        clinging.removeAll { item in
            guard !bars.contains(where: { overlaps(item, $0) }) else { return false }
            harden(item, Category.piece)
            return true
        }
    }

    func drop(_ item: SKSpriteNode, from bar: SKSpriteNode, by force: CGFloat) {
        guard let speed = bar.physicsBody, let home = homes.first(where: { $0.node === bar })?.position else { return }
        grip[item] = nil
        homes.append(Home(node: item, position: CGPoint(x: home.x + item.position.x, y: home.y + item.position.y)))
        item.move(toParent: world)
        item.zPosition = 21
        let body = SKPhysicsBody(rectangleOf: CGSize(width: max(item.size.width - 2, 5), height: max(item.size.height - 2, 5)))
        tune(body, Category.fresh, hits: Category.solid & ~Category.bar)
        body.isDynamic = true
        body.density = 1.5
        item.physicsBody = body
        // It has the bar's speed at that spot, plus a hop away from it, so it lands on top rather than inside.
        let up = 160 + force * .random(in: 0.3...0.55), aside = CGFloat.random(in: -90...90)
        let v = CGVector(dx: speed.velocity.dx - speed.angularVelocity * (item.position.y - bar.position.y), dy: speed.velocity.dy + speed.angularVelocity * (item.position.x - bar.position.x))
        body.velocity = CGVector(dx: v.dx - lastGravity.x * up + lastGravity.y * aside, dy: v.dy - lastGravity.y * up - lastGravity.x * aside)
        body.angularVelocity = .random(in: -5...5)
        items.append(item)
        clinging.append(item)
    }

    /// The point in the real menu bar for a click on a broken piece; nil between items.
    func menuSpot(on node: SKSpriteNode, at p: CGPoint) -> CGPoint? {
        guard let bar = desktop.menuBar, node === apple || bars.contains(node) || items.contains(node), let home = homes.first(where: { $0.node === node }) else { return nil }
        let q = node.convert(p, from: self), x = home.position.x + q.x, s = desktop.scale
        guard hit(node, q) else { return nil }
        if items.contains(node) { return CGPoint(x: home.position.x, y: bar.height / 2) }
        let gone = homes.contains { home in items.contains { $0 === home.node && abs(home.position.x - x) < $0.size.width / 2 + 2 } }
        if gone { return nil }   // this item has dropped off
        let near = CGRect(x: x - 7, y: 0, width: 14, height: bar.height).scaled(s)
        return node === apple || AlphaMap(bar.image).bounds(in: near, threshold: 60) != nil ? CGPoint(x: x, y: bar.height / 2) : nil
    }

    /// Lights up the item whose menu is open, given its place in the menu bar from the top left. Nil puts it out.
    func light(_ item: CGRect?, on node: SKSpriteNode? = nil) {
        world.enumerateChildNodes(withName: "//light") { light, _ in light.run(.sequence([.fadeOut(withDuration: 0.12), .removeFromParent()])) }
        guard let item, let node, let bar = desktop.menuBar, let home = homes.first(where: { $0.node === node }) else { return }
        let isBar = bars.contains(node), height = min(bar.height - 8, 24)
        let size = CGSize(width: isBar ? item.width : node.size.width + 10, height: isBar ? height : node.size.height)
        let light = SKShapeNode(rectOf: size, cornerRadius: size.height / 2)
        light.name = "light"
        light.position.x = isBar ? item.midX - home.position.x : 0
        light.fillColor = SKColor(white: bar.lightText ? 1 : 0, alpha: 0.2)
        light.strokeColor = .clear
        light.zPosition = isBar ? 0.25 : -0.1   // behind the item
        light.alpha = 0
        node.addChild(light)
        light.run(.fadeIn(withDuration: 0.08))
    }
}
