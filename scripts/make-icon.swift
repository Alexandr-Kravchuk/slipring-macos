/// Draws the app icon: an empty outline of a person, and the glint that is left of them.
///
///     swift scripts/make-icon.swift Resources/AppIcon.icns
import CoreGraphics
import Foundation
import ImageIO

func colour(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
            alpha: alpha)
}

let coral = 0xFF8C80, sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// What changes with the size, in pixels. Small icons need thicker lines than a scaled-down big one would have.
struct Design {
    var margin, line: CGFloat
    var figure = CGSize(width: 1, height: 1)  // the person's size, chosen so that the sides fill whole pixels
    var ray, reach, core: CGFloat             // thickness and length of the glint's rays, and its round middle
    var soft = true                           // glow and shadow

    init(size: Int) {
        let side = CGFloat(size)
        margin = (side * 100 / 1024).rounded()
        (line, ray, reach, core) = (side * 0.024, side * 0.0085, side * 0.07, side * 0.022)
        switch size {
        case 16:
            (margin, line, ray, reach, core, soft) = (1, 1.1, 0.9, 1.7, 0.8, false)
            figure = CGSize(width: 1.1, height: 1)
        case 32:
            (line, ray, reach, core, soft) = (2, 0.9, 3.2, 1.4, false)
            figure = CGSize(width: 1.16, height: 1.05)
        case 64:
            (line, ray, reach, core) = (2.6, 0.9, 5, 2)
        default: break
        }
    }
}

/// A square with the smooth corners of macOS icons, which start earlier than a circle's.
func plate(_ box: CGRect) -> CGPath {
    let r = box.width * 0.225, path = CGMutablePath()
    for corner in 0..<4 {
        // One corner, seen from the middle, then turned.
        let turn = CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: CGFloat(corner) * .pi / 2)
        let half = box.width / 2
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: half - x * r, y: -half + y * r).applying(turn) }
        if corner == 0 { path.move(to: at(1.5287, 0)) } else { path.addLine(to: at(1.5287, 0)) }
        path.addCurve(to: at(0.6315, 0.0749), control1: at(1.0885, 0), control2: at(0.8684, 0))
        path.addCurve(to: at(0.0749, 0.6315), control1: at(0.3728, 0.1691), control2: at(0.1691, 0.3728))
        path.addCurve(to: at(0, 1.5287), control1: at(0, 0.8684), control2: at(0, 1.0885))
    }
    path.closeSubpath()
    return path
}

/// Head and shoulders in a box from (0, 0) to (1, 1), y down. The body runs out of the box at the bottom.
func person() -> CGPath {
    let half: [(CGFloat, CGFloat)] = [  // from the top of the head down the right side, as distances from the middle
        (0.092, 0.155), (0.165, 0.225), (0.165, 0.325),
        (0.165, 0.395), (0.143, 0.440), (0.118, 0.478),
        (0.104, 0.500), (0.099, 0.520), (0.099, 0.545),
        (0.099, 0.600), (0.150, 0.612), (0.220, 0.638),
        (0.310, 0.675), (0.350, 0.745), (0.358, 0.870),
        (0.361, 0.950), (0.363, 1.050), (0.365, 1.150),
    ]
    let path = CGMutablePath(), top: (CGFloat, CGFloat) = (0, 0.155)
    for side: CGFloat in [1, -1] {
        func at(_ p: (CGFloat, CGFloat)) -> CGPoint { CGPoint(x: 0.5 + side * p.0, y: p.1) }
        path.move(to: at(top))
        for i in stride(from: 0, to: half.count, by: 3) {
            path.addCurve(to: at(half[i + 2]), control1: at(half[i]), control2: at(half[i + 1]))
        }
    }
    return path
}

/// A thin, slightly tall star with a round core, after the glint that ends the effect.
func glint(size: Int, centre: CGPoint, _ design: Design) -> CGImage {
    let (ray, reach) = (design.ray, design.reach)
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    for y in 0..<size {
        for x in 0..<size {
            let dx = abs(CGFloat(x) + 0.5 - centre.x), dy = abs(CGFloat(y) + 0.5 - centre.y)
            let core = exp(-(dx * dx + dy * dy) / (design.core * design.core))
            let star = exp(-dx * dx / (ray * ray) - dy / reach) + exp(-dy * dy / (ray * ray) - dx / (reach * 0.75)) + core
            let value = UInt8(min(max(star - 0.02, 0), 1) * 255)
            for channel in 0..<4 { pixels[(y * size + x) * 4 + channel] = value }  // white, premultiplied
        }
    }
    let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return context.makeImage()!
}

func icon(size: Int) -> CGImage {
    let design = Design(size: size), side = CGFloat(size)
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let box = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: design.margin, dy: design.margin)
    let plate = plate(box)

    context.saveGState()
    if design.soft {
        context.setShadow(offset: CGSize(width: 0, height: -side * 0.01), blur: side * 0.025, color: colour(0, 0.35))
    }
    context.addPath(plate)
    context.setFillColor(colour(0x14101A))
    context.fillPath()
    context.restoreGState()

    context.addPath(plate)
    context.clip()
    let light = CGGradient(colorsSpace: sRGB, colors: [colour(0x2B2136), colour(0x100C15)] as CFArray, locations: nil)!
    context.drawLinearGradient(light, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])

    // The person's box is the plate, y down, enlarged around the middle of its bottom edge.
    var place = CGAffineTransform(translationX: box.midX, y: box.minY).scaledBy(x: design.figure.width, y: design.figure.height)
        .translatedBy(x: -box.width / 2, y: box.height).scaledBy(x: box.width, y: -box.height)
    let outline = person().copy(using: &place)!
    context.setLineJoin(.round)
    context.setLineWidth(design.line)
    context.setStrokeColor(colour(coral))
    if design.soft {  // the glow of the rim
        context.saveGState()
        context.setShadow(offset: .zero, blur: side * 0.05, color: colour(coral, 0.9))
        context.addPath(outline)
        context.strokePath()
        context.restoreGState()
    }
    context.addPath(outline)
    context.strokePath()

    let middle = CGPoint(x: 0.5, y: 0.75).applying(place)
    let centre = CGPoint(x: side / 2, y: (side - middle.y).rounded())  // rows of pixels count from the top
    context.draw(glint(size: size, centre: centre, design),
                 in: CGRect(x: 0, y: 0, width: side, height: side))

    // A fine edge, so that the dark plate does not vanish on a dark desktop.
    context.addPath(plate)
    context.setLineWidth(max(side / 256, 0.5) * 2)  // the outer half is clipped
    context.setStrokeColor(colour(0xFFFFFF, 0.14))
    context.strokePath()
    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: swift scripts/make-icon.swift Resources/AppIcon.icns")
    exit(2)
}
let output = URL(filePath: CommandLine.arguments[1])
let work = FileManager.default.temporaryDirectory.appending(path: "slipring-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = work.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png")
        let target = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, icon(size: points * scale), nil)
        guard CGImageDestinationFinalize(target) else { fatalError("Cannot write \(file.path)") }
    }
}
let pack = Process()
pack.executableURL = URL(filePath: "/usr/bin/iconutil")
pack.arguments = ["--convert", "icns", "--output", output.path, work.path]
try pack.run()
pack.waitUntilExit()
try? FileManager.default.removeItem(at: work)
exit(pack.terminationStatus)
