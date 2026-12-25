import Testing
@testable import GenACGTKit

@Suite("Run track") struct RunTrackTests {
    private let steps: [RunTrack.Step] = [.init(title: "Check the files", weight: 0), .init(title: "Align part 1", weight: 40, learned: 1),
                                          .init(title: "Align part 2", weight: 40, learned: 1), .init(title: "Sort and mark", weight: 10, learned: 1),
                                          .init(title: "Write the CRAM", weight: 5, learned: 2)]
    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func stopsStandWhereTheirStepsStart() {
        let t = RunTrack(steps, at: 2, stepFraction: 0.5)
        #expect(t.stops == ["align", "sort", "write"] && t.index == 0)
        #expect(near(t.shares[0], 0) && near(t.shares[1], 0.8) && near(t.shares[2], 0.9) && near(t.fraction, 0.6))
        // The light reaches a stop as its step begins.
        let sort = RunTrack(steps, at: 3, stepFraction: 0)
        #expect(sort.index == 1 && near(sort.fraction, sort.shares[1]))
        #expect(near(RunTrack(steps, at: 0, stepFraction: nil).fraction, 0) && RunTrack(steps, at: 5, stepFraction: nil).fraction == 1)
    }

    @Test func aStepWithoutProgressGoesByItsTime() {
        #expect(near(RunTrack(steps, at: 3, stepFraction: nil, stepElapsed: 5).fraction, 0.85))
        #expect(RunTrack(steps, at: 3, stepFraction: nil, stepElapsed: 999).fraction < 0.9)
    }

    @Test func aShortStepKeepsRoomForItsDot() {
        let t = RunTrack([.init(title: "Align", weight: 1000), .init(title: "Index", weight: 1), .init(title: "Measure", weight: 1)], at: 0, stepFraction: 0)
        #expect(near(t.shares[1], 0.92) && near(t.shares[2], 0.96))
        #expect(RunTrack([], at: 0, stepFraction: nil).stops.isEmpty)
    }
}
