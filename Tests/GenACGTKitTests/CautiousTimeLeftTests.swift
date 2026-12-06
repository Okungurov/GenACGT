import Foundation
import Testing
@testable import GenACGTKit

@Suite struct CautiousTimeLeftTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func theMarginIsWideAtFirstAndGoneAtTheEnd() {
        #expect(CautiousTimeLeft.padded(3600, fraction: 0) == 3600 * 1.3)
        #expect(abs(CautiousTimeLeft.padded(3600, fraction: 0.5) - 3600 * 1.15) < 0.001)
        #expect(CautiousTimeLeft.padded(60, fraction: 1) == 60)
    }

    /// An estimate that wobbles up within the margin does not move the time shown up: it keeps counting down.
    @Test func aWobbleWithinTheMarginOnlyCountsDown() {
        let left = CautiousTimeLeft()
        let first = left.shown(3000, fraction: 0, at: start)!
        #expect(first == 3900)
        // A minute later the estimate says 3100 s, more than before but within the 3840 s still shown.
        let next = left.shown(3100, fraction: 0.02, at: start.addingTimeInterval(60))!
        #expect(next == 3840)
    }

    @Test func aBetterEstimateShortensIt() {
        let left = CautiousTimeLeft()
        _ = left.shown(3000, fraction: 0, at: start)
        let next = left.shown(1000, fraction: 0.5, at: start.addingTimeInterval(600))!
        #expect(next == 1150)
    }

    /// Slower than even the margin allowed: the time rises, with a margin again, and is not lowered back at once.
    @Test func itRisesOnlyWhenTheRunIsSlowerThanTheMargin() {
        let left = CautiousTimeLeft()
        _ = left.shown(1000, fraction: 0, at: start)                       // 1300 shown
        let late = left.shown(2000, fraction: 0.1, at: start.addingTimeInterval(100))!
        #expect(late == 2000 * (1 + 0.3 * 0.9))
    }

    @Test func unknownStaysUnknownUntilAnEstimateComes() {
        let left = CautiousTimeLeft()
        #expect(left.shown(nil, fraction: 0, at: start) == nil)
        _ = left.shown(100, fraction: 0.9, at: start)                      // 103 shown
        #expect(left.shown(nil, fraction: 0.9, at: start.addingTimeInterval(3)) == 100)
    }
}
