import CoreAudio
import AudioToolbox
import Foundation
import Testing
@testable import SlipringKit

private let mic = AudioDevice(id: 1, uid: "mic", name: "Studio Mic", inputs: 1, outputs: 0)
private let headset = AudioDevice(id: 2, uid: "headset", name: "Headset", inputs: 1, outputs: 1)
private let speakers = AudioDevice(id: 3, uid: "speakers", name: "Speakers", inputs: 0, outputs: 1)
private let teams = AudioDevice(id: 5, uid: "MSLoopbackDriverDevice_UID", name: "Microsoft Teams Audio", inputs: 1, outputs: 1)
private let zoom = AudioDevice(id: 6, uid: "zoom.us.zoomaudiodevice.001", name: "ZoomAudioDevice", inputs: 1, outputs: 1)
private let blackHole = AudioDevice(id: 4, uid: "BlackHole2ch_UID", name: "BlackHole 2ch", inputs: 1, outputs: 1)

@Suite struct DeviceChoiceTests {
    private let devices = [speakers, mic, headset, blackHole]

    @Test func anEmptyNameMeansBlackHoleIfItIsThere() throws {
        #expect(try AudioDevice.loopback(named: "", among: devices) == blackHole)
        #expect(try AudioDevice.loopback(named: "", among: [speakers, mic, headset]) == nil)
    }

    /// Teams and Zoom use theirs for sharing the Mac's sound.
    @Test func theCallAppsOwnDevicesAreOnlyUsedWhenNamed() throws {
        #expect(try AudioDevice.loopback(named: "", among: [teams]) == nil)
        #expect(try AudioDevice.loopback(named: "", among: [speakers, mic, teams, zoom]) == nil)
        #expect(try AudioDevice.loopback(named: "", among: [teams, zoom, blackHole]) == blackHole)
        #expect(try AudioDevice.loopback(named: "Microsoft Teams Audio", among: [teams, zoom, blackHole]) == teams)
    }

    @Test func noneMeansNoLoopbackDevice() throws {
        #expect(try AudioDevice.loopback(named: "none", among: devices) == nil)
    }

    @Test func aNamedLoopbackDeviceNeedsInputsAndOutputs() throws {
        #expect(try AudioDevice.loopback(named: "Headset", among: devices) == headset)
        for name in ["Studio Mic", "Speakers", "Nothing"] {
            let error = #expect(throws: SetupError.self) { try AudioDevice.loopback(named: name, among: devices) }
            #expect(error?.description.contains("\"\(name)\"") == true)
            #expect(error?.description.contains("\"Headset\", \"BlackHole 2ch\"") == true)
        }
    }

    @Test func anEmptyNameMeansTheDefaultMicrophone() throws {
        #expect(try AudioDevice.microphone(named: "", among: devices, usual: headset, besides: blackHole) == headset)
        #expect(throws: SetupError.self) { try AudioDevice.microphone(named: "", among: devices, usual: nil, besides: nil) }
    }

    @Test func theMicrophoneIsNeverTheLoopbackDevice() {
        #expect(throws: SetupError.self) { try AudioDevice.microphone(named: "", among: devices, usual: blackHole, besides: blackHole) }
        #expect(throws: SetupError.self) {
            try AudioDevice.microphone(named: "BlackHole 2ch", among: devices, usual: mic, besides: blackHole)
        }
    }

    @Test func aNamedMicrophoneMustExistAndHearSomething() throws {
        #expect(try AudioDevice.microphone(named: "Studio Mic", among: devices, usual: headset, besides: nil) == mic)
        for name in ["Speakers", "Nothing"] {
            #expect(throws: SetupError.self) { try AudioDevice.microphone(named: name, among: devices, usual: mic, besides: nil) }
        }
    }
}

/// Sound in memory, in the shape that Core Audio hands over: one interleaved buffer for each stream.
private final class Streams {
    let list: UnsafeMutableAudioBufferListPointer

    init(_ streams: [(channels: Int, samples: [Float])]) {
        list = AudioBufferList.allocate(maximumBuffers: max(streams.count, 1))
        list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(streams.count)
        for (i, stream) in streams.enumerated() {
            let data = UnsafeMutableBufferPointer<Float>.allocate(capacity: stream.samples.count)
            _ = data.initialize(from: stream.samples)
            list[i] = AudioBuffer(data, numberOfChannels: stream.channels)
        }
    }

    deinit {
        for buffer in list { buffer.mData?.deallocate() }
        free(list.unsafeMutablePointer)
    }

    subscript(_ i: Int) -> [Float] { Array(UnsafeMutableBufferPointer<Float>(list[i])) }
}

@Suite struct WireTests {
    private static let noise = [Float](repeating: 9, count: 6)  // an output buffer is not always empty

    private func carry(_ wire: Wire, _ input: Streams, _ output: Streams) -> Bool {
        Wire.carry(wire, from: input.list.unsafePointer, to: output.list.unsafeMutablePointer)
    }

    @Test func theFirstChannelGoesToAllChannels() {
        let input = Streams([(2, [0.1, 7, 0.2, 7, 0.3, 7]), (2, [5, 5, 5, 5, 5, 5])]), output = Streams([(2, Self.noise)])
        #expect(carry(Wire(inputs: 2, outputs: 1, before: 0, muted: false), input, output))
        #expect(output[0] == [0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
    }

    @Test func aHeadsetsOwnSpeakersStaySilent() {
        let input = Streams([(1, [0.1, 0.2, 0.3]), (2, Self.noise)]), output = Streams([(2, Self.noise), (2, Self.noise)])
        #expect(carry(Wire(inputs: 2, outputs: 2, before: 1, muted: false), input, output))
        #expect(output[0] == [0, 0, 0, 0, 0, 0])
        #expect(output[1] == [0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
    }

    @Test func mutedMeansSilenceThatStillFlows() {
        let input = Streams([(1, [0.1, 0.2, 0.3]), (2, Self.noise)]), output = Streams([(2, Self.noise)])
        #expect(carry(Wire(inputs: 2, outputs: 1, before: 0, muted: true), input, output))
        #expect(output[0] == [0, 0, 0, 0, 0, 0])
    }

    /// The microphone is unplugged: what is left is the loopback device, whose input is the call's own sound.
    @Test func withoutTheMicrophoneNothingIsCarried() {
        let input = Streams([(2, Self.noise)]), output = Streams([(2, Self.noise)])
        #expect(!carry(Wire(inputs: 2, outputs: 1, before: 0, muted: false), input, output))
        #expect(output[0] == [0, 0, 0, 0, 0, 0])
    }

    @Test func buffersOfDifferentLengthsAreNotOverrun() {
        let input = Streams([(1, [0.1, 0.2]), (2, Self.noise)]), output = Streams([(2, Self.noise)])
        #expect(carry(Wire(inputs: 2, outputs: 1, before: 0, muted: false), input, output))
        #expect(output[0] == [0.1, 0.1, 0.2, 0.2, 0, 0])
    }

    @Test func emptyBuffersAreNoVoice() {
        let output = Streams([(2, Self.noise)])
        let input = Streams([(1, [0.1]), (2, Self.noise)])
        input.list[0].mData?.deallocate()
        input.list[0].mData = nil
        #expect(!carry(Wire(inputs: 2, outputs: 1, before: 0, muted: false), input, output))
        #expect(!carry(Wire(inputs: 0, outputs: 1, before: 0, muted: false), Streams([]), output))
    }
}

@Suite struct DeckTests {
    private final class Rig {
        let deck: Deck
        init(_ sounds: [[Float]]) { deck = Deck(sounds) }
        deinit { deck.free() }

        /// The next block, which must be the same in both channels.
        func block(_ frames: Int = 4) -> [Float] {
            let output = Streams([(1, [Float](repeating: 9, count: frames)), (1, [Float](repeating: 9, count: frames))])
            var flags = AudioUnitRenderActionFlags(), time = AudioTimeStamp()
            #expect(Deck.render(deck.memory, &flags, &time, 0, UInt32(frames), output.list.unsafeMutablePointer) == noErr)
            #expect(output[0] == output[1])
            return output[0]
        }
    }

    @Test func isSilentUntilAskedToPlay() {
        let rig = Rig([[0.1, 0.2, 0.3]])
        #expect(rig.block() == [0, 0, 0, 0])
        rig.deck.order(0, play: true)
        #expect(rig.block(2) == [0.1, 0.2])
        #expect(rig.block(2) == [0.3, 0])
        #expect(rig.block(2) == [0, 0])
    }

    @Test func playStartsAgainAndStopCuts() {
        let rig = Rig([[0.1, 0.2, 0.3, 0.4]])
        rig.deck.order(0, play: true)
        #expect(rig.block(2) == [0.1, 0.2])
        rig.deck.order(0, play: true)
        #expect(rig.block(2) == [0.1, 0.2])
        rig.deck.order(0, play: false)
        #expect(rig.block(2) == [0, 0])
        rig.deck.order(0, play: false)
        rig.deck.order(0, play: true)
        #expect(rig.block(2) == [0.1, 0.2])
    }

    @Test func aPlayAndAStopWithinOneBlockAreSilent() {
        let rig = Rig([[0.1, 0.2]])
        rig.deck.order(0, play: true)
        rig.deck.order(0, play: false)
        #expect(rig.block(2) == [0, 0])
    }

    @Test func effectsAddUpWithoutClippingOver() {
        let rig = Rig([[0.25, 0.75, -0.75], [0.25, 0.75, -0.75]])
        rig.deck.order(0, play: true)
        rig.deck.order(1, play: true)
        #expect(rig.block(3) == [0.5, 1, -1])
    }

    @Test func nothingOldPlaysOnANewDevice() {
        let rig = Rig([[0.1, 0.2, 0.3], [0.5, 0.5]])
        rig.deck.order(0, play: true)
        _ = rig.block(1)
        rig.deck.order(1, play: true)
        rig.deck.forget()
        #expect(rig.block(2) == [0, 0])
        rig.deck.order(1, play: true)
        #expect(rig.block(2) == [0.5, 0.5])
    }

    @Test func anOutputWithoutADeviceIsNotHealthy() throws {
        let output = SoundOutput([.vanish: [0.1]]) { nil }
        try output.follow()
        output.order(.vanish, play: true)
        output.order(.ready, play: true)  // unknown to this output, as for the call
        #expect(!output.healthy)
    }

    /// The picture is worth more than the sound, so this must not keep Slipring from starting.
    @Test func withoutSoundThePlayerIsThereButNotHealthy() {
        let gone = AudioDevice(id: 0xFFFF_FFF0, uid: "gone", name: "Gone", inputs: 0, outputs: 1)
        let player = Player([SoundOutput([.vanish: [0.1]]) { gone }])
        player.play(.vanish)
        #expect(!player.healthy)
        player.close()
    }
}

private final class Link: VoiceLinking {
    var flowing = true, muted: Bool, closed = false
    init(muted: Bool) { self.muted = muted }
    func close() { closed = true }
}

/// Opens links that work, or fails.
private final class Opener {
    var links: [Link] = [], failure: String?
    func open(muted: Bool) throws -> VoiceLinking {
        if let failure { throw SetupError(failure) }
        links.append(Link(muted: muted))
        return links[links.count - 1]
    }
}

@Suite struct VoiceKeeperTests {
    private let opener = Opener()

    private func keeper(muted: Bool = false) -> VoiceKeeper {
        let keeper = VoiceKeeper(muted: muted, open: opener.open)
        keeper.check()
        return keeper
    }

    @Test func mutesAndUnmutes() {
        let keeper = keeper()
        #expect(keeper.answer("state").status?.voice == Voice(link: .live))
        #expect(keeper.answer("mute").status?.voice == Voice(link: .muted))
        #expect(opener.links[0].muted)
        #expect(keeper.answer("mute").status?.voice == Voice(link: .muted))
        #expect(keeper.answer("toggle-mute").status?.voice == Voice(link: .live))
        #expect(!opener.links[0].muted)
        #expect(keeper.answer("toggle-mute").message == VoiceKeeper.muted)
        #expect(keeper.answer("unmute").status?.voice == Voice(link: .live))
    }

    @Test func leavesAWorkingLinkAlone() {
        let keeper = keeper()
        keeper.check()
        #expect(opener.links.count == 1)
    }

    @Test func mendsABrokenLinkAndKeepsTheMute() {
        let keeper = keeper(muted: true)
        #expect(opener.links[0].muted)
        opener.links[0].flowing = false
        #expect(keeper.voice.link == .lost)
        opener.failure = "your microphone is gone"
        keeper.check()
        #expect(opener.links[0].closed)
        #expect(keeper.voice.link == .lost)
        #expect(keeper.voice.problem.hasPrefix("The call cannot hear you: your microphone is gone."))
        #expect(keeper.answer("state").message == VoiceKeeper.muted)  // for whoever takes over
        opener.failure = nil
        keeper.check()
        #expect(keeper.voice == Voice(link: .muted))
        #expect(opener.links[1].muted)
    }

    @Test func aMuteWhileTheLinkIsBrokenHoldsAfterwards() {
        opener.failure = "your microphone is gone"
        let keeper = keeper()
        #expect(keeper.answer("mute").status?.voice.link == .lost)
        opener.failure = nil
        keeper.check()
        #expect(opener.links[0].muted)
    }

    @Test func quittingEndsTheLinkForGood() {
        let keeper = keeper()
        #expect(keeper.answer("quit").ok)
        #expect(opener.links[0].closed)
        keeper.check()
        #expect(opener.links.count == 1)
    }

    @Test func withoutALoopbackDeviceThereIsNoVoiceToMute() {
        let keeper = VoiceKeeper(muted: false, open: nil)
        keeper.check()
        #expect(keeper.voice == .separate)
        #expect(!keeper.answer("mute").ok)
        #expect(keeper.answer("state").status?.voice == .separate)
        #expect(!keeper.answer("dance").ok)
    }
}

@Suite struct CompanionTests {
    @Test(arguments: [false, true]) func ordersSurviveTheCommandLine(muted: Bool) {
        let orders = CompanionProcess.Orders(mic: "AppleUSB:1,2 3", loopback: "--muted", muted: muted, corner: .bottomLeft,
                                             monitor: "Studio Display", socket: "/tmp/a b.sock")
        #expect(CompanionProcess.Orders(orders.arguments) == orders)
        #expect(CompanionProcess.Orders(CompanionProcess.Orders().arguments) == CompanionProcess.Orders())
    }

    @Test func refusesOtherArguments() {
        for wrong in [["--mic"], ["--corner", "middle"], ["--volume", "11"], ["hello"], ["--mic", "a"], ["--loopback", "b"]] {
            #expect(CompanionProcess.Orders(wrong) == nil, "\(wrong)")
        }
    }

    @Test func tellsWhatTheCallHears() {
        let live = Answer(ok: true, status: .stopped(Voice(link: .live)))
        #expect(Companion.voice(live, speakers: speakers, loopback: blackHole) == Voice(link: .live))
        #expect(Companion.voice(live, speakers: nil, loopback: blackHole) == Voice(link: .live))
        #expect(Companion.voice(nil, speakers: speakers, loopback: blackHole).link == .lost)
        #expect(Companion.voice(nil, speakers: speakers, loopback: blackHole).problem.contains("restart Slipring"))
        let echo = Companion.voice(live, speakers: blackHole, loopback: blackHole)
        #expect(echo.link == .live)
        #expect(echo.problem.contains("BlackHole 2ch"))
        let lost = Answer(ok: true, status: .stopped(.lost("your microphone is gone")))
        #expect(Companion.voice(lost, speakers: blackHole, loopback: blackHole).problem.contains("microphone is gone"))
    }

    @Test func answersOverASocket() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "slipring-\(getpid()).sock").path
        let opener = Opener(), keeper = VoiceKeeper(muted: true, open: opener.open)
        keeper.check()
        let server = try #require(ControlServer(at: path, answer: keeper.answer))
        #expect(Control.send("state", to: path)?.status?.voice == Voice(link: .muted))
        #expect(Control.send("unmute", to: path)?.status?.voice == Voice(link: .live))
        #expect(Control.send("nonsense", to: path)?.ok == false)
        #expect(Control.send("quit", to: path)?.ok == true)
        server.stop()
        #expect(Control.send("state", to: path) == nil)
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
