/// Runs everything: 30 pictures a second out, whatever the camera, the outline or the gesture tracking do.
///
/// Output, outline tracking and gesture tracking each have their own thread. The outline thread also takes the
/// room photo and follows the light.
import Foundation
import os
import QuartzCore

let logger = Logger(subsystem: "io.github.alexandr-kravchuk.slipring", category: "slipring")

/// A camera picture and when it arrived, in seconds.
struct Frame {
    let picture: Picture
    let time: Double
}

protocol FrameSource: AnyObject {
    /// The newest picture, however old.
    var latest: Frame? { get }
    /// Are pictures still arriving?
    var ok: Bool { get }
    /// Something about the camera that the user should change. Empty when all is well.
    var problem: String { get }
    /// Keep exposure, colour and focus as they are now, as far as this camera can.
    func lock()
}

protocol OutlineFinding: AnyObject {
    var healthy: Bool { get }
    /// The person in this picture. Nobody, and not healthy, if that failed.
    func find(in picture: Picture) -> Outline
}

protocol GestureWatching: AnyObject {
    var healthy: Bool { get }
    func submit(_ frame: Frame)
    func stop()
}

protocol EffectPlaying: AnyObject {
    var healthy: Bool { get }
    func play(_ effect: Effect)
    func stop(_ effect: Effect)
}

protocol VoiceCarrying: AnyObject {
    /// Asks the sound path what is really going on. May take some milliseconds.
    func state() -> Voice
    func mute(_ muted: Bool)
}

protocol PictureSink: AnyObject {
    /// Something the user has to do before the call can see the pictures. Empty when all is well.
    var problem: String { get }
    func send(_ picture: Picture)
}

final class Engine {
    enum Trigger: String {
        case hotkey, gesture
    }

    static let outlineFresh = 0.15  // seconds; an older outline would not fit the body, so fade instead
    static let settled = 1.5        // seconds in which the gesture cannot undo the hotkey, or the other way round
    static let seatedShare = 0.03, seatedFor = 3.0
    static let retakePatience = 30.0
    private static let matchEvery = 0.2, watchEvery = 0.5, voiceEvery = 2.0
    private static let hintAfter = 12.0, hintEvery = 10.0  // seconds of waiting for an empty room before saying why
    private static let noticeFor = 8.0

    private let camera: FrameSource, outlines: OutlineFinding, blink: EffectDrawing, player: EffectPlaying
    private let sink: PictureSink?, carrier: VoiceCarrying?, now: () -> Double
    private var watcher: GestureWatching!
    private let pool: PicturePool, card: Picture

    // Shared between threads, behind `lock`
    private let lock = NSLock()
    private var machine = Machine()
    private var room: Room?                          // nil until the start is finished
    private var pair: (frame: Frame, outline: Outline)?
    private var visible = true
    private var capture: RoomCapture?
    private var giveUpAt = Double.infinity, hintAt = Double.infinity
    private var changed = false, effectFailed = false
    private var toggled: (by: Trigger, at: Double)?
    private var hold: Status.Hold?
    private var notice = (text: "", until: -Double.infinity)
    private var voice: Voice
    private var sends: [Double] = []
    private var counts = Counts()

    // The output thread's own
    private var sentTime = -Double.infinity
    private var plain: (photo: Photo, picture: Picture)?

    // The outline thread's own
    private var match: RoomMatch?, watch = ChangeWatch()
    private var matchedAt = -Double.infinity, watchedAt = -Double.infinity
    private var seatedSince: Double?, locked = false

    private let wake = NSCondition()
    private var todo: Frame?, stopping = false

    struct Counts {
        var sent = 0, late = 0
        var delays: [Double] = []  // seconds from camera to output, while visible
    }

    /// `watcher` is given the function that receives gesture events, and returns the running watcher.
    init(camera: FrameSource, outlines: OutlineFinding, blink: EffectDrawing, player: EffectPlaying, sink: PictureSink? = nil,
         carrier: VoiceCarrying? = nil, now: @escaping () -> Double = CACurrentMediaTime,
         watcher: (@escaping (HoldDetector.Event) -> Void) -> GestureWatching) throws {
        (self.camera, self.outlines, self.blink, self.player) = (camera, outlines, blink, player)
        (self.sink, self.carrier, self.now) = (sink, carrier, now)
        voice = carrier?.state() ?? .separate
        pool = try PicturePool()
        card = try pool.next()
        let dark: [UInt8] = [46, 38, 32, 255]
        Photo(pixels: [UInt8](unsafeUninitializedCapacity: Full.bytes) { to, count in
            for i in 0..<Full.bytes { to[i] = dark[i % 4] }
            count = Full.bytes
        }).fill(card)
        self.watcher = watcher { [weak self] in self?.receive($0) }
        guide("Sit in your normal spot and look at the camera.")
    }

    // MARK: Controls, safe from any thread

    /// Vanish or appear. False if that is not possible right now.
    ///
    /// Someone who presses the hotkey because the gesture seems slow means one toggle, not two.
    @discardableResult
    func toggle(by trigger: Trigger = .hotkey) -> Bool {
        let t = now(), cameraOK = camera.ok, healthy = outlines.healthy
        let accepted = lock.withLock {
            guard room != nil else { return false }
            if let toggled, toggled.by != trigger, t - toggled.at < Self.settled { return false }
            let fresh = pair.map { t - $0.frame.time < Self.outlineFresh } ?? false
            guard machine.toggle(outlineOK: healthy && fresh, cameraOK: cameraOK) else { return false }
            toggled = (trigger, t)
            notice.until = -.infinity  // it was about the state that just ended
            return true
        }
        logger.notice("Toggle by \(trigger.rawValue, privacy: .public): \(accepted ? "done" : "refused", privacy: .public)")
        return accepted
    }

    /// Take a new room photo, once the user has stepped out.
    @discardableResult
    func retake(patience: Double = Engine.retakePatience) -> Bool {
        let healthy = outlines.healthy, t = now()
        let accepted = lock.withLock {
            guard room != nil, healthy, !visible || patience > 0 else { return false }
            giveUpAt = t + (patience > 0 ? patience : 5)
            hintAt = t + Self.hintAfter
            capture = RoomCapture()
            return true
        }
        if accepted {
            tell("Step out of the picture for a new room photo. Wait for the beep.", for: max(patience, Self.noticeFor))
        }
        return accepted
    }

    /// Mute the voice in the call. The effects are still heard. False if Slipring does not carry the voice.
    @discardableResult
    func mute(_ muted: Bool) -> Bool {
        guard let carrier else { return false }
        carrier.mute(muted)
        checkVoice()
        return true
    }

    func checkVoice() {
        guard let carrier else { return }
        let state = carrier.state()
        lock.withLock { voice = state }
    }

    func status() -> Status {
        let t = now(), cameraOK = camera.ok
        // Asked before locking: the output thread must never wait for the sound system or the camera.
        let parts = [sink?.problem ?? "", camera.problem,
                     player.healthy ? "" : "The sound effects do not play right now. Trying again.",
                     cameraOK ? "" : "No pictures from the camera. Trying again.",
                     watcher.healthy ? "" : "Gesture tracking failed. Use the hotkey.",
                     outlines.healthy ? "" : "Outline tracking failed. Fading instead of blinking."]
        return lock.withLock {
            var warnings = [t < notice.until ? notice.text : "", voice.problem] + parts
            if effectFailed { warnings.append("The effect failed. Cutting straight to the room.") }
            if changed { warnings.append("The room has changed since the photo. Retake it.") }
            let seconds = sends.count > 1 ? sends.last! - sends[0] : 0
            let fps = seconds > 0 ? Double(sends.count - 1) / seconds : 0
            let state: Status.State = room == nil ? .starting : Status.State(rawValue: machine.state.rawValue)!
            var status = Status(state: state, voice: voice, warnings: warnings.filter { !$0.isEmpty }, fps: (fps * 10).rounded() / 10)
            // Only if it will count: see toggle(by:)
            if let hold, t < hold.until + 0.3, state == .present || state == .gone && cameraOK {
                let tooSoon = toggled.map { $0.by == .hotkey && hold.until - $0.at < Self.settled } ?? false
                if !tooSoon { status.hold = hold }
            }
            return status
        }
    }

    var measured: Counts { lock.withLock { counts } }

    /// Say something on the label for a while.
    private func tell(_ text: String, for seconds: Double = Engine.noticeFor) {
        let until = now() + seconds
        lock.withLock { notice = (text, until) }
        logger.notice("\(text, privacy: .public)")
    }

    /// Say what to do next, until something else is said.
    private func guide(_ text: String) {
        tell(text, for: .infinity)
    }

    private func receive(_ event: HoldDetector.Event) {
        guard lock.withLock({ room != nil }) else { return }
        switch event {
        case .holdStart(let until):
            let from = now()
            lock.withLock { hold = Status.Hold(from: from, until: until) }
            player.play(.hum)
        case .abandon, .fire:
            lock.withLock { hold = nil }
            player.stop(.hum)
            if event == .fire {
                toggle(by: .gesture)
            } else {
                logger.notice("The palm moved or went away too soon")
            }
        }
    }

    // MARK: Output thread

    /// The next output picture.
    func step() -> Picture {
        let newest = camera.latest, t = now()
        if let newest, newest.time > sentTime {
            sentTime = newest.time
            watcher.submit(newest)
            wake.withLock {
                todo = newest
                wake.signal()
            }
        }
        var gaveUp = false
        let next: (room: Room, shot: Shot, leaving: Bool, pair: (frame: Frame, outline: Outline)?)? = lock.withLock {
            guard let room else { return nil }
            if capture != nil && t > giveUpAt {
                capture = nil
                gaveUp = true
            }
            let leaving = machine.state == .vanishing
            return (room, machine.tick(), leaving, pair)
        }
        if gaveUp { tell("No new photo: the picture was never empty and still. Keeping the old one.") }
        guard let (room, shot, leaving, pair) = next else { return card }
        if shot == Shot(kind: .blink, step: 1) || shot == Shot(kind: .fade, step: 2) {
            player.play(leaving ? .vanish : .arrive)
        }
        var live: Picture?, outline: Outline?
        if shot.kind == .blink {
            outline = pair?.outline
            live = shot.needsLive ? pair?.frame.picture : nil  // the very picture that the outline belongs to
        } else if shot.needsLive, let newest {
            live = newest.picture
            lock.withLock { counts.delays.append(now() - newest.time) }
        }
        do {
            return try blink.render(shot, room: room, live: live, outline: outline)
        } catch {
            if lock.withLock({ effectFailed ? false : { effectFailed = true; return true }() }) {
                logger.error("Drawing the effect failed: \(error)")
            }
            return still(room.photo)  // never the camera: it may be the wrong moment to be seen
        }
    }

    /// The room photo without the graphics card.
    private func still(_ photo: Photo) -> Picture {
        if let plain, plain.photo === photo { return plain.picture }
        guard let picture = try? pool.next() else { return card }
        photo.fill(picture)
        plain = (photo, picture)
        return picture
    }

    /// Send pictures until stop().
    func run() {
        let worker = DispatchSemaphore(value: 0)
        Self.thread("outline", .userInitiated) { [self] in
            work()
            worker.signal()
        }
        if carrier != nil {
            Self.thread("voice", .utility) { [self] in
                while !pause(until: now() + Self.voiceEvery) { checkVoice() }
            }
        }
        let gap = 1 / Double(Full.rate)
        var due = now()
        while !pause(until: due) {
            autoreleasepool {
                let picture = step()
                sink?.send(picture)
            }
            let t = now()
            due += gap
            let late = t > due
            if late { due = max(due, t - gap) }  // catch up by one picture at most, never in a burst
            lock.withLock {
                sends.append(t)
                if sends.count > Full.rate * 3 { sends.removeFirst() }
                counts.sent += 1
                counts.late += late ? 1 : 0
                if counts.delays.count > Full.rate * 60 { counts.delays.removeFirst(Full.rate) }
            }
        }
        _ = worker.wait(timeout: .now() + 3)
        watcher.stop()
    }

    func stop() {
        wake.withLock {
            stopping = true
            wake.broadcast()
        }
    }

    /// Waits. True if Slipring is stopping.
    private func pause(until due: Double) -> Bool {
        while true {
            let left = due - now()
            if wake.withLock({ stopping }) { return true }
            if left <= 0 { return false }
            Thread.sleep(forTimeInterval: min(left, 0.25))
        }
    }

    static func thread(_ name: String, _ quality: QualityOfService, _ work: @escaping () -> Void) {
        let thread = Thread(block: work)
        thread.name = "slipring \(name)"
        thread.qualityOfService = quality
        thread.start()
    }

    // MARK: Outline thread

    private func work() {
        while true {
            let frame: Frame? = wake.withLock {
                while todo == nil && !stopping { wake.wait() }
                defer { todo = nil }
                return stopping ? nil : todo
            }
            guard let frame else { return }
            autoreleasepool { track(frame) }
        }
    }

    /// Everything that needs the outline of this picture.
    func track(_ frame: Frame) {
        let outline = outlines.find(in: frame.picture), t = frame.time
        guard outlines.healthy else {  // an empty outline would mean "nobody here", which is not known
            lock.withLock { visible = true }
            seatedSince = nil
            return
        }
        let share = outline.share
        let capture = lock.withLock {
            pair = (frame, outline)
            visible = share > RoomCapture.person
            return self.capture
        }
        if !locked {
            settle(share, at: t)
            return
        }
        let matching = match != nil && t - matchedAt >= Self.matchEvery
        let watching = match != nil && t - watchedAt >= Self.watchEvery
        guard capture != nil || matching || watching else { return }
        let small = SmallPicture(frame.picture)
        if let capture { tryPhoto(capture, small, outline, frame) }
        guard matching || watching else { return }
        let outside = outline.outside()
        if matching {
            matchedAt = t
            match!.update(small, outside: outside, at: t)
            let room = match!.room
            lock.withLock { self.room = room }
        }
        if watching {
            watchedAt = t
            let different = watch.update(difference: match!.difference(from: small, outside: outside), at: t)
            lock.withLock { changed = different }
        }
    }

    /// Wait for someone to sit down and for the camera to adjust to them, then lock it.
    private func settle(_ share: Double, at t: Double) {
        guard share >= Self.seatedShare else {
            seatedSince = nil
            return
        }
        guard let since = seatedSince else {
            seatedSince = t
            guide("Sit still for a moment while the camera adjusts.")
            return
        }
        guard t - since >= Self.seatedFor else { return }
        camera.lock()
        locked = true
        lock.withLock {
            capture = RoomCapture()
            hintAt = now() + Self.hintAfter
        }
        guide("Now step out of the picture and put the chair back. Wait for the beep.")
    }

    private func tryPhoto(_ capture: RoomCapture, _ small: SmallPicture, _ outline: Outline, _ frame: Frame) {
        let photo = capture.update(small, outline: outline, at: frame.time) { Photo(copying: frame.picture) }
        guard let photo else {
            let t = now()
            let due = lock.withLock {
                guard self.capture === capture, !capture.blocked.isEmpty, t >= hintAt else { return false }
                hintAt = t + Self.hintEvery
                return true
            }
            if due { tell("No room photo yet. \(capture.blocked)", for: Self.hintEvery) }
            return
        }
        let first: Bool? = lock.withLock {
            guard self.capture === capture else { return nil }  // given up at the last moment
            self.capture = nil
            defer { room = Room(photo: photo) }
            changed = false
            return room == nil
        }
        guard let first else { return }
        match = RoomMatch(photo)
        watch = ChangeWatch()
        matchedAt = -.infinity
        player.play(.ready)
        tell(first ? "Room photo taken. You are INVISIBLE. Hold up an open palm to appear." : "New room photo taken.")
    }
}
