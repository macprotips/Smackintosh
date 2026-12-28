import AppKit
import SpriteKit

/// Displays a painter, and feeds it gravity and the pointer.
final class PainterView: NSView, Show, NSMenuDelegate {
    var gravitySource: () -> SIMD2<Double> = { SIMD2(0, -1) }
    var hint: CollapseScene.Steering?
    var onEscape: (() -> Void)?
    var onFirstFrame: (() -> Void)?
    var onBump: (() -> Void)?
    /// Nothing is left to see.
    var onFinished: (() -> Void)?
    var isDragging: Bool { dragging }
    private var dragging = false, opened: NSMenu?
    private(set) var frameTimes: [Double] = []

    private let painter: any Painter, sound: Sound, metal = CAMetalLayer()
    private let free = DispatchSemaphore(value: 2)   // frames in flight
    private var link: CADisplayLink?, calm = Calm()
    private var last = 0.0, lastDrawn = 0.0, frames = 0, landed = false, hinted = false, restoring = false
    private var pointer = SIMD2<Float>(), speed = SIMD2<Float>(), lastClick = 0.0, lastJolt = 0.0, lastBump = 0.0, clicked = false, hovering = false

    init(_ painter: any Painter, frame: CGRect, scale: CGFloat, sound: Sound) {
        self.painter = painter
        self.sound = sound
        super.init(frame: frame)
        metal.device = painter.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = painter.colorSpace
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)
        layer = metal
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        link?.invalidate()   // a display link retains its target
        link = nil
        guard window != nil else { return }
        pointer = place()
        link = displayLink(target: self, selector: #selector(frame(_:)))
        let most = Float(window?.screen?.framesPerSecond ?? 60)   // 120 on ProMotion
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: most, maximum: most, preferred: most)
        link?.add(to: .main, forMode: .common)
    }

    func begin() { painter.begin() }

    func restore() -> TimeInterval {
        guard !restoring else { return 0 }
        restoring = true
        dragging = false
        opened?.cancelTracking()
        for view in subviews { NSAnimationContext.runAnimationGroup { $0.duration = 0.15; view.animator().alphaValue = 0 } }
        return painter.restore()
    }

    func jolt(_ strength: Double) {
        guard strength > 1.5, painter.time > painter.landing + 1, !restoring,   // carrying the Mac isn't a slap
               CACurrentMediaTime() - lastClick > 0.15, CACurrentMediaTime() - lastJolt > 0.4 else { return }   // never flickers, however fast the taps
        lastJolt = CACurrentMediaTime()
        painter.jolt(strength)
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard free.wait(timeout: .now()) == .success else { return }
        guard let drawable = metal.nextDrawable(), let commands = painter.commands() else { free.signal(); return }
        let passed = last == 0 ? 0 : min(now - last, 1 / 30)
        last = now

        let g = calm.feel(gravitySource(), after: passed) * 2100
        painter.gravity = SIMD2(Float(g.x), Float(g.y))
        let to = place()
        if passed > 0 { speed += ((to - pointer) / Float(passed) - speed) * 0.5 }
        pointer = to
        let fast = simd_length(speed)
        let over = !restoring && !dragging && painter.grabs(at: to) == true
        if over != hovering { hovering = over; if !dragging { (over ? NSCursor.openHand : .arrow).set() } }
        if !restoring { painter.pointer = (to, fast > 4000 ? speed * 4000 / fast : speed, dragging || clicked) }
        clicked = false
        painter.draw(into: drawable.texture, after: passed, commands)
        commands.present(drawable)
        commands.addCompletedHandler { [free, weak self] done in
            free.signal()
            if done.status == .error { DispatchQueue.main.async { self?.onEscape?() } }
        }
        commands.commit()

        if frames > 3, frameTimes.count < 40_000 { frameTimes.append((now - lastDrawn) * 1000) }
        lastDrawn = now
        frames += 1
        if frames == 3 { onFirstFrame?(); onFirstFrame = nil }
        if !landed, !restoring, painter.time >= painter.landing + painter.arrival.1 { landed = true; sound.play(painter.arrival.0) }
        for cue in painter.sounds() { sound.play(cue.kind, pan: cue.pan, volume: cue.volume) }
        if painter.bumped(), now - lastBump > 0.2 { lastBump = now; onBump?() }
        if let at = painter.offerEmptying() { perform(#selector(offer), with: NSValue(point: NSPoint(x: CGFloat(at.x), y: CGFloat(at.y))), afterDelay: 0) }
        if !restoring, painter.finished { onFinished?() }
        if !hinted, !restoring, painter.time > painter.landing + 3.4, let hint { hinted = true; show(hint) }
    }

    private func show(_ hint: CollapseScene.Steering) {
        let size = CGSize(width: 260, height: 200)
        let view = SKView(frame: CGRect(x: (bounds.width - size.width) / 2, y: bounds.height * 0.68 - size.height / 2, width: size.width, height: size.height))
        view.allowsTransparency = true
        let scene = SKScene(size: size)
        scene.backgroundColor = .clear
        let plate = CollapseScene.glyph(hint, scale: metal.contentsScale)
        plate.position = CGPoint(x: size.width / 2, y: size.height / 2)
        scene.addChild(plate)
        view.presentScene(scene)
        addSubview(view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) { [weak view] in view?.removeFromSuperview() }
    }

    // MARK: The pointer

    private func place() -> SIMD2<Float> {
        guard let window else { return pointer }
        let p = window.mouseLocationOutsideOfEventStream
        return SIMD2(Float(p.x), Float(p.y))
    }

    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onEscape?() } }   // as in CollapseScene
    override func mouseDown(with event: NSEvent) { lastClick = CACurrentMediaTime(); dragging = !restoring; clicked = dragging; if painter.grabs(at: place()) != false { NSCursor.closedHand.set() } }
    override func mouseUp(with event: NSEvent) { lastClick = CACurrentMediaTime(); dragging = false; NSCursor.arrow.set() }

    // MARK: The Trash

    /// A right-click, or a click with Control held.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard !restoring, let full = painter.trash(at: place()) else { return nil }
        return trashMenu(full)
    }
    private func trashMenu(_ full: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false
        menu.delegate = self
        let item = menu.addItem(withTitle: "Empty Trash", action: #selector(emptyTrash), keyEquivalent: "")
        item.target = self
        item.isEnabled = full
        return menu
    }
    /// Opens by itself, outside the drawing, which has to go on behind it.
    @objc private func offer(_ at: NSValue) {
        guard !restoring, opened == nil, !dragging, window?.isVisible == true else { return }
        let menu = trashMenu(true)
        menu.popUp(positioning: nil, at: NSPoint(x: at.pointValue.x - menu.size.width / 2, y: at.pointValue.y), in: self)
    }
    func menuWillOpen(_ menu: NSMenu) {
        opened = menu
        dragging = false
        NSCursor.arrow.set()
        window?.level = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue - 1)   // or the menu would open behind it
    }
    func menuDidClose(_ menu: NSMenu) {
        opened = nil
        window?.level = .screenSaver
    }
    @objc private func emptyTrash() { painter.emptyTrash() }
}
