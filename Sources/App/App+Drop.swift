@preconcurrency import ApplicationServices
import AppKit
import SpriteKit
import simd

/// One drop, from taking the pictures to putting everything back.
extension App {
    func drop(seconds: Double, surprise: Bool) async {
        guard !busy, permitted(), let screen = target else { return finishOneShot() }
        busy = true
        runs += 1
        let run = runs
        // Taking the pictures can stall. Then this one is given up, so the next can start.
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in
            guard let self, run == runs, busy, overlay == nil else { return }
            (runs, busy, dockCall, watchdog) = (runs + 1, false, nil, nil)
        }
        if let intro {   // not in the picture
            intro.close()
            try? await Task.sleep(for: .milliseconds(350))
        }
        watchdog = Watchdog(limit: 25)   // Finder or the Dock may not answer
        let asked = Date(), pointer = NSEvent.mouseLocation, front = NSWorkspace.shared.frontmostApplication, content: Content
        do {
            content = try await prepare(screen)
        } catch {
            guard run == runs else { return }
            watchdog = nil
            dockCall = nil
            busy = false
            if !surprise { Self.explain(error) }
            return finishOneShot()
        }
        guard run == runs else { return }
        if oneShot != nil {
            if case .pieces(let desktop, _) = content {
                print("dock:", desktop.dock.map { "\($0.tiles.count) icons" } ?? "none")
                print("\(desktop.icons.count) icons and \(desktop.windows.count) windows")
            }
            print(String(format: "ready in %.2f s", Date().timeIntervalSince(asked)))
        }

        // Things may have changed while the pictures were taken: never over a password prompt or a full-screen app.
        guard !locked, Desktop.isShowing(on: screen.displayID), !Self.isAsking, NSScreen.screens.contains(where: { $0.displayID == screen.displayID && $0.frame == screen.frame }) else {
            watchdog = nil
            dockCall = nil
            busy = false
            return finishOneShot()
        }

        // Tilt belongs to the built-in screen; other screens use the pointer.
        let mouse = usesMouse || !screen.isBuiltIn
        if screen.isBuiltIn { tilt.start() }   // also needed for slaps when the pointer steers
        sound.enabled = settings.bool(forKey: "sound")
        sound.start()

        let (view, scene) = stage(content, on: screen, endless: seconds <= 0)
        let pointing = pointerGravity(on: screen, scene, from: pointer)
        scene.gravitySource = mouse ? pointing : Self.tiltGravity(tilt, scene, invert: settings.bool(forKey: "invert"), otherwise: pointing)
        scene.onBump = { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        if !surprise { scene.hint = mouse ? .pointer : .tilt }
        scene.onEscape = { [weak self] in self?.tidyUp() }
        tilt.onKnock = { [weak scene] in scene?.jolt($0) }
        if !surprise, case .pieces(_, let failure?) = content {
            // Not over an app that has come to the front since, perhaps with a password prompt.
            afterwards = { if NSWorkspace.shared.frontmostApplication == front { Self.explain(failure) } }
        }
        present(view, scene, on: screen)

        watchdog = Watchdog()
        listenForEscape()
        watchForPrompts()
        // Whoever is surprised may not know about Esc: any key will do, once they've had time to stop typing.
        if surprise { overlay?.anyKeyAfter = Date(timeIntervalSinceNow: 5) }
        // Never while something is being held or used. Even "Only When I Press Esc" ends some time, for a Mac left alone.
        limit = Timer(fire: Date(timeIntervalSinceNow: Self.time(seconds, surprise: surprise)), interval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.scene?.isDragging != true, self.guest == nil, self.preview == nil { self.tidyUp() } }
        }
        RunLoop.main.add(limit!, forMode: .common)
    }

    /// How long a drop may last, in seconds.
    static func time(_ chosen: Double, surprise: Bool) -> Double { chosen > 0 ? chosen : surprise ? 180 : 1800 }

    /// Ends the drop when the system has a question, which would be hidden behind it. Such windows don't always bring an app to the front.
    private func watchForPrompts() {
        prompts = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.overlay != nil, Self.isAsking else { return }
                Self.log.notice("ended: the system has a question")
                self.tidyUp()
            }
        }
        RunLoop.main.add(prompts!, forMode: .common)
    }

    /// Whether the system is asking something, such as a password or a permission.
    static var isAsking: Bool {
        NSWorkspace.shared.frontmostApplication.map(isPrompt) == true
            || hasQuestion(CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    static func hasQuestion(_ windows: [[String: Any]]) -> Bool {
        let askers = ["SecurityAgent", "UserNotificationCenter", "CoreServicesUIAgent", "coreautha", "universalAccessAuthWarn"]
        return windows.contains { askers.contains($0[kCGWindowOwnerName as String] as? String ?? "") && $0[kCGWindowAlpha as String] as? Double ?? 1 > 0 }
    }

    private static func explain(_ error: any Error) {
        NSApp.activate()
        // Only this app's own errors are worded for people.
        let alert = NSAlert(error: error is LocalizedError ? error : Desktop.Failure.noDisplay)
        alert.alertStyle = .warning   // the app's icon, not a warning triangle
        alert.runModal()
    }

    // MARK: Preparing

    /// Pieces come with the reason if another style was chosen.
    private enum Content { case pieces(Desktop, instead: (any Error)?), painter(any Painter) }

    /// Takes the pictures the chosen style needs. Falls back to Break if a Metal style can't start.
    private func prepare(_ screen: NSScreen) async throws -> Content {
        let style = style
        var failure: (any Error)?
        guard Desktop.isShowing(on: screen.displayID) else { throw Desktop.Failure.hidden }
        guard !Self.isAsking else { throw Desktop.Failure.asked }
        if style == .paper {   // takes a few seconds the first time
            statusItem?.button?.appearsDisabled = true
            let size = screen.frame.size
            await Task.detached { Paper.prepare(size, waiting: true) }.value
            statusItem?.button?.appearsDisabled = false
        }
        let before = style != .break ? try await Desktop.picture(of: screen) : nil
        // Kept until the copy is on screen, so a hidden Dock slides away unseen.
        dockCall = Desktop.isShowing(on: screen.displayID) ? await DockCall(on: screen) : nil
        if style != .break {
            let still = try await Desktop.still(screen, before: before, apart: style != .pixels), notch = screen.notch
            switch await Task.detached(operation: { try style.painter(still, notch: notch) }).result {
            case .success(let painter): return .painter(painter)
            case .failure(let error): failure = error
            }
        }
        return .pieces(try await Desktop.capture(screen, dockHides: dockCall != nil), instead: failure)
    }

    // MARK: Showing

    private func stage(_ content: Content, on screen: NSScreen, endless: Bool) -> (NSView, any Show) {
        let frame = CGRect(origin: .zero, size: screen.frame.size)
        switch content {
        case .painter(let painter):
            let view = PainterView(painter, frame: frame, scale: screen.backingScaleFactor, sound: sound)
            if !endless { view.onFinished = { [weak self] in self?.tidyUp() } }
            return (view, view)
        case .pieces(let desktop, _):
            let scene = CollapseScene(desktop: desktop, notch: screen.notch, sound: sound)
            connect(scene, on: screen)
            let view = SKView(frame: frame)
            view.ignoresSiblingOrder = true
            view.preferredFramesPerSecond = screen.framesPerSecond
            view.presentScene(scene)
            return (view, scene)
        }
    }

    private func present(_ view: NSView, _ scene: any Show, on screen: NSScreen) {
        Overlay.controlPointer
        let window = Overlay(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.hasShadow = false   // it comes with a light rim, visible along the screen's edges
        window.backgroundColor = .black
        window.setAccessibilityLabel("Smackintosh. Press Escape to restore the desktop.")
        window.contentView = view
        window.onAnyKey = { [weak self] in self?.tidyUp() }

        // Invisible until the copy is drawn, so the swap can't be seen.
        window.alphaValue = 0
        let reveal: @MainActor @Sendable () -> Void = { [weak self, weak window, weak scene] in
            guard let window, window.alphaValue == 0 else { return }
            window.alphaValue = 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.dockCall = nil }   // once it's on screen
            scene?.begin()
        }
        scene.onFirstFrame = { DispatchQueue.main.async(execute: reveal) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: reveal)

        self.scene = scene
        overlay = window
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    // MARK: Steering

    /// The pointer steers if the sensor stays silent.
    static func tiltGravity(_ tilt: Tilt, _ scene: any Show, invert: Bool, otherwise pointing: @escaping () -> SIMD2<Double>) -> () -> SIMD2<Double> {
        var frame = 0, first: SIMD2<Double>?
        return { [weak scene] in
            frame += 1
            if frame % 30 == 0 { tilt.updateLid() }
            guard let a = tilt.reading else {
                guard frame >= 120 else { return SIMD2(0, -1) }
                if frame == 120, scene?.hint != nil { scene?.hint = .pointer }
                return pointing()
            }
            let g = screenGravity(a, lidDegrees: tilt.lidDegrees, invertX: invert)
            if first == nil, frame > 30 { first = g }
            if let first, simd_distance(g, first) > 0.3 { scene?.hint = nil }   // already found out
            return g
        }
    }

    /// Straight down until the pointer moves; then from the middle of the screen towards the pointer.
    private func pointerGravity(on screen: NSScreen, _ scene: any Show, from start: NSPoint) -> () -> SIMD2<Double> {
        var moved = false, last = SIMD2(0.0, -1.0)
        return { [weak scene] in
            let p = NSEvent.mouseLocation
            moved = moved || hypot(p.x - start.x, p.y - start.y) > 40
            guard moved, scene?.isDragging != true else { return last }
            scene?.hint = nil   // already found out
            let v = SIMD2((p.x - screen.frame.midX) / (screen.frame.width / 2), (p.y - screen.frame.midY) / (screen.frame.height / 2)) * 1.3
            last = simd_length(v) > 1 ? simd_normalize(v) : v
            return last
        }
    }

    // MARK: Ending

    @objc func tidyUp() {
        guard let scene, let overlay else { return }
        limit?.invalidate()
        limit = nil
        escape = nil
        let time = scene.restore()
        guard time > 0 else { return }
        guest?.leave()
        preview?.close()
        // Timed here, so the overlay goes away even if drawing has stalled.
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; overlay.animator().alphaValue = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if self?.overlay === overlay { self?.closeNow() } }
        }
    }

    @objc func closeNow() {
        guard let overlay else { return }
        limit?.invalidate()
        limit = nil
        escape = nil
        if oneShot != nil, let taken = scene?.frameTimes, !taken.isEmpty {
            let times = taken.sorted()
            print(String(format: "%d frames, median %.1f ms, 99%% under %.1f ms, worst %.1f ms at frame %d",
                         times.count, times[times.count / 2], times[times.count * 99 / 100], times.last!, taken.firstIndex(of: times.last!)!))
        }
        watchdog = nil
        overlay.orderOut(nil)
        guest?.close()
        preview?.close()
        prompts?.invalidate()
        (guest, opening, following, menuItems, home, files, prompts) = (nil, nil, 0, nil, nil, nil, nil)
        NSCursor.arrow.set()   // it may have closed mid-drag
        (overlay.contentView as? SKView)?.presentScene(nil)
        overlay.contentView = nil
        self.overlay = nil
        scene = nil
        tilt.stop()
        sound.stop()
        dockCall = nil
        busy = false
        warmUp()   // prepare the next paper ball
        let next = afterwards
        afterwards = nil
        if !locked { next?() }
        finishOneShot()
    }

    /// Leaves time to open a menu that was clicked.
    private func finishOneShot() { if oneShot != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) } } }
}
