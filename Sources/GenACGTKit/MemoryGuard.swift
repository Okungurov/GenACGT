import Foundation

/// What the RAM guard does with a run at a given memory pressure.
///
/// It pauses a run when memory turns critical, so macOS can compress and swap and the person can quit something. But
/// a paused process keeps its memory: when the run itself is what fills the Mac (minibwa holds 10 GB of a T2T index),
/// pausing it frees nothing and the pressure never returns to normal. On 12 November 2026 a T2T pick sat paused for
/// seven and a half hours waiting for that. So a pause is short:
///   - the run goes on at once when memory is normal again, and after `shortestPause` when it is no longer critical;
///   - after `longestPause` it goes on whatever the pressure, and the guard leaves that step alone from then on
///     (pausing did not help; macOS swaps, and a slow run beats a stalled one);
///   - a step paused `mostPauses` times is left alone too.
/// A pause the person asked for is theirs: the guard never ends it.
public enum MemoryGuard {
    public static let shortestPause: TimeInterval = 10
    public static let longestPause: TimeInterval = 120
    public static let mostPauses = 3

    public enum Action: Equatable, Sendable {
        case none
        case pause
        case resume
        /// Resume, and do not pause this step again.
        case resumeAndStandDown
    }

    /// - Parameters:
    ///   - pausedFor: seconds since the guard paused the run.
    ///   - pauses: how many times the guard has paused this step, the pause now counted.
    ///   - standsDown: the guard already gave this step up.
    ///   - stepAllowsSwap: a step that may swap (a one-time index build) is never paused.
    public static func action(pressure: MemoryPressure, paused: Bool, byGuard: Bool, pausedFor: TimeInterval, pauses: Int,
                              standsDown: Bool, stepAllowsSwap: Bool) -> Action {
        if paused {
            guard byGuard else { return .none }
            if stepAllowsSwap || standsDown { return .resume }
            if pausedFor >= longestPause { return .resumeAndStandDown }
            let eased = pressure == .normal || (pressure == .warning && pausedFor >= shortestPause)
            guard eased else { return .none }
            return pauses >= mostPauses ? .resumeAndStandDown : .resume
        }
        if stepAllowsSwap || standsDown { return .none }
        return pressure == .critical ? .pause : .none
    }

    /// The line the run's log gets with each thing the guard does.
    public static func note(_ action: Action, pausedFor: TimeInterval = 0) -> String? {
        switch action {
        case .none: nil
        case .pause: "memory is critically low: the run waits for macOS to free some (two minutes at most)"
        case .resume: "memory eased"
        case .resumeAndStandDown:
            pausedFor >= longestPause
                ? "memory stayed critically low with the run paused, so pausing does not help: this step goes on and macOS swaps. Quitting other apps speeds it up."
                : "memory eased; this step was paused \(mostPauses) times and is left alone from here on"
        }
    }
}
