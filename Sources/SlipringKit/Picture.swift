/// Pictures in the sizes Slipring works with. Everything is BGRA, first row at the top.
import Accelerate
import CoreVideo

/// A full-size picture on its way through: 1920x1080, BGRA, shareable with the graphics card and other programs.
typealias Picture = CVPixelBuffer

struct PictureError: Error, CustomStringConvertible {
    let description: String
}

enum Full {
    static let width = 1920, height = 1080, rate = 30
    static let rowBytes = width * 4, bytes = rowBytes * height

    static func fits(_ picture: Picture) -> Bool {
        CVPixelBufferGetWidth(picture) == width && CVPixelBufferGetHeight(picture) == height
            && CVPixelBufferGetPixelFormatType(picture) == kCVPixelFormatType_32BGRA
    }
}

/// Hands out pictures and takes them back once nobody uses them any more.
final class PicturePool {
    private let pool: CVPixelBufferPool

    init() throws {
        let picture: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Full.width,
            kCVPixelBufferHeightKey: Full.height,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var made: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, picture as CFDictionary, &made)
        guard let made else { throw PictureError(description: "No memory for pictures") }
        pool = made
    }

    func next() throws -> Picture {
        var made: CVPixelBuffer?
        let result = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let made else { throw PictureError(description: "No memory for a picture (\(result))") }
        return made
    }
}

/// A copy of a full-size picture that is Slipring's own to keep.
final class Photo {
    let pixels: [UInt8]

    init(pixels: [UInt8]) {
        precondition(pixels.count == Full.bytes)
        self.pixels = pixels
    }

    convenience init(copying picture: Picture) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let from = CVPixelBufferGetBaseAddress(picture)!, step = CVPixelBufferGetBytesPerRow(picture)
        self.init(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { to, count in
            for y in 0..<Full.height {
                memcpy(to.baseAddress! + y * Full.rowBytes, from + y * step, Full.rowBytes)
            }
            count = Full.bytes
        })
    }

    /// Writes the photo into a picture, without the graphics card.
    func fill(_ picture: Picture) {
        CVPixelBufferLockBaseAddress(picture, [])
        defer { CVPixelBufferUnlockBaseAddress(picture, []) }
        let to = CVPixelBufferGetBaseAddress(picture)!, step = CVPixelBufferGetBytesPerRow(picture)
        pixels.withUnsafeBytes { from in
            for y in 0..<Full.height {
                memcpy(to + y * step, from.baseAddress! + y * Full.rowBytes, Full.rowBytes)
            }
        }
    }

    /// The per-pixel median of five photos: removes noise and whatever was there for a moment only.
    static func median(_ five: [Photo]) -> Photo {
        precondition(five.count == 5)
        return Photo(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { out, count in
            let to = out.baseAddress!
            five[0].pixels.withUnsafeBufferPointer { p0 in
            five[1].pixels.withUnsafeBufferPointer { p1 in
            five[2].pixels.withUnsafeBufferPointer { p2 in
            five[3].pixels.withUnsafeBufferPointer { p3 in
            five[4].pixels.withUnsafeBufferPointer { p4 in
                for i in 0..<Full.bytes {
                    let ab = (min(p0[i], p1[i]), max(p0[i], p1[i])), cd = (min(p2[i], p3[i]), max(p2[i], p3[i]))
                    let low = max(ab.0, cd.0), high = min(ab.1, cd.1)  // without the smallest and largest of four
                    to[i] = max(min(low, high), min(max(low, high), p4[i]))
                }
            }}}}}
            count = Full.bytes
        })
    }
}

/// A picture at a quarter of the size, for judging light and movement.
struct SmallPicture {
    static let width = 480, height = 270, count = width * height

    var pixels: [UInt8]

    init(pixels: [UInt8]) {
        precondition(pixels.count == Self.count * 4)
        self.pixels = pixels
    }

    init(_ picture: Picture) {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        self.init(from: CVPixelBufferGetBaseAddress(picture)!, rowBytes: CVPixelBufferGetBytesPerRow(picture))
    }

    init(_ photo: Photo) {
        self = photo.pixels.withUnsafeBytes {
            SmallPicture(from: UnsafeMutableRawPointer(mutating: $0.baseAddress!), rowBytes: Full.rowBytes)
        }
    }

    private init(from: UnsafeMutableRawPointer, rowBytes: Int) {
        pixels = [UInt8](unsafeUninitializedCapacity: Self.count * 4) { to, count in
            var source = vImage_Buffer(data: from, height: vImagePixelCount(Full.height), width: vImagePixelCount(Full.width),
                                       rowBytes: rowBytes)
            var small = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(Self.height),
                                      width: vImagePixelCount(Self.width), rowBytes: Self.width * 4)
            vImageScale_ARGB8888(&source, &small, nil, vImage_Flags(kvImageNoFlags))
            count = Self.count * 4
        }
    }
}

/// Where the person is, 0 to 255, at the size of a SmallPicture.
struct Outline {
    static let width = SmallPicture.width, height = SmallPicture.height, count = SmallPicture.count
    static let nobody = Outline(values: [UInt8](repeating: 0, count: count))

    var values: [UInt8]

    /// The part of the picture that is clearly a person, 0 to 1.
    var share: Double {
        Double(values.reduce(into: 0) { $0 += $1 > 127 ? 1 : 0 }) / Double(Self.count)
    }

    /// Where the person clearly is not, with a margin of 8 small pixels.
    func outside() -> [Bool] {
        let reach = 8
        var wide = values, tall = values
        for y in 0..<Self.height {
            let row = y * Self.width
            for x in 0..<Self.width {
                var most: UInt8 = 0
                for i in max(0, x - reach)...min(Self.width - 1, x + reach) { most = max(most, values[row + i]) }
                wide[row + x] = most
            }
        }
        for y in 0..<Self.height {
            for x in 0..<Self.width { tall[y * Self.width + x] = 0 }
            for i in max(0, y - reach)...min(Self.height - 1, y + reach) {
                for x in 0..<Self.width {
                    tall[y * Self.width + x] = max(tall[y * Self.width + x], wide[i * Self.width + x])
                }
            }
        }
        return tall.map { $0 < 13 }
    }
}
