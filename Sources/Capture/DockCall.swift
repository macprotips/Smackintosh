import AppKit

/// Brings out a hidden Dock for as long as this object lives, by moving the pointer to its screen edge. Changes no
/// settings, and puts the pointer back.
@MainActor final class DockCall {
    private let home: CGPoint, spot: CGPoint
    private var timer: Timer?

    /// Nil if the Dock is already showing or doesn't come. Returns once it's still.
    init?(on screen: NSScreen) async {
        let area = CGDisplayBounds(screen.displayID)
        guard !Self.isOut, let here = CGEvent(source: nil)?.location, let f = Desktop.dockFrames(in: area)?.slab else { return nil }
        let local = Self.spot(beside: f, in: area.size)
        home = here
        spot = CGPoint(x: area.minX + local.x, y: area.minY + local.y)

        Overlay.controlPointer
        CGDisplayHideCursor(CGMainDisplayID())
        let timer = Timer(timeInterval: 0.012, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            // A click or a drag must land where it was meant to.
            if NSEvent.pressedMouseButtons != 0 { self?.letGo() } else { self.map { Self.point(to: $0.spot) } }
        } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Not for long, whatever keeps this object: the pointer is the user's.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.letGo() }
        let asked = Date()
        while !Self.isOut {
            guard Date().timeIntervalSince(asked) < 1.5 else { return nil }   // deinit restores everything
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .seconds(0.35))   // slide-in animation
    }

    /// On the Dock's screen edge but beside it, so no icon grows, and clear of hot corners.
    nonisolated static func spot(beside dock: CGRect, in screen: CGSize) -> CGPoint {
        let x = max(dock.minX - 40, 20), y = max(dock.minY - 40, 60)
        return dock.width > dock.height ? CGPoint(x: x, y: screen.height - 1) : CGPoint(x: dock.midX < screen.width / 2 ? 0 : screen.width - 1, y: y)
    }

    private func letGo() {
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        Self.point(to: home)
        CGDisplayShowCursor(CGMainDisplayID())
    }

    deinit {
        guard let timer else { return }
        timer.invalidate()
        Self.point(to: home)
        CGDisplayShowCursor(CGMainDisplayID())
    }

    nonisolated private static func point(to p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    private static var isOut: Bool {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).contains {
            $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.dockWindow)) && $0[kCGWindowOwnerName as String] as? String == "Dock"
        }
    }
}
