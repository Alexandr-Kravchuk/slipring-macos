/// The Mac's microphones, speakers and loopback devices.
import CoreAudio

struct AudioDevice: Equatable {
    let id: AudioObjectID
    let uid: String, name: String
    let inputs: Int, outputs: Int  // streams

    static var all: [AudioDevice] { [] }
    static var defaultInput: AudioDevice? { nil }
    static var defaultOutput: AudioDevice? { nil }

    /// The device that carries sound into the call. An empty name means BlackHole, if it is installed; "none" means
    /// no device. Any other name must exist and have both inputs and outputs.
    static func loopback(named name: String) throws -> AudioDevice? { nil }

    /// An empty name means the default microphone. Never the loopback device: the call would hear itself.
    static func microphone(named name: String, besides loopback: AudioDevice?) throws -> AudioDevice {
        throw SetupError("not written yet")
    }
}
