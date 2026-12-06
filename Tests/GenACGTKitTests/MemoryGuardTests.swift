import Foundation
import Testing
@testable import GenACGTKit

@Suite struct MemoryGuardTests {
    private func action(_ pressure: MemoryPressure, paused: Bool = false, byGuard: Bool = false, pausedFor: TimeInterval = 0, pauses: Int = 0,
                        standsDown: Bool = false, swap: Bool = false) -> MemoryGuard.Action {
        MemoryGuard.action(pressure: pressure, paused: paused, byGuard: byGuard, pausedFor: pausedFor, pauses: pauses, standsDown: standsDown,
                           stepAllowsSwap: swap)
    }

    @Test func criticalMemoryPausesARunAndEasedMemoryLetsItGo() {
        #expect(action(.normal) == .none && action(.warning) == .none)
        #expect(action(.critical) == .pause)
        // Normal again: on at once. No longer critical: on after a short wait, so the edge does not flap.
        #expect(action(.normal, paused: true, byGuard: true, pausedFor: 1, pauses: 1) == .resume)
        #expect(action(.warning, paused: true, byGuard: true, pausedFor: 3, pauses: 1) == .none)
        #expect(action(.warning, paused: true, byGuard: true, pausedFor: MemoryGuard.shortestPause, pauses: 1) == .resume)
        #expect(action(.critical, paused: true, byGuard: true, pausedFor: 60, pauses: 1) == .none)
    }

    @Test func aRunPausedInVainGoesOn() {
        // The run itself holds the memory: paused, nothing eases. After two minutes it goes on, and the step is left alone.
        #expect(action(.critical, paused: true, byGuard: true, pausedFor: MemoryGuard.longestPause, pauses: 1) == .resumeAndStandDown)
        #expect(action(.warning, paused: true, byGuard: true, pausedFor: MemoryGuard.longestPause + 5, pauses: 1) == .resumeAndStandDown)
        #expect(action(.critical, standsDown: true) == .none)
        // Paused three times in one step: the third resume is the last.
        #expect(action(.normal, paused: true, byGuard: true, pausedFor: 15, pauses: MemoryGuard.mostPauses) == .resumeAndStandDown)
        #expect(action(.normal, paused: true, byGuard: true, pausedFor: 15, pauses: MemoryGuard.mostPauses - 1) == .resume)
        #expect(MemoryGuard.note(.resumeAndStandDown, pausedFor: MemoryGuard.longestPause)?.contains("pausing does not help") == true)
        #expect(MemoryGuard.note(.none) == nil && MemoryGuard.note(.pause) != nil)
    }

    @Test func thePersonsPauseAndIndexBuildsAreLeftAlone() {
        // A pause the person asked for is never ended by the guard, whatever the memory.
        #expect(action(.normal, paused: true, byGuard: false, pausedFor: 10_000) == .none)
        #expect(action(.critical, paused: true, byGuard: false) == .none)
        // A step that may swap is never paused; one paused before the step began goes on.
        #expect(action(.critical, swap: true) == .none)
        #expect(action(.critical, paused: true, byGuard: true, pausedFor: 1, pauses: 1, swap: true) == .resume)
    }
}
