/// The menu bar app: starts everything, shows what is going on, and ends everything in the right order.
import AVFoundation
import AppKit
import UniformTypeIdentifiers

/// What the hotkeys, the menu and the slipring command can do. Safe from any thread, and before the engine is ready.
final class Controls {
    private let lock = NSLock(), quit: () -> Void
    private var engine: Engine?, stopping = false, nextCamera: String?

    init(quit: @escaping () -> Void) {
        self.quit = quit
    }

    /// False if Slipring was told to stop, or to use another camera, in the meantime.
    func use(_ engine: Engine) -> Bool {
        lock.withLock {
            self.engine = engine
            return !stopping && nextCamera == nil
        }
    }

    /// Start over with another camera: the room photo is of no use for that one. Until it has its own, nobody is seen.
    func change(camera: String) {
        let old: Engine? = lock.withLock {
            nextCamera = camera
            defer { engine = nil }
            return engine
        }
        old?.stop()
    }

    /// The camera to start over with, once the engine has ended. Nil if this is the end.
    func takeNextCamera() -> String? {
        lock.withLock {
            defer { nextCamera = nil }
            return stopping ? nil : nextCamera
        }
    }

    var stopped: Bool { lock.withLock { stopping } }

    func stop() {
        let engine = lock.withLock {
            stopping = true
            return self.engine
        }
        engine?.stop()
    }

    var status: Status {
        lock.withLock { engine }?.status() ?? Status(state: .starting, voice: .separate, warnings: [])
    }

    func answer(_ command: String) -> Answer {
        let engine = lock.withLock { self.engine }
        switch command {
        case "toggle":
            let ok = engine?.toggle() ?? false
            return Answer(ok: ok, message: ok ? "" : "Not now: still starting, mid-blink, or the camera has stopped.")
        case "retake":
            let ok = engine?.retake() ?? false
            let step = "Step out within \(Int(Engine.retakePatience)) seconds."
            return Answer(ok: ok, message: ok ? step : "Not now: still starting.")
        case "mute":
            guard let engine else { return Answer(ok: false, message: "Not now: still starting.") }
            return Self.mute(engine)
        case "status":
            return Answer(ok: true, status: status)
        case "quit":
            quit()
            return Answer(ok: true, message: "Stopping.")
        default:
            return Answer(ok: false, message: "Unknown command. Known: toggle, retake, mute, status, quit")
        }
    }

    /// Says what the mic really does afterwards, not what was asked for: people rely on it.
    private static func mute(_ engine: Engine) -> Answer {
        let before = engine.status().voice.link
        guard before != .separate else {
            return Answer(ok: false, message: "Slipring does not carry your voice. Mute yourself in the call.")
        }
        engine.mute(before != .muted)
        switch engine.status().voice.link {
        case .muted: return Answer(ok: before != .muted, message: "Mic muted.")
        case .live: return Answer(ok: before == .muted, message: "Mic live.")
        case .lost, .separate: return Answer(ok: false, message: "The mic does not answer.")
        }
    }
}

/// macOS does not let Slipring use the camera or the microphone.
private struct Refusal: Error {
    let device: String

    var description: String {
        "Slipring may not use the \(device.lowercased()). Turn it on in System Settings > Privacy & Security > \(device), "
            + "then start Slipring again."
    }
    var page: URL? { URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(device)") }
}

final class App: NSObject, NSApplicationDelegate {
    private let preview = Preview()
    private let actions = DispatchQueue(label: "slipring actions", qos: .userInitiated)  // the sound path may be slow to answer
    private let running = DispatchGroup()  // entered while the camera and the other parts are in use
    private lazy var controls = Controls { [weak self] in
        // a little later, so that the slipring command still gets its answer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.quit() }
    }

    private var server: ControlServer?, label: Label?, activity: NSObjectProtocol?, signals: [DispatchSourceSignal] = []
    private var notice = (lines: [String](), until: Date.distantPast)
    private var shown: Status?

    private var item: NSStatusItem?
    private let state = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Appear", action: #selector(toggle), keyEquivalent: "")
    private let retakeItem = NSMenuItem(title: "New Room Photo", action: #selector(retake), keyEquivalent: "")
    private let muteItem = NSMenuItem(title: "Mute Mic", action: #selector(mute), keyEquivalent: "")
    private let cameraMenu = NSMenu(title: "Camera")
    private var camera = ""  // as in the settings: empty means the default one

    static func main() -> Never {
        let app = App()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.delegate = app
        withExtendedLifetime(app) { NSApplication.shared.run() }
        exit(0)
    }

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        for number in [SIGTERM, SIGINT] {
            signal(number) { _ in }  // not SIG_IGN, which the companion process would inherit
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.quit() }
            source.resume()
            signals.append(source)
        }
        do {
            // first, so that a second start never touches the camera
            server = ControlServer(at: Control.app) { [controls] in controls.answer($0) }
            guard server != nil else {
                let answers = Control.send("status", to: Control.app) != nil
                throw SetupError(answers ? "Slipring is already running." : "Slipring cannot use \(Control.app). "
                                 + "End any Slipring that hangs, and check that you may write to that folder.")
            }
            try Settings.create()
            let settings = try Settings.load()
            label = Label(corner: settings.corner, monitor: settings.monitor)
            addMenu()
            try addHotkeys(settings)
            // or macOS slows down an app that has no window
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "Sending pictures to a video call")
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.refresh() }
            RunLoop.main.add(timer, forMode: .common)  // also while the menu is open
            refresh()
            Engine.thread("output", .userInteractive) { [self] in
                do {
                    try work(settings)
                } catch {
                    RunLoop.main.perform(inModes: [.common]) { self.fail(error) }
                }
            }
        } catch {
            fail(error)
        }
    }

    /// Puts the parts together, sends pictures until told to stop, and takes the parts apart again.
    private func work(_ settings: Settings) throws {
        let loopback = try AudioDevice.loopback(named: settings.callAudio)
        let mic = try loopback.map { try AudioDevice.microphone(named: settings.mic, besides: $0) }
        let effects = try settings.effects()
        try Self.ask(for: .video, "Camera")
        if mic != nil { try Self.ask(for: .audio, "Microphone") }

        running.enter()
        var undo: [() -> Void] = []
        defer {
            undo.forEach { $0() }
            running.leave()
        }
        let call = VirtualCamera()
        undo.append(call.stop)
        let blink = try Blink()
        if controls.stopped { return }  // the companion may take seconds to start and to end again
        let player = Player(effects: effects, call: loopback)
        undo.append(player.close)
        // Last: until here, a problem leaves the voice alone that a crashed Slipring left running
        let companion = try Companion(mic: mic, loopback: loopback, settings: settings)
        undo.append(companion.close)
        var name: String? = settings.camera
        while let wanted = name {
            let camera = try open(wanted)
            defer { camera.stop() }  // before anything else ends: other programs would get it with its settings locked
            let engine = try Engine(camera: camera, outlines: OutlineFinder(), blink: blink, player: player,
                                    sink: Output(camera: call, preview: preview), carrier: companion) {
                HandWatcher(HandTracker(), hold: settings.hold, report: $0)
            }
            if controls.use(engine) { engine.run() }
            name = controls.takeNextCamera()
        }
    }

    /// The default camera if this one is not there, such as that of a screen in the office.
    private func open(_ name: String) throws -> Camera {
        do {
            let camera = try Camera(name)
            DispatchQueue.main.async { self.camera = name }
            return camera
        } catch where !name.isEmpty {
            let camera = try Camera("")
            DispatchQueue.main.async {
                self.camera = ""
                self.say(["\(error)", "Using the default camera instead."], for: 20)
            }
            return camera
        }
    }

    /// Waits for the user's answer if macOS has to ask.
    private static func ask(for media: AVMediaType, _ name: String) throws {
        var allowed = AVCaptureDevice.authorizationStatus(for: media) == .authorized
        if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
            let answered = DispatchSemaphore(value: 0)
            AVCaptureDevice.requestAccess(for: media) {
                allowed = $0
                answered.signal()
            }
            answered.wait()
        }
        guard allowed else { throw Refusal(device: name) }
    }

    private func addHotkeys(_ settings: Settings) throws {
        var taken: [String] = []
        for (name, text, command, item) in [("toggle_key", settings.toggleKey, "toggle", toggleItem),
                                            ("retake_key", settings.retakeKey, "retake", retakeItem),
                                            ("mute_key", settings.muteKey, "mute", muteItem)] where !text.isEmpty {
            if Hotkeys.register(try Hotkey(text), action: { [weak self] in self?.act(command) }) {
                Self.show(text, at: item)
            } else {
                taken.append("\(text) is already in use. Choose a different \(name) in the settings file.")
            }
        }
        if !taken.isEmpty { say(taken, for: 30) }
    }

    // MARK: Menu and label

    private func addMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        state.isEnabled = false
        let cameras = NSMenuItem(title: "Camera", action: nil, keyEquivalent: "")
        cameras.submenu = cameraMenu
        cameraMenu.autoenablesItems = false
        cameraMenu.delegate = self
        for item in [state, .separator(), toggleItem, retakeItem, muteItem, .separator(), cameras,
                     NSMenuItem(title: "Show Preview", action: #selector(showPreview), keyEquivalent: ""),
                     NSMenuItem(title: "Open Settings File", action: #selector(openSettings), keyEquivalent: ""), .separator(),
                     NSMenuItem(title: "Quit Slipring", action: #selector(quit), keyEquivalent: "q")] {
            item.target = self
            menu.addItem(item)
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item?.menu = menu
    }

    /// The cameras of this moment, with a tick at the one in use. An unknown one from the settings is not in the list.
    static func cameraItems(_ names: [String], preferred: String?, chosen: String) -> [NSMenuItem] {
        let title = preferred.map { "Default (\($0))" } ?? "Default"
        let items = [(title, "")] + names.map { ($0, $0) }
        return items.map { title, name in
            let item = NSMenuItem(title: title, action: #selector(chooseCamera), keyEquivalent: "")
            item.representedObject = name
            item.state = name == chosen ? .on : .off
            return item
        }
    }

    /// Writes a hotkey such as "ctrl+opt+x" next to its menu item.
    static func show(_ hotkey: String, at item: NSMenuItem) {
        let parts = hotkey.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let names: [String: NSEvent.ModifierFlags] = ["ctrl": .control, "opt": .option, "shift": .shift, "cmd": .command]
        guard let key = parts.last else { return }
        let number = key.count > 1 ? Int(key.dropFirst()) : nil  // f1 to f12
        item.keyEquivalent = number.flatMap { UnicodeScalar(NSF1FunctionKey + $0 - 1) }.map { String(Character($0)) } ?? key
        item.keyEquivalentModifierMask = NSEvent.ModifierFlags(parts.dropLast().compactMap { names[$0] })
    }

    /// Show what is going on. Called ten times a second.
    private func refresh() {
        let status = controls.status
        label?.show(status.headline, status.lines + (Date() < notice.until ? notice.lines : []), calm: status.voice.link == .muted,
                    hold: status.hold, hint: status.holdHint)
        guard status != shown else { return }
        if status.state != shown?.state {
            let visible = status.state == .present
            item?.button?.image = NSImage(systemSymbolName: visible ? "person.fill" : "person.slash.fill",
                                          accessibilityDescription: visible ? "Slipring, visible" : "Slipring, invisible")
        }
        shown = status
        state.title = status.summary
        let here = status.state == .present || status.state == .arriving, ready = status.state != .starting
        toggleItem.title = here ? "Vanish" : "Appear"
        toggleItem.isEnabled = ready
        retakeItem.isEnabled = ready
        muteItem.title = status.voice.link == .muted ? "Unmute Mic" : "Mute Mic"
        muteItem.isEnabled = status.voice.link != .separate
    }

    /// Say something on the label for a while.
    private func say(_ lines: [String], for seconds: Double) {
        notice = (lines, Date() + seconds)
    }

    private func act(_ command: String) {
        actions.async { [self] in
            let answer = controls.answer(command)
            // Why it cannot vanish or take a photo is on the label already. Nobody may believe that they are muted, though.
            guard command == "mute" && !answer.ok else { return }
            DispatchQueue.main.async { self.say([answer.message], for: 6) }
        }
    }

    @objc private func toggle() { act("toggle") }
    @objc private func retake() { act("retake") }
    @objc private func mute() { act("mute") }
    @objc private func showPreview() { preview.show() }

    @objc private func chooseCamera(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        do {
            try Settings.save(camera: name)
            guard name != camera else { return }
            camera = name
            controls.change(camera: name)
        } catch {
            say(["\(error)"], for: 10)
        }
    }

    @objc private func openSettings() {
        let file = Settings.file(), workspace = NSWorkspace.shared
        guard let editor = workspace.urlForApplication(toOpen: file) ?? workspace.urlForApplication(toOpen: UTType.plainText) else {
            return
        }
        workspace.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: End

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    /// Every way to quit ends here, logging out included.
    func applicationWillTerminate(_ notification: Notification) {
        controls.stop()
        if running.wait(timeout: .now() + 10) == .timedOut { logger.error("Some parts did not stop in time") }
        server?.stop()
    }

    /// Slipring could not start. Say why, and end.
    private func fail(_ error: Error) {
        let text = switch error {
        case let refusal as Refusal: refusal.description
        case is SetupError, is PictureError: "\(error)"
        default: error.localizedDescription
        }
        FileHandle.standardError.write(Data((text + "\n").utf8))
        logger.error("\(text, privacy: .public)")
        label?.show("", [], calm: true)
        label = nil
        server?.stop()
        server = nil
        let alert = NSAlert()
        alert.messageText = "Slipring cannot start"
        alert.informativeText = text
        let page = (error as? Refusal)?.page
        if page != nil { alert.addButton(withTitle: "Open System Settings") }
        alert.addButton(withTitle: "Quit")
        NSApplication.shared.activate()
        let answer = alert.runModal()
        if let page, answer == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
        exit(1)
    }
}

extension App: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = Self.cameraItems(Camera.all.map(\.localizedName), preferred: try? Camera.find("").localizedName, chosen: camera)
        for item in menu.items { item.target = self }
    }
}
