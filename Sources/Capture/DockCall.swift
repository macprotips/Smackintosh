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
        // Beside the Dock, so no icon grows, and clear of hot corners.
        let x = max(f.minX - 40, 20), y = max(f.minY - 40, 60)
        let local = f.width > f.height ? CGPoint(x: x, y: area.height - 1) : CGPoint(x: f.midX < area.width / 2 ? 0 : area.width - 1, y: y)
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
