import CoreVideo
import QuartzCore
import Foundation
import Testing
@testable import SlipringKit

/// The person is pure magenta, a colour that is nowhere in the room or the effect: any of it in an output
/// picture is a leaked camera picture.
private enum Paint {
    static let person: [UInt8] = [255, 0, 255], room: [UInt8] = [90, 110, 100]
    static let pool = try! PicturePool()

    /// One colour, with another inside a box.
    static func picture(_ colour: [UInt8], _ inside: [UInt8]? = nil, x: Range<Int> = 0..<0, y: Range<Int> = 0..<0) -> Picture {
        let picture = try! pool.next()
        Photo(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { to, count in
            for i in 0..<Full.width * Full.height {
                let here = x.contains(i % Full.width) && y.contains(i / Full.width) ? inside ?? colour : colour
                for c in 0..<3 { to[i * 4 + c] = here[c] }
                to[i * 4 + 3] = 255
            }
            count = Full.bytes
        }).fill(picture)
        return picture
    }

    static func at(_ x: Int, _ y: Int, in picture: Picture) -> [Int] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
        let start = y * CVPixelBufferGetBytesPerRow(picture) + x * 4
        return (0..<3).map { Int(p[start + $0]) }
    }

    static func leaks(_ picture: Picture) -> Bool {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
        let step = CVPixelBufferGetBytesPerRow(picture)
        for y in stride(from: 0, to: Full.height, by: 4) {
            for x in stride(from: 0, to: Full.width, by: 4) {
                let i = y * step + x * 4
                if p[i] > 200 && p[i + 2] > 200 && p[i + 1] < 90 { return true }
            }
        }
        return false
    }
}

private final class Camera: FrameSource {
    static let seated = Paint.picture(Paint.room, Paint.person, x: 600..<1200, y: 300..<1080)
    static let empty = Paint.picture(Paint.room)
    var picture = Camera.seated, time = 0.0, ok = true, problem = "", locked = false
    var latest: Frame? { Frame(picture: picture, time: time) }
    func lock() { locked = true }
}

private final class Outlines: OutlineFinding {
    var healthy = true
    func find(in picture: Picture) -> Outline {
        guard healthy && Paint.leaks(picture) else { return .nobody }
        var outline = Outline.nobody
        for y in 75..<270 { for x in 150..<300 { outline.values[y * 480 + x] = 255 } }
        return outline
    }
}

private final class Player: EffectPlaying {
    var healthy = true, playing: Set<Effect> = [], played: [(at: Int, effect: Effect)] = [], picture = 0
    func play(_ effect: Effect) {
        playing.insert(effect)
        played.append((picture, effect))
    }
    func stop(_ effect: Effect) { playing.remove(effect) }
}

private final class Watcher: GestureWatching {
    var healthy = true
    let report: (HoldDetector.Event) -> Void
    init(_ report: @escaping (HoldDetector.Event) -> Void) { self.report = report }
    func submit(_ frame: Frame) {}
    func stop() {}
}

private final class Carrier: VoiceCarrying {
    var voice = Voice(link: .live)
    func state() -> Voice { voice }
    func mute(_ muted: Bool) { voice.link = muted ? .muted : .live }
}

/// Draws nothing, ever.
private final class BrokenBlink: EffectDrawing {
    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture {
        throw PictureError(description: "broken")
    }
}

/// Fails on demand.
private final class Brittle: EffectDrawing {
    let real = try! Blink()
    var broken = false
    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture {
        try (broken ? BrokenBlink() : real as EffectDrawing).render(shot, room: room, live: live, outline: outline)
    }
}

/// Drives the engine one picture at a time, with outline tracking in step.
private final class Rig {
    let camera = Camera(), outlines = Outlines(), player = Player(), carrier = Carrier(), blink = Brittle()
    var watcher: Watcher!, engine: Engine!, clock = 100.0

    init() {
        engine = try! Engine(camera: camera, outlines: outlines, blink: blink, player: player, carrier: carrier,
                             now: { [unowned self] in clock }) { [unowned self] report in
            watcher = Watcher(report)
            return watcher
        }
    }

    @discardableResult
    func run(_ count: Int) -> [Picture] {
        (0..<count).map { _ in
            clock += 1 / 30.0
            if camera.ok { camera.time = clock }
            let picture = engine.step()
            player.picture += 1
            if camera.ok { engine.track(camera.latest!) }
            return picture
        }
    }

    /// Goes through the real start: seated, camera locked, stepped out, photo, sat back down.
    func ready() -> Rig {
        run(100)
        camera.picture = Camera.empty
        run(45)
        #expect(state == .gone)
        camera.picture = Camera.seated
        run(5)
        player.played = []
        player.playing = []
        player.picture = 0
        return self
    }

    func present() -> Rig {
        _ = ready()
        #expect(engine.toggle())
        run(10)
        #expect(state == .present)
        run(60)
        player.played = []
        player.picture = 0
        return self
    }

    var state: Status.State { engine.status().state }
    var warnings: String { engine.status().warnings.joined(separator: "\n").lowercased() }
}

@Suite(.enabled(if: Blink.possible)) struct EngineTests {
    @Test func startsWithADarkCardUntilThePhoto() {
        let rig = Rig()
        #expect(rig.run(100).allSatisfy { Paint.at(960, 540, in: $0) == [46, 38, 32] })
        #expect(rig.camera.locked && rig.state == .starting && !rig.engine.toggle())
        rig.camera.picture = Camera.empty
        rig.run(45)
        #expect(rig.state == .gone && rig.player.played.map(\.effect) == [.ready])
    }

    @Test func doesNotLockTheCameraOnAnEmptyRoom() {
        let rig = Rig()
        rig.camera.picture = Camera.empty
        rig.run(150)
        #expect(rig.state == .starting && !rig.camera.locked)
    }

    @Test func noCameraPictureWhileGone() {
        let rig = Rig().ready()
        #expect(!rig.run(60).contains(where: Paint.leaks))
        rig.engine.toggle()
        #expect(rig.run(5).map(Paint.leaks) == [false, false, false, true, true])  // glint, pinch, silhouette, body, live
        rig.run(60)
        rig.engine.toggle()
        #expect(rig.run(60).map(Paint.leaks).lastIndex(of: true) ?? 0 == 0)
    }

    @Test func presentPassesTheCameraThroughUntouched() {
        let rig = Rig().present()
        #expect(rig.run(1)[0] === Camera.seated)
    }

    @Test func theSoundLandsOnTheSilhouette() {
        let rig = Rig().ready()
        rig.engine.toggle()
        let arriving = rig.run(5)
        #expect(rig.player.played.map(\.effect) == [.arrive] && rig.player.played[0].at == 2)
        #expect(Paint.at(900, 600, in: arriving[2]).allSatisfy { $0 >= 235 })

        let other = Rig().present()
        other.engine.toggle()
        let leaving = other.run(5)
        #expect(other.player.played.map(\.effect) == [.vanish] && other.player.played[0].at == 1)
        #expect(Paint.at(900, 600, in: leaving[1]).allSatisfy { $0 >= 235 })
    }

    @Test func theGestureHumsThenToggles() {
        let rig = Rig().ready()
        rig.watcher.report(.holdStart(until: 200))
        #expect(rig.player.playing == [.hum])
        rig.watcher.report(.abandon)
        #expect(rig.player.playing.isEmpty && rig.state == .gone)
        rig.watcher.report(.holdStart(until: 200))
        rig.watcher.report(.fire)
        #expect(rig.player.playing.isEmpty && rig.state == .arriving)
    }

    @Test func theGestureDoesNothingBeforeThePhoto() {
        let rig = Rig()
        rig.watcher.report(.holdStart(until: 200))
        rig.watcher.report(.fire)
        #expect(rig.player.played.isEmpty && rig.state == .starting)
    }

    @Test func aLateGestureDoesNotUndoTheHotkey() {
        let rig = Rig().present()
        #expect(rig.engine.toggle())
        rig.run(6)
        rig.watcher.report(.fire)
        rig.run(40)
        #expect(rig.state == .gone)
        rig.watcher.report(.fire)  // later it counts again
        #expect(rig.state == .arriving)
    }

    @Test func aStalledCameraHoldsThePictureWhilePresent() {
        let rig = Rig().present()
        rig.camera.ok = false
        #expect(rig.run(30).allSatisfy { $0 === Camera.seated })
        #expect(rig.warnings.contains("camera"))
        rig.camera.ok = true
        rig.run(1)
        #expect(rig.warnings.isEmpty)
    }

    @Test func aStalledCameraKeepsTheRoomAndRefusesToAppear() {
        let rig = Rig().ready()
        rig.camera.ok = false
        #expect(!rig.run(30).contains(where: Paint.leaks))
        #expect(!rig.engine.toggle() && rig.state == .gone)
    }

    @Test(arguments: [true, false]) func fadesWithoutAGoodOutline(failed: Bool) {
        let rig = Rig().present()
        if failed {
            rig.outlines.healthy = false
            rig.run(1)
        } else {  // tracking has not reported for half a second
            rig.clock += 0.5
        }
        #expect(rig.engine.toggle())
        let greens = rig.run(6).map { Paint.at(900, 600, in: $0)[1] }  // magenta has no green, the room does
        #expect(greens == greens.sorted() && Set(greens).count == 6)
        #expect(rig.state == .gone && rig.player.played.map(\.effect) == [.vanish])
        #expect(rig.warnings.contains("outline") == failed)
    }

    @Test func aFailedOutlineNeverTakesAPhotoOfThePerson() {
        let rig = Rig()
        rig.run(100)
        rig.outlines.healthy = false  // still seated, but the outline says "nobody"
        rig.run(90)
        #expect(rig.state == .starting)
    }

    @Test func aBrokenEffectShowsTheRoomNotThePerson() {
        let rig = Rig().present()
        rig.blink.broken = true
        rig.engine.toggle()
        #expect(!rig.run(20).contains(where: Paint.leaks))
        #expect(rig.warnings.contains("effect failed"))
    }

    @Test func aRetakeWaitsForThePersonToStepOut() {
        let rig = Rig().ready()
        #expect(!rig.engine.retake(patience: 0))
        #expect(rig.engine.retake())
        rig.run(60)
        rig.camera.picture = Paint.picture(Paint.room, [200, 200, 200], x: 0..<300, y: 0..<300)
        rig.run(45)
        #expect(Paint.at(100, 100, in: rig.run(1)[0]).allSatisfy { $0 > 150 })
        #expect(rig.warnings.contains("new room photo"))
    }

    @Test(arguments: ["person", "outline", "camera"]) func aRetakeGivesUp(because: String) {
        let rig = Rig().ready()
        #expect(rig.engine.retake(patience: 2))
        #expect(rig.warnings.contains("step out"))
        if because == "outline" { rig.outlines.healthy = false }
        if because == "camera" { rig.camera.ok = false }
        rig.run(70)
        #expect(rig.warnings.contains("no new photo"))
        rig.run(300)
        #expect(!rig.warnings.contains("no new photo"))
    }

    @Test func aChangedRoomWarns() {
        let rig = Rig().ready()
        rig.camera.picture = Paint.picture([10, 240, 20])  // nobody, and nothing like the photo
        rig.run(150)
        #expect(rig.warnings.contains("room has changed"))
    }

    @Test func problemsReachTheStatus() {
        let rig = Rig().ready()
        rig.run(300)
        #expect(rig.warnings.isEmpty)
        rig.carrier.voice = Voice(link: .lost, problem: "The call cannot hear you.")
        rig.engine.checkVoice()
        rig.player.healthy = false
        rig.watcher.healthy = false
        rig.camera.problem = "Turn off Portrait."
        #expect(rig.engine.status().voice.link == .lost)
        for word in ["cannot hear", "sound effects", "gesture", "portrait"] { #expect(rig.warnings.contains(word)) }
    }

    @Test func muteReachesTheVoiceAndTheStatus() {
        let rig = Rig().ready()
        #expect(rig.engine.mute(true) && rig.engine.status().voice.link == .muted)
        #expect(rig.engine.mute(false) && rig.engine.status().voice.link == .live)
    }

    @Test func theHoldIsShownOnlyWhenItWillCount() throws {
        let rig = Rig()
        func hold(after wait: Double) -> Status.Hold? {
            rig.watcher.report(.holdStart(until: rig.clock + 1))
            defer { rig.watcher.report(.abandon) }
            rig.clock += wait
            return rig.engine.status().hold
        }
        #expect(hold(after: 0.3) == nil)  // no room photo yet
        _ = rig.present()
        #expect(hold(after: 1.5) == nil)  // no news for too long: the bar must not stay
        let shown = try #require(hold(after: 0.25))
        #expect(abs(shown.share(at: rig.clock) - 0.25) < 0.001 && shown.share(at: rig.clock + 9) == 1)
        #expect(rig.engine.status().hold == nil && rig.engine.status().holdHint.contains("vanish"))

        #expect(rig.engine.toggle())
        #expect(hold(after: 0.2) == nil)  // mid-blink
        rig.run(6)
        #expect(rig.state == .gone && hold(after: 0.2) == nil)  // so soon after the hotkey it is ignored
        rig.run(40)
        #expect(hold(after: 0.2) != nil && rig.engine.status().holdHint.contains("appear"))
    }

    /// The real loop and threads, with gesture tracking that does not come back.
    @Test func slowGestureTrackingDoesNotSlowTheOutput() throws {
        final class Sink: PictureSink {
            let problem = "", enough = DispatchSemaphore(value: 0)
            var sent = 0
            func send(_ picture: Picture) {
                sent += 1
                if sent == 30 { enough.signal() }
            }
        }
        final class Stuck: PalmFinding {
            let asked = DispatchSemaphore(value: 0), released = DispatchSemaphore(value: 0)
            func palm(in frame: Frame) -> Palm? {
                asked.signal()
                released.wait()
                released.signal()
                return nil
            }
        }
        final class Live: FrameSource {
            let ok = true, problem = ""
            var latest: Frame? { Frame(picture: Camera.seated, time: CACurrentMediaTime()) }
            func lock() {}
        }
        let sink = Sink(), stuck = Stuck(), ended = DispatchSemaphore(value: 0)
        let engine = try Engine(camera: Live(), outlines: Outlines(), blink: Blink(), player: Player(), sink: sink) {
            HandWatcher(stuck, hold: 0.4, report: $0)
        }
        Engine.thread("test", .userInitiated) {
            engine.run()
            ended.signal()
        }
        #expect(stuck.asked.wait(timeout: .now() + 60) == .success)
        // 30 more pictures while the tracking is stuck. How fast they come is measured by `slipring rehearse`, since a
        // busy machine says nothing about it.
        #expect(sink.enough.wait(timeout: .now() + 60) == .success)
        stuck.released.signal()
        engine.stop()
        #expect(ended.wait(timeout: .now() + 60) == .success)
    }
}
