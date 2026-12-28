import AppKit

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T?) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}

extension CGRect {
    func scaled(_ s: CGFloat) -> CGRect { CGRect(x: minX * s, y: minY * s, width: width * s, height: height * s) }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID() }
    var isBuiltIn: Bool { CGDisplayIsBuiltin(displayID) != 0 }
    /// The screen's full rate, or less to save power.
    var framesPerSecond: Int { ProcessInfo.processInfo.isLowPowerModeEnabled ? min(60, maximumFramesPerSecond) : maximumFramesPerSecond }
    /// Camera housing in points, top-left origin.
    var notch: CGRect? {
        guard let l = auxiliaryTopLeftArea, let r = auxiliaryTopRightArea, safeAreaInsets.top > 0 else { return nil }
        return CGRect(x: l.maxX - frame.minX, y: 0, width: r.minX - l.maxX, height: safeAreaInsets.top)
    }
}

extension CGRect { var center: CGPoint { CGPoint(x: midX, y: midY) } }
