import AppKit
import Testing
@testable import SlipringKit

/// An open right hand in a picture of 1080 lines, with the proportions of a real one. The wrist is at `x`, `y`.
private func hand(_ x: Double = 900, _ y: Double = 800, size: Double = 200) -> Hand {
    func at(_ dx: Double, _ dy: Double) -> Point { Point(x + dx * size, y - dy * size) }
    return Hand(wrist: at(0, 0), indexKnuckle: at(0.3, 0.97), middleKnuckle: at(0, 1), littleKnuckle: at(-0.4, 0.85),
                indexTip: at(0.4, 1.7), middleTip: at(0, 1.85), ringTip: at(-0.25, 1.75), littleTip: at(-0.55, 1.4))
}

private let parts = [\Hand.wrist, \.indexKnuckle, \.middleKnuckle, \.littleKnuckle, \.indexTip, \.middleTip, \.ringTip, \.littleTip]

private extension Hand {
    func moved(_ change: (Point) -> Point) -> Hand {
        var hand = self
        for part in parts { hand[keyPath: part] = change(self[keyPath: part]) }
        return hand
    }

    func turned(_ degrees: Double) -> Hand {
        let a = degrees * .pi / 180
        return moved { p in
            let d = p - wrist
            return wrist + Point(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))
        }
    }

    var isPalm: Bool { palm(inPictureOf: 1080) != nil }
}

@Suite struct PalmTests {
    @Test func anOpenHandOnEitherSide() {
        #expect(hand().palm(inPictureOf: 1080) == Palm(tip: Point(900, 430), size: 200 + 1e-6))
        #expect(hand().moved { Point(1920 - $0.x, $0.y) }.isPalm)
    }

    @Test func aSlightLeanIsFine() {
        #expect(hand().turned(30).isPalm && hand().turned(-30).isPalm)
        #expect(!hand().turned(75).isPalm && !hand().turned(180).isPalm)
    }

    @Test(arguments: [[\Hand.ringTip, \.littleTip], [\.littleTip], [\.middleTip, \.ringTip, \.littleTip], [\.indexTip],
                      [\.indexTip, \.middleTip, \.ringTip, \.littleTip]])
    func aBentFingerIsSomethingElse(bent: [WritableKeyPath<Hand, Point>]) {
        var h = hand()
        for tip in bent { h[keyPath: tip] = h.wrist + (h[keyPath: tip] - h.wrist) * 0.55 }
        #expect(!h.isPalm)
    }

    @Test func theEdgeOfTheHandDoesNotCount() {
        #expect(!hand().moved { Point(900 + ($0.x - 900) * 0.1, $0.y) }.isPalm)
    }

    @Test func someoneFurtherAwayDoesNotCount() {
        #expect(!hand(size: 60).isPalm && hand(size: 90).isPalm)
    }

    /// Measured in front of a real camera, by someone who held up a palm: index, middle, ring, little, width, upright, size.
    @Test(arguments: [
        [1.98, 2.14, 2.08, 1.83, 0.25, 0.65, 0.21], [1.90, 2.01, 1.97, 1.80, 0.16, 0.66, 0.22], [1.84, 2.09, 2.07, 1.93, 0.36, 0.73, 0.18],
        [1.74, 1.81, 1.80, 1.74, 0.23, 0.75, 0.20], [1.70, 1.92, 1.92, 1.80, 0.30, 0.56, 0.19], [1.82, 1.85, 1.88, 1.94, 0.44, 0.78, 0.14],
        [1.53, 1.54, 1.49, 1.31, 0.30, 0.75, 0.20], [1.77, 1.64, 1.48, 1.26, 0.87, 1.00, 0.19], [2.31, 1.93, 1.46, 1.34, 1.02, 0.74, 0.17],
        [2.18, 2.10, 1.89, 1.68, 0.98, 0.53, 0.12],
    ]) func realTries(m: [Double]) {
        let size = m[6] * 1080, wrist = Point(900, 800), up = Point((1 - m[5] * m[5]).squareRoot(), -m[5]), side = Point(-up.y, up.x)
        func at(_ along: Double, _ across: Double = 0) -> Point { wrist + (up * along + side * across) * size }
        let hand = Hand(wrist: wrist, indexKnuckle: at(1, m[4] / 2), middleKnuckle: at(1), littleKnuckle: at(1, -m[4] / 2),
                        indexTip: at(m[0]), middleTip: at(m[1]), ringTip: at(m[2]), littleTip: at(m[3]))
        #expect(hand.isPalm)
    }

    @Test func almostOpenIsWorthALine() {
        var h = hand()
        h.littleTip = h.wrist
        #expect(!h.isPalm && h.isAlmostOpen && h.measures(inPictureOf: 1080).contains("little 0.0"))
        h.ringTip = h.wrist
        #expect(!h.isAlmostOpen)
    }

    /// The real hand tracking of macOS, with a drawing: there are no pictures of people in this project.
    @Test func macOSFindsADrawnPalm() throws {
        func found(_ sign: String) throws -> Palm? { try HandTracker().palm(in: Frame(picture: drawn(sign), time: 0)) }
        let palm = try #require(try found("✋🏻"))
        #expect((100...400).contains(palm.size) && (600...1300).contains(palm.tip.x))
        #expect(try found("👍🏻") == nil && found("✌🏻") == nil && found("🏠") == nil)
    }

    private func drawn(_ sign: String) throws -> Picture {
        let picture = try PicturePool().next()
        CVPixelBufferLockBaseAddress(picture, [])
        defer { CVPixelBufferUnlockBaseAddress(picture, []) }
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(picture), width: Full.width, height: Full.height,
                                             bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(picture),
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        context.setFillColor(CGColor(red: 0.45, green: 0.5, blue: 0.55, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Full.width, height: Full.height))
        let before = NSGraphicsContext.current
        defer { NSGraphicsContext.current = before }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSAttributedString(string: sign, attributes: [.font: NSFont.systemFont(ofSize: 400)]).draw(at: CGPoint(x: 750, y: 250))
        return picture
    }
}

@Suite struct HoldTests {
    private let palm = Palm(tip: Point(900, 430), size: 200)

    /// Each segment is a palm, or none, for some seconds.
    private func run(_ segments: [(Bool, Double)], hold: Double = 0.4, rate: Double = 30,
                     moving: (Double) -> Point = { _ in .zero }) -> [(event: HoldDetector.Event, at: Double)] {
        var detector = HoldDetector(hold: hold), tick = 0, events: [(HoldDetector.Event, Double)] = []
        for (up, seconds) in segments {
            for _ in 0..<Int((seconds * rate).rounded()) {
                let t = Double(tick) / rate, here = Palm(tip: palm.tip + moving(t), size: palm.size)
                if let event = detector.update(palm: up ? here : nil, at: t) { events.append((event, t)) }
                tick += 1
            }
        }
        return events
    }

    @Test func firesOncePerHold() {
        #expect(run([(false, 1), (true, 2)]).map(\.event) == [.holdStart(until: 1.4), .fire])
    }

    @Test func aHandThatPassesByIsNotMentioned() {
        #expect(run([(true, 0.1), (false, 1)]).isEmpty)
        #expect(run([(true, 1)]).map(\.at)[0] > 0.14)
    }

    @Test func aShortHoldIsAbandoned() {
        #expect(run([(true, 0.3), (false, 1)]).map(\.event) == [.holdStart(until: 0.4), .abandon])
    }

    @Test func rearmsOnlyAfterHalfASecondAway() {
        #expect(run([(true, 1), (false, 0.4), (true, 1)]).filter { $0.event == .fire }.count == 1)
        #expect(run([(true, 1), (false, 0.7), (true, 1)]).filter { $0.event == .fire }.count == 2)
    }

    @Test(arguments: [10.0, 30, 60]) func measuresTimeNotPictures(rate: Double) {
        let fired = run([(true, 2)], hold: 1, rate: rate).first { $0.event == .fire }!
        #expect(abs(fired.at - 1) < 0.04)
    }

    @Test func oneMissedDetectionDoesNotAbandon() {
        #expect(run([(true, 0.2), (false, 1 / 30.0), (true, 0.5)]).map(\.event) == [.holdStart(until: 0.4), .fire])
    }

    @Test func wavingDoesNothing() {
        let events = run([(true, 5)], hold: 1) { Point(180 * sin($0 * 2 * .pi * 1.5), 0) }
        #expect(!events.contains { $0.event == .fire })
        #expect(run([(true, 5)], hold: 1) { Point(400 * $0, 0) }.contains { $0.event == .fire } == false)
    }

    /// The elbow rests on the desk, and only the hand rocks from side to side.
    @Test(arguments: [10.0, 15, 25, 35], [0.7, 1.5, 3]) func wavingFromTheWristDoesNothing(degrees: Double, perSecond: Double) {
        var detector = HoldDetector(hold: 1), fired = false
        for tick in 0..<150 {
            let t = Double(tick) / 30, palm = hand().turned(degrees * sin(t * 2 * .pi * perSecond)).palm(inPictureOf: 1080)
            if detector.update(palm: palm, at: t) == .fire { fired = true }
        }
        #expect(!fired)
    }

    @Test func aHandIsNeverPerfectlyStill() {
        let events = run([(true, 1.5)], hold: 1) { Point(25 * sin($0 * 40), 25 * cos($0 * 31)) }
        #expect(events.map(\.event) == [.holdStart(until: 1), .fire])
    }

    @Test func aGapWithoutPicturesRestartsTheHold() {
        var detector = HoldDetector(hold: 0.4)
        func hold(_ t: Double) -> HoldDetector.Event? { detector.update(palm: palm, at: t) }
        #expect(hold(0) == nil && hold(0.2) == .holdStart(until: 0.4))
        #expect(hold(5) == .abandon)  // nothing is known about the time between
        #expect(hold(5.3) == .holdStart(until: 5.4))
        #expect(hold(5.4) == .fire)
    }
}
