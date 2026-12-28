import AppKit
import SpriteKit

/// The menu bar app.
@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = UserDefaults.standard
    let tilt = Tilt()
    let sound = Sound()
    var statusItem: NSStatusItem!

    // The current drop
    var overlay: Overlay?
    var scene: (any Show)?
    var escape: EscapeKey?
    var watchdog: Watchdog?
    var limit: Timer?, prompts: Timer?
    /// Where each icon's file was when the drop began.
    var files: Task<[ObjectIdentifier: URL], Never>?
    var dockCall: DockCall?
    var afterwards: (() -> Void)?
    /// Counts launches, so one that stalled can be told from the next.
    var runs = 0
    // Real things opened in front of Break
    var guest: Guest?, preview: Preview?
    /// The app that is on its way, and how many menus or closed windows may still lead to something.
    var opening: URL?, following = 0
    /// The app whose menus are in the menu bar, and the items there.
    var home: NSRunningApplication?, menuItems: Task<[MenuItem], Never>?
    var busy = false
    var intro: Welcome?, introClock: Timer?

    // Launch Later
    var laterAt: Date?, secret = false
    var laterClock: Timer?

    /// `--drop 8` runs one 8-second drop and quits.
    let oneShot: Double? = CommandLine.arguments.firstIndex(of: "--drop")
        .map { CommandLine.arguments.dropFirst($0 + 1).first.flatMap(Double.init) ?? 60 }

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings.register(defaults: ["sound": true, "seconds": 180.0])
        watch()
        if let oneShot {
            Task { await drop(seconds: oneShot, surprise: false) }
            return
        }
        warmUp()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.crackedApple()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        welcome()
    }

    /// Outside events that end a drop.
    private func watch() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(self, selector: #selector(closeNow), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(closeNow), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(closeNow), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(closeNow), name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        center.addObserver(self, selector: #selector(cameToFront), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    /// Another app came to the front, perhaps with a password prompt.
    @objc private func cameToFront(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard overlay != nil, app.map(isWelcome) != true else { return }
        // Closing or quitting what was opened brings the app before it back, sometimes a moment before its window is gone.
        if let app, Self.isOrdinary(app), let guest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, overlay != nil, guest.hasWindow, NSWorkspace.shared.frontmostApplication == app, !isWelcome(app) else { return }
                end(app)
            }
        } else { end(app) }
    }

    private func end(_ app: NSRunningApplication?) {
        Self.log.info("ended: \(app?.bundleIdentifier ?? "an app", privacy: .public) came to the front")   // info: kept in memory only
        tidyUp()
    }

    /// Opening the app again drops too, in case the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        dropNow()
        return false
    }

    var usesMouse: Bool { !tilt.available || settings.bool(forKey: "mouse") }
    var style: Style { settings.string(forKey: "style").flatMap(Style.init) ?? .break }

    /// Prepares shaders and the paper simulation ahead of the first drop.
    func warmUp() {
        let style = style
        if style != .paper { Crumple.forget() }
        guard style != .break else { return }
        let size = target?.frame.size
        Task.detached(priority: .utility) {
            if style.works, style == .paper, let size { Paper.prepare(size) }
        }
    }

    var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }
    var target: NSScreen? { NSScreen.screens.first(where: \.isBuiltIn) ?? NSScreen.screens.first }
}
