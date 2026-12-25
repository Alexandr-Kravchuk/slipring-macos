import CoreVideo
import Foundation
import Testing
@testable import SlipringKit

private typealias Colour = SIMD3<UInt8>  // blue, green, red

private func photo(_ colour: (Int, Int) -> Colour) -> Photo {
    Photo(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { to, count in
        for y in 0..<Full.height {
            for x in 0..<Full.width {
                let here = colour(x, y), i = (y * Full.width + x) * 4
                (to[i], to[i + 1], to[i + 2], to[i + 3]) = (here.x, here.y, here.z, 255)
            }
        }
        count = Full.bytes
    })
}

private func picture(_ colour: Colour) throws -> Picture {
    let picture = try PicturePool().next()
    photo { _, _ in colour }.fill(picture)
    return picture
}

/// A room in which every channel and every place looks different.
private let empty = photo { x, y in Colour(UInt8(20 + x / 20), UInt8(30 + y / 18), UInt8(140 - x / 20)) }

/// A head and shoulders reaching the bottom edge. `head` is where the head is, in full-size pixels.
private func person(head: Int) -> Outline {
    var outline = Outline.nobody
    func within(_ x: Int, _ y: Int, _ centre: (Int, Int), _ size: (Int, Int)) -> Bool {
        pow(Double(x - centre.0) / Double(size.0), 2) + pow(Double(y - centre.1) / Double(size.1), 2) < 1
    }
    for y in 0..<Outline.height {
        for x in 0..<Outline.width
        where within(x * 4, y * 4, (head, 330), (110, 150)) || within(x * 4, y * 4, (head, 1000), (330, 520)) {
            outline.values[y * Outline.width + x] = 255
        }
    }
    return outline
}

/// What was drawn, for looking at single pixels.
private struct Drawn {
    let pixels: [UInt8]

    init(_ picture: Picture) {
        pixels = Photo(copying: picture).pixels
    }

    func at(_ x: Int, _ y: Int) -> [Int] {
        (0..<3).map { Int(pixels[(y * Full.width + x) * 4 + $0]) }
    }

    /// The largest difference from the room in any channel.
    func change(_ x: Int, _ y: Int) -> Int {
        let i = (y * Full.width + x) * 4
        return (0..<3).map { abs(Int(pixels[i + $0]) - Int(empty.pixels[i + $0])) }.max() ?? 0
    }

    func isWhite(_ x: Int, _ y: Int) -> Bool { at(x, y).allSatisfy { $0 >= 235 } }
}

private func blink(_ step: Int) -> Shot { Shot(kind: .blink, step: step) }

@Suite(.enabled(if: Blink.possible)) struct BlinkTests {
    private let effect: Blink, room = Room(photo: empty)

    init() throws {
        effect = try Blink()
    }

    private func draw(_ shot: Shot, live: Picture? = nil, _ outline: Outline? = nil, room: Room? = nil) throws -> Drawn {
        Drawn(try effect.render(shot, room: room ?? self.room, live: live, outline: outline))
    }

    // Written out, not taken from Shot.needsLive: this is the rule itself.
    @Test(arguments: [Shot(kind: .room), blink(1), blink(2), blink(3)] + (0..<10).map { Shot(kind: .shudder, step: $0) })
    func refusesALivePicture(shot: Shot) throws {
        let live = try picture(Colour(255, 0, 255))
        #expect(throws: PictureError.self) { try effect.render(shot, room: room, live: live, outline: person(head: 900)) }
        _ = try effect.render(shot, room: room, live: nil, outline: person(head: 900))
    }

    @Test(arguments: [Shot(kind: .live), blink(0)] + (0..<5).map { Shot(kind: .fade, step: $0) })
    func needsALivePicture(shot: Shot) {
        #expect(throws: PictureError.self) { try effect.render(shot, room: room, live: nil, outline: person(head: 900)) }
    }

    @Test func liveIsTheCameraPictureItself() throws {
        let live = try picture(Colour(1, 2, 3))
        #expect(try effect.render(Shot(kind: .live), room: room, live: live, outline: nil) === live)
    }

    @Test(arguments: [Gain(repeating: 1), Gain(1.2, 1.05, 0.85), Gain(0.8, 1.25, 1.1)])
    func theRoomIsThePhotoTimesTheGain(gain: Gain) throws {
        let drawn = try draw(Shot(kind: .room), room: Room(photo: empty, gain: gain))
        var worst: Float = 0
        for i in stride(from: 0, to: Full.bytes, by: 4) {
            for c in 0..<3 { worst = max(worst, abs(Float(drawn.pixels[i + c]) - min(255, Float(empty.pixels[i + c]) * gain[c]))) }
        }
        #expect(worst <= 1)
    }

    @Test func aNewPhotoReplacesTheOldOne() throws {
        _ = try draw(Shot(kind: .room))
        let other = photo { _, _ in Colour(10, 20, 30) }
        #expect(try draw(Shot(kind: .room), room: Room(photo: other)).at(960, 540) == [10, 20, 30])
    }

    @Test func theBodyLightsUpAndTheRestStaysAsItIs() throws {
        let drawn = try draw(blink(0), live: picture(Colour(200, 90, 40)), person(head: 1100))
        #expect(zip(drawn.at(150, 100), [200, 90, 40]).allSatisfy { abs($0 - $1) <= 1 })
        #expect(zip(drawn.at(1100, 900), [200, 90, 40]).allSatisfy { $0 > $1 + 20 })
    }

    @Test func theSilhouetteIsWhiteInsideAndRoomOutside() throws {
        let outline = person(head: 1100), drawn = try draw(blink(1), outline), outside = outline.outside()
        var inside = 0
        for y in 1..<Outline.height - 1 {
            for x in 1..<Outline.width - 1 {
                // The edge itself blends when it is enlarged.
                let body = (-1...1).allSatisfy { dy in
                    (-1...1).allSatisfy { outline.values[(y + dy) * Outline.width + x + $0] == 255 }
                }
                if body {
                    inside += 1
                    if !drawn.isWhite(x * 4 + 2, y * 4 + 2) { Issue.record("the body shows at \(x * 4), \(y * 4)") }
                }
            }
        }
        #expect(inside > 10_000)
        for (x, y) in [(100, 100), (300, 900), (1850, 200), (1800, 1000)] {  // further away than the glow reaches
            #expect(outside[y / 4 * Outline.width + x / 4] && drawn.change(x, y) <= 1)
        }
    }

    @Test func aHesitantOutlineStillHidesTheBody() throws {
        var outline = person(head: 1100)
        for i in outline.values.indices { outline.values[i] = UInt8(Double(outline.values[i]) * 0.91) }
        #expect(try draw(blink(1), outline).isWhite(1100, 900))
    }

    @Test func thePinchedSilhouetteStillStandsOnTheBottomEdge() throws {
        let full = try draw(blink(1), person(head: 1100)), pinched = try draw(blink(2), person(head: 1100))
        let bottom = Full.height - 1
        let before = (0..<Full.width).filter { full.isWhite($0, bottom) }
        let after = (0..<Full.width).filter { pinched.isWhite($0, bottom) }
        #expect(!after.isEmpty && after.count < before.count / 2)
        let middle = Double(after.reduce(0, +)) / Double(max(after.count, 1))
        #expect(abs(middle - 1100) < 20)
        // The same all the way down: no gap and no straight cut above the edge.
        #expect((900..<Full.height).allSatisfy { pinched.isWhite(1100, $0) })
        #expect(pinched.change(100, 100) <= 1)
    }

    @Test(arguments: [400, 1100, 1500]) func theGlintSitsWhereTheOutlineSays(head: Int) throws {
        let drawn = try draw(blink(3), person(head: head))
        // The rays are the row and the column with the most added light.
        var columns = [Int](repeating: 0, count: Full.width), rows = [Int](repeating: 0, count: Full.height)
        for y in 0..<Full.height {
            for x in 0..<Full.width {
                let change = drawn.change(x, y)
                columns[x] += change
                rows[y] += change
            }
        }
        let x = columns.firstIndex(of: columns.max() ?? 0) ?? 0, y = rows.firstIndex(of: rows.max() ?? 0) ?? 0
        let top = 180  // of the head
        #expect(abs(x - head) <= 4 && abs(y - (top + (Full.height - top) * 42 / 100)) <= 6)
        #expect(drawn.change(x, y) > 100)
        #expect(drawn.change(x + 200, y - 200) == 0 && drawn.change((x + 960) % Full.width, 40) == 0)  // room, not a person
    }

    @Test func theShudderDiesDown() throws {
        let stripes = photo { x, _ in x / 20 % 2 == 0 ? Colour(0, 0, 0) : Colour(255, 255, 255) }
        let still = try draw(Shot(kind: .room), room: Room(photo: stripes)).pixels
        let moved = try (0..<Shot.shudderSteps).map { step in
            let drawn = try draw(Shot(kind: .shudder, step: step), room: Room(photo: stripes)).pixels
            var sum = 0
            for i in stride(from: 0, to: Full.bytes, by: 4) { sum += abs(Int(drawn[i]) - Int(still[i])) }
            return Double(sum) / Double(Full.width * Full.height)
        }
        #expect(moved[0] > 20 && moved[9] < moved[0] / 5)
    }

    @Test func theFadeGoesFromTheCameraToTheRoom() throws {
        let blue = try picture(Colour(255, 0, 0)), red = Room(photo: photo { _, _ in Colour(0, 0, 255) })
        let drawn = try (0..<Shot.fadeSteps).map { try draw(Shot(kind: .fade, step: $0), live: blue, room: red).at(500, 500) }
        let live = drawn.map { $0[0] }, room = drawn.map { $0[2] }
        #expect(live == live.sorted(by: >) && live[0] > 200 && live[4] < 60)
        #expect(room == room.sorted() && room[0] < 60 && room[4] > 200)
    }

    /// The glow is coral: more red than blue. Swapped, it would look violet.
    @Test func theGlowIsNotBlue() throws {
        let black = Room(photo: photo { _, _ in Colour(0, 0, 0) })
        let glow = try draw(blink(1), person(head: 1100), room: black).at(1100 + 110 + 20, 330)
        #expect(glow[1] > 10 && glow[0] > glow[1] && glow[2] * 2 > glow[0] * 3)
    }

    @Test(arguments: 1..<3) func nobodyInTheOutlineLeavesTheRoom(step: Int) throws {
        let drawn = try draw(blink(step), .nobody)
        #expect([(5, 5), (960, 540), (1900, 1070)].allSatisfy { drawn.change($0.0, $0.1) <= 1 })
    }
}
