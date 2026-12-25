/// A second process that carries the voice into the call, so that it survives a crash of Slipring itself.
///
/// The two talk over a socket. The companion also holds one end of a pipe: when Slipring dies, however that happens,
/// the pipe closes. Then it tells the user, and the voice goes on.
import AppKit

/// Slipring's side: starts the companion process and talks to it.
final class Companion: VoiceCarrying {
    private static let slowest = 5.0  // seconds for a companion to start, or to end

    private let process = Process(), lifeline = Pipe()
    private let loopback: AudioDevice?, socket: String

    /// Without a loopback device it carries no voice, and is only there to say that Slipring has stopped.
    init(mic: AudioDevice?, loopback: AudioDevice?, settings: Settings, socket: String = Control.companion) throws {
        self.loopback = mic == nil ? nil : loopback
        self.socket = socket
        var orders = CompanionProcess.Orders(corner: settings.corner, monitor: settings.monitor, socket: socket)
        if let mic, let loopback { (orders.mic, orders.loopback) = (mic.uid, loopback.uid) }
        orders.muted = Self.replace(at: socket)
        process.executableURL = Bundle.main.executableURL
        process.arguments = [CompanionProcess.command] + orders.arguments
        process.standardInput = lifeline
        do { try process.run() } catch { throw SetupError("The companion process does not start: \(error.localizedDescription)") }
        let started = Self.wait(until: { !self.process.isRunning || Control.send("state", to: socket) != nil })
        guard started, process.isRunning else {
            close()
            throw SetupError("The companion process, which carries your voice, does not start.")
        }
    }

    func state() -> Voice {
        guard let loopback else { return .separate }
        return Self.voice(Control.send("state", to: socket), speakers: AudioDevice.defaultOutput, loopback: loopback)
    }

    func mute(_ muted: Bool) {
        _ = Control.send(muted ? "mute" : "unmute", to: socket)
    }

    /// Ends the companion, and with it the voice.
    func close() {
        guard process.isRunning else { return }
        _ = Control.send("quit", to: socket)
        if !Self.wait(until: { !self.process.isRunning }) { process.terminate() }
    }

    static func voice(_ answer: Answer?, speakers: AudioDevice?, loopback: AudioDevice) -> Voice {
        guard var voice = answer?.status?.voice else { return .lost("the voice link is down") }
        if voice.problem.isEmpty && speakers?.uid == loopback.uid {
            voice.problem = "The call hears itself: this Mac plays its sound into \(loopback.name). Choose your headphones or "
                + "speakers in System Settings > Sound."
        }
        return voice
    }

    /// Ends the companion that a crashed Slipring left behind. Was the user muted?
    private static func replace(at socket: String) -> Bool {
        guard let last = Control.send("state", to: socket) else { return false }
        _ = Control.send("quit", to: socket)
        _ = wait(until: { Control.send("state", to: socket) == nil })
        return last.message == VoiceKeeper.muted
    }

    private static func wait(until done: () -> Bool) -> Bool {
        let end = Date.now + slowest
        while !done() {
            if Date.now > end { return false }
            usleep(20_000)
        }
        return true
    }
}

extension Voice {
    static func lost(_ reason: String) -> Voice {
        Voice(link: .lost, problem: "The call cannot hear you: \(reason). Pick your real mic in the call, or restart Slipring.")
    }
}

/// Keeps the voice going: opens the link, and opens it again when it breaks. Whoever is muted stays muted.
final class VoiceKeeper {
    static let muted = "Your mic is muted."

    private let queue = DispatchQueue(label: "slipring voice")
    private let open: (_ muted: Bool) throws -> VoiceLinking
    private let carries: Bool
    private var link: VoiceLinking?, isMuted: Bool, trouble = "the voice link is down", ended = false

    /// Without `open` the call uses the real mic, and there is no voice to carry.
    init(muted: Bool, open: ((_ muted: Bool) throws -> VoiceLinking)?) {
        isMuted = muted
        carries = open != nil
        self.open = open ?? { _ in throw SetupError("there is no loopback device") }
    }

    var voice: Voice { queue.sync { current } }

    private var current: Voice {
        guard carries else { return .separate }
        guard let link else { return .lost(trouble) }
        return link.flowing ? Voice(link: link.muted ? .muted : .live) : .lost("no sound comes from your microphone")
    }

    /// Mends the link if it is broken. Call this again and again. May take some seconds.
    func check() {
        queue.sync {
            guard carries, !ended, link?.flowing != true else { return }
            link?.close()
            link = nil
            do {
                link = try open(isMuted)
            } catch {
                if trouble != "\(error)" { logger.error("The call cannot hear the user: \(error)") }
                trouble = "\(error)"
            }
        }
    }

    func answer(_ command: String) -> Answer {
        queue.sync {
            switch command {
            case "state": break
            case "mute", "unmute", "toggle-mute":
                guard carries else { return Answer(ok: false, message: "The call uses your real mic: mute it there.") }
                isMuted = command == "toggle-mute" ? !isMuted : command == "mute"
                link?.muted = isMuted
            case "quit":
                ended = true
                link?.close()
                link = nil
            default: return Answer(ok: false, message: "Unknown command: \(command)")
            }
            let voice = current
            return Answer(ok: true, message: isMuted ? Self.muted : voice.link == .live ? "Your mic is live." : voice.problem,
                          status: .stopped(voice))
        }
    }
}

/// The companion's own side.
enum CompanionProcess {
    static let command = "companion"
    private static let checkEvery = 0.5, labelFor = 20.0  // seconds

    /// What Slipring tells its companion on the command line.
    struct Orders: Equatable {
        var mic = "", loopback = ""  // uids; empty if there is no voice to carry
        var muted = false
        var corner = Settings.Corner.topRight, monitor = "all"
        var socket = Control.companion
    }

    /// Runs until told to stop. `arguments` are those after the word "companion".
    static func main(_ arguments: [String]) -> Never {
        guard let orders = Orders(arguments) else {
            fputs("The companion is started by Slipring itself.\n", stderr)
            exit(2)
        }
        // Ctrl-C and a closed terminal are for Slipring. If they end it, the user still needs the voice.
        signal(SIGINT, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Carrying the voice into the call")
        let keeper = VoiceKeeper(muted: orders.muted, open: orders.loopback.isEmpty ? nil : {
            try VoiceLink(mic: orders.mic, loopback: orders.loopback, muted: $0)
        })
        keeper.check()
        var server: ControlServer?
        func end() -> Never {
            server?.stop()
            exit(0)
        }
        server = ControlServer(at: orders.socket) { command in
            defer {
                if command == "quit" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { end() } }  // answer first
            }
            return keeper.answer(command)
        }
        guard server != nil else { exit(1) }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "slipring companion"))
        timer.schedule(deadline: .now() + checkEvery, repeating: checkEvery)
        timer.setEventHandler { keeper.check() }
        timer.resume()
        let app = NSApplication.shared, desk = Desk()
        app.setActivationPolicy(.accessory)
        app.delegate = desk
        Engine.thread("lifeline", .utility) {
            var byte: UInt8 = 0, got = 1
            while got > 0 || (got < 0 && errno == EINTR) { got = read(STDIN_FILENO, &byte, 1) }
            DispatchQueue.main.async {
                desk.alone = true
                tell(orders, keeper) { if orders.loopback.isEmpty { end() } }
            }
        }
        withExtendedLifetime((activity, timer, desk)) { app.run() }
        end()
    }

    /// Slipring has died. Say so for a while, with what the mic is doing.
    private static func tell(_ orders: Orders, _ keeper: VoiceKeeper, then done: @escaping () -> Void) {
        logger.error("Slipring has stopped")
        let label = Label(corner: orders.corner, monitor: orders.monitor), until = Date.now + labelFor
        func show() {
            let voice = keeper.voice
            label.show(Status.stopped(voice).stoppedHeadline,
                       ["Choose your real camera and mic in the call, or start Slipring again."], calm: voice.link == .muted)
        }
        show()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            if Date.now < until { return show() }
            timer.invalidate()
            label.show("", [], calm: true)
            done()
        }
    }

    /// macOS takes the companion for Slipring itself, as both are the same app. Once Slipring has died, opening the app
    /// again would only reach the companion, so it has to start Slipring.
    private final class Desk: NSObject, NSApplicationDelegate {
        var alone = false

        func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
            if alone {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            return false
        }
    }
}

extension CompanionProcess.Orders {
    var arguments: [String] {
        ["--mic", mic, "--loopback", loopback, "--corner", corner.rawValue, "--monitor", monitor, "--socket", socket]
            + (muted ? ["--muted"] : [])
    }

    /// Nil if that is not what `arguments` gives.
    init?(_ arguments: [String]) {
        var rest = arguments[...]
        while let name = rest.popFirst() {
            if name == "--muted" {
                muted = true
                continue
            }
            guard let value = rest.popFirst() else { return nil }
            switch name {
            case "--mic": mic = value
            case "--loopback": loopback = value
            case "--corner":
                guard let corner = Settings.Corner(rawValue: value) else { return nil }
                self.corner = corner
            case "--monitor": monitor = value
            case "--socket": socket = value
            default: return nil
            }
        }
        guard mic.isEmpty == loopback.isEmpty else { return nil }
    }
}
