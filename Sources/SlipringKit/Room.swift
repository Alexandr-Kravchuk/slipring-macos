/// The empty-room photo: taking it, matching it to the current light, and noticing when it is out of date.
import Foundation

/// Brightness factors for blue, green and red.
typealias Gain = SIMD3<Float>

/// What the call sees while nobody is there.
struct Room {
    let photo: Photo
    var gain = Gain(repeating: 1)
}

/// The part of the picture that most of these points are in.
private func place(_ spots: [Bool], width: Int) -> String {
    var xs: [Int] = [], ys: [Int] = []
    for (i, set) in spots.enumerated() where set {
        xs.append(i % width)
        ys.append(i / width)
    }
    guard !xs.isEmpty else { return "middle" }
    xs.sort()
    let y = Double(ys[ys.count / 2]) / Double(spots.count / width), x = Double(xs[xs.count / 2]) / Double(width)
    let row = y < 1 / 3.0 ? "top" : y > 2 / 3.0 ? "bottom" : ""
    let column = x < 1 / 3.0 ? "left" : x > 2 / 3.0 ? "right" : ""
    let name = [row, column].filter { !$0.isEmpty }.joined(separator: " ")
    return name.isEmpty ? "middle" : name
}

/// Waits until the room is empty and still for a second, then takes its photo.
final class RoomCapture {
    static let still = 1.0      // seconds the room must be empty and unmoving
    static let person = 0.001   // share of the outline that may be set before someone counts as visible
    private static let moved = 9       // brightness change, of 255, that counts as movement in a tile
    private static let restless = 10   // moving tiles, of 1296, to put up with: car lights in a window, a blinking lamp
    private static let across = 48, down = 27, tile = SmallPicture.width / across

    /// What the last picture had against it, for the user.
    private(set) var blocked = ""
    private var since: Double?
    private var first: [Int]?
    private var kept: [Photo] = []

    /// Feed every picture. `copy` is called for the few that are kept.
    func update(_ small: SmallPicture, outline: Outline, at t: Double, copy: () -> Photo) -> Photo? {
        let tiles = Self.tiles(small)
        let empty = outline.share <= Self.person
        let moving = first.map { Self.moving(tiles, $0) } ?? []
        let movement = moving.reduce(0) { $0 + ($1 ? 1 : 0) }
        if !empty {
            blocked = "I still see someone, or something shaped like a person, at the "
                + "\(place(outline.values.map { $0 > 127 }, width: Outline.width)) of the picture."
        } else if movement > Self.across * Self.down / 2 {
            blocked = "The whole picture keeps changing: the camera is moving, or the light is."
        } else if movement > Self.restless {
            blocked = "Something keeps moving at the \(place(moving, width: Self.across)) of the picture."
        } else if let since, t - since >= Self.still / 2 {
            blocked = ""
        }
        guard empty, first != nil, let since, movement <= Self.restless else {
            self.since = empty ? t : nil
            first = empty ? tiles : nil
            kept = []
            return nil
        }
        if t - since >= Double(kept.count) * Self.still / 5 {
            kept.append(copy())
        }
        guard t - since >= Self.still - 1e-6, kept.count >= 5 else { return nil }
        return Photo.median(Array(kept.prefix(5)))
    }

    /// Average blue, green and red of each tile.
    private static func tiles(_ small: SmallPicture) -> [Int] {
        var sums = [Int](repeating: 0, count: across * down * 3)
        small.pixels.withUnsafeBufferPointer { p in
            for y in 0..<SmallPicture.height {
                for x in 0..<SmallPicture.width {
                    let from = (y * SmallPicture.width + x) * 4, to = (y / tile * across + x / tile) * 3
                    for c in 0..<3 { sums[to + c] += Int(p[from + c]) }
                }
            }
        }
        return sums.map { $0 / (tile * tile) }
    }

    private static func moving(_ a: [Int], _ b: [Int]) -> [Bool] {
        (0..<across * down).map { i in (0..<3).contains { abs(a[i * 3 + $0] - b[i * 3 + $0]) > moved } }
    }
}

/// Every seventh pixel is plenty for judging light, and visits every column in turn. Fewer than 70 are too few.
private let sampled = stride(from: 0, to: SmallPicture.count, by: 7), enough = 70

/// How much brighter each colour is now than in the photo, judged beside the person.
func lightGain(live: SmallPicture, room: SmallPicture, outside: [Bool]) -> Gain {
    var ratios: [[Float]] = [[], [], []]
    for i in sampled where outside[i] {
        let usable = (i * 4..<i * 4 + 3).allSatisfy {  // no glare, no black
            live.pixels[$0] < 237 && room.pixels[$0] < 237 && room.pixels[$0] > 10
        }
        guard usable else { continue }
        for c in 0..<3 { ratios[c].append(Float(live.pixels[i * 4 + c]) / Float(room.pixels[i * 4 + c])) }
    }
    guard ratios[0].count >= enough else { return Gain(repeating: 1) }
    var gain = Gain(repeating: 1)
    for c in 0..<3 {
        ratios[c].sort()
        gain[c] = min(max(ratios[c][ratios[c].count / 2], 0.8), 1.25)
    }
    return gain
}

/// The photo, following slow changes in the light.
struct RoomMatch {
    static let drift = 2.0  // seconds over which the match follows

    let photo: Photo
    private let small: SmallPicture
    private var gain: Gain?
    private var last = 0.0

    init(_ photo: Photo) {
        self.photo = photo
        small = SmallPicture(photo)
    }

    var room: Room { Room(photo: photo, gain: gain ?? Gain(repeating: 1)) }

    mutating func update(_ live: SmallPicture, outside: [Bool], at t: Double) {
        let now = lightGain(live: live, room: small, outside: outside)
        gain = gain.map { $0 + (now - $0) * Float(1 - exp(-(t - last) / Self.drift)) } ?? now
        last = t
    }

    /// The average difference, 0 to 1, between the picture and the matched photo beside the person.
    /// Nil if too little of the room can be seen.
    func difference(from live: SmallPicture, outside: [Bool]) -> Double? {
        let factor = room.gain
        var total: Float = 0, count = 0
        for i in sampled where outside[i] {
            for c in 0..<3 {
                total += abs(Float(live.pixels[i * 4 + c]) - min(255, Float(small.pixels[i * 4 + c]) * factor[c]))
            }
            count += 1
        }
        return count >= enough ? Double(total) / Double(count * 3) / 255 : nil
    }
}

/// Says when the room no longer looks like the photo, for example after moving furniture.
struct ChangeWatch {
    static let changed = 0.08, patience = 3.0

    private var since: Double?

    mutating func update(difference: Double?, at t: Double) -> Bool {
        guard let difference, difference > Self.changed else {
            since = nil
            return false
        }
        if since == nil { since = t }
        return t - since! >= Self.patience
    }
}
