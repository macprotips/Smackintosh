import AppKit
import ScreenCaptureKit

/// Shows other apps' real windows and menus in the middle of a drop. The overlay stays above everything, with an opening
/// cut out over each, through which it can be clicked. A plain sheet of wallpaper right behind them hides the desktop.
@MainActor final class Guest: NSObject {
    /// An opening. `cover` hides the window until it fades out; `shade` is the window's shadow.
    private struct Pane {
        var frame: CGRect, before: CGRect, shape: Shape, measured: CGSize
        let kind: Kind, cover = CAShapeLayer(), shade = CALayer()
        var visible: CGRect { shape.visible(in: frame) }
    }
    /// A window's rounded corners and see-through margins, in points.
    private struct Shape {
        var radius: CGFloat = 12, margins = NSEdgeInsetsZero
        func visible(in f: CGRect) -> CGRect {
            CGRect(x: f.minX + margins.left, y: f.minY + margins.bottom, width: max(f.width - margins.left - margins.right, 1), height: max(f.height - margins.top - margins.bottom, 1))
        }
    }
    /// Palettes and pop-ups float: they aren't solid.
    private enum Kind { case window, floating, menu }

    private let overlay: NSWindow, keep: CGRect?, curtain: NSPanel
    private let mask = CALayer(), around = CAShapeLayer()
    private var panes: [CGWindowID: Pane] = [:], measuring: Set<CGWindowID> = []
    private var link: CADisplayLink?, ticks = 0, seen = false
    /// Whether the pointer was over a window that shows when the button went down.
    private var inWindow = false
    /// The apps whose windows show.
    var owners: Set<pid_t>
    /// While a menu is open: the windows there were before. Whatever app a menu belongs to, it shows because it's new.
    private(set) var older: Set<CGWindowID>?
    private var menuSeen = 0
    var menuCame: Bool { menuSeen > 0 }
    /// The last window was closed.
    var onEmpty: (() -> Void)?
    /// The menu was closed; false if none ever came.
    private var onMenuClosed: ((Bool) -> Void)?
    private var menuDue = Date.distantFuture

    /// The ordinary windows, from the bottom left.
    var solid: [CGWindowID: CGRect] { panes.filter { $0.value.kind == .window }.mapValues(\.visible) }
    /// Whether a window is open right now, not as of the last frame.
    var hasWindow: Bool { windows().values.contains { $0.kind == .window } }

    /// `keep` is a part of the overlay that windows go behind: the Dock, from the bottom left.
    init(over overlay: NSWindow, owners: Set<pid_t>, wallpaper: CGImage, keep: CGRect?, below window: CGWindowID?, level: NSWindow.Level) {
        (self.overlay, self.owners, self.keep) = (overlay, owners, keep)
        curtain = NSPanel(contentRect: overlay.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        curtain.level = level
        curtain.collectionBehavior = overlay.collectionBehavior
        curtain.isReleasedWhenClosed = false
        curtain.hidesOnDeactivate = false
        curtain.animationBehavior = .none
        curtain.hasShadow = false
        curtain.contentView?.wantsLayer = true
        curtain.contentView?.layer?.contents = wallpaper
        if let window { curtain.order(.below, relativeTo: Int(window)) } else { curtain.orderFrontRegardless() }

        guard let view = overlay.contentView, let layer = view.layer else { return }
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        mask.frame = view.bounds
        around.fillRule = .evenOdd
        mask.addSublayer(around)
        layer.mask = mask
        redraw()
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    /// Lets a menu show that is about to open.
    func expectMenu(besides older: Set<CGWindowID>, within seconds: Double = 1.5, closed: @escaping (Bool) -> Void) {
        (self.older, menuSeen, menuDue, onMenuClosed) = (older, 0, Date(timeIntervalSinceNow: seconds), closed)
    }

    func forgetMenu() { (older, onMenuClosed) = (nil, nil) }

    /// Takes the wallpaper away and keeps the windows showing while the desktop is put back.
    func leave() {
        curtain.orderOut(nil)
        (onEmpty, onMenuClosed, older) = (nil, nil, nil)
    }

    func close() {
        leave()
        link?.invalidate()
        link = nil
        for pane in panes.values { pane.shade.removeFromSuperlayer() }
        overlay.contentView?.layer?.mask = nil
        overlay.isOpaque = true
        overlay.backgroundColor = .black
        overlay.ignoresMouseEvents = false
    }

    /// The windows and menus to show, in the overlay's coordinates. All are in front of the curtain.
    private func windows() -> [CGWindowID: (frame: CGRect, kind: Kind)] {
        let corner = overlay.frame.origin, top = NSScreen.screens.first?.frame.maxY ?? 0, all = CGRect(origin: .zero, size: overlay.frame.size)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(curtain.windowNumber)) as? [[String: Any]] ?? []
        return list.reduce(into: [:]) { found, w in
            guard let owner = w[kCGWindowOwnerPID as String] as? pid_t, let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let level = w[kCGWindowLayer as String] as? Int, level >= curtain.level.rawValue, level < overlay.level.rawValue,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.5,
                  let box = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: box), min(r.width, r.height) > 20 else { return }
            let frame = CGRect(x: r.minX - corner.x, y: top - r.maxY - corner.y, width: r.width, height: r.height)
            guard frame.intersects(all) else { return }
            let known = owners.contains(owner), floating = level > curtain.level.rawValue
            if let older, !older.contains(id), !known || floating, !["Window Server", "Notification Center"].contains(w[kCGWindowOwnerName as String] as? String) { found[id] = (frame, .menu) }
            else if known { found[id] = (frame, floating ? .floating : .window) }
        }
    }

    @objc private func tick() {
        ticks += 1
        let now = curtain.isVisible ? windows() : panes.mapValues { ($0.frame, $0.kind) }
        var changed = false
        for (id, pane) in panes where now[id] == nil {
            pane.shade.removeFromSuperlayer()
            pane.cover.removeFromSuperlayer()
            panes[id] = nil
            changed = true
        }
        for (id, (frame, kind)) in now {
            guard let pane = panes[id] else {
                if measuring.insert(id).inserted { Task { await self.welcome(id, kind) } }
                continue
            }
            if pane.frame != frame || pane.before != pane.frame { changed = true }
            panes[id]!.before = pane.frame
            panes[id]!.frame = frame
            // It has grown, or was still growing when it was measured.
            if pane.measured != frame.size, pane.before == frame, measuring.insert(id).inserted { Task { await self.remeasure(id) } }
        }
        if changed { redraw() }
        steer(NSEvent.mouseLocation, pressed: NSEvent.pressedMouseButtons != 0)
        if older != nil {
            if now.values.contains(where: { $0.kind == .menu }) { menuSeen = ticks }
            // One menu may be about to follow another.
            if menuSeen > 0 ? ticks - menuSeen > 15 : Date() > menuDue {
                let closed = onMenuClosed
                (older, onMenuClosed) = (nil, nil)
                closed?(menuSeen > 0)
            }
        } else if panes.isEmpty, seen, curtain.isVisible, now.isEmpty { onEmpty?() }
    }

    /// Clicks go to a window that shows. What's dragged out of it can't be dropped on the real desktop or Dock behind the overlay.
    func steer(_ mouse: CGPoint, pressed: Bool) {
        let p = CGPoint(x: mouse.x - overlay.frame.minX, y: mouse.y - overlay.frame.minY)
        let over = panes.values.contains { $0.visible.contains(p) && ($0.kind == .menu || keep?.contains(p) != true) }
        let through = Self.goesThrough(over: over, pressed: pressed, &inWindow)
        if overlay.ignoresMouseEvents != through { overlay.ignoresMouseEvents = through }
    }

    /// `inWindow` remembers whether the button went down over a window.
    static func goesThrough(over: Bool, pressed: Bool, _ inWindow: inout Bool) -> Bool {
        if !pressed { inWindow = over }
        return over && inWindow
    }

    /// Measures a new window, then lets it show.
    private func welcome(_ id: CGWindowID, _ kind: Kind) async {
        if kind != .menu { try? await Task.sleep(for: .seconds(0.15)) }   // it grows into place
        defer { measuring.remove(id) }
        let shape = await measure(id) ?? Shape()
        guard link != nil, curtain.isVisible, let frame = windows()[id]?.frame, let layer = overlay.contentView?.layer else { return }
        let pane = Pane(frame: frame, before: frame, shape: shape, measured: frame.size, kind: kind)
        pane.shade.shadowOpacity = 0.45
        pane.shade.shadowRadius = 22
        pane.shade.shadowOffset = CGSize(width: 0, height: -14)
        pane.shade.zPosition = 1
        layer.addSublayer(pane.shade)
        mask.addSublayer(pane.cover)
        panes[id] = pane
        seen = true
        redraw()
        if kind == .menu {   // panels may still be fading in
            pane.cover.opacity = 0
            Task {
                try? await Task.sleep(for: .seconds(0.35))
                if measuring.insert(id).inserted { await remeasure(id) }
            }
            return
        }
        for (layer, from, to) in [(pane.cover, Float(1), Float(0)), (pane.shade, 0, 1)] {
            let fade = CABasicAnimation(keyPath: "opacity")
            (fade.fromValue, fade.toValue, fade.duration) = (from, to, 0.15)
            layer.opacity = to
            layer.add(fade, forKey: nil)
        }
    }

    private func remeasure(_ id: CGWindowID) async {
        defer { measuring.remove(id) }
        guard let size = panes[id]?.frame.size else { return }
        let shape = await measure(id)
        guard panes[id] != nil else { return }
        panes[id]!.measured = size
        if let shape { panes[id]!.shape = shape }
        redraw()
    }

    private func measure(_ id: CGWindowID) async -> Shape? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true), let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let c = SCStreamConfiguration(), scale = overlay.backingScaleFactor
        c.width = Int(window.frame.width * scale); c.height = Int(window.frame.height * scale)
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: c) else { return nil }
        return await Task.detached { Self.shape(of: image, scale) }.value
    }

    nonisolated private static func shape(of image: CGImage, _ scale: CGFloat) -> Shape {
        let map = AlphaMap(image), w = CGFloat(map.width), h = CGFloat(map.height)
        guard let box = map.bounds(in: CGRect(x: 0, y: 0, width: w, height: h), threshold: 40), box.width > 40, box.height > 20 else { return Shape() }
        var shape = Shape(margins: NSEdgeInsets(top: box.minY / scale, left: box.minX / scale, bottom: (h - box.maxY) / scale, right: (w - box.maxX) / scale))
        // How far in along the diagonal the corner starts.
        let x = Int(box.minX), y = Int(box.minY), reach = min(Int(60 * scale), map.width - x, map.height - y)
        if let inset = (0..<reach).first(where: { map.rgba[((y + $0) * map.width + x + $0) * 4 + 3] > 127 }) { shape.radius = CGFloat(inset) / scale / (1 - 0.5.squareRoot()) }
        return shape
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var open: CGPath = CGMutablePath()   // a null rect would be refused, and the overlay hidden with it
        // Menus last, as only windows go behind the Dock.
        for pane in panes.values.filter({ $0.kind != .menu }) + panes.values.filter({ $0.kind == .menu }) {
            let round = { (frame: CGRect) in
                let r = pane.shape.visible(in: frame)
                return CGPath(roundedRect: r, cornerWidth: min(pane.shape.radius, r.width / 2), cornerHeight: min(pane.shape.radius, r.height / 2), transform: nil)
            }
            let shape = round(pane.frame)
            var hole = shape
            // What's known of a moving window is a frame old, so the opening reaches ahead.
            if pane.before != pane.frame { hole = hole.union(round(pane.frame.offsetBy(dx: pane.frame.minX - pane.before.minX, dy: pane.frame.minY - pane.before.minY))) }
            pane.shade.shadowPath = shape
            pane.cover.path = shape
            if let keep, pane.kind != .menu { hole = hole.subtracting(CGPath(rect: keep, transform: nil)) }
            open = open.isEmpty ? hole : open.union(hole)
        }
        let path = CGMutablePath()
        path.addRect(mask.bounds)
        path.addPath(open)
        around.path = path
        CATransaction.commit()
    }
}
