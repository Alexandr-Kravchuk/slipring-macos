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
