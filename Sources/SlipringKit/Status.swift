/// What is going on, for the label, the menu and the slipring command.

/// How the user's voice reaches the call.
struct Voice: Codable, Equatable {
    enum Link: String, Codable {
        case live, muted
        case lost      // the call cannot hear the user at all
        case separate  // the call uses the real mic, so Slipring neither carries nor mutes it
    }

    var link: Link
    var problem = ""  // for the user; empty when all is well

    static let separate = Voice(link: .separate)
}

struct Status: Codable, Equatable {
    enum State: String, Codable {
        case starting, present, vanishing, gone, arriving
    }

    var state: State
    var voice: Voice
    var warnings: [String]
    var fps = 0.0
    var hold: Hold?

    /// The gesture is being held, and will count. In seconds since the Mac started.
    struct Hold: Codable, Equatable {
        var from, until: Double

        /// How much of it is done, from 0 to 1.
        func share(at t: Double) -> Double {
            until > from ? min(max((t - from) / (until - from), 0), 1) : 1
        }
    }

    private var mic: String? {
        switch voice.link {
        case .live: "MIC LIVE"
        case .muted: "MIC MUTED"
        case .lost: "MIC LOST"
        case .separate: nil
        }
    }

    /// The label's text. Empty when the label can be hidden.
    var headline: String {
        let word = switch state {
        case .present: ""
        case .starting: "STARTING"
        case .vanishing, .gone, .arriving: "INVISIBLE"
        }
        return word.isEmpty ? "" : [word, mic].compactMap { $0 }.joined(separator: ", ")
    }

    /// The smaller lines under it.
    var lines: [String] {
        var lines: [String] = []
        if state == .present && voice.link == .muted { lines.append("Mic muted") }
        if state == .gone && voice.link == .separate { lines.append("The call still hears you, unless you mute there.") }
        return lines + warnings
    }

    /// What to do while the gesture is held.
    var holdHint: String { state == .present ? "Hold still to vanish" : "Hold still to appear" }

    /// One line for the terminal.
    var summary: String {
        [state.rawValue.uppercased(), mic?.lowercased() ?? "mic not handled by Slipring", "\(fps) pictures a second"]
            .joined(separator: ", ")
    }

    /// The label after a crash. The voice, or its mute, carries on without Slipring.
    static func stopped(_ voice: Voice) -> Status {
        Status(state: .gone, voice: voice, warnings: [])
    }

    var stoppedHeadline: String {
        ["SLIPRING STOPPED", mic].compactMap { $0 }.joined(separator: ", ")
    }
}
