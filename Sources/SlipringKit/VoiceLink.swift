/// Carries the voice from the microphone into the loopback device, where the call picks it up.
///
/// A private aggregate device joins the two, so that both run in step: the microphone is the clock, and macOS
/// resamples for the loopback device. Only this process sees that device, and it ends with it. Other apps, such as
/// Teams, can use the same microphone at the same time.
import AVFoundation
import CoreAudio
import QuartzCore

protocol VoiceLinking: AnyObject {
    /// Is sound really passing from the one device to the other? Silence counts, if the user is muted.
    var flowing: Bool { get }
    var muted: Bool { get set }
    func close()
}

final class VoiceLink: VoiceLinking {
    private static let patience = 1.0  // seconds without a round after which the link is broken
    private static let slowest = 3.0   // seconds that a wireless microphone may take to start
    private static let settled = 0.3   // seconds without a change after which it has started

    private let devices: [AudioDevice], aggregate: AudioObjectID
    private var shapes: [AudioDevice.Shape] = []  // of the devices, when they were joined
    private let wire: UnsafeMutablePointer<Wire>
    private var round: AudioDeviceIOProcID?, closed = false

    /// Takes the devices' uids. Returns once the voice is flowing. The errors complete "The call cannot hear you: ...".
    init(mic: String, loopback: String, muted: Bool) throws {
        try Self.askForMicrophone()
        guard let mic = AudioDevice.with(uid: mic) else { throw SetupError("your microphone is gone") }
        guard let loopback = AudioDevice.with(uid: loopback) else { throw SetupError("the loopback device is gone") }
        devices = [mic, loopback]
        aggregate = try Self.join(mic, loopback)
        wire = .allocate(capacity: 1)
        wire.initialize(to: Wire(inputs: mic.inputs + loopback.inputs, outputs: mic.outputs + loopback.outputs,
                                 before: mic.outputs, muted: muted))
        AudioDeviceCreateIOProcID(aggregate, Wire.round, wire, &round)
        let started = round == nil ? kAudioHardwareUnspecifiedError : AudioDeviceStart(aggregate, round)
        // Joining and starting may themselves change the devices' rates, which is no reason to begin again
        let begun = CACurrentMediaTime()
        var changed = begun, now = begun
        while started == noErr, now - begun < Self.slowest, now - changed < Self.settled {
            usleep(20_000)
            now = CACurrentMediaTime()
            if !flowing { (shapes, changed) = (devices.map(\.shape), now) }
        }
        guard flowing else {
            close()
            throw SetupError("no sound comes from \(mic.name)" + (started == noErr ? "" : " (error \(started))"))
        }
        logger.notice("The voice goes from \(mic.name, privacy: .public) to \(loopback.name, privacy: .public)")
    }

    deinit {
        close()
        wire.deallocate()
    }

    /// The devices are compared too: without the microphone, macOS may carry on with what is left. And after a change of
    /// sample rate or streams, the link has to be made again.
    var flowing: Bool {
        CACurrentMediaTime() - wire.pointee.carried < Self.patience
            && AudioDevice.parts(of: aggregate) == devices.map(\.id) && devices.map(\.shape) == shapes
    }

    var muted: Bool {
        get { wire.pointee.muted }
        set { wire.pointee.muted = newValue }
    }

    func close() {
        if closed { return }
        closed = true
        if let round {
            AudioDeviceStop(aggregate, round)
            AudioDeviceDestroyIOProcID(aggregate, round)
        }
        AudioHardwareDestroyAggregateDevice(aggregate)
    }

    private static var asked = false

    private static func askForMicrophone() throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            if !asked { AVCaptureDevice.requestAccess(for: .audio) { _ in } }
            asked = true
            throw SetupError("macOS is asking whether Slipring may use the microphone")
        default:  // macOS would hand out silence
            throw SetupError("Slipring may not use the microphone. Allow that in System Settings > Privacy & Security > Microphone")
        }
    }

    /// The microphone's streams come first, then the loopback device's.
    static func join(_ mic: AudioDevice, _ loopback: AudioDevice) throws -> AudioObjectID {
        let parts: [[String: Any]] = [[kAudioSubDeviceUIDKey: mic.uid],
                                      [kAudioSubDeviceUIDKey: loopback.uid, kAudioSubDeviceDriftCompensationKey: 1]]
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Slipring", kAudioAggregateDeviceUIDKey: "slipring-\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1, kAudioAggregateDeviceMainSubDeviceKey: mic.uid,
            kAudioAggregateDeviceSubDeviceListKey: parts,
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr else { throw SetupError("the voice link cannot be made (error \(status))") }
        guard AudioDevice.parts(of: aggregate) == [mic.id, loopback.id] else {  // macOS leaves out what it cannot find
            AudioHardwareDestroyAggregateDevice(aggregate)
            throw SetupError("\(mic.name) and \(loopback.name) cannot be linked")
        }
        return aggregate
    }
}

/// What the sound system's thread works with. That thread must never wait, so there is no lock: each field is written
/// by one side only, whole.
struct Wire {
    let inputs: Int, outputs: Int  // streams in every round
    let before: Int                // the output streams before the loopback device's: a headset's own speakers
    var muted: Bool
    var carried = -Double.infinity  // when the last round was

    static let round: AudioDeviceIOProc = { _, _, input, _, output, _, wire in
        guard let wire = wire?.assumingMemoryBound(to: Wire.self) else { return noErr }
        if carry(wire.pointee, from: input, to: output) { wire.pointee.carried = CACurrentMediaTime() }
        return noErr
    }

    /// Copies the microphone's first channel to all channels of the loopback device. Everything else gets silence.
    ///
    /// False if the streams are not the expected ones. Then a device has gone, and the first input may be what the
    /// call says: that must not go back into the call.
    static func carry(_ wire: Wire, from input: UnsafePointer<AudioBufferList>,
                      to output: UnsafeMutablePointer<AudioBufferList>) -> Bool {
        let heard = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let said = UnsafeMutableAudioBufferListPointer(output)
        for buffer in said {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        guard heard.count == wire.inputs, said.count == wire.outputs, wire.before < said.count,
              let mic = heard.first, let voice = mic.mData?.assumingMemoryBound(to: Float.self), mic.mNumberChannels > 0
        else { return false }
        if wire.muted { return true }
        let step = Int(mic.mNumberChannels), sample = MemoryLayout<Float>.size
        for i in wire.before..<said.count {
            let channels = Int(said[i].mNumberChannels)
            guard let out = said[i].mData?.assumingMemoryBound(to: Float.self), channels > 0 else { return false }
            let frames = min(Int(mic.mDataByteSize) / (sample * step), Int(said[i].mDataByteSize) / (sample * channels))
            for frame in 0..<frames {
                for channel in 0..<channels { out[frame &* channels &+ channel] = voice[frame &* step] }
            }
        }
        return true
    }
}
