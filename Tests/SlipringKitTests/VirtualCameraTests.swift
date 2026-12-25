import Testing
@testable import SlipringKit

@Suite struct VirtualCameraTests {
    private func stuck() -> Stall {
        var stall = Stall()
        stall.tried(false, at: 100)
        return stall
    }

    @Test func aCameraThatTakesNoPicturesForASecondIsStuck() {
        #expect(!Stall().isStuck(at: 100))  // nothing was sent yet
        #expect(!stuck().isStuck(at: 100.9) && stuck().isStuck(at: 101))
    }

    @Test func aPictureThatHadToWaitIsNoReasonToConnectAgain() {
        var stall = stuck()
        for i in 1...Stall.proof { stall.tried(i % 5 > 0, at: 100 + Double(i) / 30) }
        for i in 1...5 { stall.tried(true, at: 100.5 + Double(i) / 30) }
        #expect(!stall.isStuck(at: 101))
    }

    /// Else the warning would blink with every attempt.
    @Test func aNewQueueThatOnlyFillsUpProvesNothing() {
        var stall = stuck()
        for attempt in 1...5 {
            stall.gotNewQueue()
            for i in 0..<10 { stall.tried(true, at: 100 + Double(attempt) * 3 + Double(i) / 30) }
            stall.tried(false, at: 100.4 + Double(attempt) * 3)
            #expect(stall.isStuck(at: 101 + Double(attempt) * 3))
        }
        stall.gotNewQueue()
        for i in 0..<Stall.proof { stall.tried(true, at: 120 + Double(i) / 30) }
        #expect(!stall.isStuck(at: 121))
    }
}
