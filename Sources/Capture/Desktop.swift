import AppKit
import ScreenCaptureKit

/// Everything on one display, cut into pieces. Rects are in points, top-left origin.
struct Desktop {
    /// `element` is the real item, for opening it.
    struct Icon { let image: CGImage; let frame: CGRect; let solids: [CGRect]; var element: AXUIElement? }
    /// `shadowed` is the window with its shadow; `corner` is where the window starts in it.
    struct Window { let image: CGImage; let frame: CGRect; var shadowed: (image: CGImage, corner: CGPoint)?; var id: CGWindowID = 0 }
    struct MenuBar { let image: CGImage; let height: CGFloat; let lightText: Bool; let apple: CGRect? }

    /// The Dock's icons and its bare background. `still` is the Dock as it looked; `hides` if it had to be called out.
    struct Dock { let still: CGImage?; let frame: CGRect; let tiles: [Icon]; let slab: CGImage; let slabFrame: CGRect; var hides = false }

    let size: CGSize
    let scale: CGFloat
    let wallpaper: CGImage
    let icons: [Icon]
    let windows: [Window]   // front to back
    let menuBar: MenuBar?
    let dock: Dock?         // nil if it's on another display
    var picture: CGImage?   // everything, as it looked

    enum Failure: LocalizedError {
        case noDisplay, hidden, asked
        var errorDescription: String? {
            switch self {
            case .noDisplay: "This display can’t be captured"
            case .hidden: "Your desktop isn’t showing"
            case .asked: "Your Mac is asking you something"
            }
        }
        var recoverySuggestion: String? {
            switch self {
            case .noDisplay: "Wait a moment, then choose Launch Now again."
            case .hidden: "Leave full screen, then choose Launch Now again."
            case .asked: "Answer it first, then choose Launch Now again."
            }
        }
    }

    /// False while a full-screen app has the display.
    static func isShowing(on id: CGDirectDisplayID) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard let layer = w[kCGWindowLayer as String] as? Int, layer < Int(CGWindowLevelForKey(.desktopIconWindow)),
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, let box = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: box), frame.intersects(CGDisplayBounds(id)) else { return false }
            // The agent draws the wallpaper on one desktop, the window manager on the others.
            return ["com.apple.wallpaper.agent", "com.apple.WindowManager", "com.apple.dock"].contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        }
    }

    @MainActor static func capture(_ screen: NSScreen, dockHides: Bool) async throws -> Desktop {
        let id = screen.displayID, scale = screen.backingScaleFactor
        guard isShowing(on: id) else { throw Failure.hidden }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw Failure.noDisplay }
        let area = CGDisplayBounds(id)
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let here = content.windows.filter { $0.frame.intersects(area) }

        @Sendable func config(_ size: CGSize) -> SCStreamConfiguration {
            let c = SCStreamConfiguration()
            c.width = Int(size.width * scale); c.height = Int(size.height * scale)
            c.showsCursor = false
            c.ignoreShadowsSingleWindow = true
            return c
        }
        @Sendable func shoot(_ w: SCWindow) async -> CGImage? {
            try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w),
                                                        configuration: config(w.frame.size))
        }

        /// A window, with its shadow if macOS gives one.
        @Sendable func shootWindow(_ w: SCWindow) async -> Window? {
            let frame = w.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            let c = config(w.frame.insetBy(dx: -100, dy: -100).size)
            c.ignoreShadowsSingleWindow = false
            c.scalesToFit = false
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) {
                let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
                // More solid than any shadow: the window and its hairline rim.
                if let solid = AlphaMap(image).bounds(in: CGRect(x: 0, y: 0, width: image.width, height: image.height), threshold: 160),
                   abs(solid.width - size.width) <= 4, abs(solid.height - size.height) <= 4 {
                    let corner = CGPoint(x: (solid.midX - size.width / 2).rounded(), y: (solid.midY - size.height / 2).rounded())
                    if let bare = image.cropping(to: CGRect(origin: corner, size: size)) {
                        return Window(image: bare, frame: frame, shadowed: (image, CGPoint(x: corner.x / scale, y: corner.y / scale)), id: w.windowID)
                    }
                }
            }
            return await shoot(w).map { Window(image: $0, frame: frame, id: w.windowID) }
        }

        // The wallpaper is what's left without the icons and everything above them.
        async let wallpaper: CGImage = SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: content.windows.filter { $0.windowLayer >= iconLevel }),
            configuration: config(area.size))

        // SCShareableContent isn't ordered; the window server's list is front to back.
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let me = getpid()
        let open = order.compactMap { id in here.first { $0.windowID == id } }
            .filter { (0..<20).contains($0.windowLayer) && $0.owningApplication?.processID != me
                && $0.owningApplication?.bundleIdentifier != "com.apple.dock" && $0.frame.width > 40 && $0.frame.height > 40 }

        async let finderShot = here.first { $0.windowLayer == iconLevel && $0.owningApplication?.bundleIdentifier == "com.apple.finder" }
            .asyncMap { await shoot($0) }
        async let barShot = here.first { $0.windowLayer == Int(CGWindowLevelForKey(.mainMenuWindow)) && $0.title == "Menubar" }
            .asyncMap { w in await shoot(w).map { ($0, w.frame.height) } }
        let dockWindow = here.first { $0.windowLayer == Int(CGWindowLevelForKey(.dockWindow)) && $0.owningApplication?.bundleIdentifier == "com.apple.dock" }
        // Limitation: assumes the Dock's window covers the whole display, as it does today.
        let dockPlan = dockWindow?.frame == area ? dockFrames(in: area) : nil
        let dockArea = dockPlan.map { plan in
            plan.tiles.reduce(plan.slab) { $0.union($1.frame) }.intersection(CGRect(origin: .zero, size: area.size))
        } ?? .zero
        async let dockShot = dockPlan == nil ? nil : dockWindow.asyncMap { await shoot($0) }
        // Taken with the windows, so moving content behind the Dock lines up.
        async let whole = Self.shoot(content, screen, without: [])
        async let windowShots = withTaskGroup(of: (Int, Window?).self) { group in
            // Limitation: front 60 windows only.
            for (i, w) in open.prefix(60).enumerated() {
                group.addTask { (i, await shootWindow(w)) }
            }
            var found: [(Int, Window?)] = []
            for await shot in group { found.append(shot) }
            return found.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }

        var icons: [Icon] = []
        if let image = await finderShot {
            let found = iconFrames(in: area)
            icons = zip(cut(image, found.map(\.frame), scale: scale), found).compactMap { icon, source in
                var icon = icon
                icon?.element = source.element
                return icon
            }
        }
        let bar = await barShot.map { image, height in
            let map = AlphaMap(image)
            return MenuBar(image: image, height: height, lightText: map.isLight, apple: appleLogo(map, scale))
        }
        var dock: Dock?
        if let image = await dockShot, let plan = dockPlan,
           let parts = takeApart(image, slab: plan.slab, tiles: plan.tiles.map(\.frame), scale: scale) {
            let tiles = zip(parts.tiles, plan.tiles).compactMap { icon, source in
                var icon = icon
                icon?.element = source.element
                return icon
            }
            dock = Dock(still: try? await whole.cropping(to: dockArea.scaled(scale).integral), frame: dockArea, tiles: tiles, slab: parts.slab, slabFrame: parts.slabFrame, hides: dockHides)
        }
        return Desktop(size: area.size, scale: scale, wallpaper: try await wallpaper,
                       icons: icons, windows: await windowShots, menuBar: bar, dock: dock, picture: try? await whole)
    }

    /// The whole display in one picture.
    @MainActor static func picture(of screen: NSScreen) async throws -> CGImage {
        guard isShowing(on: screen.displayID) else { throw Failure.hidden }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return try await shoot(content, screen, without: [])
    }

    @MainActor private static func shoot(_ content: SCShareableContent, _ screen: NSScreen, without: [SCWindow]) async throws -> CGImage {
        guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { throw Failure.noDisplay }
        let c = SCStreamConfiguration(), scale = screen.backingScaleFactor
        c.width = Int(screen.frame.width * scale); c.height = Int(screen.frame.height * scale)
        // A content filter leaves out the windows' shadows, so everything around them would light up as the copy appears.
        if without.isEmpty, #available(macOS 15.2, *),
           let image = try? await SCScreenshotManager.captureImage(in: CGDisplayBounds(screen.displayID)), image.width == c.width, image.height == c.height {
            return image
        }
        c.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: without), configuration: c)
    }

    /// Pictures for the Metal styles. `apart` lifts the Dock's icons off it; `before` was taken before a hidden Dock
    /// came out.
    @MainActor static func still(_ screen: NSScreen, before: CGImage?, apart: Bool) async throws -> Still {
        guard isShowing(on: screen.displayID) else { throw Failure.hidden }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let area = CGDisplayBounds(screen.displayID), scale = screen.backingScaleFactor, me = getpid()
        let here = content.windows.filter { $0.frame.intersects(area) }
        async let picture = shoot(content, screen, without: [])
        async let wallpaper = shoot(content, screen, without: content.windows.filter { $0.windowLayer >= Int(CGWindowLevelForKey(.desktopIconWindow)) })
        var solids = here.filter { (0..<20).contains($0.windowLayer) && $0.owningApplication?.processID != me && $0.owningApplication?.bundleIdentifier != "com.apple.dock" }
            .map { $0.frame.offsetBy(dx: -area.minX, dy: -area.minY) }.filter { $0.width > 40 && $0.height > 40 }
        var icons = iconFrames(in: area).map(\.frame).filter { icon in !solids.contains { $0.intersects(icon) } }
        var docked: [(frame: CGRect, image: CGImage)] = [], glass: (frame: CGRect, image: CGImage)?
        if let dock = dockFrames(in: area), dock.slab.intersects(CGRect(origin: .zero, size: area.size)) {
            solids.insert(dock.slab, at: 0)
            icons += dock.tiles.map(\.frame).filter { min($0.width, $0.height) > 18 }   // not the dividers
            if apart, let w = here.first(where: {
                $0.windowLayer == Int(CGWindowLevelForKey(.dockWindow)) && $0.owningApplication?.bundleIdentifier == "com.apple.dock" && $0.frame == area
            }) {
                let c = SCStreamConfiguration()
                c.width = Int(area.width * scale); c.height = Int(area.height * scale)
                c.showsCursor = false
                c.ignoreShadowsSingleWindow = true
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) {
                    let slab = dock.slab, tiles = dock.tiles.map(\.frame)
                    let parts = await Task.detached { takeApart(image, slab: slab, tiles: tiles, scale: scale) }.value
                    docked = parts?.tiles.compactMap { $0.map { ($0.frame, $0.image) } } ?? []
                    glass = parts.map { ($0.slabFrame, $0.slab) }
                }
            }
        }
        let now = try await picture
        return Still(size: area.size, scale: scale, wallpaper: try await wallpaper, picture: now, after: before ?? now, solids: solids, icons: icons, docked: docked, glass: glass)
    }

    private static func appleLogo(_ map: AlphaMap, _ scale: CGFloat) -> CGRect? {
        map.glyphs(gap: Int(4 * scale)).first.map { $0.scaled(1 / scale) }.flatMap { $0.width > $0.height * 1.3 ? nil : $0 }
    }

    /// Frames of the desktop icons, without their names, from Finder.
    private static func iconFrames(in area: CGRect) -> [(frame: CGRect, element: AXUIElement)] {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return [] }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 3)
        func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
        }
        func children(_ e: AXUIElement) -> [AXUIElement] { get(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

        var frames: [(frame: CGRect, element: AXUIElement)] = []
        for desktop in children(app) where get(desktop, kAXRoleAttribute) as? String == kAXScrollAreaRole {
            for icon in children(desktop).flatMap(children) {
                guard let value = get(icon, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() else { continue }
                var r = CGRect.zero
                AXValueGetValue(value as! AXValue, .cgRect, &r)
                // Skips icons buried under others; a messy desktop may have thousands.
                if area.contains(r), !frames.contains(where: { hypot($0.frame.midX - r.midX, $0.frame.midY - r.midY) < 20 }) { frames.append((r, icon)) }
            }
        }
        return frames.map { ($0.frame.offsetBy(dx: -area.minX, dy: -area.minY), $0.element) }
    }

    /// The Dock's background and tiles; magnified tiles reach beyond it.
    static func dockFrames(in area: CGRect) -> (slab: CGRect, tiles: [(frame: CGRect, element: AXUIElement)])? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 3)
        func children(_ e: AXUIElement) -> [AXUIElement] {
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &value)
            return value as? [AXUIElement] ?? []
        }
        func frame(_ e: AXUIElement) -> CGRect? {
            var value: CFTypeRef?, r = CGRect.zero
            guard AXUIElementCopyAttributeValue(e, "AXFrame" as CFString, &value) == .success, let value,
                  CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &r) else { return nil }
            return r.offsetBy(dx: -area.minX, dy: -area.minY)
        }
        guard let list = children(app).first, let slab = frame(list) else { return nil }
        return (slab, children(list).compactMap { tile in frame(tile).map { ($0, tile) } })
    }

    /// Lifts the icons off the Dock and patches the background behind them.
    static func takeApart(_ image: CGImage, slab: CGRect, tiles: [CGRect], scale: CGFloat) -> (tiles: [Icon?], slab: CGImage, slabFrame: CGRect)? {
        var map = AlphaMap(image)
        let screen = CGRect(x: 0, y: 0, width: map.width, height: map.height)
        let bar = slab.scaled(scale).integral.intersection(screen)
        guard !bar.isEmpty else { return nil }   // a Dock that is sliding away
        let upright = slab.height > slab.width   // a Dock on the left or right
        // Between two icons there's only background, the same all the way along.
        let resting = tiles.filter { slab.insetBy(dx: -5, dy: -5).contains($0) }
        let gap = zip(resting, resting.dropFirst()).lazy
            .filter { upright ? abs($0.maxY - $1.minY) < 1 : abs($0.maxX - $1.minX) < 1 }
            .map { Int((upright ? $0.0.maxY : $0.0.maxX) * scale) }
            .first { upright ? (Int(bar.minY)..<Int(bar.maxY)).contains($0) : (Int(bar.minX)..<Int(bar.maxX)).contains($0) }
        guard let gap else { return nil }
        func background(_ x: Int, _ y: Int) -> (Int, Int) { upright ? (x, gap) : (gap, y) }

        let icons = tiles.map { tile -> Icon? in
            let r = tile.scaled(scale).integral.intersection(screen)
            guard !r.isEmpty else { return nil }
            let w = Int(r.width), h = Int(r.height), x0 = Int(r.minX), y0 = Int(r.minY)
            // 0 unseen, 1 background, 2 and up: separate shapes. The largest is the icon, a small one the running dot.
            var mark = [Int](repeating: 0, count: w * h), sizes: [Int: Int] = [:]
            func flood(_ seeds: [Int], as id: Int, where ok: (Int) -> Bool) {
                var stack = seeds.filter { mark[$0] == 0 && ok($0) }
                for i in stack { mark[i] = id }
                while let i = stack.popLast() {
                    sizes[id, default: 0] += 1
                    let x = i % w, y = i / w
                    for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                        let n = ny * w + nx
                        if mark[n] == 0, ok(n) { mark[n] = id; stack.append(n) }
                    }
                }
            }
            let edge = (0..<w).flatMap { [$0, (h - 1) * w + $0] } + (0..<h).flatMap { [$0 * w, $0 * w + w - 1] }
            flood(edge, as: 1) { i in
                let p = (i % w + x0, i / w + y0)
                return map.alike(p, background(p.0, p.1))
            }
            var id = 1
            for i in mark.indices where mark[i] == 0 { id += 1; flood([i], as: id) { _ in true } }
            guard let main = sizes.filter({ $0.key > 1 }).max(by: { $0.value < $1.value }), main.value > 100 else { return nil }
            // The rim shifts slightly beside magnified icons, leaving hairlines on their sides.
            let (lines, length) = upright ? (h, w) : (w, h)
            for line in 0..<lines {
                var run: [Int] = []
                for step in 0...length {
                    let i = step == length ? -1 : upright ? line * w + step : step * w + line
                    if i >= 0, mark[i] == main.key { run.append(i); continue }
                    if run.count <= Int(2 * scale) { for j in run { mark[j] = 0 } }
                    run = []
                }
            }
            let xs = mark.indices.filter { mark[$0] == main.key }
            guard !xs.isEmpty else { return nil }
            let minX = xs.map { $0 % w }.min()!, maxX = xs.map { $0 % w }.max()!, minY = xs.first! / w, maxY = xs.last! / w
            let crop = CGRect(x: minX + x0, y: minY + y0, width: maxX - minX + 1, height: maxY - minY + 1)
            guard min(crop.width, crop.height) > 6 * scale,   // a divider
                  let cut = map.image(crop, keep: { mark[($1 - y0) * w + $0 - x0] == main.key }) else { return nil }
            let frame = crop.scaled(1 / scale)
            return Icon(image: cut, frame: frame, solids: [frame.insetBy(dx: 1, dy: 1)])
        }

        let covered = tiles.reduce(CGRect.null) { $0.union($1) }.scaled(scale).integral.intersection(bar)
        if !covered.isEmpty {
            for y in Int(covered.minY)..<Int(covered.maxY) {
                for x in Int(covered.minX)..<Int(covered.maxX) { map.copy(from: background(x, y), to: (x, y)) }
            }
        }
        guard let bare = map.bounds(in: bar, threshold: 4), let patched = map.image(bare, keep: { _, _ in true }) else { return nil }
        return (icons, patched, bare.scaled(1 / scale))
    }

    /// Cuts each icon and its name out of Finder's desktop layer.
    static func cut(_ image: CGImage, _ frames: [CGRect], scale: CGFloat) -> [Icon?] {
        let map = AlphaMap(image)
        return frames.map { f in
            // A name may be wider than its icon, but not past half way to the neighbours.
            let gaps = frames.filter { $0 != f && abs($0.midY - f.midY) < f.height }.map { abs($0.midX - f.midX) }
            let half = min(80, max(f.width / 2, (gaps.min() ?? 160) / 2))
            let below = frames.filter { $0.minY > f.midY && abs($0.midX - f.midX) < half * 2 }.map(\.minY).min() ?? .infinity
            let bottom = max(f.maxY, min(f.maxY + 56, below - 2))
            let name = CGRect(x: f.midX - half, y: f.maxY, width: half * 2, height: bottom - f.maxY)

            guard let crop = map.bounds(in: f.union(name).scaled(scale), threshold: 4), let cut = image.cropping(to: crop) else { return nil }
            let solids = [f, name].compactMap { map.bounds(in: $0.scaled(scale), threshold: 100)?.scaled(1 / scale) }
            return Icon(image: cut, frame: crop.scaled(1 / scale), solids: solids)
        }
    }
}
