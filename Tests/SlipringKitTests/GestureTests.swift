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
        #expect(!hand().turned(60).isPalm && !hand().turned(180).isPalm)
    }

    @Test(arguments: [[\Hand.ringTip, \.littleTip], [\.littleTip], [\.middleTip, \.ringTip, \.littleTip], [\.indexTip],
                      [\.indexTip, \.middleTip, \.ringTip, \.littleTip]])
    func aBentFingerIsSomethingElse(bent: [WritableKeyPath<Hand, Point>]) {
        var h = hand()
        for tip in bent { h[keyPath: tip] = h.wrist + (h[keyPath: tip] - h.wrist) * 0.55 }
        #expect(!h.isPalm)
    }

    @Test func theEdgeOfTheHandDoesNotCount() {
        #expect(!hand().moved { Point(900 + ($0.x - 900) * 0.4, $0.y) }.isPalm)
    }

    @Test func someoneFurtherAwayDoesNotCount() {
        #expect(!hand(size: 60).isPalm && hand(size: 90).isPalm)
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
