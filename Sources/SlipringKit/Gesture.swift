/// The gesture, as pure logic: is this the pose, and has it been held long enough?
/// Positions are in pixels, measured from the top left.
import simd

typealias Point = SIMD2<Double>

struct Box: Equatable {
    var x, y, w, h: Double

    var centre: Point { Point(x + w / 2, y + h / 2) }

    /// This box moved a part of the way towards another one.
    func eased(towards other: Box, by share: Double) -> Box {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * share }
        return Box(x: mix(x, other.x), y: mix(y, other.y), w: mix(w, other.w), h: mix(h, other.h))
    }
}

/// The parts of a hand that the pose depends on.
struct Hand {
    var wrist, thumbTip, indexTip, middleKnuckle, middleTip, ringTip, littleTip: Point

    /// Index and middle fingertips together at the forehead or temple, other fingers folded away.
    ///
    /// The limits are the original Slipring's, tuned there on recordings of real gestures against glasses,
    /// headphones and face touching.
    func isPose(at face: Box) -> Bool {
        let palm = distance(middleKnuckle, wrist) + 1e-6
        func apart(_ a: Point, _ b: Point) -> Double { distance(a, b) / palm }
        let tip = (indexTip + middleTip) / 2
        let near = tip.x > face.x - 0.25 * face.w && tip.x < face.x + 1.05 * face.w
            && tip.y > face.y - 0.5 * face.h && tip.y < face.y + 0.45 * face.h
        let together = apart(indexTip, middleTip) < 0.45
        let extended = min(apart(indexTip, wrist), apart(middleTip, wrist)) > 1.3
        let folded = min(apart(ringTip, middleTip), apart(littleTip, middleTip)) > 0.55
        let notPinching = apart(thumbTip, indexTip) > 0.5
        let upright = wrist.y > tip.y
        return near && together && extended && folded && notPinching && upright
    }
}

/// Stay with the person already being followed; otherwise take the largest face.
func pickFace(_ faces: [Box], previous: Box?) -> Box? {
    guard let previous else { return faces.max { $0.w * $0.h < $1.w * $1.h } }
    func far(_ face: Box) -> Double { distance(face.centre, previous.centre) }
    guard let nearest = faces.min(by: { far($0) < far($1) }) else { return nil }
    return far(nearest) < 1.5 * previous.w ? nearest : nil
}

struct HoldDetector {
    enum Event {
        case holdStart, fire, abandon
    }

    static let gap = 0.5      // seconds without any picture after which a hold starts over
    static let dropout = 0.1  // seconds a detection may flicker without ending the hold
    static let rearm = 0.5    // seconds the hand must be away before the gesture counts again
    private static let tiny = 1e-6

    let hold: Double
    private var start: Double?
    private var last = 0.0
    private var fired = false

    init(hold: Double = 0.4) {
        self.hold = hold
    }

    mutating func update(pose: Bool, at t: Double) -> Event? {
        guard pose else {
            guard start != nil else { return nil }
            let away = t - last
            if fired && away >= Self.rearm - Self.tiny {
                start = nil
                fired = false
            } else if !fired && away > Self.dropout + Self.tiny {
                start = nil
                return .abandon
            }
            return nil
        }
        defer { last = t }
        guard var since = start else {
            start = t
            return .holdStart
        }
        if !fired && t - last > Self.gap {
            since = t
            start = t
        }
        if !fired && t - since >= hold - Self.tiny {
            fired = true
            return .fire
        }
        return nil
    }
}
