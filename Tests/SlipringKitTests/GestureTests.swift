import Testing
@testable import SlipringKit

private let face = Box(x: 800, y: 300, w: 200, h: 200)

/// An upright hand: wrist below, index and middle fingertips together at `tip`, the rest folded.
private func hand(_ x: Double, _ y: Double, spread: Double = 10) -> Hand {
    let folded = Point(x, y + 120)
    return Hand(wrist: Point(x, y + 200), thumbTip: folded, indexTip: Point(x - spread / 2, y), middleKnuckle: Point(x, y + 100),
                middleTip: Point(x + spread / 2, y), ringTip: folded, littleTip: folded)
}

@Suite struct PoseTests {
    @Test func fingersAtTheForehead() {
        #expect(hand(850, 320).isPose(at: face))
    }

    @Test func anotherPersonsForehead() {
        #expect(!hand(850, 320).isPose(at: Box(x: 100, y: 700, w: 200, h: 200)))
    }

    @Test func spreadFingers() {
        #expect(!hand(850, 320, spread: 90).isPose(at: face))
    }

    @Test func handAtTheChin() {
        #expect(!hand(900, 480).isPose(at: face))
    }

    @Test func pointingDown() {
        var h = hand(850, 320)
        for part in [\Hand.wrist, \.thumbTip, \.indexTip, \.middleKnuckle, \.middleTip, \.ringTip, \.littleTip] {
            h[keyPath: part].y = 640 - h[keyPath: part].y
        }
        #expect(!h.isPose(at: face))
    }

    @Test func holdingGlasses() {
        var h = hand(850, 320)
        h.thumbTip = h.indexTip + Point(20, 10)
        #expect(!h.isPose(at: face))
    }

    @Test func openHand() {
        var h = hand(850, 320)
        h.ringTip = h.middleTip + Point(20, 5)
        h.littleTip = h.middleTip + Point(40, 15)
        #expect(!h.isPose(at: face))
    }

    @Test func followsTheSamePersonNotAPasserBy() {
        let visitor = Box(x: 200, y: 700, w: 260, h: 260)
        #expect(pickFace([visitor, face], previous: Box(x: 810, y: 305, w: 200, h: 200)) == face)
        #expect(pickFace([visitor], previous: face) == nil)
        #expect(pickFace([Box(x: 0, y: 0, w: 50, h: 50), face], previous: nil) == face)
        #expect(pickFace([], previous: face) == nil)
    }
}

@Suite struct HoldTests {
    /// Each segment is a pose, or none, for some seconds.
    private func run(_ segments: [(Bool, Double)], rate: Double = 30) -> [(event: HoldDetector.Event, at: Double)] {
        var detector = HoldDetector(), tick = 0, events: [(HoldDetector.Event, Double)] = []
        for (pose, seconds) in segments {
            for _ in 0..<Int((seconds * rate).rounded()) {
                let t = Double(tick) / rate
                if let event = detector.update(pose: pose, at: t) { events.append((event, t)) }
                tick += 1
            }
        }
        return events
    }

    @Test func firesOncePerHold() {
        #expect(run([(false, 1), (true, 2)]).map(\.event) == [.holdStart, .fire])
    }

    @Test func aShortHoldIsAbandoned() {
        #expect(run([(true, 0.3), (false, 1)]).map(\.event) == [.holdStart, .abandon])
    }

    @Test func rearmsOnlyAfterHalfASecondAway() {
        #expect(run([(true, 1), (false, 0.4), (true, 1)]).filter { $0.event == .fire }.count == 1)
        #expect(run([(true, 1), (false, 0.7), (true, 1)]).filter { $0.event == .fire }.count == 2)
    }

    @Test(arguments: [10.0, 30, 60]) func measuresTimeNotPictures(rate: Double) {
        let fired = run([(true, 1)], rate: rate).first { $0.event == .fire }!
        #expect(abs(fired.at - 0.4) < 0.04)
    }

    @Test func oneMissedDetectionDoesNotAbandon() {
        #expect(run([(true, 0.2), (false, 1 / 30.0), (true, 0.5)]).map(\.event) == [.holdStart, .fire])
    }

    @Test func aGapWithoutPicturesRestartsTheHold() {
        var detector = HoldDetector()
        func hold(_ t: Double) -> HoldDetector.Event? { detector.update(pose: true, at: t) }
        #expect(hold(0) == .holdStart)
        #expect(hold(5) == nil)  // nothing is known about the time between
        #expect(hold(5.3) == nil)
        #expect(hold(5.4) == .fire)
    }
}
