/// Which picture to show, as pure logic. No clocks, no pixels: one tick is one output picture.

enum Presence: String {
    case present, vanishing, gone, arriving
}

struct Shot: Equatable {
    enum Kind: CaseIterable {
        case live     // the camera, untouched
        case room     // the stored photo
        case blink    // steps 0...3: body, silhouette, pinch, glint
        case fade     // steps 0...4: mostly live to mostly room
        case shudder  // steps 0...9: the room shaking less and less
    }

    static let blinkSteps = 4, fadeSteps = 5, shudderSteps = 10

    let kind: Kind
    var step = 0

    /// May live camera pixels appear in this picture? Everything else must be built without them.
    var needsLive: Bool {
        switch kind {
        case .live, .fade: true
        case .blink: step == 0
        case .room, .shudder: false
        }
    }
}

struct Machine {
    private(set) var state: Presence
    private var queue: [Shot] = []

    init(_ start: Presence = .gone) {
        state = start
    }

    /// Start vanishing or arriving. Returns false, changing nothing, if that is not possible now.
    mutating func toggle(outlineOK: Bool, cameraOK: Bool) -> Bool {
        guard state == .present || state == .gone else { return false }
        let arriving = state == .gone
        if arriving && !cameraOK { return false }
        queue = outlineOK
            ? (0..<Shot.blinkSteps).map { Shot(kind: .blink, step: $0) }
            : (0..<Shot.fadeSteps).map { Shot(kind: .fade, step: $0) }
        if arriving {
            queue.reverse()
        } else if outlineOK {
            queue += (0..<Shot.shudderSteps).map { Shot(kind: .shudder, step: $0) }
        }
        state = arriving ? .arriving : .vanishing
        return true
    }

    mutating func tick() -> Shot {
        if queue.isEmpty || queue[0].kind == .shudder {
            if state == .vanishing {
                state = .gone
            } else if state == .arriving {
                state = .present
            }
        }
        return queue.isEmpty ? Shot(kind: state == .present ? .live : .room) : queue.removeFirst()
    }
}
