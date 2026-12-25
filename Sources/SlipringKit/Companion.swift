/// A second process that carries the voice into the call, so that it survives a crash of Slipring itself.
import Foundation

/// Slipring's side: starts the companion process and talks to it.
final class Companion: VoiceCarrying {
    /// Without a loopback device it carries no voice, and is only there to say that Slipring has stopped.
    init(mic: AudioDevice?, loopback: AudioDevice?, settings: Settings) throws {}

    func state() -> Voice { .separate }
    func mute(_ muted: Bool) {}
    /// Ends the companion, and with it the voice.
    func close() {}
}

/// The companion's own side.
enum CompanionProcess {
    static let command = "companion"

    /// Runs until told to stop. `arguments` are those after the word "companion".
    static func main(_ arguments: [String]) -> Never { exit(1) }
}
