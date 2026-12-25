/// The slipring command: run | toggle | retake | mute | status | quit
import AppKit

public enum SlipringCommand {
    /// What to print, and the exit code: 0 for done, 1 for refused or not running, 2 for a mistake in the command.
    struct Reply: Equatable {
        var code: Int32
        var text = ""
    }

    private static let commands = ["toggle", "retake", "mute", "status", "quit"]
    private static let reminder = """
    Slipring is starting. Look for it in the menu bar. Before the call:
      - Wear headphones, or the call will hear the sounds twice.
      - In the call, choose the camera "\(VirtualCamera.name)", and your headphones as the speaker.
      - If you use a loopback device such as BlackHole, choose it as the mic.
    """

    public static func main() -> Never {
        leaveLink()
        let arguments = Array(CommandLine.arguments.dropFirst()), others = Array(arguments.dropFirst())
        if arguments.isEmpty && getppid() == 1 { App.main() }  // opened as an app
        if arguments.first == CompanionProcess.command { CompanionProcess.main(others) }
        // REHEARSAL: enable together with Rehearsal.swift
        // if arguments.first == "rehearse" { Rehearsal.main(others) }

        let reply = arguments == ["run"] ? run() : ask(arguments)
        if !reply.text.isEmpty {
            (reply.code == 0 ? FileHandle.standardOutput : .standardError).write(Data((reply.text + "\n").utf8))
        }
        exit(reply.code)
    }

    /// Passes a command on to the running Slipring. `send` takes the command and the socket's path.
    static func ask(_ arguments: [String], send: (String, String) -> Answer? = { Control.send($0, to: $1) }) -> Reply {
        guard arguments.count == 1, let command = arguments.first, commands.contains(command) else {
            return Reply(code: 2, text: "Usage: slipring run | \(commands.joined(separator: " | "))")
        }
        var answer = send(command, Control.app)
        if answer == nil {  // the voice outlives a crash, so its mute must too
            let left = ["mute": "toggle-mute", "quit": "quit"]
            answer = left[command].flatMap { send($0, Control.companion) }
        }
        guard let answer else { return Reply(code: 1, text: "Slipring is not running. Start it with: slipring run") }
        var lines = [answer.message]
        if command == "status", let status = answer.status { lines += [status.summary] + status.warnings }
        return Reply(code: answer.ok ? 0 : 1, text: lines.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Lets macOS open the app, so that it asks for the camera in Slipring's name and not in the terminal's.
    private static func run() -> Reply {
        if Control.send("status", to: Control.app) != nil {
            return Reply(code: 1, text: "Slipring is already running. Stop it with: slipring quit")
        }
        guard let bundle = bundle(of: URL(filePath: executable.real)) else {
            return Reply(code: 1, text: "This slipring is not inside Slipring.app. Build the app with: scripts/build-app.sh")
        }
        let how = NSWorkspace.OpenConfiguration(), opened = DispatchSemaphore(value: 0)
        how.activates = false
        how.createsNewApplicationInstance = true  // or macOS is content with the companion that a crashed Slipring left behind
        var problem: Error?
        NSWorkspace.shared.openApplication(at: bundle, configuration: how) { _, error in
            problem = error
            opened.signal()
        }
        opened.wait()
        if let problem { return Reply(code: 1, text: "macOS cannot open \(bundle.path): \(problem.localizedDescription)") }
        return Reply(code: 0, text: reminder)
    }

    /// Through a link, such as ~/.local/bin/slipring, macOS does not find the app around the program. Start again without it.
    private static func leaveLink() {
        // Never in a loop: started from its real path, a program is told exactly that path
        guard Bundle.main.bundleIdentifier == nil, executable.real != executable.started,
              bundle(of: URL(filePath: executable.real)) != nil else { return }
        execv(executable.real, CommandLine.unsafeArgv)
    }

    /// This program's path as it was started, and without links.
    private static let executable: (started: String, real: String) = {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        _NSGetExecutablePath(&path, &size)
        let started = String(cString: path)
        guard let real = realpath(started, nil) else { return (started, started) }
        defer { free(real) }
        return (started, String(cString: real))
    }()

    /// The app that this program is part of: Slipring.app for Slipring.app/Contents/MacOS/slipring.
    static func bundle(of executable: URL) -> URL? {
        let folder = executable.deletingLastPathComponent(), contents = folder.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard folder.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension == "app" else {
            return nil
        }
        return bundle
    }
}
