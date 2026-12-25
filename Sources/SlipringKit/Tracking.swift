/// Finds the person, their face and their hand, with the models that are part of macOS.
import Accelerate
import Vision

/// The outline of whoever is in the picture.
final class OutlineFinder: OutlineFinding {
    private let lock = NSLock()
    private var working = true  // behind `lock`
    var healthy: Bool { lock.withLock { working } }

    private let request = VNGeneratePersonSegmentationRequest()
    private var sequence = VNSequenceRequestHandler()

    init() {
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    func find(in picture: Picture) -> Outline {
        do {
            try sequence.perform([request], on: picture)
            guard let mask = request.results?.first?.pixelBuffer else { throw PictureError(description: "no outline came back") }
            let outline = try Self.outline(mask)
            lock.withLock { working = true }
            return outline
        } catch {
            if healthy { logger.error("Outline tracking failed: \(error)") }
            lock.withLock { working = false }
            sequence = VNSequenceRequestHandler()
            return .nobody
        }
    }

    private static func outline(_ mask: CVPixelBuffer) throws -> Outline {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        var from = vImage_Buffer(data: CVPixelBufferGetBaseAddress(mask), height: vImagePixelCount(CVPixelBufferGetHeight(mask)),
                                 width: vImagePixelCount(CVPixelBufferGetWidth(mask)), rowBytes: CVPixelBufferGetBytesPerRow(mask))
        var result = kvImageNoError
        let values = [UInt8](unsafeUninitializedCapacity: Outline.count) { to, count in
            var small = vImage_Buffer(data: to.baseAddress, height: vImagePixelCount(Outline.height),
                                      width: vImagePixelCount(Outline.width), rowBytes: Outline.width)
            result = vImageScale_Planar8(&from, &small, nil, vImage_Flags(kvImageNoFlags))
            count = Outline.count
        }
        guard result == kvImageNoError else { throw PictureError(description: "the outline could not be scaled (\(result))") }
        return Outline(values: values)
    }
}

protocol PoseFinding: AnyObject {
    /// Is the gesture being made in this picture?
    func pose(in frame: Frame) throws -> Bool
}

final class HandTracker: PoseFinding {
    private static let faceMemory = 2.0  // seconds to keep the last face while a hand hides it
    private static let sure: Float = 0.3

    private let faces = VNDetectFaceRectanglesRequest(), hands = VNDetectHumanHandPoseRequest()
    private var face: Box?, seen = 0.0

    init() {
        hands.maximumHandCount = 2
    }

    func pose(in frame: Frame) throws -> Bool {
        let handler = VNImageRequestHandler(cvPixelBuffer: frame.picture)
        try handler.perform([faces, hands])
        let width = Double(CVPixelBufferGetWidth(frame.picture)), height = Double(CVPixelBufferGetHeight(frame.picture))
        let found = (faces.results ?? []).map { result in  // Vision counts from the bottom left, in shares of the picture
            let box = result.boundingBox
            return Box(x: box.minX * width, y: (1 - box.maxY) * height, w: box.width * width, h: box.height * height)
        }
        if frame.time - seen > Self.faceMemory { face = nil }
        if let nearest = pickFace(found, previous: face) {
            face = face?.eased(towards: nearest, by: 0.3) ?? nearest
            seen = frame.time
        }
        guard let face else { return false }
        return (hands.results ?? []).contains { Self.hand($0, width, height)?.isPose(at: face) ?? false }
    }

    private static func hand(_ result: VNHumanHandPoseObservation, _ width: Double, _ height: Double) -> Hand? {
        guard let points = try? result.recognizedPoints(.all) else { return nil }
        func at(_ joint: VNHumanHandPoseObservation.JointName) -> Point? {
            guard let point = points[joint], point.confidence >= sure else { return nil }
            return Point(point.x * width, (1 - point.y) * height)
        }
        guard let wrist = at(.wrist), let thumb = at(.thumbTip), let index = at(.indexTip), let knuckle = at(.middleMCP),
              let middle = at(.middleTip), let ring = at(.ringTip), let little = at(.littleTip) else { return nil }
        return Hand(wrist: wrist, thumbTip: thumb, indexTip: index, middleKnuckle: knuckle, middleTip: middle, ringTip: ring,
                    littleTip: little)
    }
}

/// Watches for the gesture on its own thread, always in the newest picture.
final class HandWatcher: GestureWatching {
    private let wake = NSCondition()
    private var newest: Frame?, stopping = false, working = true

    var healthy: Bool { wake.withLock { working } }

    init(_ tracker: PoseFinding, hold: Double, report: @escaping (HoldDetector.Event) -> Void) {
        var detector = HoldDetector(hold: hold)
        Engine.thread("gesture", .userInitiated) { [self] in
            while let frame = next() {
                autoreleasepool {
                    do {
                        let pose = try tracker.pose(in: frame)
                        wake.withLock { working = true }
                        if let event = detector.update(pose: pose, at: frame.time) { report(event) }
                    } catch {
                        if healthy { logger.error("Gesture tracking failed; the hotkey still works: \(error)") }
                        wake.withLock { working = false }
                    }
                }
            }
        }
    }

    private func next() -> Frame? {
        wake.withLock {
            while newest == nil && !stopping { wake.wait() }
            defer { newest = nil }
            return stopping ? nil : newest
        }
    }

    func submit(_ frame: Frame) {
        wake.withLock {
            newest = frame
            wake.signal()
        }
    }

    func stop() {
        wake.withLock {
            stopping = true
            wake.signal()
        }
    }
}
