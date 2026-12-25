/// The Mac's microphones, speakers and loopback devices.
import CoreAudio
import Foundation

struct AudioDevice: Equatable {
    let id: AudioObjectID
    let uid: String, name: String
    let inputs: Int, outputs: Int  // streams

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    static var all: [AudioDevice] { numbers(of: system, kAudioHardwarePropertyDevices).compactMap(find) }
    static var defaultInput: AudioDevice? { value(of: system, kAudioHardwarePropertyDefaultInputDevice, or: 0).flatMap(find) }
    static var defaultOutput: AudioDevice? { value(of: system, kAudioHardwarePropertyDefaultOutputDevice, or: 0).flatMap(find) }

    /// The device with this uid, if it is there now. Ids change when a device comes back, uids do not.
    static func with(uid: String) -> AudioDevice? { all.first { $0.uid == uid } }

    /// Samples a second. Zero if the device is gone.
    var rate: Double { Self.value(of: id, kAudioDevicePropertyNominalSampleRate, or: 0.0) ?? 0 }

    /// What another app can change about a device while it is in use, such as Teams with a Bluetooth headset.
    struct Shape: Equatable {
        let rate: Double
        let inputs: [UInt32], outputs: [UInt32]  // channels of each stream
    }

    /// Empty if the device is gone.
    var shape: Shape {
        func channels(_ scope: AudioObjectPropertyScope) -> [UInt32] {
            Self.numbers(of: id, kAudioDevicePropertyStreams, scope).map { stream in
                Self.value(of: stream, kAudioStreamPropertyVirtualFormat, or: AudioStreamBasicDescription())?.mChannelsPerFrame ?? 0
            }
        }
        return Shape(rate: rate, inputs: channels(kAudioObjectPropertyScopeInput),
                     outputs: channels(kAudioObjectPropertyScopeOutput))
    }

    /// The devices that an aggregate device is made of right now, in the order of its streams.
    static func parts(of aggregate: AudioObjectID) -> [AudioObjectID] {
        numbers(of: aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
    }

    // MARK: Choosing

    /// The device that carries sound into the call. An empty name means BlackHole, if it is installed; "none" means
    /// no device. Any other name must exist and have both inputs and outputs.
    ///
    /// Other loopback devices are never chosen unasked: Teams and Zoom bring their own, for sharing the Mac's sound.
    static func loopback(named name: String) throws -> AudioDevice? { try loopback(named: name, among: all) }

    /// An empty name means the default microphone. Never the loopback device: the call would hear itself.
    static func microphone(named name: String, besides loopback: AudioDevice?) throws -> AudioDevice {
        try microphone(named: name, among: all, usual: defaultInput, besides: loopback)
    }

    static func loopback(named name: String, among devices: [AudioDevice]) throws -> AudioDevice? {
        if name == "none" { return nil }
        let able = devices.filter { $0.inputs > 0 && $0.outputs > 0 }
        if name.isEmpty { return able.first { $0.name.hasPrefix("BlackHole") } }  // its name ends in the number of channels
        if let device = able.first(where: { $0.name == name }) { return device }
        throw SetupError("Loopback device not found: \"\(name)\". This Mac has: \(names(able)). Set call_audio to one of "
            + "them, or to \"none\".")
    }

    static func microphone(named name: String, among devices: [AudioDevice], usual: AudioDevice?,
                           besides loopback: AudioDevice?) throws -> AudioDevice {
        let real = devices.filter { $0.inputs > 0 && $0.uid != loopback?.uid }
        if name.isEmpty {
            if let usual, let device = real.first(where: { $0.uid == usual.uid }) { return device }
            if let usual, usual.uid == loopback?.uid {
                throw SetupError("The default microphone is \"\(usual.name)\", which carries your voice into the call. Choose your "
                    + "real one in System Settings > Sound > Input, or set mic in the settings.")
            }
            throw SetupError("No microphone found. Plug one in, or choose one in System Settings > Sound > Input.")
        }
        if let device = real.first(where: { $0.name == name }) { return device }
        throw SetupError("Microphone not found: \"\(name)\". This Mac has: \(names(real)).")
    }

    private static func names(_ devices: [AudioDevice]) -> String {
        devices.isEmpty ? "none" : devices.map { "\"\($0.name)\"" }.joined(separator: ", ")
    }

    // MARK: Asking Core Audio

    private static func find(_ id: AudioObjectID) -> AudioDevice? {
        guard let uid = text(of: id, kAudioDevicePropertyDeviceUID) else { return nil }
        return AudioDevice(id: id, uid: uid, name: text(of: id, kAudioObjectPropertyName) ?? uid,
                           inputs: numbers(of: id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count,
                           outputs: numbers(of: id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).count)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func value<Value: BitwiseCopyable>(of object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                      or start: Value) -> Value? {
        var address = address(selector), value = start, size = UInt32(MemoryLayout<Value>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector), text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    private static func numbers(of object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [UInt32] {
        var address = address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var numbers = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &numbers) == noErr else { return [] }
        return Array(numbers.prefix(Int(size) / MemoryLayout<UInt32>.size))  // fewer, if one has gone in between
    }
}
