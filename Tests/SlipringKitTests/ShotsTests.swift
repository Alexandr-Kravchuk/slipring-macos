import Testing
@testable import SlipringKit

@Suite struct ShotsTests {
    private func shots(_ machine: inout Machine, _ count: Int) -> [Shot] {
        (0..<count).map { _ in machine.tick() }
    }

    private func toggle(_ machine: inout Machine, outlineOK: Bool, cameraOK: Bool = true) -> Bool {
        machine.toggle(outlineOK: outlineOK, cameraOK: cameraOK)
    }

    private func blink(_ steps: Int...) -> [Shot] { steps.map { Shot(kind: .blink, step: $0) } }

    @Test func startsGoneAndShowsOnlyTheRoom() {
        var machine = Machine()
        #expect(machine.state == .gone)
        #expect(shots(&machine, 3) == Array(repeating: Shot(kind: .room), count: 3))
    }

    @Test func vanishes() {
        var machine = Machine(.present)
        #expect(toggle(&machine, outlineOK: true))
        #expect(machine.state == .vanishing)
        #expect(shots(&machine, 5) == blink(0, 1, 2, 3) + [Shot(kind: .shudder, step: 0)])
        #expect(machine.state == .gone)
        #expect(shots(&machine, 10) == (1..<10).map { Shot(kind: .shudder, step: $0) } + [Shot(kind: .room)])
    }

    @Test func arrivesInReverseWithoutShudder() {
        var machine = Machine()
        #expect(toggle(&machine, outlineOK: true))
        #expect(shots(&machine, 5) == blink(3, 2, 1, 0) + [Shot(kind: .live)])
        #expect(machine.state == .present)
    }

    @Test func fadesWithoutAnOutline() {
        var machine = Machine(.present)
        #expect(toggle(&machine, outlineOK: false))
        #expect(shots(&machine, 6) == (0..<5).map { Shot(kind: .fade, step: $0) } + [Shot(kind: .room)])
        #expect(toggle(&machine, outlineOK: false))
        #expect(shots(&machine, 6) == (0..<5).reversed().map { Shot(kind: .fade, step: $0) } + [Shot(kind: .live)])
    }

    @Test(arguments: [Presence.present, .gone], [true, false])
    func toggleDuringTheEffectChangesNothing(start: Presence, outlineOK: Bool) {
        var machine = Machine(start), untouched = Machine(start)
        _ = toggle(&machine, outlineOK: outlineOK)
        _ = toggle(&untouched, outlineOK: outlineOK)
        for _ in 0..<(outlineOK ? 4 : 5) {
            #expect(!toggle(&machine, outlineOK: true))
            #expect(machine.tick() == untouched.tick())
        }
        #expect(shots(&machine, 12) == shots(&untouched, 12))
    }

    @Test func toggleDuringTheShudderArrives() {
        var machine = Machine(.present)
        _ = toggle(&machine, outlineOK: true)
        _ = shots(&machine, 6)
        #expect(toggle(&machine, outlineOK: true))
        #expect(shots(&machine, 5) == blink(3, 2, 1, 0) + [Shot(kind: .live)])
    }

    @Test func needsTheCameraToArriveButNotToVanish() {
        var gone = Machine(), present = Machine(.present)
        #expect(!toggle(&gone, outlineOK: true, cameraOK: false))
        #expect(shots(&gone, 3) == Array(repeating: Shot(kind: .room), count: 3))
        #expect(toggle(&present, outlineOK: true, cameraOK: false))
    }

    /// Per picture: no toggle, or a toggle with a good or a bad outline. All 6561 orders of 8 pictures.
    @Test func neverNeedsLivePixelsWhileGone() {
        for order in 0..<6561 {
            var machine = Machine(), rest = order
            for _ in 0..<8 {
                if rest % 3 > 0 { _ = machine.toggle(outlineOK: rest % 3 == 1, cameraOK: true) }
                rest /= 3
                let shot = machine.tick()
                #expect(!(machine.state == .gone && shot.needsLive), "order \(order)")
            }
        }
    }
}
