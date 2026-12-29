import AppKit
import AVFoundation

/// Small synthesised sounds; no audio files.
final class Sound {
    enum Kind: Int { case thud, crack, plop, rumble, crumple, bin, tap, knock, empty, water, drain }
    /// One sound to play. `pan` runs from -1 (left) to 1 (right), `volume` up to 1.
    struct Cue { var kind: Kind, pan = 0.0, volume = 1.0 }
    var enabled = true

    private let engine = AVAudioEngine()
    private let players = (0..<8).map { _ in AVAudioPlayerNode() }
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    /// A few takes of each sound, so the ones heard often are never twice the same.
    private(set) var buffers: [[AVAudioPCMBuffer]] = []
    private lazy var emptying = NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/finder/empty trash.aif", byReference: true)
    /// Written here and read while the sound is made: how much the water moves, where, and a count that shows it's still being said.
    private let wanted = UnsafeMutablePointer<(level: Float, pan: Float, drain: Float, count: Int)>.allocate(capacity: 1)
    private let water = UnsafeMutablePointer<Water>.allocate(capacity: 1)

    init() {
        for p in players { engine.attach(p); engine.connect(p, to: engine.mainMixerNode, format: format) }
        engine.mainMixerNode.outputVolume = 0.4
        wanted.initialize(to: (0, 0, 0, 0))
        water.initialize(to: Water())
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        var seen = 0, since = 0
        let source = AVAudioSourceNode(format: stereo) { [wanted, water] silent, _, count, list in
            let sides = UnsafeMutableAudioBufferListPointer(list), now = wanted.pointee
            since = now.count == seen ? since + Int(count) : 0
            seen = now.count
            // If nobody says so any more, it falls silent by itself.
            let heard = water.pointee.render(left: sides[0].mData!.assumingMemoryBound(to: Float.self), right: sides[1].mData!.assumingMemoryBound(to: Float.self),
                                             count: Int(count), level: since > 8820 ? 0 : now.level, pan: now.pan, drain: since > 8820 ? 0 : now.drain)
            if !heard { silent.pointee = true }
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: stereo)
        let single = [
            render(0.35) { t, noise in sin(2 * .pi * (52 * t + 3 * (1 - exp(-t * 30)))) * exp(-t * 13) + noise * 0.3 * exp(-t * 160) },
            render(0.4) { t, noise in
                noise * (exp(-t * 90) + 0.6 * (t > 0.045 ? exp(-(t - 0.045) * 110) : 0) + 0.35 * (t > 0.11 ? exp(-(t - 0.11) * 60) : 0))
            },
            // A drop into water: a short rising tone.
            render(0.3) { t, _ in 0.7 * sin(2 * .pi * (330 * t + 1500 * t * t)) * min(1, t * 400) * exp(-t * 19) },
            // The hole opening: a deep, sinking note.
            render(4.5) { t, _ in
                let deep = 2 * .pi * (38 * t + 9 * (1 - exp(-t * 1.6)))
                return 0.42 * (sin(deep) + 0.7 * sin(deep * 1.013) + 0.35 * sin(deep * 2.01)) * min(1, t * 5) * exp(-t * 0.9) * min(1, (4.5 - t) * 2)
            },
            crumpling(),
            // Paper dropping into a plastic bin: two knocks and some rustling.
            render(0.6) { t, noise in
                0.5 * Self.plastic(t, fading: 21) + 0.2 * Self.plastic(t - 0.13, fading: 21) + noise * 0.13 * exp(-t * 26) * (0.6 + 0.4 * sin(t * 190))
            },
        ]
        buffers = single.map { [$0] } + [(0..<6).map { _ in tap() }, (0..<3).map { _ in
            // The ball against the bin: one soft, hollow knock, tuned a little differently each time.
            let tune = Double.random(in: 0.96...1.04)
            return render(0.22) { t, noise in 0.34 * Self.plastic(t * tune, fading: 36) * min(1, t * 800) + noise * 0.1 * exp(-t * 70) }
        }]
    }

    /// The bin's plastic wall, struck.
    private static func plastic(_ t: Double, fading: Double) -> Double {
        t < 0 ? 0 : (sin(2 * .pi * 118 * t) + 0.55 * sin(2 * .pi * 197 * t) + 0.3 * sin(2 * .pi * 331 * t)) * exp(-t * fading)
    }

    private func render(_ seconds: Double, _ wave: (Double, Double) -> Double) -> AVAudioPCMBuffer {
        let count = AVAudioFrameCount(seconds * 44100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        buffer.frameLength = count
        for i in 0..<Int(count) { buffer.floatChannelData![0][i] = Float(max(-1, min(1, wave(Double(i) / 44100, .random(in: -1...1))))) }
        return buffer
    }

    /// Paper being crushed: thousands of tiny snaps in three squeezes.
    private func crumpling() -> AVAudioPCMBuffer {
        var snap = 0.0, pitch = 0.0, ring = 0.0, last = 0.0
        return render(2.5) { t, noise in
            func squeeze(_ a: Double, _ b: Double) -> Double { t > a && t < b ? sin(.pi * pow((t - a) / (b - a), 0.7)) : 0 }
            let force = 0.9 * squeeze(0.05, 0.95) + squeeze(0.95, 1.6) + 0.8 * squeeze(1.6, 2.25) + 0.12 * exp(-max(0, t - 2.2) * 6)
            if Double.random(in: 0...1) < force * 0.011 { snap = .random(in: 0.15...1) * (0.4 + 0.6 * force); pitch = .random(in: 0.25...0.95) }
            snap *= 0.985
            ring += (noise - ring) * pitch
            defer { last = ring }
            return ((ring - last * 0.6) * snap * 1.1 + noise * 0.02 * force) * min(1, (2.5 - t) * 8)
        }
    }

    /// A paper ball touching something: a soft, dry pat, and a few creases giving way.
    private func tap() -> AVAudioPCMBuffer {
        var snap = 0.0, pitch = Double.random(in: 0.15...0.4), ring = 0.0, last = 0.0, soft = 0.0
        let body = Double.random(in: 150...210)
        let buffer = render(0.11) { t, noise in
            if Double.random(in: 0...1) < 0.005 * exp(-t * 40) { snap = .random(in: 0.3...0.8); pitch = .random(in: 0.15...0.5) }
            snap *= 0.994
            ring += (noise - ring) * pitch
            defer { last = ring }
            soft += ((ring - last * 0.6) * (exp(-t * 60) + snap * 0.8) - soft) * 0.5   // less hiss than the crumpling
            return (soft + 0.05 * sin(2 * .pi * body * t) * exp(-t * 55)) * min(1, t * 1500) * min(1, (0.11 - t) * 200)
        }
        // Every take is as loud as the next.
        let wave = UnsafeMutableBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)), peak = wave.map(abs).max()!
        for i in wave.indices { wave[i] *= 0.6 / peak }
        return buffer
    }

    func start() { if enabled { try? engine.start() } }
    func stop() {
        players.forEach { $0.stop() }
        engine.stop()
        (wanted.pointee.level, wanted.pointee.drain) = (0, 0)
        water.pointee.hush()
    }

    /// `pan` runs from -1 (left) to 1 (right). Water has no takes: `volume` is how much it moves, to be said again every frame.
    func play(_ kind: Kind, pan: Double = 0, volume: Double = 1) {
        guard enabled, engine.isRunning else { return }
        let side = Float(max(-1, min(1, pan)) * 0.7)
        if kind == .water {
            wanted.pointee = (Float(volume), side, wanted.pointee.drain, wanted.pointee.count &+ 1)
            return
        }
        if kind == .drain {   // `volume` is how far it has got
            wanted.pointee.drain = Float(volume)
            return
        }
        if kind == .empty {   // the Mac's own
            emptying?.volume = 0.5
            emptying?.play()
            return
        }
        let player = players[kind.rawValue]
        player.pan = side
        player.volume = Float(volume)
        player.scheduleBuffer(buffers[kind.rawValue].randomElement()!, at: nil, options: .interrupts)
        player.play()
    }
}

/// Water sloshing: nothing but bubbles of every size, each a fading note that rises a little (van den Doel,
/// "Physically-based models for liquid sounds", 2005). They come in a crowd when a wave meets a wall and thin out after.
/// No noise, which sounds like surf. Runs on the audio thread, so its memory is allocated once.
struct Water {
    private struct Bubble { var turn: Float = 0, step: Float = 0, rise: Float = 0, left: Float = 0, right: Float = 0, fade: Float = 0 }
    private static let most = 96, rate: Float = 44100
    private let bubbles: UnsafeMutablePointer<Bubble>
    private var level: Float = 0, pan: Float = 0, usual: Float = 0, slap: Float = 0, glug: Float = 0
    private var seed: UInt32 = 0x9E37_79B9

    init() {
        bubbles = .allocate(capacity: Self.most)
        bubbles.initialize(repeating: Bubble(), count: Self.most)
    }

    mutating func hush() {
        bubbles.update(repeating: Bubble(), count: Self.most)
        (level, usual, slap, glug) = (0, 0, 0, 0)
    }

    /// 0 to 1. The system's own generator may lock.
    private mutating func random() -> Float {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
        return Float(seed >> 8) / 16_777_216
    }

    /// `level` runs from 0 to 1, and so does `drain` while the plug is out. Returns whether there was anything to hear.
    mutating func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count: Int, level wanted: Float, pan side: Float, drain: Float = 0) -> Bool {
        left.update(repeating: 0, count: count)
        right.update(repeating: 0, count: count)
        var heard = false
        if wanted > 0 || level > 0 || slap > 0 || drain > 0 {
            heard = true
            if level == 0 { pan = side }
            for _ in 0..<count {
                level += (wanted - level) * 0.002   // 10 ms, so steps don't click
                pan += (side - pan) * 0.0005
                // A sudden rise is a wave hitting a wall.
                usual += (wanted - usual) * 0.00015
                if wanted - usual > 0.12, slap < 0.3 * (wanted - usual) { slap = min(1, 1.6 * (wanted - usual)) }
                slap *= 0.99975
                if random() * Self.rate < level * (15 + 85 * level) + 600 * slap { bubble() }
                // The drain gulps air, faster and higher as the water runs out.
                if drain > 0 {
                    glug -= (3.5 + 7 * drain * drain) / Self.rate
                    if glug <= 0 {
                        glug = 0.75 + 0.5 * random()
                        gulp(drain)
                    }
                    if random() * Self.rate < 45 { bubble() }
                }
            }
            if wanted == 0, drain == 0, level < 0.001, slap < 0.001 { (level, slap) = (0, 0) }
        }
        for k in 0..<Self.most where bubbles[k].left + bubbles[k].right > 0 {
            heard = true
            var b = bubbles[k]
            for i in 0..<count {
                let wave = sin(b.turn)
                left[i] += wave * b.left
                right[i] += wave * b.right
                b.turn += b.step
                b.step += b.rise
                b.left *= b.fade
                b.right *= b.fade
            }
            if b.turn > 2 * .pi { b.turn.formRemainder(dividingBy: 2 * .pi) }
            if b.left + b.right < 1e-4 { (b.left, b.right) = (0, 0) }
            bubbles[k] = b
        }
        // Rounds off the peaks when several big ones meet.
        if heard { for i in 0..<count { left[i] = 0.7 * tanh(left[i] / 0.7); right[i] = 0.7 * tanh(right[i] / 0.7) } }
        return heard
    }

    /// One gulp of the drain: a big bubble, low and round, whose note rises as it closes.
    private mutating func gulp(_ drain: Float) {
        guard let k = (0..<Self.most).first(where: { bubbles[$0].left + bubbles[$0].right == 0 }) else { return }
        let note = 2 * .pi * (190 + 130 * drain + 70 * random()) / Self.rate, dying = 26 / Self.rate
        let loud = (0.10 + 0.05 * random()) * min(1, drain * 6)
        bubbles[k] = Bubble(turn: 0, step: note, rise: note * 7 / Self.rate, left: loud, right: loud, fade: exp(-dying))
    }

    /// Starts one, if a voice is free. Mostly small ones, with a few big ones for the glug underneath.
    private mutating func bubble() {
        guard let k = (0..<Self.most).first(where: { bubbles[$0].left + bubbles[$0].right == 0 }) else { return }
        let share = random(), size = 0.9 * pow((6 + 4 * level) / 0.9, share * share.squareRoot()), r = size / 1000   // the radius, in mm and m
        let note = 2 * .pi * 3 / r / Self.rate, dying = (0.13 / r + 0.0072 * pow(r, -1.5)) / Self.rate, rising: Float = random() < 0.3 ? 0 : 0.1
        let depth = random(), loud = 0.045 * pow(size / 4, 1.2) * (0.1 + 0.9 * depth * depth) * (0.4 + 1.1 * level), spot = max(-1, min(1, pan + (random() - 0.5) * 0.5))
        bubbles[k] = Bubble(turn: 0, step: note, rise: 2 * rising * dying * note, left: loud * (1 - spot).squareRoot(), right: loud * (1 + spot).squareRoot(), fade: exp(-dying))
    }
}
