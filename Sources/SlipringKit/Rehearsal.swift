/// For developers: runs the real engine with a video in place of the camera, and checks what the call would have seen.
import AVFoundation
import QuartzCore
import VideoToolbox

/// `slipring rehearse <video> [seconds]`
///
/// The video goes through the normal start, so it has to show a person for five seconds or more, then the empty
/// room for three or more. It plays in a loop. No camera, microphone, sound or virtual camera is used.
///
/// Exits with 1 if a person was seen in a picture that must be without one, if too few pictures came out, or if the
/// run put nothing to the test.
enum Rehearsal {
    private static let toggleEvery = 2.5, slowest = 29.0

    /// `arguments` are those after the word "rehearse".
    static func main(_ arguments: [String]) -> Never {
        let seconds = arguments.count > 1 ? Double(arguments[1]) : 60
        guard let path = arguments.first, arguments.count < 3, let seconds, seconds > 0 else {
            print("Usage: slipring rehearse <video> [seconds]")
            exit(2)
        }
        do {
            let faults = try run(URL(filePath: path), for: seconds)
            for fault in faults { print("FAILED: \(fault)") }
            if faults.isEmpty { print("Passed.") }
            exit(faults.isEmpty ? 0 : 1)
        } catch {
            print("The rehearsal could not run: \(error)")
            exit(2)
        }
    }

    /// Returns what went wrong.
    private static func run(_ video: URL, for seconds: Double) throws -> [String] {
        let camera = try FilmCamera(video), outlines = TimedOutlines(), hands = TimedHands()
        let witness = Witness(try Blink(), someone: { outlines.someone }), gestures = Tally()
        let engine = try Engine(camera: camera, outlines: outlines, blink: witness, player: Silence(), sink: witness) { report in
            HandWatcher(hands, hold: Settings().hold) { event in
                if event == .fire { gestures.add(1) }
                report(event)
            }
        }
        let ended = DispatchSemaphore(value: 0), start = CACurrentMediaTime()
        Engine.thread("output", .userInteractive) {
            engine.run()
            ended.signal()
        }
        var said: Set<String> = [], toggleAt = 0.0, toggles = 0
        while CACurrentMediaTime() - start < seconds {
            Thread.sleep(forTimeInterval: 0.1)
            let t = CACurrentMediaTime(), status = engine.status()
            for warning in status.warnings where said.insert(warning).inserted {
                print(String(format: "%5.1f s  %@", t - start, warning))
            }
            guard status.state != .starting, t >= toggleAt else { continue }
            if toggleAt > 0 && engine.toggle() { toggles += 1 }
            toggleAt = t + toggleEvery
        }
        engine.stop()
        ended.wait()
        camera.stop()

        let counts = engine.measured, rate = Double(counts.sent) / (CACurrentMediaTime() - start)
        print(String(format: "\n%.1f pictures a second, %.1f%% late", rate, 100 * Double(counts.late) / Double(max(counts.sent, 1))))
        print("camera to output:  \(spread(counts.delays))")
        print("outline tracking:  \(spread(outlines.times.values))")
        print("hand tracking:     \(spread(hands.times.values))")
        print("effect:            \(spread(witness.times.values))")
        print("\(toggles) toggles, \(gestures.values.count) gestures seen")
        var faults = check(witness)
        if toggles == 0 { faults.append("nothing was toggled: the start needs a person for five seconds, then the empty room") }
        if rate < slowest { faults.append("fewer than \(Int(slowest)) pictures a second") }
        return faults
    }

    /// Looks for a person in the pictures that must be without one. Each gets a new outline finder, as the running one
    /// remembers earlier pictures.
    private static func check(_ witness: Witness) -> [String] {
        func people(in pictures: [Picture]) -> (seen: Int, failed: Int) {
            pictures.reduce(into: (0, 0)) { sum, picture in
                autoreleasepool {
                    let finder = OutlineFinder(), share = finder.find(in: picture).share
                    if !finder.healthy { sum.1 += 1 } else if share > RoomCapture.person { sum.0 += 1 }
                }
            }
        }
        let checked = people(in: witness.empty), known = people(in: witness.present)
        print("\(witness.sent) pictures sent, camera pixels allowed in \(witness.live) of them")
        print("\(witness.empty.count) pictures checked that must be without a person, \(witness.hiding) of them sent while "
              + "the user was gone but in front of the camera: \(checked.seen) with a person")
        print("the same check on \(witness.present.count) pictures of the user: \(known.seen) with a person")
        var faults: [String] = []
        if checked.seen > 0 { faults.append("a person is visible in pictures that must be without one") }
        if witness.hiding == 0 { faults.append("nobody was in front of the camera while gone, so nothing was put to the test") }
        if known.seen == 0 { faults.append("the check finds no person even where there is one") }
        if checked.failed + known.failed > 0 { faults.append("the outline request failed during the check") }
        if witness.failures > 0 { faults.append("the effect could not be drawn \(witness.failures) times") }
        return faults
    }

    private static func spread(_ seconds: [Double]) -> String {
        guard !seconds.isEmpty else { return "never measured" }
        let sorted = seconds.sorted()
        return String(format: "median %.1f ms, p95 %.1f ms", 1000 * sorted[sorted.count / 2], 1000 * sorted[sorted.count * 95 / 100])
    }
}

/// Numbers collected on one thread and read on another.
private final class Tally {
    private let lock = NSLock()
    private var all: [Double] = []

    var values: [Double] { lock.withLock { all } }

    func add(_ value: Double) { lock.withLock { all.append(value) } }

    func time<T>(_ work: () throws -> T) rethrows -> T {
        let start = CACurrentMediaTime()
        defer { add(CACurrentMediaTime() - start) }
        return try work()
    }
}

private final class TimedOutlines: OutlineFinding {
    let times = Tally()
    private let real = OutlineFinder(), lock = NSLock()
    private var found = false

    var healthy: Bool { real.healthy }

    /// Is a person in front of the camera?
    var someone: Bool { lock.withLock { found } }

    func find(in picture: Picture) -> Outline {
        let outline = times.time { real.find(in: picture) }, share = outline.share
        lock.withLock { found = share >= Engine.seatedShare }
        return outline
    }
}

private final class TimedHands: PalmFinding {
    let times = Tally()
    private let real = HandTracker()

    func palm(in frame: Frame) throws -> Palm? { try times.time { try real.palm(in: frame) } }
}

private final class Silence: EffectPlaying {
    let healthy = true
    func play(_ effect: Effect) {}
    func stop(_ effect: Effect) {}
}

/// Stands between the engine and the call. It learns the shot when the picture is drawn, and keeps the picture that
/// is really sent. The engine does both on its output thread; read the results after it has stopped.
private final class Witness: EffectDrawing, PictureSink {
    private static let most = 100        // full-size pictures of 8 MB
    private static let every = 10        // room pictures all look the same, so keep one of this many
    private static let known = 10

    let times = Tally(), problem = ""
    private(set) var sent = 0, live = 0, failures = 0
    /// Of the pictures that must be without a person, a random choice from the whole run.
    private(set) var kept: [(picture: Picture, someone: Bool)] = []  // was someone hidden at that moment?
    private(set) var present: [Picture] = []  // pictures with the user in them, to see that the check works

    private let real: EffectDrawing, someone: () -> Bool
    private var shot: Shot?, rooms = 0, candidates = 0

    var empty: [Picture] { kept.map(\.picture) }
    var hiding: Int { kept.filter(\.someone).count }

    init(_ real: EffectDrawing, someone: @escaping () -> Bool) {
        (self.real, self.someone) = (real, someone)
    }

    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture {
        self.shot = shot
        do {
            return try times.time { try real.render(shot, room: room, live: live, outline: outline) }
        } catch {
            failures += 1
            throw error
        }
    }

    func send(_ picture: Picture) {
        sent += 1
        let shot = self.shot
        self.shot = nil
        if shot?.needsLive == true { live += 1 }
        switch shot?.kind {
        case .live:
            if present.count < Self.known && live % Full.rate == 0 && someone() { present.append(picture) }
        case .fade:
            break
        case .blink where shot?.step != 3:  // the silhouettes have the shape of a person on purpose
            break
        case .blink, .shudder:
            keep(picture, someone())
        case .room, nil:  // nil: sent without drawing anything, like the card before the first room photo
            rooms += 1
            if rooms % Self.every == 0 { keep(picture, shot != nil && someone()) }
        }
    }

    private func keep(_ picture: Picture, _ someone: Bool) {
        candidates += 1
        if kept.count < Self.most {
            kept.append((picture, someone))
        } else {
            let place = Int.random(in: 0..<candidates)
            if place < kept.count { kept[place] = (picture, someone) }
        }
    }
}

/// Plays a video in real time as if it came from the camera.
private final class FilmCamera: FrameSource {
    let problem = ""
    private let lock_ = NSLock()
    private var newest: Frame?, stopping = false

    init(_ video: URL) throws {
        let film = try Film(video)
        newest = Frame(picture: try film.next(), time: CACurrentMediaTime())
        Engine.thread("film", .userInteractive) { [self] in
            var due = CACurrentMediaTime()
            while !lock_.withLock({ stopping }) {
                due += 1 / Double(Full.rate)
                autoreleasepool {
                    do {
                        let picture = try film.next()
                        Thread.sleep(forTimeInterval: max(0, due - CACurrentMediaTime()))
                        lock_.withLock { newest = Frame(picture: picture, time: CACurrentMediaTime()) }
                    } catch {
                        print("The video stopped: \(error)")
                        stop()
                    }
                }
            }
        }
    }

    var latest: Frame? { lock_.withLock { newest } }
    var ok: Bool { latest.map { CACurrentMediaTime() - $0.time < 0.5 } ?? false }
    func lock() {}
    func stop() { lock_.withLock { stopping = true } }
}

/// The pictures of a video, 30 for every second of it, starting over at the end.
final class Film {
    private let asset: AVURLAsset, track: AVAssetTrack, pool: PicturePool, scaler: VTPixelTransferSession
    private var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?
    private var ahead: CMSampleBuffer?, shown: CVPixelBuffer?
    private var start = 0.0, count = 0

    init(_ video: URL) throws {
        asset = AVURLAsset(url: video)
        let loaded = DispatchSemaphore(value: 0)
        var tracks: [AVAssetTrack]?
        asset.loadTracks(withMediaType: .video) { found, _ in
            tracks = found
            loaded.signal()
        }
        loaded.wait()
        guard let track = tracks?.first else { throw SetupError("\(video.path) is not a video that can be read.") }
        self.track = track
        pool = try PicturePool()
        var made: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &made)
        guard let made else { throw PictureError(description: "Pictures cannot be scaled") }
        scaler = made
        VTSessionSetProperty(scaler, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Trim)  // aspect fill
    }

    func next() throws -> Picture {
        if ahead == nil { try rewind() }
        let time = start + (Double(count) + 0.5) / Double(Full.rate)
        count += 1
        while let sample = ahead, shown == nil || sample.presentationTimeStamp.seconds <= time {
            shown = sample.imageBuffer ?? shown
            ahead = output?.copyNextSampleBuffer()
        }
        if let error = reader?.error { throw error }
        guard let shown else { throw PictureError(description: "The video has no pictures") }
        let picture = try pool.next(), result = VTPixelTransferSessionTransferImage(scaler, from: shown, to: picture)
        guard result == noErr else { throw PictureError(description: "A picture could not be scaled (\(result))") }
        return picture
    }

    private func rewind() throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
        (self.reader, self.output) = (reader, output)
        ahead = output.copyNextSampleBuffer()
        start = ahead?.presentationTimeStamp.seconds ?? 0
        count = 0
    }
}
