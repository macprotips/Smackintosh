import AppKit
import CoreImage
import SpriteKit

/// The Break style: the desktop as physical pieces. The first frame matches the real screen.
final class CollapseScene: SKScene, SKPhysicsContactDelegate {
    enum Category {
        static let wall: UInt32 = 1, piece: UInt32 = 2, apple: UInt32 = 4, window: UInt32 = 8, fresh: UInt32 = 16, bar: UInt32 = 32, slab: UInt32 = 64, guest: UInt32 = 128
        static let solid = wall | piece | apple | bar | slab
    }

    enum Steering { case tilt, pointer }

    struct Home { let node: SKNode; let position: CGPoint }

    // MARK: Set by the app

    /// Gravity in g, read every frame.
    var gravitySource: () -> SIMD2<Double> = { SIMD2(0, -1) }
    /// How to steer, shown as an animated glyph a few seconds in; nil shows nothing.
    var hint: Steering?
    var onFirstFrame: (() -> Void)?
    /// A piece's real item was opened or right-clicked; the text is the accessibility action.
    var onOpen: ((SKSpriteNode, AXUIElement, String) -> Void)?
    /// The space bar was pressed with this icon selected.
    var onPreview: ((AXUIElement) -> Void)?
    /// The real windows in front of the pieces, from the bottom left. Read every frame.
    var windowSource: () -> [CGWindowID: CGRect] = { [:] }
    /// The piece whose app is on its way. It hops until then.
    var waiting: SKSpriteNode?, nextHop = 0.0
    /// A menu or status item was clicked, at this point in the menu bar (top-left origin).
    var onMenu: ((SKSpriteNode, CGPoint) -> Void)?
    var onEscape: (() -> Void)?
    /// The dragged piece hit something.
    var onBump: (() -> Void)?

    // MARK: Pieces

    let desktop: Desktop
    let sound: Sound
    let world = SKNode()
    var homes: [Home] = []
    var icons: [SKSpriteNode] = [], bars: [SKSpriteNode] = [], tiles: [SKSpriteNode] = [], slabs: [SKSpriteNode] = []
    var apple: SKSpriteNode?, dockStill: SKSpriteNode?
    /// The whole screen as it was, until things start to move: some details can't be put back together exactly.
    var cover: SKSpriteNode?
    /// Windows that join the pile, and windows that fall off the screen for lack of room.
    var kept: [SKSpriteNode] = [], windows: [SKSpriteNode] = []
    var leaving: [Desktop.Window] = []
    /// Where each kept window is thrown first, and how often it has been thrown.
    var spotFor: [SKNode: CGPoint] = [:], tossed: [SKNode: Int] = [:]
    /// Menu bar items still attached to a bar, how hard a hit each can still take, and the bars' hits since the last frame.
    var grip: [SKSpriteNode: CGFloat] = [:], knocks: [(bar: SKSpriteNode, at: CGPoint, force: CGFloat)] = [], shaken: Set<SKSpriteNode> = [], motions: [SKSpriteNode: SIMD3<Double>] = [:]
    var items: [SKSpriteNode] = [], clinging: [SKSpriteNode] = []
    /// State of each Dock piece, and the hits since the last frame.
    var shards: [SKSpriteNode: Shard] = [:], blows: [(slab: SKSpriteNode, at: CGPoint, force: CGFloat)] = []
    lazy var glass = glassShader()
    let fall = SKUniform(name: "u_fall", vectorFloat3: SIMD3(0, 0, 1))
    /// Pieces that still overlap what they started on. They pass through things until they're clear.
    var fresh: [SKSpriteNode] = []
    /// The real items behind the pieces, for opening them.
    var elements: [SKNode: AXUIElement] = [:]
    /// Real windows opened during the drop: their bodies and where they should be. `copies` are the pieces made from them.
    var blocks: [CGWindowID: SKSpriteNode] = [:], aims: [CGWindowID: CGPoint] = [:], copies: [CGWindowID: SKSpriteNode] = [:], touching = false
    /// Everything that can be grabbed and has to stay on screen.
    var loose: [SKSpriteNode] { icons + bars + items + tiles + slabs + kept + [apple].compactMap { $0 } }

    // MARK: State

    let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var collapsed = false, dockBroken = false, restoring = false
    var now = 0.0, collapsedAt = 0.0
    var lastGravity = SIMD2<Double>(0, -1)
    var frames = 0
    private var lastFrame = 0.0
    /// Frame times in ms, printed by `--drop`.
    private(set) var frameTimes: [Double] = []
    var drag: (node: SKSpriteNode, grip: CGPoint, target: CGPoint)?   // grip is in the node's own space
    var isDragging: Bool { drag != nil }
    var selected: SKSpriteNode?
    var press = (point: CGPoint.zero, time: 0.0)
    var lastBump = 0.0, lastTouch = 0.0, lastSnap = 0.0
    var hovering = false

    // MARK: Building

    init(desktop: Desktop, notch: CGRect?, sound: Sound) {
        self.desktop = desktop
        self.sound = sound
        super.init(size: desktop.size)
        backgroundColor = .black
        physicsWorld.contactDelegate = self
        addChild(world)

        let wallpaper = SKSpriteNode(texture: SKTexture(cgImage: desktop.wallpaper), size: size)
        wallpaper.position = CGPoint(x: size.width / 2, y: size.height / 2)
        wallpaper.zPosition = -10
        addChild(wallpaper)

        physicsBody = wall(SKPhysicsBody(edgeLoopFrom: CGRect(origin: .zero, size: size)))
        if let notch {
            let node = SKNode()
            node.position = flip(notch).center
            node.physicsBody = wall(SKPhysicsBody(rectangleOf: notch.size))
            node.physicsBody?.isDynamic = false
            addChild(node)
        }
        buildIcons()
        buildWindows()
        buildDock()
        buildMenuBar(notch)
        fresh += kept
        if let picture = desktop.picture {
            let node = SKSpriteNode(texture: SKTexture(cgImage: picture), size: size)
            node.position = CGPoint(x: size.width / 2, y: size.height / 2)
            node.zPosition = 100
            addChild(node)
            cover = node
        }
        // A Dock that was hidden slides back past its screen edge.
        var away = CGVector.zero
        if let dock = desktop.dock, dock.hides {
            let f = dock.frame
            away = dock.slabFrame.width > dock.slabFrame.height ? CGVector(dx: 0, dy: f.minY - size.height - 8)
                : CGVector(dx: f.midX < size.width / 2 ? -f.maxX - 8 : size.width - f.minX + 8, dy: 0)
        }
        let hiding = Set(tiles + slabs)
        homes = (loose + windows).map { node in
            let p = node.position
            return Home(node: node, position: hiding.contains(node) ? CGPoint(x: p.x + away.dx, y: p.y + away.dy) : p)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// A break line across the Dock or menu bar: slanted, slightly bowed, a little rough. Both sides share it.
    struct Crack {
        let at: CGFloat, lean: CGFloat
        var bow = CGFloat.random(in: -4...4), seed = CGFloat.random(in: 0...20)

        /// Position along the break; `c` runs from 0 to 1 across. Must match `crackAt` in the shader.
        func place(_ c: CGFloat) -> CGFloat {
            at + lean * (c - 0.5) + bow * 4 * c * (1 - c) + 0.5 * sin(c * 7 + seed) + 0.12 * sin(c * 19 + seed * 1.7) + 0.07 * sin(c * 61 + seed * 3.1)
        }
        var reach: ClosedRange<CGFloat> {
            let all = stride(from: CGFloat(0), through: 1, by: 0.05).map(place)
            return all.min()!...all.max()!
        }
    }

    /// A true 1 g per 150 points looks too slow; 14 feels right.
    static let gravity = 14.0

    // MARK: Every frame

    override func update(_ currentTime: TimeInterval) {
        let passed = currentTime - now
        now = currentTime
        guard !restoring else { return }
        let g = gravitySource()
        if frames == 0 || simd_distance(g, lastGravity) > 0.015 {   // setting it unconditionally keeps a settled pile awake
            lastGravity = g
            physicsWorld.gravity = CGVector(dx: g.x * Self.gravity, dy: g.y * Self.gravity)
            for node in loose { node.physicsBody?.isResting = false }
        }
        strikeDock(within: passed)
        settle()
        clear()
        hold(windowSource())
        moveGuests(after: passed)
        hop()
        if let window = windows.first, let home = homes.first(where: { $0.node === window }) {
            fall.vectorFloat3Value = SIMD3(Float(window.position.x - home.position.x), Float(window.position.y - home.position.y), Float(window.alpha))
        }
        if let drag { pull(drag.node, by: drag.grip, to: drag.target) } else { hover() }
    }

    override func didSimulatePhysics() {
        if collapsed, !restoring { damage(); shed() }
        // Brings back anything a violent shake pushed through a wall.
        for node in loose where node.physicsBody != nil && node.physicsBody!.collisionBitMask != 0 && !frame.insetBy(dx: -60, dy: -60).contains(node.position) {
            node.position = CGPoint(x: min(max(node.position.x, 60), size.width - 60), y: min(max(node.position.y, 60), size.height - 60))
            node.physicsBody?.velocity = .zero
        }
        // Stops what fell off the screen.
        let near = frame.insetBy(dx: -size.width, dy: -size.height)
        for node in windows + kept where node.physicsBody?.collisionBitMask == 0 && !near.contains(node.position) { node.physicsBody = nil }
    }

    override func didFinishUpdate() {
        let now = CACurrentMediaTime()
        if frames > 3, frameTimes.count < 40_000 { frameTimes.append((now - lastFrame) * 1000) }
        lastFrame = now
        for slab in slabs {   // the glass shader samples what's behind each piece
            slab.setValue(SKAttributeValue(vectorFloat3: SIMD3(Float(slab.position.x), Float(slab.position.y), Float(slab.zRotation))), forAttribute: "a_place")
        }
        frames += 1
        if frames == 3 { onFirstFrame?(); onFirstFrame = nil }
    }

    func didBegin(_ contact: SKPhysicsContact) {   // sent for the apple, Dock pieces, the menu bar and the dragged piece
        if !collapsed, contact.contactPoint.y < size.height - 60 { collapse(from: contact.contactPoint) }
        for body in [contact.bodyA, contact.bodyB] {
            guard collapsed, let node = body.node as? SKSpriteNode else { continue }
            let force = contact.collisionImpulse / body.mass   // bodies can't be changed in here
            if dockBroken, shards[node] != nil, force > Self.blow { blows.append((node, contact.contactPoint, force)) }
            if bars.contains(node), force > Self.knock { knocks.append((node, contact.contactPoint, force)) }
        }
        guard let node = drag?.node, contact.bodyA.node === node || contact.bodyB.node === node, let mass = node.physicsBody?.mass,
              contact.collisionImpulse / mass > Self.bump else { return }
        if now - lastBump > 0.2 { onBump?() }   // one bump, not a string of them
        lastBump = now
        lastTouch = now
    }

    // MARK: Input

    /// Backs up the Esc hot key; other keys are swallowed.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() }
        if event.keyCode == 49, !event.isARepeat, !restoring, let selected, let element = elements[selected] { onPreview?(element) }
    }

    override func rightMouseDown(with event: NSEvent) {
        lastTouch = now
        guard !restoring, drag == nil, let node = piece(at: event.location(in: self)) else { return select(nil) }
        select(icons.contains(node) ? node : nil)
        if let element = elements[node] { onOpen?(node, element, kAXShowMenuAction) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
        press = (event.location(in: self), event.timestamp)
        lastTouch = now
        grab(at: press.point)
    }

    override func mouseDragged(with event: NSEvent) { moveGrab(to: event.location(in: self)) }

    override func mouseUp(with event: NSEvent) {
        lastTouch = now
        let taken = letGo(), p = event.location(in: self)
        guard hypot(p.x - press.point.x, p.y - press.point.y) < 5, event.timestamp - press.time < 0.4 else { return }
        // The attached menu bar can be clicked, though not dragged.
        if let spot = (taken.map { [$0] } ?? bars).lazy.compactMap({ bar in self.menuSpot(on: bar, at: p).map { (bar, $0) } }).first { onMenu?(spot.0, spot.1); return }
        guard let node = taken, let element = elements[node] else { return }
        // As on the real desktop: one click in the Dock, two on an icon.
        if tiles.contains(node) { onOpen?(node, element, kAXPressAction) }
        else if event.clickCount == 2 { onOpen?(node, element, "AXOpen") }
    }

    // MARK: Helpers

    func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

    func wall(_ body: SKPhysicsBody) -> SKPhysicsBody {
        body.categoryBitMask = Category.wall
        body.friction = 0.6
        return body
    }

    func sprite(_ image: CGImage, _ frame: CGRect, z: CGFloat) -> SKSpriteNode {
        let node = SKSpriteNode(texture: SKTexture(cgImage: image), size: frame.size)
        node.position = flip(frame).center
        node.zPosition = z
        world.addChild(node)
        return node
    }

    func tune(_ body: SKPhysicsBody, _ category: UInt32, hits: UInt32) {
        body.isDynamic = false
        body.categoryBitMask = category
        body.collisionBitMask = hits
        body.restitution = 0.22
        body.friction = 0.45
        body.angularDamping = 0.25
        body.usesPreciseCollisionDetection = true
    }

    func render(_ points: CGSize, _ draw: (CGContext) -> Void) -> CGImage? { Self.render(points, scale: desktop.scale, draw) }

    static func render(_ points: CGSize, scale s: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(points.width * s), height: Int(points.height * s), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: s, y: s)
        draw(context)
        return context.makeImage()
    }

    func pan(_ x: CGFloat) -> Double { Double(x / size.width) * 2 - 1 }
}
