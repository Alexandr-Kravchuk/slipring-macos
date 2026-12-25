/// Plays the effects, for the user and into the call.
///
/// Each output runs all the time, silent or not, so that an effect starts with its very next block of sound.
import AudioToolbox
import Foundation
import QuartzCore

final class Player: EffectPlaying {
    private static let checkEvery = 0.5  // seconds until a new default output is noticed

    private let outputs: [SoundOutput]
    private let queue = DispatchQueue(label: "slipring sound")
    private let timer: DispatchSourceTimer

    /// `call` is the loopback device that the call listens to, if there is one.
    convenience init(effects: [Effect: [Float]], call: AudioDevice?) {
        let user = SoundOutput(effects) {  // never the loopback device: the call would hear what is only for the user
            AudioDevice.defaultOutput.flatMap { $0.uid == call?.uid ? nil : $0 }
        }
        let forCall = call.map { call in SoundOutput(effects.filter { $0.key != .ready }) { AudioDevice.with(uid: call.uid) } }
        self.init([user, forCall].compactMap { $0 })
    }

    /// Does not fail without sound: the picture is worth more. `healthy` tells.
    init(_ outputs: [SoundOutput]) {
        self.outputs = outputs
        timer = DispatchSource.makeTimerSource(queue: queue)
        for output in outputs {
            do { try output.follow() } catch { logger.error("\(error)") }
        }
        timer.schedule(deadline: .now() + Self.checkEvery, repeating: Self.checkEvery)
        timer.setEventHandler { [outputs] in
            for output in outputs {
                let news = output.healthy  // it is tried again and again, but said only at first
                do { try output.follow() } catch { if news { logger.error("\(error)") } }
            }
        }
        timer.resume()
    }

    /// Is every output really taking sound?
    var healthy: Bool { outputs.allSatisfy(\.healthy) }

    /// Starts from the beginning, even if it is still playing.
    func play(_ effect: Effect) { outputs.forEach { $0.order(effect, play: true) } }
    func stop(_ effect: Effect) { outputs.forEach { $0.order(effect, play: false) } }

    /// Ends all sound output.
    func close() {
        timer.cancel()
        queue.sync { outputs.forEach { $0.close() } }
    }
}

/// Sound out of one device, whichever that is at the moment.
final class SoundOutput {
    private static let patience = 1.0  // seconds without a new block until the device is opened again
    private static let lost = 2.0      // and until the user should know
    private static let slowest = 3.0   // seconds that a wireless device may take to start
    private static let block: UInt32 = 256  // samples; the usual 512 would double the delay

    private let device: () -> AudioDevice?
    private let effects: [Effect], deck: Deck
    private let lock = NSLock()  // between those who give orders
    private(set) var unit: AudioUnit?
    private var opened: (device: AudioObjectID, rate: Double)?

    /// `device` is asked again and again, as the answer may change.
    init(_ effects: [Effect: [Float]], device: @escaping () -> AudioDevice?) {
        self.device = device
        self.effects = Array(effects.keys)
        deck = Deck(self.effects.map { effects[$0] ?? [] })
    }

    deinit {
        close()
        deck.free()
    }

    var healthy: Bool { deck.age < Self.lost }

    func order(_ effect: Effect, play: Bool) {
        guard let track = effects.firstIndex(of: effect) else { return }
        lock.withLock { deck.order(track, play: play) }
    }

    /// Opens the device, or opens it again if it has changed or stopped. Always from the same thread.
    func follow() throws {
        let wanted = device(), rate = wanted?.rate ?? 0
        if let opened, let wanted, opened == (wanted.id, rate), deck.age < Self.patience { return }
        close()
        guard let wanted else { return }
        deck.forget()
        unit = try Self.start(wanted, deck)
        opened = (wanted.id, rate)
        logger.notice("Playing the effects on \(wanted.name, privacy: .public)")
    }

    func close() {
        if let unit { Self.end(unit) }
        (unit, opened) = (nil, nil)
    }

    private static func end(_ unit: AudioUnit) {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    /// The system converts to the device's own sample rate.
    ///
    /// If the device has inputs too, as loopback devices do, macOS asks whether Slipring may use the microphone, even
    /// though only the output is used. This then waits for the user's answer.
    private static func start(_ device: AudioDevice, _ deck: Deck) throws -> AudioUnit {
        var kind = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &kind), AudioComponentInstanceNew(component, &made) == noErr,
              let unit = made else { throw SetupError("macOS gave Slipring no sound output.") }
        func set<Value: BitwiseCopyable>(_ property: AudioUnitPropertyID, _ value: Value,
                                         _ scope: AudioUnitScope = kAudioUnitScope_Global) -> OSStatus {
            var value = value
            return AudioUnitSetProperty(unit, property, scope, 0, &value, UInt32(MemoryLayout<Value>.size))
        }
        let sample = UInt32(MemoryLayout<Float>.size)
        let stereo = AudioStreamBasicDescription(
            mSampleRate: Sounds.rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: sample, mFramesPerPacket: 1, mBytesPerFrame: sample, mChannelsPerFrame: 2, mBitsPerChannel: 32,
            mReserved: 0)
        let callback = AURenderCallbackStruct(inputProc: Deck.render, inputProcRefCon: deck.memory)
        let before = deck.filled
        let steps = [
            { set(kAudioOutputUnitProperty_CurrentDevice, device.id) },
            { set(kAudioUnitProperty_StreamFormat, stereo, kAudioUnitScope_Input) },
            { set(kAudioUnitProperty_SetRenderCallback, callback, kAudioUnitScope_Input) },
            { _ = set(kAudioDevicePropertyBufferFrameSize, block); return noErr },  // if refused, effects start a little later
            { AudioUnitInitialize(unit) },
            { AudioOutputUnitStart(unit) },
        ]
        for step in steps {
            let status = step()
            guard status == noErr else {
                end(unit)
                throw SetupError("Sound cannot be played on \(device.name) (error \(status)).")
            }
        }
        let started = CACurrentMediaTime()
        while deck.filled == before {
            guard CACurrentMediaTime() - started < slowest else {
                end(unit)
                throw SetupError("\(device.name) does not take any sound.")
            }
            usleep(2000)
        }
        return unit
    }
}

/// What one output is playing.
///
/// The sound system's thread reads it and must never wait, so there is no lock: an order is one aligned word, which
/// is always written and read whole, and everything else belongs to one side only.
struct Deck {
    private struct Track {
        let samples: UnsafeMutableBufferPointer<Float>
        var order: UInt32 = 0  // odd: play from the start, even: be silent; a new number is a new order
        // The sound thread's own
        var seen: UInt32 = 0, position: Int
    }
    private struct State {
        let tracks: UnsafeMutableBufferPointer<Track>
        var filled = -Double.infinity  // when the last block was made
    }

    private let state: UnsafeMutablePointer<State>
    var memory: UnsafeMutableRawPointer { UnsafeMutableRawPointer(state) }

    init(_ sounds: [[Float]]) {
        let tracks = UnsafeMutableBufferPointer<Track>.allocate(capacity: sounds.count)
        _ = tracks.initialize(from: sounds.map { sound in
            let samples = UnsafeMutableBufferPointer<Float>.allocate(capacity: sound.count)
            _ = samples.initialize(from: sound)
            return Track(samples: samples, position: sound.count)
        })
        state = .allocate(capacity: 1)
        state.initialize(to: State(tracks: tracks))
    }

    /// Only once no output uses it any more.
    func free() {
        state.pointee.tracks.forEach { $0.samples.deallocate() }
        state.pointee.tracks.deallocate()
        state.deallocate()
    }

    var filled: Double { state.pointee.filled }
    /// Seconds since the last block.
    var age: Double { CACurrentMediaTime() - filled }

    /// From one thread at a time.
    func order(_ track: Int, play: Bool) {
        let last = state.pointee.tracks[track].order
        state.pointee.tracks[track].order = play ? (last | 1) &+ 2 : (last &+ 1) & ~1
    }

    /// Be silent until the next order. Only while no output is running: nothing old should burst out when one starts.
    func forget() {
        for i in state.pointee.tracks.indices {
            state.pointee.tracks[i].seen = state.pointee.tracks[i].order
            state.pointee.tracks[i].position = state.pointee.tracks[i].samples.count
        }
    }

    /// Fills one block: everything that is playing, added up, the same in every channel.
    static let render: AURenderCallback = { memory, _, _, _, frames, buffers in
        guard let buffers else { return noErr }
        let state = memory.assumingMemoryBound(to: State.self), tracks = state.pointee.tracks
        for i in tracks.indices where tracks[i].seen != tracks[i].order {
            tracks[i].seen = tracks[i].order
            tracks[i].position = tracks[i].seen % 2 == 1 ? 0 : tracks[i].samples.count
        }
        for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
            guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            out.update(repeating: 0, count: Int(frames))
            for track in tracks {
                let count = min(Int(frames), track.samples.count - track.position)
                for i in 0..<count { out[i] += track.samples[track.position + i] }
            }
            for i in 0..<Int(frames) { out[i] = min(max(out[i], -1), 1) }
        }
        for i in tracks.indices { tracks[i].position = min(tracks[i].position + Int(frames), tracks[i].samples.count) }
        state.pointee.filled = CACurrentMediaTime()
        return noErr
    }
}
