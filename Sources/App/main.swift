import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

if CommandLine.arguments.contains("--check") {
    selfCheck()
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate   // weak reference; run() keeps this scope alive
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
