/// Slipring's own sounds, synthesized from scratch, after the original's recipes.
///
/// They are voice-like on purpose: the noise cancellation in meeting apps removes what does not resemble speech.
import Foundation

enum Effect: CaseIterable {
    case hum     // rises while the gesture is held
    case vanish
    case arrive
    case ready   // for the user only: the room photo is taken
}

enum Sounds {
    static let rate = 48_000.0
    static let peak: Float = 0.7
    private static let quiet: Float = 0.2

    /// A short hiss that strikes into a falling, ringing tone.
    static func vanish() -> [Float] {
        var noise = Noise(seed: 5)
        var last = noise.next()
        var tone = Voice([(330, 130, 1), (2400, 300, 0.8), (3200, 350, 0.5)])
        return make(seconds: 1, attack: 0.005, release: 0.15, peak: peak) { t in
            let fresh = noise.next()
            defer { last = fresh }
            let hiss = (fresh - last) * exp(-pow((t - 0.05) / 0.035, 2)) * 0.8
            let tail = tone.next(270 - 50 * t) * min(max((t - 0.08) / 0.03, 0), 1) * exp(-1.6 * t)
            return hiss + tail + (t > 0.08 ? 0.35 * bell(t, 1890, 5) : 0)
        }
    }

    /// A chime with a quickly rising, sung tone underneath.
    static func arrive() -> [Float] {
        var tone = Voice([(500, 200, 1), (2300, 350, 0.7), (3100, 400, 0.4)])
        return make(seconds: 0.9, attack: 0.03, release: 0.15, peak: peak) { t in
            let pitch = 300 + 180 * min(t / 0.18, 1) + 5 * sin(2 * .pi * 5.5 * t)
            return tone.next(pitch) * exp(-1.8 * t) + 0.5 * bell(t, 1440, 5)
        }
    }

    static func ready() -> [Float] {
        make(seconds: 0.35, attack: 0.005, release: 0.1, peak: quiet * 2) { bell($0, 880, 6) }
    }

    static func hum(seconds: Double) -> [Float] {
        make(seconds: seconds, attack: 0.004, release: 0.004, peak: quiet) { t in
            let tone = sin(2 * .pi * 110 * t) + 0.5 * sin(2 * .pi * 165.5 * t) + 0.25 * sin(2 * .pi * 331 * t)
            return tone * pow(t / seconds, 2)
        }
    }

    private static func make(seconds: Double, attack: Double, release: Double, peak: Float,
                             _ wave: (Double) -> Double) -> [Float] {
        let count = Int(seconds * rate), end = Double(count - 1) / rate
        let samples = (0..<count).map { i in
            let t = Double(i) / rate
            return Float(wave(t) * min(t / attack, 1) * min((end - t) / release, 1))
        }
        return level(samples, to: peak)
    }

    static func level(_ samples: [Float], to peak: Float) -> [Float] {
        let loudest = samples.reduce(0) { max($0, abs($1)) }
        return loudest > 0 ? samples.map { $0 / loudest * peak } : samples
    }

    private static func bell(_ t: Double, _ hz: Double, _ decay: Double) -> Double {
        [(1, 1, 1), (2.01, 0.5, 1.5), (3.02, 0.25, 2.2)].reduce(0) { sum, partial in
            sum + partial.1 * sin(2 * .pi * hz * partial.0 * t) * exp(-decay * partial.2 * t)
        }
    }

    /// Harmonics of a moving pitch, weighted by vowel-like resonances (centre Hz, width Hz, level).
    private struct Voice {
        let resonances: [(Double, Double, Double)]
        var phase = 0.0

        init(_ resonances: [(Double, Double, Double)]) {
            self.resonances = resonances
        }

        mutating func next(_ pitch: Double) -> Double {
            phase += 2 * .pi * pitch / rate
            return (1..<24).reduce(0) { sum, n in
                let f = Double(n) * pitch
                guard f < 7500 else { return sum }
                let gain = resonances.reduce(0.03) { $0 + $1.2 * exp(-pow((f - $1.0) / $1.1, 2)) }
                return sum + gain * sin(Double(n) * phase)
            }
        }
    }

    /// Repeatable noise with a normal distribution.
    private struct Noise {
        var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        private mutating func uniform() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return (Double((z ^ (z >> 31)) >> 11) + 0.5) / 9_007_199_254_740_992
        }

        mutating func next() -> Double {
            sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform())
        }
    }
}
