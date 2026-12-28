import AppKit
import QuickLookUI
import UniformTypeIdentifiers

/// A file's preview, in front of the drop. The app's own window, as the system's panel would open behind it.
final class Preview: NSPanel {
    var onClose: (() -> Void)?
    private let quickLook = QLPreviewView(frame: .zero, style: .normal)!

    init(_ url: URL, over overlay: NSWindow) {
        let size = Self.size(for: url, in: overlay.frame.size), middle = CGPoint(x: overlay.frame.midX, y: overlay.frame.midY)
        super.init(contentRect: CGRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = FileManager.default.displayName(atPath: url.path)
        level = NSWindow.Level(overlay.level.rawValue + 1)
        collectionBehavior = overlay.collectionBehavior
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        minSize = NSSize(width: 240, height: 180)
        quickLook.autostarts = true
        quickLook.shouldCloseWithWindow = false
        contentView = quickLook
        quickLook.previewItem = url as NSURL
    }

    override var canBecomeKey: Bool { true }

    /// Space and Esc close it, whatever it shows.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 49 || event.keyCode == 53 { if !event.isARepeat { close() } } else { super.sendEvent(event) }
    }

    override func close() {
        guard let done = onClose else { return super.close() }
        onClose = nil
        quickLook.close()
        super.close()
        done()
    }

    /// Pictures keep their shape; everything else gets a page or, for folders and apps, a card.
    private static func size(for url: URL, in screen: CGSize) -> CGSize {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? .data, most = CGSize(width: screen.width * 0.6, height: screen.height * 0.7)
        var size = CGSize(width: 620, height: 780)
        if type.conforms(to: .directory) { size = CGSize(width: 560, height: 340) }
        else if type.conforms(to: .audiovisualContent) { size = CGSize(width: 1280, height: 720) }
        else if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let w = info[kCGImagePropertyPixelWidth] as? CGFloat, let h = info[kCGImagePropertyPixelHeight] as? CGFloat, w > 0, h > 0 {
            size = info[kCGImagePropertyOrientation] as? Int ?? 1 > 4 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)   // stored sideways
        }
        let fit = min(1, most.width / size.width, most.height / size.height)
        return CGSize(width: max(size.width * fit, 240), height: max(size.height * fit, 180))
    }
}
