/// Finds the person and their hands, with the models that are part of macOS.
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

protocol PalmFinding: AnyObject {
    /// The open palm in this picture, if someone holds one up.
    func palm(in frame: Frame) throws -> Palm?
}

final class HandTracker: PalmFinding {
    private static let sure: Float = 0.3
    private static let logEvery = 1.0  // seconds

    private let request = VNDetectHumanHandPoseRequest()
    private var loggedAt = -Double.infinity

    init() {
        request.maximumHandCount = 2
    }

    func palm(in frame: Frame) throws -> Palm? {
        try VNImageRequestHandler(cvPixelBuffer: frame.picture).perform([request])
        let width = Double(CVPixelBufferGetWidth(frame.picture)), height = Double(CVPixelBufferGetHeight(frame.picture))
        let hands = (request.results ?? []).compactMap { Self.hand($0, width, height) }
        if let palm = hands.lazy.compactMap({ $0.palm(inPictureOf: height) }).first { return palm }
        if let missed = hands.first(where: \.isAlmostOpen), frame.time - loggedAt > Self.logEvery {
            loggedAt = frame.time
            logger.notice("Not quite an open palm: \(missed.measures(inPictureOf: height), privacy: .public)")
        }
        return nil
    }

    private static func hand(_ result: VNHumanHandPoseObservation, _ width: Double, _ height: Double) -> Hand? {
        guard let points = try? result.recognizedPoints(.all) else { return nil }
        func at(_ joint: VNHumanHandPoseObservation.JointName) -> Point? {  // Vision counts from the bottom left, in shares
            guard let point = points[joint], point.confidence >= sure else { return nil }
            return Point(point.x * width, (1 - point.y) * height)
        }
        guard let wrist = at(.wrist), let index = at(.indexMCP), let middle = at(.middleMCP), let little = at(.littleMCP),
              let indexTip = at(.indexTip), let middleTip = at(.middleTip), let ringTip = at(.ringTip),
              let littleTip = at(.littleTip) else { return nil }
        return Hand(wrist: wrist, indexKnuckle: index, middleKnuckle: middle, littleKnuckle: little, indexTip: indexTip,
                    middleTip: middleTip, ringTip: ringTip, littleTip: littleTip)
    }
}

/// Watches for the gesture on its own thread, always in the newest picture.
final class HandWatcher: GestureWatching {
    private let wake = NSCondition()
    private var newest: Frame?, stopping = false, working = true

    var healthy: Bool { wake.withLock { working } }

    init(_ tracker: PalmFinding, hold: Double, report: @escaping (HoldDetector.Event) -> Void) {
        var detector = HoldDetector(hold: hold)
        Engine.thread("gesture", .userInitiated) { [self] in
            while let frame = next() {
                autoreleasepool {
                    do {
                        let palm = try tracker.palm(in: frame)
                        wake.withLock { working = true }
                        if let event = detector.update(palm: palm, at: frame.time) { report(event) }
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
