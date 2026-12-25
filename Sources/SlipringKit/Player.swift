/// Plays the effects, for the user and into the call.
final class Player: EffectPlaying {
    var healthy: Bool { false }

    /// `call` is the loopback device that the call listens to, if there is one.
    init(effects: [Effect: [Float]], call: AudioDevice?) throws {}

    func play(_ effect: Effect) {}
    func stop(_ effect: Effect) {}
    /// Ends all sound output.
    func close() {}
}
