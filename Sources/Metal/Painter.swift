import AppKit
import SpriteKit

/// A style, as the app sees it.
@MainActor protocol Show: AnyObject {
    var gravitySource: () -> SIMD2<Double> { get set }
    var hint: CollapseScene.Steering? { get set }
    var onEscape: (() -> Void)? { get set }
    var onFirstFrame: (() -> Void)? { get set }
    /// What's being dragged hit something.
    var onBump: (() -> Void)? { get set }
    var isDragging: Bool { get }
    var frameTimes: [Double] { get }
    func begin()
    func jolt(_ strength: Double)
    /// Puts everything back. Returns how long that takes.
    func restore() -> TimeInterval
}

extension CollapseScene: Show {}

/// A style drawn with Metal. Speeds and forces are in points, y up.
protocol Painter: AnyObject {
    var device: MTLDevice { get }
    var colorSpace: CGColorSpace { get }
    var gravity: SIMD2<Float> { get set }
    var pointer: (at: SIMD2<Float>, speed: SIMD2<Float>, pressed: Bool)? { get set }
    var time: Double { get }
    /// When it starts to look different from the desktop.
    var landing: Double { get }
    /// Its first sound, and how long after `landing` it plays.
    var arrival: (Sound.Kind, Double) { get }
    /// Nothing is left to see.
    var finished: Bool { get }
    /// Whether there's something to pick up here; nil if anywhere will do.
    func grabs(at p: SIMD2<Float>) -> Bool?
    /// Whether the Trash here has something in it; nil if there's no Trash here.
    func trash(at p: SIMD2<Float>) -> Bool?
    func emptyTrash()
    /// Where to offer emptying the Trash by itself, once.
    func offerEmptying() -> SIMD2<Float>?
    /// Whether the dragged thing hit something since the last call.
    func bumped() -> Bool
    /// Sounds to play since the last call.
    func sounds() -> [Sound.Cue]
    func commands() -> MTLCommandBuffer?
    func begin()
    func jolt(_ strength: Double)
    func restore() -> TimeInterval
    /// Advances by `seconds` and draws.
    func draw(into target: MTLTexture, after seconds: Double, _ commands: MTLCommandBuffer)
}

extension Painter {
    var finished: Bool { false }
    func grabs(at p: SIMD2<Float>) -> Bool? { nil }
    func trash(at p: SIMD2<Float>) -> Bool? { nil }
    func emptyTrash() {}
    func offerEmptying() -> SIMD2<Float>? { nil }
    func bumped() -> Bool { false }
    func sounds() -> [Sound.Cue] { [] }
}
