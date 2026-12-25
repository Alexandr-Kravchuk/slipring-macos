/// Settings and sound files in ~/.config/slipring, in the original's format.
import AVFoundation

/// Something the user can put right. The message says how.
struct SetupError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

struct Settings {
    enum Corner: String, CaseIterable {
        case topLeft = "top-left", topRight = "top-right", bottomLeft = "bottom-left", bottomRight = "bottom-right"
    }

    var sounds = true, vanishSound = "", arriveSound = ""
    var hold = 1.0
    var corner = Corner.topRight
    var monitor = "all"
    var camera = "", mic = "", callAudio = ""
    var toggleKey = "ctrl+opt+x", retakeKey = "ctrl+opt+shift+x", muteKey = "ctrl+opt+m"

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/slipring")
    static let longest = 5.0  // seconds of a sound file that are used

    static func file(in folder: URL = folder) -> URL { folder.appending(path: "config.toml") }

    static let template = """
    # Slipring settings. Restart Slipring after a change.

    # false: no sound effects, only the beep that tells you that the room photo is taken
    sounds = true
    # Sounds: wav, mp3, m4a, aiff or flac. Replace the files, or point to others here.
    # Use sounds you have the rights to: your audience hears them.
    vanish_sound = "sounds/vanish.wav"
    arrive_sound = "sounds/arrive.wav"

    # Seconds to hold up an open palm, 0.4 to 2. Raise it if it ever fires by accident.
    hold = 1.0

    # Where the INVISIBLE label sits: \(Corner.allCases.map(\.rawValue).joined(separator: ", "))
    indicator_corner = "top-right"
    # Which screen shows it: "all", or a name from System Settings > Displays, such as the one you never share
    indicator_monitor = "all"

    # Names as macOS shows them. Empty means the default camera and microphone. The camera is also in Slipring's menu.
    camera = ""
    mic = ""
    # The loopback device that carries your voice and the sounds into the call. Empty means BlackHole, if it is
    # installed. "none" means the call uses your real mic, and only you hear the sounds.
    call_audio = ""

    # Hotkeys: ctrl, opt, shift and cmd, then a letter, a digit or f1 to f12. Empty means no hotkey.
    toggle_key = "ctrl+opt+x"
    retake_key = "ctrl+opt+shift+x"
    mute_key = "ctrl+opt+m"

    """

    /// Write the default settings and sound files. Existing files are left alone.
    static func create(in folder: URL = folder) throws {
        let sounds = folder.appending(path: "sounds"), files = FileManager.default
        try files.createDirectory(at: sounds, withIntermediateDirectories: true)
        if !files.fileExists(atPath: file(in: folder).path) {
            try template.write(to: file(in: folder), atomically: true, encoding: .utf8)
        }
        for (name, make) in [("vanish", Sounds.vanish), ("arrive", Sounds.arrive)] {
            let path = sounds.appending(path: "\(name).wav")
            if !files.fileExists(atPath: path.path) {
                try SoundFile.write(make(), to: path)
            }
        }
    }

    static func load(from folder: URL = folder) throws -> Settings {
        let path = file(in: folder)
        guard FileManager.default.fileExists(atPath: path.path) else { return Settings() }
        guard let text = try? String(contentsOf: path, encoding: .utf8) else {
            throw SetupError("\(path.path) cannot be read as text.")
        }
        return try parse(text)
    }

    /// Writes another camera into the file. Everything else in it stays as it is.
    static func save(camera: String, in folder: URL = folder) throws {
        guard !camera.contains(where: { $0 == "\"" || $0.isNewline }) else {
            throw SetupError("The settings file cannot hold the camera name \(camera)")
        }
        let path = file(in: folder).resolvingSymlinksInPath()  // or a link to a file elsewhere would be replaced
        guard let old = try? String(contentsOf: path, encoding: .utf8) else { throw SetupError("\(path.path) cannot be read as text.") }
        let line = #/^([ \t]*camera[ \t]*=[ \t]*)"[^"\n]*"/#.anchorsMatchLineEndings()
        var new = old.replacing(line) { "\($0.1)\"\(camera)\"" }
        if old.firstMatch(of: line) == nil { new += "\ncamera = \"\(camera)\"\n" }
        _ = try parse(new)
        do { try new.write(to: path, atomically: true, encoding: .utf8) } catch {
            throw SetupError("\(path.path) cannot be written: \(error.localizedDescription)")
        }
    }

    /// Reads the part of TOML that the settings use: `key = "text"`, `key = number` and `key = true`, with comments.
    static func parse(_ text: String) throws -> Settings {
        var settings = Settings()
        for (number, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let match = line.wholeMatch(of: #/([A-Za-z_]+)\s*=\s*(?:"([^"]*)"|([^"#\s]+))\s*(?:#.*)?/#) else {
                throw SetupError("Settings, line \(number + 1): expected something like  name = \"text\"  but found: \(line)")
            }
            try settings.set(String(match.1), text: match.2.map(String.init), number: match.3.map(String.init))
        }
        return settings
    }

    private mutating func set(_ key: String, text: String?, number: String?) throws {
        let texts: [String: WritableKeyPath<Settings, String>] = [
            "vanish_sound": \.vanishSound, "arrive_sound": \.arriveSound, "indicator_monitor": \.monitor,
            "camera": \.camera, "mic": \.mic, "call_audio": \.callAudio,
            "toggle_key": \.toggleKey, "retake_key": \.retakeKey, "mute_key": \.muteKey,
        ]
        if key == "hold" {
            guard let value = number.flatMap(Double.init), (0.4...2).contains(value) else {
                throw SetupError("hold: must be a number from 0.4 to 2, not \(number ?? "text")")
            }
            hold = value
            return
        }
        if key == "sounds" {
            guard let value = number.flatMap(Bool.init) else { throw SetupError("sounds: must be true or false, without quotes") }
            sounds = value
            return
        }
        guard key == "indicator_corner" || texts[key] != nil else {
            throw SetupError("\(key): unknown setting. Known: \((texts.keys + ["hold", "indicator_corner", "sounds"]).sorted().joined(separator: ", "))")
        }
        guard let text else { throw SetupError("\(key): must be text in quotes, not \(number ?? "")") }
        if let path = texts[key] {
            self[keyPath: path] = text
            guard key.hasSuffix("_key") && !text.isEmpty else { return }
            do { _ = try Hotkey(text) } catch { throw SetupError("\(key): \(error)") }
        } else if let corner = Corner(rawValue: text) {
            self.corner = corner
        } else {
            throw SetupError("indicator_corner: must be one of \(Corner.allCases.map(\.rawValue).joined(separator: ", "))")
        }
    }

    /// The effects that shall be heard, ready to play.
    func effects(in folder: URL = folder) throws -> [Effect: [Float]] {
        if !sounds { return [.ready: Sounds.ready()] }  // else nobody knows when to come back into the picture
        func sound(_ key: String, _ path: String, _ make: () -> [Float]) throws -> [Float] {
            if path.isEmpty { return make() }
            let expanded = (path as NSString).expandingTildeInPath
            let url = expanded.hasPrefix("/") ? URL(filePath: expanded) : folder.appending(path: expanded)
            do {
                return try SoundFile.effect(url)
            } catch let error as SetupError {
                throw SetupError("\(key): \(error.description)")
            }
        }
        return [.vanish: try sound("vanish_sound", vanishSound, Sounds.vanish),
                .arrive: try sound("arrive_sound", arriveSound, Sounds.arrive),
                .hum: Sounds.hum(seconds: hold), .ready: Sounds.ready()]
    }
}

enum SoundFile {
    static func write(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Sounds.rate,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer(samples))
    }

    static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: Sounds.rate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    /// Any audio file as a mono effect: starting at once, at the usual loudness, not too long.
    static func effect(_ url: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SetupError("there is no file \(url.path)") }
        guard var samples = try? read(url), !samples.isEmpty else {
            throw SetupError("\(url.path) is not a sound file that can be read")
        }
        let peak = samples.reduce(0) { max($0, abs($1)) }
        guard peak >= 0.001 else { throw SetupError("\(url.path) is silent") }
        let start = samples.firstIndex { abs($0) > 0.01 * peak }!
        if start > Int(Sounds.rate) / 50 { samples.removeFirst(start) }
        let most = Int(Settings.longest * Sounds.rate)
        if samples.count > most {
            samples.removeLast(samples.count - most)
            let fade = Int(Sounds.rate) / 2
            for i in 0..<fade { samples[most - fade + i] *= 1 - Float(i) / Float(fade - 1) }
        }
        return Sounds.level(samples, to: Sounds.peak)
    }

    private static func read(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let mono = AVAudioFormat(standardFormatWithSampleRate: Sounds.rate, channels: 1)!
        guard file.length > 0, let converter = AVAudioConverter(from: file.processingFormat, to: mono),
              let all = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(
                Double(file.length) * Sounds.rate / file.processingFormat.sampleRate) + 4096)
        else { return [] }
        try file.read(into: all)
        converter.downmix = true
        var given = false, failure: NSError?
        converter.convert(to: out, error: &failure) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : all
        }
        if let failure { throw failure }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }
}
