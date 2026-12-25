import AVFoundation
import Foundation
import Testing
@testable import SlipringKit

/// A settings folder that is gone after the test. Never the user's own.
private final class Folder {
    let url = FileManager.default.temporaryDirectory.appending(path: "slipring-tests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// A 600 Hz tone, at 44.1 kHz unless told otherwise. `left` leaves the other channels silent.
    func tone(_ name: String, seconds: Double = 0.5, silence: Double = 0, level: Float = 0.1, rate: Double = 44_100,
              channels: Int = 2, left: Bool = false) throws -> URL {
        let path = url.appending(path: name)
        let file = try AVAudioFile(forWriting: path, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 16,
        ])
        let quiet = Int(silence * rate), count = quiet + Int(seconds * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)))
        let samples = try #require(buffer.floatChannelData)
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<channels {
            for i in 0..<count {
                let tone = level * Float(sin(2 * .pi * 600 * Double(i - quiet) / rate))
                samples[channel][i] = i < quiet || (left && channel > 0) ? 0 : tone
            }
        }
        try file.write(from: buffer)
        return path
    }
}

private func loudest(_ samples: some Sequence<Float>) -> Float {
    samples.reduce(0) { max($0, abs($1)) }
}

/// What the user gets to read.
private func complaint(_ work: () throws -> Void) -> String {
    do {
        try work()
        return ""
    } catch {
        return error is SetupError ? "\(error)" : "not a SetupError: \(error)"
    }
}

@Suite struct SettingsTests {
    @Test func withoutSoundsOnlyTheBeepForTheUserIsLeft() throws {
        #expect(try Settings.parse("sounds = false").effects().keys.sorted { "\($0)" < "\($1)" } == [.ready])
        #expect(try Settings.parse("sounds = true  # all").effects().count == 4)
    }

    @Test(arguments: [
        ("# mine\nsounds = false\ncamera = \"\"  # none\nmic = \"a\"\n", "# mine\nsounds = false\ncamera = \"Studio Display Camera\"  # none\nmic = \"a\"\n"),
        ("  camera = \"Old\"\r\nhold = 0.6\r\n", "  camera = \"Studio Display Camera\"\r\nhold = 0.6\r\n"),
        ("# camera = \"no\"\nhold = 0.6\n", "# camera = \"no\"\nhold = 0.6\n\ncamera = \"Studio Display Camera\"\n"),
    ]) func onlyTheCameraIsReplaced(before: String, after: String) throws {
        let folder = try Folder(), file = Settings.file(in: folder.url)
        try before.write(to: file, atomically: true, encoding: .utf8)
        try Settings.save(camera: "Studio Display Camera", in: folder.url)
        #expect(try String(contentsOf: file, encoding: .utf8) == after)
        #expect(try Settings.load(from: folder.url).camera == "Studio Display Camera")
        try Settings.save(camera: "", in: folder.url)
        #expect(try Settings.load(from: folder.url).camera.isEmpty)
    }

    @Test func aCameraThatCannotBeWrittenChangesNothing() throws {
        let folder = try Folder(), file = Settings.file(in: folder.url)
        try "hold = 0.6".write(to: file, atomically: true, encoding: .utf8)
        #expect(complaint { try Settings.save(camera: "The \"big\" one", in: folder.url) }.contains("big"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "hold = 0.6")
    }

    /// Some people keep their settings files in one place, and only a link in ~/.config.
    @Test func aLinkToTheSettingsStaysALink() throws {
        let folder = try Folder(), file = Settings.file(in: folder.url), real = folder.url.appending(path: "real.toml")
        try "camera = \"\"".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        try Settings.save(camera: "Desk", in: folder.url)
        #expect(try String(contentsOf: real, encoding: .utf8) == "camera = \"Desk\"")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == real.path)
    }

    @Test func aFileFromAWindowsEditorIsRead() throws {
        let read = try Settings.parse("# mine\r\nhold = 0.6\r\n\r\ncamera = \"Desk\"\r\n")
        #expect(read.hold == 0.6 && read.camera == "Desk")
    }

    @Test func theTemplateSaysWhatTheDefaultsAre() throws {
        let read = try Settings.parse(Settings.template), usual = Settings()
        #expect(read.sounds && usual.sounds && read.hold == usual.hold && read.corner == usual.corner && read.monitor == usual.monitor)
        #expect(read.camera == usual.camera && read.mic == usual.mic && read.callAudio == usual.callAudio)
        #expect(read.toggleKey == usual.toggleKey && read.retakeKey == usual.retakeKey && read.muteKey == usual.muteKey)
        #expect(read.vanishSound == "sounds/vanish.wav" && read.arriveSound == "sounds/arrive.wav")  // the files next to it
    }

    @Test func everySettingIsRead() throws {
        let read = try Settings.parse("""
        vanish_sound = "a.wav"
        arrive_sound="b.wav"   # a comment
          hold = 0.6 # another
        indicator_corner = "bottom-left"
        indicator_monitor = "DELL #2"
        camera = "FaceTime HD Camera"
        mic = "Mein Mikrofon"
        call_audio = "none"
        toggle_key = "cmd+f5"
        retake_key = ""
        mute_key = "f6"
        """)
        #expect(read.vanishSound == "a.wav" && read.arriveSound == "b.wav" && read.hold == 0.6 && read.corner == .bottomLeft)
        #expect(read.monitor == "DELL #2" && read.camera == "FaceTime HD Camera" && read.mic == "Mein Mikrofon")
        #expect(read.callAudio == "none" && read.toggleKey == "cmd+f5" && read.retakeKey.isEmpty && read.muteKey == "f6")
    }

    @Test(arguments: [
        ("hold = 3", "hold"), ("hold = \"long\"", "hold"), ("hold = true", "hold"), ("hold = nan", "hold"),
        ("indicator_corner = \"middle\"", "indicator_corner"), ("indicator_corner = 1", "indicator_corner"),
        ("sounds = 1", "sounds"), ("sounds = \"false\"", "sounds"), ("camera = 3", "camera"), ("volume = 3", "volume"),
        ("mic = \"\"\nhold = = 3", "line 2"), ("mic", "line 1"), ("mic = \"open", "line 1"), ("[slipring]", "line 1"),
        ("toggle_key = \"ctrl+banana\"", "toggle_key: "), ("mute_key = \"x\"", "mute_key: "),
    ]) func aBadLineIsNamed(text: String, name: String) {
        let message = complaint { _ = try Settings.parse(text) }
        #expect(message.contains(name) && !message.hasPrefix("not a SetupError"))
    }

    @Test func theHoldHasLimits() throws {
        for good in [0.4, 1.0, 2.0] { #expect(try Settings.parse("hold = \(good)").hold == good) }
        for bad in ["0.39", "2.01", "-0.5", "0"] {
            let message = complaint { _ = try Settings.parse("hold = \(bad)") }
            #expect(message.contains("0.4 to 2"))
        }
    }

    @Test func withoutAFileTheDefaultsCount() throws {
        let folder = try Folder(), settings = try Settings.load(from: folder.url)
        #expect(settings.hold == 1 && settings.vanishSound.isEmpty)
        #expect(try settings.effects(in: folder.url)[.vanish] == Sounds.vanish())
    }

    @Test func aFileThatIsNotTextIsRefused() throws {
        let folder = try Folder()
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: Settings.file(in: folder.url))
        let message = complaint { _ = try Settings.load(from: folder.url) }
        #expect(message.contains("config.toml"))
    }

    @Test func theCreatedFilesGiveTheBuiltInSounds() throws {
        let folder = try Folder()
        try Settings.create(in: folder.url)
        let effects = try Settings.load(from: folder.url).effects(in: folder.url)
        for (effect, original) in [(Effect.vanish, Sounds.vanish()), (.arrive, Sounds.arrive())] {
            let read = try #require(effects[effect])
            #expect(read.count == original.count)
            #expect(loudest(zip(read, original).map { $0 - $1 }) < 0.001)  // 16 bits on disk
        }
        #expect(effects[.hum] == Sounds.hum(seconds: 1) && effects[.ready] == Sounds.ready())
    }

    @Test func createLeavesExistingFilesAlone() throws {
        let folder = try Folder(), sounds = folder.url.appending(path: "sounds")
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        try "hold = 0.6".write(to: Settings.file(in: folder.url), atomically: true, encoding: .utf8)
        try Data("mine".utf8).write(to: sounds.appending(path: "vanish.wav"))
        try Settings.create(in: folder.url)
        #expect(try Settings.load(from: folder.url).hold == 0.6)
        #expect(try Data(contentsOf: sounds.appending(path: "vanish.wav")) == Data("mine".utf8))
        #expect(FileManager.default.fileExists(atPath: sounds.appending(path: "arrive.wav").path))
    }

    @Test func aBadSoundNamesItsSetting() throws {
        let folder = try Folder()
        _ = try folder.tone("quiet.wav", level: 0)
        for (text, why) in [("vanish_sound = \"nope.mp3\"", "no file"), ("vanish_sound = \"quiet.wav\"", "silent")] {
            let message = complaint { _ = try Settings.parse(text).effects(in: folder.url) }
            #expect(message.hasPrefix("vanish_sound: ") && message.contains(why))
        }
    }
}

@Suite struct SoundFileTests {
    private let folder: Folder

    init() throws {
        folder = try Folder()
    }

    @Test(arguments: [false, true]) func stereoBecomesMonoAtTheUsualRateAndPeak(onlyLeft: Bool) throws {
        let sound = try SoundFile.effect(folder.tone("tone.wav", left: onlyLeft))
        #expect(abs(Double(sound.count) / Sounds.rate - 0.5) < 0.01)
        #expect(abs(loudest(sound) - Sounds.peak) < 0.001)
        // Still 600 Hz: twice as many changes of sign in a second.
        let turns = zip(sound, sound.dropFirst()).reduce(0) { $0 + (($1.0 < 0) != ($1.1 < 0) ? 1 : 0) }
        #expect(abs(turns - 600) <= 6)
    }

    @Test func leadingSilenceIsTrimmed() throws {
        let sound = try SoundFile.effect(folder.tone("late.wav", silence: 0.4))
        #expect(abs(Double(sound.count) / Sounds.rate - 0.5) < 0.01)
        #expect(loudest(sound.prefix(480)) > 0.3)
    }

    @Test func aLongSoundIsCutWithAFade() throws {
        let sound = try SoundFile.effect(folder.tone("long.wav", seconds: 7))
        #expect(sound.count == Int(Settings.longest * Sounds.rate))
        #expect(loudest(sound.suffix(100)) < 0.01)
        #expect(loudest(sound[(sound.count - 26_400)..<(sound.count - 24_000)]) > 0.6)  // the fade lasts half a second
    }

    @Test func silentBrokenAndMissingFilesAreRefused() throws {
        let silent = try folder.tone("silent.wav", level: 0), broken = folder.url.appending(path: "broken.wav")
        try Data("not a sound".utf8).write(to: broken)
        let missing = folder.url.appending(path: "missing.wav")
        for (file, why) in [(silent, "silent"), (broken, "not a sound file"), (missing, "no file")] {
            let message = complaint { _ = try SoundFile.effect(file) }
            #expect(message.contains(why))
        }
    }
}

@Suite struct SoundsTests {
    @Test(arguments: [
        (.vanish, 1, 0.7), (.arrive, 0.9, 0.7), (.ready, 0.35, 0.4), (.hum, 1, 0.2),
    ] as [(Effect, Double, Float)])
    func eachEffectIsClean(effect: Effect, seconds: Double, peak: Float) throws {
        let sound = try #require(Settings().effects()[effect])  // without a file in the settings: the built-in ones
        #expect(abs(Double(sound.count) / Sounds.rate - seconds) < 0.001)
        #expect(sound.allSatisfy { $0.isFinite })
        #expect(abs(loudest(sound) - peak) < 0.001)
        #expect(abs(sound[0]) < 0.001 && abs(sound[sound.count - 1]) < 0.001)
    }

    @Test(arguments: [0.4, 0.8]) func theHumSwellsForAsLongAsTheHold(seconds: Double) {
        let hum = Sounds.hum(seconds: seconds), quarter = hum.count / 4
        #expect(abs(Double(hum.count) / Sounds.rate - seconds) < 0.001)
        #expect(loudest(hum.prefix(quarter)) < loudest(hum.suffix(quarter)) / 2)
    }
}
