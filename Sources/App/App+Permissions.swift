@preconcurrency import ApplicationServices
import AppKit

/// Accessibility and Screen Recording, and the intro window that asks for them.
extension App {
    private var allowed: Welcome.State {
        Welcome.State(icons: AXIsProcessTrusted(), screen: CGPreflightScreenCaptureAccess(), asked: settings.bool(forKey: "askedScreen"),
                      welcomed: settings.bool(forKey: "welcomed"), tilts: !usesMouse, seconds: settings.double(forKey: "seconds"))
    }

    /// Whether both are allowed. If not, the intro asks for what's missing.
    func permitted() -> Bool {
        let now = allowed
        if now.icons && now.screen { return true }
        showIntro()
        return false
    }

    /// At launch: the intro, until it has been seen with everything allowed.
    func welcome() {
        let now = allowed
        if !(now.icons && now.screen && now.welcomed) { showIntro() }
    }

    func showIntro() {
        if overlay != nil {   // it would open behind the picture
            after { [weak self] in self?.showIntro() }
            return tidyUp()
        }
        if intro == nil {
            let window = Welcome(allowed, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            window.onStep = { [weak self] in self?.take($0) }
            window.onClose = { [weak self] in self?.introClosed() }
            intro = window
            // macOS doesn't say when a permission is given.
            introClock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if let self { self.intro?.state = self.allowed } }
            }
        }
        intro?.state = allowed
        intro?.show()
    }

    private func take(_ step: Welcome.Step) {
        switch step {
        case .icons:
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screen where settings.bool(forKey: "askedScreen"):   // macOS only asks once
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        case .screen:
            settings.set(true, forKey: "askedScreen")
            CGRequestScreenCaptureAccess()
        case .start:
            intro?.close()
            dropNow()
        }
    }

    private func introClosed() {
        introClock?.invalidate()
        (intro, introClock) = (nil, nil)
        let now = allowed
        if now.icons && now.screen { settings.set(true, forKey: "welcomed") }
    }
}
