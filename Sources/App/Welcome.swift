import AppKit

/// The intro window: what the app does, the two permissions it needs, and one button for the next step.
/// Shown at first launch, whenever a permission is missing, and as About.
final class Welcome: NSPanel {
    /// What macOS has allowed so far, whether it has been asked for the screen, and whether the intro has been through before.
    struct State: Equatable { var icons = false, screen = false, asked = false, welcomed = false, tilts = true, seconds = 180.0 }
    enum Step { case icons, screen, start }
    /// The list's name in System Settings.
    static let screenName = if #available(macOS 15, *) { "Screen & System Audio Recording" } else { "Screen Recording" }

    /// Since macOS 15, the first picture brings up one more question.
    static let ready = if #available(macOS 15, *) { "Both are allowed. macOS may ask once more when you launch. It’s Apple’s standard message, so just click Allow." } else { "Both are allowed. You’re all set." }

    var onStep: ((Step) -> Void)?, onClose: (() -> Void)?
    var state: State { didSet { if state != oldValue { refresh() } } }
    var step: Step { !state.icons ? .icons : !state.screen ? .screen : .start }

    let apple = FallingApple(frame: NSRect(x: 0, y: 0, width: 96, height: 112))
    private let next = NSButton(title: "", target: nil, action: nil), later = NSButton(title: "", target: nil, action: nil)
    private let needs = Plate(), ticks = [NSImageView(), NSImageView()]
    private let asks = Welcome.label("", .systemFont(ofSize: 12, weight: .medium), .secondaryLabelColor)
    private let screenNote = Welcome.label("", .systemFont(ofSize: 12), .secondaryLabelColor)

    init(_ state: State, version: String) {
        self.state = state
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 100), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        title = "Smackintosh"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isFloatingPanel = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        animationBehavior = .alertPanel
        for kind in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { standardWindowButton(kind)?.isHidden = true }

        let name = Self.label("Smackintosh", .systemFont(ofSize: 28, weight: .bold))
        let line = Self.label("Brings your whole desktop down. Safely.", .systemFont(ofSize: 15), .secondaryLabelColor)
        let head = NSStackView(views: [apple, name, line])
        (head.orientation, head.spacing) = (.vertical, 6)
        head.setCustomSpacing(10, after: apple)

        let facts = NSStackView(views: [
            Self.row("photo.on.rectangle", "It’s only a picture", "It plays with a picture of your desktop. Your files never move, but anything you open from it is real."),
            state.tilts ? Self.row("laptopcomputer", "Tilt your Mac", "Everything slides the way you tip it. A light tap on the case makes it jump.")
                        : Self.row("cursorarrow.motionlines", "Steer with the pointer", "Everything slides towards the side of the screen the pointer is on."),
            Self.row("escape", "Esc puts everything back", "Press it at any time." + (state.seconds <= 0 ? "" : " It also stops by itself after \(state.seconds < 90 ? "a minute" : "\(Int(state.seconds / 60)) minutes").")),
        ])
        (facts.orientation, facts.alignment, facts.spacing) = (.vertical, .leading, 16)

        needs.setViews([asks, Self.row(ticks[0], "Accessibility", Self.label("To find your icons and open what you click.", .systemFont(ofSize: 12), .secondaryLabelColor)),
                        Self.row(ticks[1], Self.screenName, screenNote)], in: .top)
        (needs.orientation, needs.alignment, needs.spacing) = (.vertical, .leading, 12)
        needs.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

        for (button, action) in [(next, #selector(go)), (later, #selector(dismiss))] {
            (button.target, button.action, button.bezelStyle, button.controlSize) = (self, action, .push, .large)
        }
        next.keyEquivalent = "\r"
        later.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [later, next])
        (buttons.spacing, buttons.distribution) = (12, .fillEqually)

        let foot = Self.label("Smackintosh lives in the menu bar, under the cracked apple.\nCan’t see it there? Open the app again to start it.\nVersion \(version) · An homage to Newton Virus by Troika, 2005",
                              .systemFont(ofSize: 11), .tertiaryLabelColor)
        foot.alignment = .center

        let all = NSStackView(views: [head, facts, needs, buttons, foot])
        (all.orientation, all.spacing) = (.vertical, 24)
        all.setCustomSpacing(14, after: buttons)
        all.edgeInsets = NSEdgeInsets(top: 12, left: 40, bottom: 22, right: 40)   // the apple drops in from the top edge
        all.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(all)
        contentView = content
        var fit = [all.widthAnchor.constraint(equalToConstant: 440), buttons.widthAnchor.constraint(equalTo: facts.widthAnchor)]
        fit += [all.topAnchor.constraint(equalTo: content.topAnchor), all.bottomAnchor.constraint(equalTo: content.bottomAnchor)]
        fit += [all.leadingAnchor.constraint(equalTo: content.leadingAnchor), all.trailingAnchor.constraint(equalTo: content.trailingAnchor)]
        fit += [facts.widthAnchor.constraint(equalToConstant: 360), needs.widthAnchor.constraint(equalTo: facts.widthAnchor)]
        NSLayoutConstraint.activate(fit)
        refresh()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// There's no menu bar to give ⌘W and ⌘Q their usual meaning.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers {
        case "w": close()
        case "q": NSApp.terminate(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func close() {
        super.close()
        withExtendedLifetime(self) { onClose?() }   // which may let go of the window
    }

    func show() {
        if !isVisible { layoutIfNeeded(); center(); apple.drop() }
        NSApp.activate()
        makeKeyAndOrderFront(nil)
    }

    @objc private func go() { onStep?(step) }
    @objc private func dismiss() { close() }

    private func refresh() {
        let waiting = state.asked && !state.screen   // macOS asks once; after that it's a switch in System Settings
        next.title = switch step { case .icons: "Allow Accessibility…"; case .screen: waiting ? "Open System Settings…" : "Allow Screen Recording…"; case .start: "Launch Now" }
        asks.stringValue = step == .start ? Self.ready : state.icons || state.screen ? "One more thing to allow:" : "macOS has to allow two things first:"
        screenNote.stringValue = waiting ? "Switch Smackintosh on in the list and let macOS reopen it. Already on? Press ⌘Q, then open Smackintosh again."
            : "To take the picture. It records no sound, and saves and sends nothing." + (state.screen ? "" : " macOS will offer to reopen Smackintosh afterwards.")
        later.title = state.welcomed && step == .start ? "Close" : "Not Now"
        // Once everything is allowed and the intro has been seen, the permissions needn't be mentioned again.
        needs.isHidden = state.welcomed && step == .start
        for (tick, done) in zip(ticks, [state.icons, state.screen]) {
            tick.image = NSImage(systemSymbolName: done ? "checkmark.circle.fill" : "circle", accessibilityDescription: done ? "Allowed" : "Not allowed yet")
            tick.contentTintColor = done ? .systemGreen : .tertiaryLabelColor
        }
    }

    private static func label(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        (label.font, label.textColor, label.isSelectable) = (font, color, false)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    private static func row(_ symbol: String, _ title: String, _ text: String) -> NSView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .controlAccentColor
        return row(icon, title, label(text, .systemFont(ofSize: 12), .secondaryLabelColor))
    }

    /// A symbol with a title and a line or two beside it.
    private static func row(_ icon: NSImageView, _ title: String, _ note: NSTextField) -> NSView {
        icon.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        icon.imageScaling = .scaleNone
        let words = NSStackView(views: [label(title, .systemFont(ofSize: 13, weight: .semibold)), note])
        (words.orientation, words.alignment, words.spacing) = (.vertical, .leading, 2)
        let row = NSStackView(views: [icon, words])
        (row.alignment, row.spacing) = (.centerY, 12)
        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return row
    }
}

/// A rounded plate behind the permissions, right in light and dark.
private final class Plate: NSStackView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let layer else { return }
        (layer.backgroundColor, layer.cornerRadius, layer.cornerCurve) = (NSColor.quaternarySystemFill.cgColor, 10, .continuous)
    }
}

/// The apple from the menu bar: it drops in, lands, and cracks.
final class FallingApple: NSView {
    /// Seconds since it was let go; nil once it lies still.
    var moment: Double? { didSet { needsDisplay = true } }
    private var began = 0.0, link: CADisplayLink?
    private static let lands = 0.42, ends = 1.5

    override var intrinsicContentSize: NSSize { frame.size }

    func drop() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        (began, moment) = (CACurrentMediaTime(), 0)
        link?.invalidate()
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        let t = CACurrentMediaTime() - began
        moment = t < Self.ends ? t : nil
        if moment == nil { link?.invalidate(); link = nil }
    }

    override func viewDidMoveToWindow() { if window == nil { link?.invalidate(); link = nil } }

    override func draw(_ dirty: NSRect) {
        let t = moment ?? Self.ends, since = t - Self.lands, unit = bounds.width / 18
        // It falls like anything else, then gives a little as it lands and rocks open.
        let height = since < 0 ? 1 - (t / Self.lands) * (t / Self.lands) : 0
        let ring = since < 0 ? 0 : exp(-since * 6) * cos(since * 17)
        let squash = since < 0 ? 0 : 0.10 * exp(-since * 13) * cos(since * 24)
        let open = since < 0 ? 0 : 1 - exp(-since * 9)
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.translateBy(x: bounds.midX, y: 1.0 * unit + height * bounds.height)   // the ground is the apple's base
        c.scaleBy(x: unit * (1 + squash), y: unit * (1 - squash))
        c.translateBy(x: 0, y: 6.3)
        c.setAlpha(min(1, t / 0.12))
        NSColor.labelColor.set()
        App.drawApple(gap: 0.65 * open, lean: 0.05 * open + 0.07 * ring * (since < 0 ? 0 : 1))
    }
}
