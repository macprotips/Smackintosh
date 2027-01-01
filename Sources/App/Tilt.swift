import Foundation
import IOKit.hid
import simd

/// Screen gravity in g (x right, y up) from the accelerometer in the keyboard half. Sensor axes: x right, y towards
/// the hinge, z up; flat and still reads (0, 0, -1).
func screenGravity(_ a: SIMD3<Double>, lidDegrees: Double, invertX: Bool = false) -> SIMD2<Double> {
    let lid = lidDegrees * .pi / 180
    return SIMD2(invertX ? -a.x : a.x, a.z * sin(lid) - a.y * cos(lid))
}

/// Smoothed gravity for the Metal styles: ignores shaky hands and follows real, lasting tilts.
struct Calm {
    // Tuned on one MacBook. A longer `lag` is calmer, a larger `sideways` tilts more.
    static let lag = 0.2, sideways = 0.75, ignored = 0.02
    private var held: SIMD2<Double>?, first = SIMD2(0.0, -1.0), second = SIMD2(0.0, -1.0)

    mutating func feel(_ new: SIMD2<Double>, after seconds: Double) -> SIMD2<Double> {
        let g = SIMD2(new.x * Self.sideways, new.y)
        guard let last = held else { (held, first, second) = (g, g, g); return g }
        // Ignores the first bit of any change, so a Mac at rest stays at rest.
        let off = g - last, size = simd_length(off)
        let aim = size > Self.ignored ? last + off * (size - Self.ignored) / size : last
        held = aim
        let share = 1 - exp(-seconds / Self.lag)
        first += (aim - first) * share
        second += (first - second) * share
        return second
    }
}

/// Tells a slap on the Mac from typing and tilting, by the jump between two readings.
struct Knock {
    // 3 times the largest jump in normal use of one MacBook. Raise it if typing triggers it, lower it if
    // slaps are missed.
    static let threshold = 0.1
    private var last: SIMD3<Double>?, wait = 0

    /// Strength from 1 to 2.5, once per knock. Expects about 100 readings a second.
    mutating func feel(_ a: SIMD3<Double>) -> Double? {
        defer { last = a; wait -= 1 }
        guard let last, wait <= 0 else { return nil }
        let jump = simd_distance(a, last)
        guard jump > Self.threshold else { return nil }
        wait = 25   // the case rings for a moment
        return min(jump / Self.threshold, 2.5)
    }
}

/// The MacBook motion and lid sensors. Undocumented, so any step may fail and leave `available` false.
final class Tilt {
    private var accel: IOHIDDevice?
    private var lid: IOHIDDevice?
    private let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    private var running = false, woken = false
    private(set) var reading: SIMD3<Double>?
    private(set) var lidDegrees = 110.0
    var onKnock: ((Double) -> Void)?
    private var knock = Knock()

    var available: Bool { accel != nil }

    init() {
        accel = Self.open("accel")
        lid = Self.open("las")
    }

    private static func open(_ product: String) -> IOHIDDevice? {
        find(product, in: "AppleSPUHIDDevice") { service in
            guard let device = IOHIDDeviceCreate(nil, service), IOHIDDeviceOpen(device, 0) == kIOReturnSuccess else { return nil }
            return device
        }
    }

    private static func find<T>(_ product: String, in kind: String, _ use: (io_service_t) -> T?) -> T? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind), &iterator) == 0 else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let name = IORegistryEntryCreateCFProperty(service, "Product" as CFString, nil, 0)?.takeRetainedValue() as? String
            if name == product, let found = use(service) { return found }
        }
        return nil
    }

    /// Microseconds between readings. 0 is asleep, as the sensor is after a restart.
    static var interval: Int? {
        get { find("accel", in: "AppleSPUHIDDriver") { IORegistryEntryCreateCFProperty($0, "ReportInterval" as CFString, nil, 0)?.takeRetainedValue() as? Int } }
        set { _ = find("accel", in: "AppleSPUHIDDriver") { IORegistryEntrySetCFProperty($0, "ReportInterval" as CFString, (newValue ?? 0) as CFNumber) } }
    }

    func start() {
        guard let accel, !running else { return }
        running = true
        reading = nil
        knock = Knock()
        IOHIDDeviceRegisterInputReportCallback(accel, buffer, 64, { context, _, _, _, _, report, length in
            guard length >= 18, let context else { return }
            func axis(_ o: Int) -> Double {
                let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(report[o + $1]) << (8 * UInt32($1)) }
                return Double(Int32(bitPattern: raw)) / 65536
            }
            let tilt = Unmanaged<Tilt>.fromOpaque(context).takeUnretainedValue()
            let new = SIMD3(axis(6), axis(10), axis(14))
            // Light smoothing hides sensor noise but lets a shake through.
            tilt.reading = tilt.reading.map { $0 + (new - $0) * 0.3 } ?? new
            if let strength = tilt.knock.feel(new) { tilt.onKnock?(strength) }
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(accel, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        // Another app may be using it at its own pace.
        woken = Self.interval == 0
        if woken { Self.interval = 10_000 }
        updateLid()
    }

    func stop() {
        guard let accel, running else { return }
        running = false
        if woken { Self.interval = 0 }
        IOHIDDeviceUnscheduleFromRunLoop(accel, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    func updateLid() {
        guard let lid else { return }
        var report = [UInt8](repeating: 0, count: 8), length = 8
        guard IOHIDDeviceGetReport(lid, kIOHIDReportTypeFeature, 1, &report, &length) == kIOReturnSuccess, length >= 3 else { return }
        let degrees = Double(UInt16(report[1]) | UInt16(report[2]) << 8)
        if (1...360).contains(degrees) { lidDegrees = degrees }
    }
}
