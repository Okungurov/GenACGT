import Foundation

/// How long a run and its step have worked: the time since they started less the time the run stood paused (the person's Pause,
/// the RAM guard's). Until 23 December 2026 a pause counted as work, so an hour's pause taught this Mac's speed book that the
/// step takes an hour longer, and the time left jumped.
public struct StepClock: Sendable, Equatable {
    public private(set) var started: Date
    private var stepStarted: Date
    private var pausedSince: Date?
    /// Seconds paused before the pause going now: in the whole run, and in this step.
    private var pausedInRun: TimeInterval = 0
    private var pausedInStep: TimeInterval = 0

    public init(started: Date = .now) {
        self.started = started
        stepStarted = started
    }

    /// Paused already: the first pause counts.
    public mutating func pause(at date: Date = .now) {
        if pausedSince == nil { pausedSince = date }
    }

    public mutating func resume(at date: Date = .now) {
        guard let since = pausedSince else { return }
        pausedInRun += max(0, date.timeIntervalSince(since))
        pausedInStep += max(0, date.timeIntervalSince(max(since, stepStarted)))
        pausedSince = nil
    }

    /// The next step starts; a pause going on goes on.
    public mutating func nextStep(at date: Date = .now) {
        stepStarted = date
        pausedInStep = 0
    }

    public func step(at date: Date = .now) -> TimeInterval {
        let now = pausedSince.map { max(0, date.timeIntervalSince(max($0, stepStarted))) } ?? 0
        return max(0, date.timeIntervalSince(stepStarted) - pausedInStep - now)
    }

    public func run(at date: Date = .now) -> TimeInterval {
        let now = pausedSince.map { max(0, date.timeIntervalSince($0)) } ?? 0
        return max(0, date.timeIntervalSince(started) - pausedInRun - now)
    }
}
