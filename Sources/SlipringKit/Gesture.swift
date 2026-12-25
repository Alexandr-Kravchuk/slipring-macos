/// The gesture, as pure logic: is this an open palm, and has it been held still long enough?
/// Positions are in pixels, measured from the top left.
import simd

typealias Point = SIMD2<Double>

/// An open hand that is turned towards the camera.
struct Palm: Equatable {
    var tip: Point    // of the middle finger: the part that moves the most when a hand waves, however it does that
    var size: Double  // from the wrist to the knuckle of the middle finger
}

/// The parts of a hand that the gesture depends on.
struct Hand {
    var wrist, indexKnuckle, middleKnuckle, littleKnuckle, indexTip, middleTip, ringTip, littleTip: Point

    private var size: Double { distance(middleKnuckle, wrist) + 1e-6 }
    private func reach(_ tip: Point) -> Double { distance(tip, wrist) / size }
    private var width: Double { distance(indexKnuckle, littleKnuckle) / size }
    private var height: Double { (wrist.y - middleKnuckle.y) / size }

    /// The sign for "stop": four straight fingers that point up, by someone who sits at the camera. The face does not matter,
    /// since a hand in front of the camera often hides it.
    ///
    /// The limits come from the log of someone who tried it. People turn and lean the hand far more than they think, and a
    /// hand that is held up for long is rarely quite straight. What keeps other hands out is that it has to stay still.
    ///
    /// macOS cannot tell the palm from the back of the hand, so both count.
    func palm(inPictureOf pictureHeight: Double) -> Palm? {
        let straight = min(reach(indexTip), reach(middleTip), reach(ringTip)) > 1.4 && reach(littleTip) > 1.2
        let facing = width > 0.15    // not quite from the side
        let upright = height > 0.45  // 63 degrees off, at most
        let near = size > 0.07 * pictureHeight  // about 1.5 m away, with a usual webcam
        return straight && facing && upright && near ? Palm(tip: middleTip, size: size) : nil
    }

    /// Three fingers are straight, so this may have been meant as the gesture.
    var isAlmostOpen: Bool { [indexTip, middleTip, ringTip, littleTip].filter { reach($0) > 1.25 }.count >= 3 }

    /// What the limits above are compared with, for the log.
    func measures(inPictureOf pictureHeight: Double) -> String {
        let values = [("index", reach(indexTip)), ("middle", reach(middleTip)), ("ring", reach(ringTip)), ("little", reach(littleTip)),
                      ("width", width), ("upright", height), ("size", size / pictureHeight)]
        return values.map { "\($0.0) \(($0.1 * 100).rounded() / 100)" }.joined(separator: ", ")
    }
}

/// Counts how long the palm is held. It has to stay where it is, so that waving or talking with the hands does not count.
struct HoldDetector {
    enum Event: Equatable {
        case holdStart(until: Double)  // the time at which it will count. Not sent for a hand that only passes by
        case fire, abandon
    }

    static let gap = 0.5      // seconds without any picture after which a hold starts over
    static let dropout = 0.1  // seconds a detection may flicker without ending the hold
    static let rearm = 0.5    // seconds the hand must be away before the gesture counts again
    static let still = 0.5    // how far the fingertip may move during a hold, in palms
    static let brief = 0.15   // seconds before a hold is worth a word
    private static let tiny = 1e-6

    let hold: Double
    private var start: (time: Double, low: Point, high: Point, told: Bool)?  // `low` and `high`: where the fingertip has been
    private var last = 0.0
    private var fired = false

    init(hold: Double) {
        self.hold = hold
    }

    mutating func update(palm: Palm?, at t: Double) -> Event? {
        guard let palm else {
            guard let begun = start else { return nil }
            let away = t - last
            if fired && away >= Self.rearm - Self.tiny {
                start = nil
                fired = false
            } else if !fired && away > Self.dropout + Self.tiny {
                start = nil
                return begun.told ? .abandon : nil
            }
            return nil
        }
        defer { last = t }
        guard var begun = start, fired || t - last <= Self.gap else {
            let told = start?.told ?? false
            start = (t, palm.tip, palm.tip, false)
            return told ? .abandon : nil
        }
        if fired { return nil }
        begun.low = min(begun.low, palm.tip)
        begun.high = max(begun.high, palm.tip)
        if distance(begun.low, begun.high) > Self.still * palm.size {
            start = (t, palm.tip, palm.tip, false)
            return begun.told ? .abandon : nil
        }
        defer { start = begun }
        if t - begun.time >= hold - Self.tiny {
            fired = true
            return .fire
        }
        if !begun.told && t - begun.time >= Self.brief - Self.tiny {
            begun.told = true
            return .holdStart(until: begun.time + hold)
        }
        return nil
    }
}
