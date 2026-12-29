@preconcurrency import ApplicationServices
import AppKit
import SpriteKit
import os

/// Opening real files, apps and menus in front of Break. Whatever can't be shown there ends the drop, so nothing is ever
/// left hidden behind it.
extension App {
    struct MenuItem: @unchecked Sendable { let frame: CGRect, element: AXUIElement, isExtra: Bool }
    struct Target: @unchecked Sendable { let element: AXUIElement, app: URL, url: URL?; var isDockFolder = false; let patience: Double }
    private struct Icon: @unchecked Sendable { let id: ObjectIdentifier, element: AXUIElement }
    nonisolated private static let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

    func connect(_ scene: CollapseScene, on screen: NSScreen) {
        home = NSWorkspace.shared.menuBarOwningApplication
        let owner = home?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited || $0.bundleIdentifier?.hasPrefix("com.apple.") == true }.map(\.processIdentifier)
        let mine = Self.findMenuItems(nil, [getpid()])   // the app's own only from the main thread, here and in `perform`
        menuItems = Task.detached(priority: .userInitiated) { Self.findMenuItems(owner, apps.filter { $0 != getpid() }) + mine }

        let icons = scene.icons.compactMap { node in scene.elements[node].map { Icon(id: ObjectIdentifier(node), element: $0) } }
        files = Task.detached(priority: .userInitiated) {
            icons.reduce(into: [:]) { found, icon in found[icon.id] = Self.get(icon.element, kAXURLAttribute) as? URL }
        }

        scene.onOpen = { [weak self] node, element, action in
            guard let self else { return }
            Task {
                // Emptying the real Trash is for good, and in Paper the same menu is only a game.
                guard await Task.detached(operation: { Self.get(element, kAXSubroleAttribute) as? String != "AXTrashDockItem" }).value || action != kAXShowMenuAction else { return }
                // Icons can move or be renamed meanwhile, so that Finder means another file by this one.
                if let was = await self.files?.value[ObjectIdentifier(node)], await Task.detached(operation: { Self.get(element, kAXURLAttribute) as? URL }).value != was {
                    Self.log.notice("ended: the desktop changed")
                    return self.tidyUp()
                }
                if action == kAXShowMenuAction { self.showMenu(of: element, action, from: node) } else { self.open(element, action, from: node) }
            }
        }
        scene.onPreview = { [weak self] in self?.look(at: $0) }
        let corner = CGDisplayBounds(screen.displayID).origin
        scene.onMenu = { [weak self] node, p in self?.pressMenu(at: CGPoint(x: corner.x + p.x, y: corner.y + p.y), on: node, in: corner) }
        scene.windowSource = { [weak self] in
            var all = self?.guest?.solid ?? [:]
            if let preview = self?.preview { all[CGWindowID(preview.windowNumber)] = preview.frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) }
            return all
        }
    }

    /// Whether an app may come to the front without ending the drop.
    func isWelcome(_ app: NSRunningApplication) -> Bool {
        if Self.isPrompt(app) { return false }
        // Many menu bar apps come to the front to open their menu.
        return guest?.owners.contains(app.processIdentifier) == true || guest?.older != nil || opening.map { Self.same(app, $0) } == true
            || following > 0 && (Self.isOrdinary(app) || app == home)
    }

    /// The system asking for a password. Nothing may cover that.
    static func isPrompt(_ app: NSRunningApplication) -> Bool { ["com.apple.SecurityAgent", "com.apple.loginwindow"].contains(app.bundleIdentifier) }

    /// Adds something to do once the desktop is back.
    func after(_ work: @escaping () -> Void) {
        let earlier = afterwards
        afterwards = { earlier?(); work() }
    }

    /// Not one of the system's helpers, which only come up to ask something.
    static func isOrdinary(_ app: NSRunningApplication) -> Bool { app.activationPolicy == .regular || app.bundleIdentifier?.hasPrefix("com.apple.") == false }

    /// Why a drop ended, for `log show --predicate 'subsystem == "local.windfall"'`.
    nonisolated static let log = Logger(subsystem: "local.windfall", category: "open")

    private func raiseHome() {   // its menus are the ones in the broken menu bar
        if let home, home != NSWorkspace.shared.frontmostApplication { Self.raise(home.processIdentifier) }
    }

    func listenForEscape() {
        escape = EscapeKey { [weak self] in
            MainActor.assumeIsolated { if let preview = self?.preview { preview.close() } else { self?.tidyUp() } }
        }
    }

    // MARK: Files, folders and apps

    private func open(_ element: AXUIElement, _ action: String, from node: SKSpriteNode) {
        guard let scene = scene as? CollapseScene, let overlay, opening == nil, guest?.older == nil else { return }
        preview?.close()
        scene.waiting = node
        opening = Self.finder   // blocks a second click while this is looked up
        Task {
            defer { if self.overlay === overlay { (opening, scene.waiting) = (nil, nil) } }
            guard let target = await Self.soon(1, { Self.target(element) }) ?? nil else {
                Task.detached { AXUIElementPerformAction(element, action as CFString) }
                return tidyUp()
            }
            guard self.overlay === overlay, !scene.restoring else { return }
            opening = target.app
            let older = Set(Self.windows(on: overlay).map(\.id)), start = Date()
            if target.isDockFolder, let url = target.url { NSWorkspace.shared.open(url) }   // its pop-up belongs to the Dock itself
            else { Task.detached { AXUIElementPerformAction(target.element, action as CFString) } }
            var raised: Date?
            while raised.map({ -$0.timeIntervalSinceNow < 3 }) ?? (-start.timeIntervalSinceNow < 15) {
                try? await Task.sleep(for: .seconds(0.05))
                guard self.overlay === overlay, !scene.restoring else { return }
                guard let app = NSWorkspace.shared.runningApplications.first(where: { Self.same($0, target.app) }), app.isFinishedLaunching else { continue }
                if raised == nil {   // it may not come to the front by itself
                    raised = Date()
                    Self.raise(app.processIdentifier)
                }
                // An older window will do if no new one comes.
                guard let front = Self.windows(on: overlay).first(where: { $0.owner == app.processIdentifier }),
                      !older.contains(front.id) || -raised!.timeIntervalSinceNow > target.patience else { continue }
                show(front, over: overlay, scene)
                return
            }
            Self.log.notice("ended: no window came")
            tidyUp()
        }
    }

    /// What an icon opens, and with which app. Nil if that can't be told beforehand.
    nonisolated static func target(_ element: AXUIElement) -> Target? {
        let kind = get(element, kAXSubroleAttribute) as? String
        if kind == "AXTrashDockItem" { return Target(element: element, app: finder, url: nil, patience: 0.6) }
        guard kind != "AXMinimizedWindowDockItem", let found = get(element, kAXURLAttribute) as? URL else { return nil }
        return target(element, kind, found)
    }

    nonisolated static func target(_ element: AXUIElement, _ kind: String?, _ found: URL) -> Target? {
        let url = (try? URL(resolvingAliasFileAt: found, options: [.withoutUI, .withoutMounting])) ?? found
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isApplicationKey]) else { return nil }
        if values.isApplication == true { return Target(element: element, app: url, url: url, patience: 0.2) }
        if values.isDirectory == true, values.isPackage != true { return Target(element: element, app: finder, url: url, isDockFolder: kind == "AXFolderDockItem", patience: 0.6) }
        return NSWorkspace.shared.urlForApplication(toOpen: url).map { Target(element: element, app: $0, url: url, patience: 1.5) }
    }

    /// Lets a window show, and the others of its app from now on.
    private func show(_ window: (id: CGWindowID, owner: pid_t, level: Int), over overlay: Overlay, _ scene: CollapseScene) {
        if let guest { guest.owners.insert(window.owner); return }
        let guest = Guest(over: overlay, owners: [window.owner], wallpaper: scene.desktop.wallpaper, keep: dockArea(scene), below: window.id, level: NSWindow.Level(window.level))
        guest.onEmpty = { [weak self] in
            guard let self else { return }
            // An app that has just started may only have closed its splash screen.
            let isNew = self.guest?.owners.contains { -(NSRunningApplication(processIdentifier: $0)?.launchDate?.timeIntervalSinceNow ?? -100) < 20 } == true
            dismissGuest()
            follow(besides: Set(Self.windows(on: overlay).map(\.id)), for: isNew ? 8 : 1) { [weak self] in self?.raiseHome() }
        }
        self.guest = guest
    }

    private func dismissGuest() {
        guest?.close()
        guest = nil
        overlay?.makeKey()
    }

    private func dockArea(_ scene: CollapseScene) -> CGRect? { scene.desktop.dock.flatMap { $0.hides ? nil : scene.flip($0.slabFrame) } }

    // MARK: Menus

    private func pressMenu(at p: CGPoint, on node: SKSpriteNode, in corner: CGPoint) {
        Task {
            let items = await menuItems?.value ?? [], front = NSWorkspace.shared.menuBarOwningApplication
            guard overlay != nil else { return }
            let item = Self.item(at: p.x, in: items)
            if let item, item.isExtra || front == home {
                (scene as? CollapseScene)?.light(item.frame.offsetBy(dx: -corner.x, dy: -corner.y), on: node)
                return showMenu(of: item.element, kAXPressAction, from: nil)
            }
            // Not one that can be opened from here: once the desktop is back.
            Self.log.notice("ended: menu item \(item == nil ? "not found" : "of another app", privacy: .public)")
            let home = home
            after {
                if let home, home != front { Self.raise(home.processIdentifier) }
                Task {
                    try? await Task.sleep(for: .seconds(0.1))
                    let element: AXUIElement? = if let item { item.element } else { await Task.detached { Self.element(at: p) }.value }
                    if let element { self.perform(kAXPressAction, on: element) }
                }
            }
            tidyUp()
        }
    }

    /// The narrowest there, as some apps' items overlap.
    static func item(at x: CGFloat, in items: [MenuItem]) -> MenuItem? {
        items.filter { $0.frame.minX <= x && x <= $0.frame.maxX }.min { $0.frame.width < $1.frame.width }
    }

    /// Opens a real menu, then shows whatever is chosen from it.
    private func showMenu(of element: AXUIElement, _ action: String, from node: SKSpriteNode?) {
        guard let scene = scene as? CollapseScene, let overlay, !scene.restoring, opening == nil, guest?.older == nil else { return }
        preview?.close()
        let older = Set(Self.windows(on: overlay, levels: 0...Int.max).map(\.id)), alone = guest == nil
        // In front of the windows and the Dock, behind menus and panels such as Siri's.
        let guest = guest ?? Guest(over: overlay, owners: [], wallpaper: scene.desktop.wallpaper, keep: dockArea(scene), below: nil, level: NSWindow.Level(Int(CGWindowLevelForKey(.dockWindow))))
        self.guest = guest
        escape = nil   // Esc closes the menu
        let finish = { [weak self] in
            guard let self else { return }
            scene.light(nil)
            listenForEscape()
            if alone { dismissGuest() }
        }
        guest.expectMenu(besides: older) { [weak self] came in
            guard let self else { return }
            if !came { Self.log.notice("no menu came") }   // some items only switch something
            finish()
            follow(besides: older, for: 1.5, from: node, otherwise: alone ? { [weak self] in self?.raiseHome() } : nil)
        }
        perform(action, on: element)
        // Some status items open a window instead, or bring one to the front.
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        Task {
            let start = Date()
            while self.overlay === overlay, !scene.restoring, guest.older != nil, !guest.menuCame {
                try? await Task.sleep(for: .seconds(0.05))
                let front = NSWorkspace.shared.frontmostApplication, raised = -start.timeIntervalSinceNow > 0.5 && front?.processIdentifier == owner && front != home
                guard let window = Self.windows(on: overlay).first(where: { !older.contains($0.id) || raised && $0.owner == owner }),
                      NSRunningApplication(processIdentifier: window.owner).map(Self.isOrdinary) == true, guest.older != nil, !guest.menuCame else { continue }
                guest.forgetMenu()
                finish()
                show(window, over: overlay, scene)
            }
        }
    }

    nonisolated private static func element(at p: CGPoint) -> AXUIElement? {
        var found: AXUIElement?
        return AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &found) == .success ? found : nil
    }

    /// In the background, as it may not return until the menu closes.
    private func perform(_ action: String, on element: AXUIElement) {
        var owner: pid_t = 0
        AXUIElementGetPid(element, &owner)
        guard owner == getpid() else { Task.detached { AXUIElementPerformAction(element, action as CFString) }; return }
        // Not from the main queue: it would stand still, and the drop with it, while the menu is open.
        RunLoop.main.perform { MainActor.assumeIsolated { self.statusItem?.button?.performClick(nil) } }
    }

    /// Shows a window that opens in the next moments. Something only the system can ask, or a name to type, ends the drop.
    private func follow(besides older: Set<CGWindowID>, for seconds: Double, from node: SKSpriteNode? = nil, otherwise: (() -> Void)? = nil) {
        guard let overlay, let scene = scene as? CollapseScene else { return }
        let element = node.flatMap { scene.icons.contains($0) ? scene.elements[$0] : nil }, start = Date()
        var end = start + seconds
        following += 1
        Task {
            defer { if self.overlay === overlay { following -= 1 } }
            let file = await Task.detached { element.flatMap { Self.get($0, kAXURLAttribute) as? URL } }.value
            while Date() < end {
                try? await Task.sleep(for: .seconds(0.05))
                guard self.overlay === overlay, !scene.restoring else { return }
                guard opening == nil, guest?.older == nil else { return }   // something else was clicked
                if element != nil, await Task.detached(operation: Self.isTyping).value { return tidyUp() }
                if let node, let file, Self.isGone(file) { scene.remove(node); return }
                guard let new = Self.windows(on: overlay).first(where: { !older.contains($0.id) }) else {
                    // An app is starting: give its window time.
                    if start.timeIntervalSinceNow > -15, NSWorkspace.shared.runningApplications.contains(where: { $0.activationPolicy == .regular && !$0.isFinishedLaunching }) { end = max(end, Date() + 1.5) }
                    continue
                }
                guard let app = NSRunningApplication(processIdentifier: new.owner), Self.isOrdinary(app) else {
                    Self.log.notice("ended: a system window came")
                    return tidyUp()
                }
                show(new, over: overlay, scene)
                return
            }
            if let otherwise {
                otherwise()
                try? await Task.sleep(for: .seconds(1))   // until the app is in front
                // Which gave it the keyboard, though its windows are hidden.
                if self.overlay === overlay, !scene.restoring, guest == nil, preview == nil, opening == nil { overlay.makeKey() }
            }
        }
    }

    /// The items in the menu bar, read while nothing is clicked yet.
    nonisolated static func findMenuItems(_ owner: pid_t?, _ apps: [pid_t]) -> [MenuItem] {
        func items(_ e: AXUIElement, _ isExtra: Bool, _ depth: Int = 0) -> [MenuItem] {
            (get(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { child -> [MenuItem] in
                guard get(child, kAXRoleAttribute) as? String == kAXMenuBarItemRole else { return depth < 2 ? items(child, isExtra, depth + 1) : [] }
                var frame = CGRect.zero
                if let value = get(child, "AXFrame") { AXValueGetValue(value as! AXValue, .cgRect, &frame) }
                return frame.width > 4 ? [MenuItem(frame: frame, element: child, isExtra: isExtra)] : []
            }
        }
        let lock = NSLock()
        var found: [MenuItem] = []
        DispatchQueue.concurrentPerform(iterations: apps.count) { i in   // each may take a while to answer
            let app = AXUIElementCreateApplication(apps[i])
            AXUIElementSetMessagingTimeout(app, 0.5)
            var mine: [MenuItem] = []
            if apps[i] == owner, let bar = get(app, kAXMenuBarAttribute) { mine += items(bar as! AXUIElement, false) }
            if let bar = get(app, "AXExtrasMenuBar") { mine += items(bar as! AXUIElement, true) }
            lock.withLock { found += mine }
        }
        return found
    }

    // MARK: Quick Look

    private func look(at element: AXUIElement) {
        guard preview == nil, let overlay else { return }
        Task { [weak self] in
            guard let self else { return }
            // The first time, macOS asks whether the app may read the Desktop folder. That can't be seen behind the overlay.
            guard let url = await Self.soon(1, { (Self.get(element, kAXURLAttribute) as? URL).map { ($0, Self.canRead($0)) } }) else { return tidyUp() }
            guard let (url, readable) = url, readable, self.overlay === overlay, (scene as? CollapseScene)?.restoring == false, preview == nil, opening == nil else { return }
            let preview = Preview(url, over: overlay)
            preview.onClose = { [weak self] in
                self?.preview = nil
                self?.overlay?.makeKey()
            }
            self.preview = preview
            preview.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Helpers

    nonisolated private static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }

    /// The result, or nil if it takes too long, as when the system has a question first.
    nonisolated static func soon<T: Sendable>(_ limit: Double, _ work: @escaping @Sendable () -> T) async -> T? {
        await withCheckedContinuation { done in
            let answered = OSAllocatedUnfairLock(initialState: false)
            let answer: @Sendable (T?) -> Void = { result in
                if answered.withLock({ was in defer { was = true }; return !was }) { done.resume(returning: result) }
            }
            DispatchQueue.global(qos: .userInitiated).async { answer(work()) }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { answer(nil) }
        }
    }

    nonisolated private static func canRead(_ url: URL) -> Bool {
        let file = Darwin.open(url.path, O_RDONLY | O_NONBLOCK)
        if file >= 0 { Darwin.close(file) }
        return file >= 0
    }

    /// Moved to the Trash, say. Not being allowed to look doesn't count.
    nonisolated static func isGone(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }

    private static func same(_ app: NSRunningApplication, _ url: URL) -> Bool { app.bundleURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }

    private static func raise(_ app: pid_t) {
        Task.detached { AXUIElementSetAttributeValue(AXUIElementCreateApplication(app), kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
    }

    /// Whether Finder is waiting for a name to be typed.
    @Sendable nonisolated private static func isTyping() -> Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
              let focus = get(AXUIElementCreateApplication(finder.processIdentifier), kAXFocusedUIElementAttribute) else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole].contains(get(focus as! AXUIElement, kAXRoleAttribute) as? String)
    }

    /// Other apps' windows on the overlay's screen, front to back. Ordinary ones and palettes, unless told otherwise.
    private static func windows(on overlay: NSWindow, levels: ClosedRange<Int> = 0...19) -> [(id: CGWindowID, owner: pid_t, level: Int)] {
        let top = NSScreen.screens.first?.frame.maxY ?? 0, o = overlay.frame, area = CGRect(x: o.minX, y: top - o.maxY, width: o.width, height: o.height)
        return (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { w in
            guard let level = w[kCGWindowLayer as String] as? Int, levels.contains(level), let owner = w[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  let id = w[kCGWindowNumber as String] as? CGWindowID, w[kCGWindowAlpha as String] as? Double ?? 1 > 0,
                  let box = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: box), min(r.width, r.height) > 40, r.intersects(area) else { return nil }
            return (id, owner, level)
        }
    }
}
