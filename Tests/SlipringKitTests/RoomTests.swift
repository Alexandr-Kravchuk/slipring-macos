import Testing
@testable import SlipringKit

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}

/// A made-up room of 48x27 coloured tiles, at the small size.
private func scene(noise seed: UInt64? = nil) -> SmallPicture {
    var dice = Dice(state: 2)
    let tiles = (0..<48 * 27 * 3).map { _ in Int.random(in: 40..<180, using: &dice) }
    var noise = Dice(state: seed ?? 0)
    var pixels = [UInt8](repeating: 255, count: SmallPicture.count * 4)
    for y in 0..<270 {
        for x in 0..<480 {
            let shift = seed == nil ? 0 : Int.random(in: -6...6, using: &noise)
            for c in 0..<3 { pixels[(y * 480 + x) * 4 + c] = UInt8(tiles[(y / 10 * 48 + x / 10) * 3 + c] + shift) }
        }
    }
    return SmallPicture(pixels: pixels)
}

private func paint(_ picture: SmallPicture, x: Range<Int>, y: Range<Int>, _ value: UInt8) -> SmallPicture {
    var picture = picture
    for y in y { for x in x { for c in 0..<3 { picture.pixels[(y * 480 + x) * 4 + c] = value } } }
    return picture
}

private func times(_ picture: SmallPicture, _ gain: Gain) -> SmallPicture {
    var picture = picture
    for i in 0..<SmallPicture.count {
        for c in 0..<3 { picture.pixels[i * 4 + c] = UInt8(min(255, Float(picture.pixels[i * 4 + c]) * gain[c])) }
    }
    return picture
}

private func person(x: Range<Int>, y: Range<Int> = 50..<270) -> Outline {
    var outline = Outline.nobody
    for y in y { for x in x { outline.values[y * 480 + x] = 255 } }
    return outline
}

private func blownUp(_ small: SmallPicture) -> Photo {
    Photo(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { to, count in
        for y in 0..<Full.height {
            for x in 0..<Full.width {
                for c in 0..<4 { to[(y * Full.width + x) * 4 + c] = small.pixels[(y / 4 * 480 + x / 4) * 4 + c] }
            }
        }
        count = Full.bytes
    })
}

private let everywhere = [Bool](repeating: true, count: SmallPicture.count)
private let calm = scene(), noisy = (1...3).map { scene(noise: $0) }

private func near(_ a: Gain, _ b: Gain, _ tolerance: Float = 0.02) -> Bool {
    (0..<3).allSatisfy { abs(a[$0] - b[$0]) <= tolerance }
}

@Suite struct RoomCaptureTests {
    private let photo = blownUp(calm)

    /// Runs at 10 pictures a second. Returns when the photo was taken.
    private func feed(_ capture: RoomCapture, _ outline: Outline, seconds: Double, from start: Double = 0,
                      _ picture: (Int) -> SmallPicture = { noisy[$0 % 3] }) -> Double? {
        for i in 0..<Int((seconds * 10).rounded()) {
            let t = start + Double(i) / 10
            if capture.update(picture(i), outline: outline, at: t, copy: { photo }) != nil { return t }
        }
        return nil
    }

    @Test func waitsForOneSecondStillAndEmpty() throws {
        let at = try #require(feed(RoomCapture(), .nobody, seconds: 3))
        #expect(abs(at - 1) < 0.11)
    }

    @Test func aPersonBlocksIt() {
        let capture = RoomCapture()
        #expect(feed(capture, person(x: 200..<300), seconds: 3) == nil)
        #expect(feed(capture, .nobody, seconds: 0.9, from: 3) == nil)
        #expect(feed(capture, .nobody, seconds: 1, from: 3.9) != nil)
    }

    @Test func aPersonAtTheEdgeBlocksIt() {
        #expect(feed(RoomCapture(), person(x: 472..<480, y: 200..<270), seconds: 3) == nil)
    }

    @Test func aFewStrayOutlinePixelsDoNot() {
        #expect(feed(RoomCapture(), person(x: 250..<260, y: 150..<160), seconds: 3) != nil)
    }

    @Test func aChairStillTurningBlocksIt() {
        let capture = RoomCapture()
        let at = feed(capture, .nobody, seconds: 3) { i in
            paint(calm, x: 400 + 10 * (i % 4)..<430 + 10 * (i % 4), y: 0..<75, 250)
        }
        #expect(at == nil)
        #expect(capture.blocked.contains("moving") && capture.blocked.contains("top right"))
    }

    @Test func aCarLightInTheWindowDoesNot() {
        #expect(feed(RoomCapture(), .nobody, seconds: 3) { i in
            paint(noisy[i % 3], x: 10 * (i % 9)..<10 * (i % 9) + 15, y: 120..<130, 255)
        } != nil)
    }

    @Test func saysWhatIsInTheWay() {
        let someone = RoomCapture(), everything = RoomCapture(), nothing = RoomCapture()
        _ = feed(someone, person(x: 0..<30, y: 220..<270), seconds: 1)
        #expect(someone.blocked.contains("someone") && someone.blocked.contains("bottom left"))
        _ = feed(everything, .nobody, seconds: 1) { paint(calm, x: 0..<480, y: 0..<270, UInt8(60 + 20 * ($0 % 3))) }
        #expect(everything.blocked.contains("whole picture"))
        _ = feed(nothing, .nobody, seconds: 0.5)
        #expect(nothing.blocked.isEmpty)
    }

    @Test func theMedianRemovesWhatWasThereForAMoment() {
        func plain(_ value: UInt8) -> Photo { Photo(pixels: [UInt8](repeating: value, count: Full.bytes)) }
        for order in [[10, 20, 30, 40, 255], [255, 0, 30, 30, 1], [30, 200, 201, 5, 6], [50, 40, 30, 20, 10]] as [[UInt8]] {
            let median = Photo.median(order.map(plain))
            #expect(median.pixels[0] == order.sorted()[2] && median.pixels.last == order.sorted()[2])
        }
    }
}

@Suite struct LightTests {
    @Test func gainFollowsTheLight() {
        let gain = Gain(1.1, 1.05, 0.9)
        #expect(near(lightGain(live: times(calm, gain), room: calm, outside: everywhere), gain))
    }

    @Test func gainIgnoresThePersonAndGlare() {
        let someone = person(x: 150..<325, y: 50..<270)
        let live = paint(paint(times(calm, Gain(repeating: 1.1)), x: 150..<325, y: 50..<270, 5), x: 0..<125, y: 0..<125, 255)
        let room = paint(calm, x: 0..<125, y: 0..<125, 255)
        #expect(near(lightGain(live: live, room: room, outside: someone.outside()), Gain(repeating: 1.1)))
    }

    @Test func gainIsLimited() {
        let dark = times(calm, Gain(repeating: 0.4))
        #expect(lightGain(live: calm, room: dark, outside: everywhere) == Gain(repeating: 1.25))
        #expect(lightGain(live: dark, room: calm, outside: everywhere) == Gain(repeating: 0.8))
    }

    @Test func gainIsNeutralWithNothingToCompare() {
        let nowhere = [Bool](repeating: false, count: SmallPicture.count)
        #expect(lightGain(live: calm, room: calm, outside: nowhere) == Gain(repeating: 1))
    }

    @Test func theMatchDriftsWithoutPopping() {
        var match = RoomMatch(blownUp(calm))
        match.update(calm, outside: everywhere, at: 0)
        #expect(near(match.room.gain, Gain(repeating: 1)))
        let brighter = times(calm, Gain(repeating: 1.2))
        var last = match.room.gain[0]
        for i in 1..<80 {
            match.update(brighter, outside: everywhere, at: Double(i) / 10)
            #expect(match.room.gain[0] - last < 0.02)
            last = match.room.gain[0]
        }
        #expect(near(match.room.gain, Gain(repeating: 1.2)))
    }

    @Test func theChangeWarningNeedsThreeSeconds() throws {
        let match = RoomMatch(blownUp(calm))
        var moved = calm
        for i in moved.pixels.indices where i % 4 < 3 { moved.pixels[i] += 40 }
        let same = match.difference(from: calm, outside: everywhere), different = match.difference(from: moved, outside: everywhere)
        #expect(try #require(same) < 0.02)
        var watch = ChangeWatch()
        let quiet = (0..<50).map { watch.update(difference: same, at: Double($0) / 10) }
        #expect(!quiet.contains(true))
        let warned = (0..<40).map { watch.update(difference: different, at: 5 + Double($0) / 10) }
        #expect([30, 31].contains(warned.firstIndex(of: true)))
        let after = watch.update(difference: same, at: 9.1)
        #expect(!after)
    }

    @Test func theChangeWarningIgnoresThePerson() throws {
        let someone = person(x: 150..<325), live = paint(calm, x: 150..<325, y: 50..<270, 255)
        let difference = RoomMatch(blownUp(calm)).difference(from: live, outside: someone.outside())
        #expect(try #require(difference) < 0.02)
    }
}
