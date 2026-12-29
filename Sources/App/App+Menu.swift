import AppKit
import CoreAudio

/// The menu bar icon, its menu, and Launch Later.
extension App {
    /// The menu bar icon: an apple with a crack through it.
    static func crackedApple() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let middle = NSAffineTransform()
            middle.translateX(by: 9, yBy: 8.1)
            middle.concat()
            NSColor.black.set()
            drawApple(gap: 0.65, lean: 0)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Smackintosh"
        return image
    }

    /// Fills the apple around the origin, 18 points tall. `gap`: half the width of the crack, 0 for a whole apple;
    /// `lean`: how far each half tips away from the other, hinged at the bottom.
    static func drawApple(gap: Double, lean: Double) {
        func p(_ x: Double, _ y: Double) -> NSPoint { NSPoint(x: x, y: y) }
        let leaf = NSBezierPath()
        leaf.move(to: p(0.2, 4.9))
        leaf.curve(to: p(3.6, 8.2), controlPoint1: p(0.1, 6.9), controlPoint2: p(1.6, 8.2))
        leaf.curve(to: p(0.2, 4.9), controlPoint1: p(3.7, 6.3), controlPoint2: p(2.3, 4.9))
        let apple = NSBezierPath()
        apple.move(to: p(0, 3.5))
        apple.curve(to: p(6.3, 0.3), controlPoint1: p(2.2, 5.2), controlPoint2: p(6.3, 4.9))
        apple.curve(to: p(2.3, -6.3), controlPoint1: p(6.3, -3.2), controlPoint2: p(4.3, -6.3))
        apple.curve(to: p(0, -5.7), controlPoint1: p(1.3, -6.3), controlPoint2: p(0.9, -5.7))
        apple.curve(to: p(-2.3, -6.3), controlPoint1: p(-0.9, -5.7), controlPoint2: p(-1.3, -6.3))
        apple.curve(to: p(-6.3, 0.3), controlPoint1: p(-4.3, -6.3), controlPoint2: p(-6.3, -3.2))
        apple.curve(to: p(0, 3.5), controlPoint1: p(-6.3, 4.9), controlPoint2: p(-2.2, 5.2))
        guard gap > 0 else { leaf.fill(); return apple.fill() }
        let crack = [(0.6, 9.0), (0.6, 3), (-1.5, 0.9), (1.5, -1.2), (-0.6, -3.6), (0.2, -9)]
        for side in [-1.0, 1] {   // each half ends just short of the crack; the leaf goes with the right one
            NSGraphicsContext.saveGraphicsState()
            let tip = NSAffineTransform()
            tip.translateX(by: 0, yBy: -6.3)
            tip.rotate(byRadians: -lean * side)
            tip.translateX(by: 0, yBy: 6.3)
            tip.concat()
            if side > 0 { leaf.fill() }
            let half = NSBezierPath()
            half.move(to: p(9 * side, 9))
            for (x, y) in crack { half.line(to: p(x + gap * side, y)) }
            half.line(to: p(9 * side, -9))
            half.addClip()
            apple.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false, value: Any? = nil, to target: NSMenu? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.representedObject = value
            (target ?? menu).addItem(item)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu()
            item.submenu = sub
            menu.addItem(item)
            return sub
        }

        if overlay != nil { add("Put It Back", #selector(tidyUp)) } else {
            add("Launch Now", #selector(dropNow))
            menu.items.last?.attributedTitle = NSAttributedString(string: "Launch Now", attributes: [.foregroundColor: NSColor.systemYellow, .font: NSFont.menuFont(ofSize: 0)])
        }
        if let laterAt {
            add(secret ? "Cancel Surprise" : "Cancel \(laterAt.formatted(date: .omitted, time: .shortened)) Launch", #selector(cancelLater))
        } else {
            let later = submenu("Launch Later")
            for (title, seconds) in [("In 30 Seconds", 30.0), ("In 5 Minutes", 300), ("In 30 Minutes", 1800)] {
                add(title, #selector(dropLater), value: seconds, to: later)
            }
            later.addItem(.separator())
            add("Surprise Me", #selector(dropLater), value: -1.0, to: later)
        }
        menu.addItem(.separator())
        for value in Style.allCases {
            add(value.title, #selector(setStyle), on: style == value, value: value.rawValue)
            menu.items.last?.view = StayingRow(value.title)
            if value == .break { menu.addItem(.separator()) }
        }
        menu.addItem(.separator())

        let more = submenu("Settings"), current = settings.double(forKey: "seconds")
        more.addItem(.sectionHeader(title: "Steer By"))
        add(tilt.available ? "Tilting the Mac" : "Tilting the Mac (No Sensor)", tilt.available ? #selector(setMouse) : nil, on: !usesMouse, value: false, to: more)
        add("Moving the Pointer", #selector(setMouse), on: usesMouse, value: true, to: more)
        if !usesMouse { add("Swap Left and Right", #selector(toggle), on: settings.bool(forKey: "invert"), value: "invert", to: more) }
        more.addItem(.sectionHeader(title: "Put It Back"))
        for (title, seconds) in [("After 1 Minute", 60.0), ("After 3 Minutes", 180), ("After 5 Minutes", 300), ("Only When I Press Esc", 0)] {
            add(title, #selector(setTime), on: current == seconds, value: seconds, to: more)
        }
        more.addItem(.separator())
        add("Sound", #selector(toggle), on: settings.bool(forKey: "sound"), value: "sound", to: more)
        add("About Smackintosh", #selector(about), to: more)
        add("Quit Smackintosh", #selector(quit))
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for case let row as StayingRow in menu.items.map(\.view) { row.lit = row.enclosingMenuItem === item }
    }

    // MARK: Actions

    @objc func dropNow() {
        Task {
            try? await Task.sleep(for: .milliseconds(400))   // let the menu close first
            await drop(seconds: settings.double(forKey: "seconds"), surprise: false)
        }
    }

    @objc private func setTime(_ item: NSMenuItem) { settings.set(item.representedObject, forKey: "seconds") }

    @objc private func setStyle(_ item: NSMenuItem) {
        settings.set(item.representedObject, forKey: "style")
        for other in item.menu?.items ?? [] where other.view is StayingRow {
            other.state = other === item ? .on : .off
            other.view?.needsDisplay = true
        }
        warmUp()
    }

    @objc private func setMouse(_ item: NSMenuItem) { settings.set(item.representedObject, forKey: "mouse") }

    @objc private func toggle(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        settings.set(!settings.bool(forKey: key), forKey: key)
    }

    @objc private func about() { showIntro() }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: Launch Later

    @objc private func dropLater(_ item: NSMenuItem) {
        guard permitted(), let seconds = item.representedObject as? Double else { return }
        secret = seconds < 0
        laterAt = Date().addingTimeInterval(seconds < 0 ? .random(in: 120...1800) : seconds)
        laterClock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkLater() } }
        RunLoop.main.add(laterClock!, forMode: .common)
    }

    /// What would make a surprise unwelcome.
    struct Moment {
        var locked = false, listening = false, pressed = false, showing = true, asking = false
        var isGood: Bool { !locked && !listening && !pressed && showing && !asking }
    }

    /// Waits until somebody is using the Mac, and no call, full-screen app, drag or question is in the way. Given up after an hour.
    private func checkLater() {
        if let laterAt, Date().timeIntervalSince(laterAt) > 3600 { return cancelLater() }
        guard let laterAt, Date() >= laterAt, !busy,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved) < 3 else { return }
        guard Moment(locked: locked, listening: Self.isListening, pressed: NSEvent.pressedMouseButtons != 0,
                     showing: target.map { Desktop.isShowing(on: $0.displayID) } ?? false, asking: Self.isAsking).isGood else { return }
        cancelLater()
        Task { await drop(seconds: settings.double(forKey: "seconds"), surprise: true) }
    }

    /// Whether an app is using the microphone, as in a call. Needs no permission.
    static var isListening: Bool {
        var device = AudioObjectID(0), on: UInt32 = 0, size = UInt32(MemoryLayout<AudioObjectID>.size)
        var at = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &at, 0, nil, &size, &device) == noErr, device != 0 else { return false }
        size = UInt32(MemoryLayout<UInt32>.size)
        at.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        return AudioObjectGetPropertyData(device, &at, 0, nil, &size, &on) == noErr && on != 0
    }

    @objc private func cancelLater() {
        laterClock?.invalidate()
        laterClock = nil
        laterAt = nil
    }
}

/// A menu row that looks like any other, but a click on it leaves the menu open.
final class StayingRow: NSView {
    var lit = false { didSet { needsDisplay = needsDisplay || lit != oldValue } }
    private let title: String
    /// Where macOS puts things in its own rows.
    private static let look: (height: CGFloat, round: CGFloat, check: CGFloat, text: CGFloat) = if #available(macOS 26, *) { (24, 8, 18, 30) } else { (22, 4, 13, 22) }

    init(_ title: String) {
        self.title = title
        super.init(frame: NSRect(x: 0, y: 0, width: Self.look.text + title.size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width + 20, height: Self.look.height))
        autoresizingMask = .width
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var allowsVibrancy: Bool { !lit }

    override func draw(_ dirty: NSRect) {
        let look = Self.look, font = NSFont.menuFont(ofSize: 0), color: NSColor = lit ? .selectedMenuItemTextColor : .labelColor
        if lit {
            NSColor.controlAccentColor.set()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: look.round, yRadius: look.round).fill()
        }
        title.draw(at: NSPoint(x: look.text, y: (bounds.midY - font.capHeight / 2 + font.descender).rounded() - 1), withAttributes: [.font: font, .foregroundColor: color])
        let bold = NSImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        guard enclosingMenuItem?.state == .on, let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?.withSymbolConfiguration(bold) else { return }
        let tinted = NSImage(size: check.size, flipped: false) { box in
            check.draw(in: box)
            color.set()
            box.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(at: NSPoint(x: look.check - check.size.width / 2, y: bounds.midY - 1 - check.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), let item = enclosingMenuItem, let action = item.action else { return }
        NSApp.sendAction(action, to: item.target, from: item)
    }
}
