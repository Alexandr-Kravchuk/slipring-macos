import AppKit
import Testing
@testable import SlipringKit

/// Answers like a running program, and keeps what it was asked.
private final class Line {
    var asked: [String] = []
    let app: Answer?, companion: Answer?

    init(app: Answer? = nil, companion: Answer? = nil) {
        (self.app, self.companion) = (app, companion)
    }

    func ask(_ arguments: String...) -> SlipringCommand.Reply {
        SlipringCommand.ask(arguments) { command, path in
            self.asked.append("\(command) to \(path == Control.app ? "app" : "companion")")
            return path == Control.app ? self.app : self.companion
        }
    }
}

@Suite struct CommandTests {
    @Test(arguments: ["toggle", "retake", "mute", "status", "quit"])
    func goesToSlipring(command: String) {
        let line = Line(app: Answer(ok: true, message: "Done."))
        #expect(line.ask(command) == .init(code: 0, text: "Done."))
        #expect(line.asked == ["\(command) to app"])
    }

    @Test func aRefusalIsAnError() {
        #expect(Line(app: Answer(ok: false, message: "Not now.")).ask("toggle") == .init(code: 1, text: "Not now."))
    }

    @Test func nothingToSay() {
        #expect(Line(app: Answer(ok: true)).ask("toggle") == .init(code: 0, text: ""))
    }

    @Test func statusWithWarnings() {
        let status = Status(state: .gone, voice: Voice(link: .live), warnings: ["One.", "Two."], fps: 29.9)
        #expect(Line(app: Answer(ok: true, status: status)).ask("status")
                == .init(code: 0, text: "GONE, mic live, 29.9 pictures a second\nOne.\nTwo."))
    }

    @Test(arguments: ["toggle", "retake", "status"])
    func notRunning(command: String) {
        let line = Line(companion: Answer(ok: true, message: "Never asked."))
        #expect(line.ask(command) == .init(code: 1, text: "Slipring is not running. Start it with: slipring run"))
        #expect(line.asked == ["\(command) to app"])
    }

    @Test func theCompanionOfACrashedSlipring() {
        let line = Line(companion: Answer(ok: true, message: "Mic muted."))
        #expect(line.ask("mute") == .init(code: 0, text: "Mic muted."))
        #expect(line.ask("quit").code == 0)
        #expect(line.asked == ["mute to app", "toggle-mute to companion", "quit to app", "quit to companion"])
        #expect(Line().ask("mute") == .init(code: 1, text: "Slipring is not running. Start it with: slipring run"))
    }

    @Test(arguments: [[], ["dance"], ["toggle", "twice"], ["run", "now"], ["toggle-mute"]])
    func usage(arguments: [String]) {
        let reply = SlipringCommand.ask(arguments) { _, _ in
            Issue.record("nothing should be sent")
            return nil
        }
        #expect(reply == .init(code: 2, text: "Usage: slipring run | toggle | retake | mute | status | quit"))
    }

    @Test func theAppAroundTheProgram() {
        func bundle(_ path: String) -> String? { SlipringCommand.bundle(of: URL(filePath: path))?.path }
        #expect(bundle("/Applications/My Apps/Slipring.app/Contents/MacOS/slipring") == "/Applications/My Apps/Slipring.app")
        #expect(bundle("/Users/me/slipring/.build/release/slipring") == nil)
        #expect(bundle("/Users/me/Slipring.app/Contents/Resources/slipring") == nil)
        #expect(bundle("/slipring") == nil)
    }
}

/// Stands in for every part of the engine.
private final class Part: FrameSource, OutlineFinding, GestureWatching, EffectPlaying, EffectDrawing, VoiceCarrying {
    var voice = Voice(link: .live), stuck = false
    var latest: Frame?, ok = true, problem = "", healthy = true

    func lock() {}
    func find(in picture: Picture) -> Outline { .nobody }
    func submit(_ frame: Frame) {}
    func stop() {}
    func play(_ effect: Effect) {}
    func stop(_ effect: Effect) {}
    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture { throw SetupError("not here") }
    func state() -> Voice { voice }
    func mute(_ muted: Bool) { if !stuck { voice.link = muted ? .muted : .live } }

    func engine(voice: Voice.Link) throws -> Engine {
        self.voice.link = voice
        return try Engine(camera: self, outlines: self, blink: self, player: self, carrier: self) { _ in self }
    }
}

@Suite struct ControlsTests {
    @Test func beforeTheEngine() {
        var quits = 0
        let controls = Controls { quits += 1 }
        for command in ["toggle", "retake", "mute"] {
            let answer = controls.answer(command)
            #expect(!answer.ok)
            #expect(answer.message.hasPrefix("Not now: still starting"))
        }
        #expect(controls.answer("status") == Answer(ok: true, status: Status(state: .starting, voice: .separate, warnings: [])))
        #expect(quits == 0)
        #expect(controls.answer("quit") == Answer(ok: true, message: "Stopping."))
        #expect(quits == 1)
    }

    @Test func unknownCommand() {
        let answer = Controls {}.answer("dance")
        #expect(!answer.ok)
        #expect(answer.message == "Unknown command. Known: toggle, retake, mute, status, quit")
    }

    @Test func toldToStopBeforeTheEngineIsReady() throws {
        let controls = Controls {}
        controls.stop()
        #expect(try !controls.use(Part().engine(voice: .live)))
    }

    @Test func anotherCameraMeansStartingOver() throws {
        let controls = Controls {}, first = try Part().engine(voice: .live)
        #expect(controls.use(first) && controls.takeNextCamera() == nil)
        controls.change(camera: "Desk")
        first.run()  // ends at once
        #expect(controls.status.state == .starting && !controls.answer("toggle").ok)
        #expect(!controls.use(try Part().engine(voice: .live)))  // it still has the old camera
        #expect(controls.takeNextCamera() == "Desk" && controls.takeNextCamera() == nil)
        #expect(controls.use(try Part().engine(voice: .live)))
        controls.change(camera: "")
        controls.stop()
        #expect(controls.takeNextCamera() == nil)  // quitting wins
    }

    @Test func theCameraMenuTicksTheOneInUse() {
        func ticked(_ chosen: String) -> [String] {
            App.cameraItems(["Built-in", "Desk"], preferred: "Desk", chosen: chosen).filter { $0.state == .on }.map(\.title)
        }
        #expect(App.cameraItems(["Built-in", "Desk"], preferred: "Desk", chosen: "").map(\.title) == ["Default (Desk)", "Built-in", "Desk"])
        #expect(ticked("") == ["Default (Desk)"] && ticked("Desk") == ["Desk"] && ticked("Gone").isEmpty)
        #expect(App.cameraItems([], preferred: nil, chosen: "").map(\.title) == ["Default"])
    }

    @Test func muteAndUnmute() throws {
        let controls = Controls {}
        #expect(try controls.use(Part().engine(voice: .live)))
        #expect(controls.answer("mute") == Answer(ok: true, message: "Mic muted."))
        #expect(controls.status.voice.link == .muted)
        #expect(controls.answer("mute") == Answer(ok: true, message: "Mic live."))
    }

    @Test func neverClaimsAMuteThatFailed() throws {
        let part = Part(), controls = Controls {}
        part.stuck = true
        _ = try controls.use(part.engine(voice: .live))
        #expect(controls.answer("mute") == Answer(ok: false, message: "Mic live."))
        part.voice.link = .lost
        #expect(controls.answer("mute") == Answer(ok: false, message: "The mic does not answer."))
    }

    @Test func theCallUsesTheRealMic() throws {
        let part = Part(), controls = Controls {}
        _ = try controls.use(part.engine(voice: .separate))
        #expect(controls.answer("mute").message == "Slipring does not carry your voice. Mute yourself in the call.")
        #expect(!controls.answer("mute").ok)
        #expect(part.voice.link == .separate)
    }
}

@Suite struct StatusTests {
    private func status(_ state: Status.State, _ link: Voice.Link, _ warnings: [String] = []) -> Status {
        Status(state: state, voice: Voice(link: link), warnings: warnings)
    }

    @Test func headlines() {
        #expect(status(.present, .live).headline == "")
        #expect(status(.starting, .live).headline == "STARTING, MIC LIVE")
        #expect(status(.vanishing, .live).headline == "INVISIBLE, MIC LIVE")
        #expect(status(.gone, .muted).headline == "INVISIBLE, MIC MUTED")
        #expect(status(.arriving, .lost).headline == "INVISIBLE, MIC LOST")
        #expect(status(.gone, .separate).headline == "INVISIBLE")
        #expect(Status.stopped(Voice(link: .live)).stoppedHeadline == "SLIPRING STOPPED, MIC LIVE")
    }

    @Test func lines() {
        #expect(status(.present, .live).lines == [])
        #expect(status(.present, .muted, ["Careful."]).lines == ["Mic muted", "Careful."])
        #expect(status(.gone, .muted).lines == [])
        #expect(status(.gone, .separate).lines == ["The call still hears you, unless you mute there."])
    }

    @Test func summary() {
        #expect(status(.present, .separate).summary == "PRESENT, mic not handled by Slipring, 0.0 pictures a second")
        #expect(status(.gone, .muted).summary == "GONE, mic muted, 0.0 pictures a second")
    }
}

@Suite struct LabelTests {
    @Test func placement() {
        // the second screen, to the left of the main one and a little lower, with a Dock at the bottom
        let area = CGRect(x: -1920, y: -200, width: 1920, height: 1000), size = CGSize(width: 300, height: 60)
        #expect(Label.origin(of: size, in: area, .topLeft) == CGPoint(x: -1904, y: 724))
        #expect(Label.origin(of: size, in: area, .topRight) == CGPoint(x: -316, y: 724))
        #expect(Label.origin(of: size, in: area, .bottomLeft) == CGPoint(x: -1904, y: -184))
        #expect(Label.origin(of: size, in: area, .bottomRight) == CGPoint(x: -316, y: -184))
    }

    @MainActor @Test func theBarNeedsRoomOnlyDuringAHold() {
        let box = LabelBox()
        box.set("INVISIBLE", [], calm: false)
        let usual = box.fittingSize
        box.set("INVISIBLE", [], calm: false, hint: "Hold still to appear")
        #expect(box.fittingSize.height > usual.height + 25 && box.fittingSize.width >= 276)
        box.set("INVISIBLE", [], calm: false)
        #expect(box.fittingSize == usual)
    }
}

@Suite struct HotkeyTests {
    @Test func reads() throws {
        #expect(try Hotkey("ctrl+opt+x") == Hotkey(" Opt + CTRL + X "))
        #expect(try Hotkey("ctrl+opt+x") != Hotkey("ctrl+opt+shift+x"))
        #expect(try Hotkey("f12").modifiers == 0)
    }

    @Test(arguments: ["", "x", "ctrl", "ctrl+", "ctrl+opt", "alt+x", "ctrl+f13", "ctrl+x+y"])
    func refuses(text: String) {
        #expect(throws: SetupError.self) { try Hotkey(text) }
    }

    @Test func nextToAMenuItem() {
        let item = NSMenuItem()
        App.show("ctrl+opt+shift+x", at: item)
        #expect(item.keyEquivalent == "x")
        #expect(item.keyEquivalentModifierMask == [.control, .option, .shift])
        App.show("cmd+f5", at: item)
        #expect(item.keyEquivalent.unicodeScalars.map(\.value) == [UInt32(NSF5FunctionKey)])
        #expect(item.keyEquivalentModifierMask == .command)
    }
}

@Suite struct ControlTests {
    /// Short, because the path of a socket may have 103 characters at most.
    private let path = FileManager.default.temporaryDirectory.appending(path: "slp-\(UUID().uuidString.prefix(8)).sock").path

    @Test func roundTrips() throws {
        let server = try #require(ControlServer(at: path, answer: Controls {}.answer))
        defer { server.stop() }
        #expect(Control.send("status", to: path)?.status?.state == .starting)
        #expect(Control.send("quit", to: path) == Answer(ok: true, message: "Stopping."))
        #expect(Control.send("dance", to: path)?.ok == false)
    }

    @Test func aSecondServerIsRefused() throws {
        let server = try #require(ControlServer(at: path) { Answer(ok: true, message: "first, \($0)") })
        defer { server.stop() }
        #expect(ControlServer(at: path) { _ in Answer(ok: true, message: "second") } == nil)
        #expect(Control.send("hello", to: path)?.message == "first, hello")
    }

    @Test func aStaleSocketIsReplaced() throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let killed = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(killed, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        close(killed)
        try #require(bound == 0 && FileManager.default.fileExists(atPath: path))
        #expect(Control.send("status", to: path) == nil)

        let server = try #require(ControlServer(at: path) { _ in Answer(ok: true) })
        #expect(Control.send("status", to: path) == Answer(ok: true))
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(Control.send("status", to: path) == nil)
    }
}
