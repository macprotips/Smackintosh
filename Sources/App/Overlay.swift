import AppKit
import Carbon.HIToolbox

/// The borderless window that covers the screen.
final class Overlay: NSPanel {
    override var canBecomeKey: Bool { true }
    /// From then on, any key calls `onAnyKey`.
    var anyKeyAfter = Date.distantFuture, onAnyKey: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.isARepeat, Date() > anyKeyAfter { onAnyKey?() } else { super.sendEvent(event) }
    }

    /// Lets a background app hide the pointer or turn it into a hand. Undocumented; without it the pointer just stays an arrow.
    static let controlPointer: Void = {
        let all = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connect = dlsym(all, "_CGSDefaultConnection"), let set = dlsym(all, "CGSSetConnectionProperty") else { return }
        let me = unsafeBitCast(connect, to: (@convention(c) () -> Int32).self)()
        _ = unsafeBitCast(set, to: (@convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32).self)(me, me, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()
}

/// Esc during a drop. A hot key works in any app and needs no permission.
final class EscapeKey {
    private var hotKey: EventHotKeyRef?, handler: EventHandlerRef?
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            Unmanaged<EscapeKey>.fromOpaque(context!).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x574E4446, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
