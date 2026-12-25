import Foundation

/// Time left for the current step and the whole run.
/// Each step has a weight (its expected cost). The run learns how many seconds
/// one weight unit takes from what is done so far, and from the current step's
/// own progress when the tool reports it (bwa's read count, export chunks).
public struct ProgressEstimator: Sendable {
    public let weights: [Double]
    /// Seconds per weight unit for each step, learned from this Mac's finished runs (nil: not known yet).
    public let learned: [Double?]
    /// Steps whose time no other step's speed tells (`PipelineStep.ownRate`): the whole-genome calls after the panel's, which read
    /// 34 chunks in two minutes. Until this Mac has timed one, its time is unknown, not the neighbour's rate times its weight,
    /// unless the step now running is one of that kind too (then its own pace tells).
    public let ownRate: [Bool]
    /// The share of a step after which its own pace alone tells its time left, when this Mac has timed the step before.
    public static let trustOwnPaceAt = 0.3
    public init(weights: [Double], learned: [Double?] = [], ownRate: [Bool] = []) {
        self.weights = weights.map { max(0, $0) }
        self.learned = learned
        self.ownRate = ownRate
    }

    public struct Estimate: Sendable, Equatable {
        /// Seconds left in the current step, nil while unknown.
        public var step: TimeInterval?
        /// Seconds left for the whole run, nil while unknown.
        public var total: TimeInterval?
        /// 0…1 of the whole run by weight.
        public var fraction: Double
    }

    /// - Parameters:
    ///   - index: current step
    ///   - stepElapsed: seconds in the current step
    ///   - stepFraction: the current step's own progress, if reported
    ///   - completedSeconds: seconds the finished steps took
    ///   - movedAt, movedFrom: the step's seconds and its progress when that progress first showed. The pace is taken from
    ///     there: a build from a CRAM unpacks for six minutes before the first read is aligned, and with them in the pace a
    ///     build with 30 minutes left said 1 h 12 min (23 December 2026).
    public func estimate(index: Int, stepElapsed: TimeInterval, stepFraction: Double?, completedSeconds: TimeInterval,
                         movedAt: TimeInterval = 0, movedFrom: Double = 0) -> Estimate {
        guard index < weights.count else { return Estimate(step: 0, total: 0, fraction: 1) }
        let totalWeight = max(weights.reduce(0, +), 0.000_1)
        let doneWeight = weights[..<index].reduce(0, +)
        let current = weights[index]

        // Seconds per weight unit: from finished steps, else from the current step's progress.
        var rate: Double?
        var observedHere: Double?
        if doneWeight > 0, completedSeconds > 1 { rate = completedSeconds / doneWeight }
        // Seconds the whole step takes at its own pace since it first moved.
        let working = stepElapsed - movedAt
        let pace: Double? = stepFraction.flatMap { f in f - movedFrom > 0.02 && working > 1 ? working / (f - movedFrom) : nil }
        if let pace, current > 0 {
            let observed = pace / current
            observedHere = observed
            rate = rate.map { ($0 + observed * 2) / 3 } ?? observed
        }

        // A step this Mac has timed before (learned) is measured, not guessed: its own rate, else the run's.
        let known = index < learned.count ? learned[index] : nil
        var stepLeft: TimeInterval?
        if let f = stepFraction, let pace {
            let observedLeft = pace * (1 - f)
            if let known, current > 0 {
                // A few percent of a step is no pace yet: the step's own measure leads until it has gone `trustOwnPaceAt`,
                // then its own pace alone (13 December 2026: a sort's first 4% read said 3 h 35 min, it took 1 h 19 min).
                let trust = min(1, f / Self.trustOwnPaceAt)
                stepLeft = trust * observedLeft + (1 - trust) * max(0, known * current - stepElapsed)
            } else {
                stepLeft = observedLeft
            }
        } else if let known, current > 0 {
            stepLeft = max(0, known * current - stepElapsed)
        } else if let rate, current > 0 {
            stepLeft = max(0, rate * current - stepElapsed)
        }
        // Each later step: its learned rate, else the run's; unknown when neither exists.
        var later: Double? = 0
        for i in (index + 1)..<max(index + 1, weights.count) {
            let known: Double? = i < learned.count ? learned[i] : nil
            let own = i < ownRate.count && ownRate[i]
            let here = index < ownRate.count && ownRate[index]
            let fallback: Double? = own ? (here ? observedHere : nil) : rate
            if let r = known ?? fallback, let sum = later { later = sum + weights[i] * r } else { later = nil }
        }
        let total: TimeInterval? = {
            guard let later else { return nil }
            if let stepLeft { return stepLeft + later }
            guard let rate else { return nil }
            return max(0, rate * current - stepElapsed) + later
        }()
        let fraction = min(1, (doneWeight + current * (stepFraction ?? 0)) / totalWeight)
        return Estimate(step: stepLeft, total: total, fraction: fraction)
    }
}

/// The run's log keeps what the person was shown (13 December 2026: an Active badge said 3 h 35 min left at 68% of a
/// build that ended 1 h 19 min later, and its log had no clock time and no estimate to tell which step misled it).
public enum EstimateLogLine {
    /// Every 5 minutes while a run goes, and once a step has gone 30 s.
    public static let interval: TimeInterval = 300
    public static let afterStepStart: TimeInterval = 30

    /// "# 19:58:12 · 68% · 3 hr, 35 min left (estimate 3 hr, 16 min; this step 3 hr, 10 min) · step 4/6, 4 min in · sorting: 22.7 GB of 234 GB read"
    public static func line(at date: Date, fraction: Double, shown: TimeInterval?, raw: TimeInterval?, stepLeft: TimeInterval?,
                            stepIndex: Int, stepCount: Int, stepElapsed: TimeInterval, stepFraction: Double?, detail: String?) -> String {
        func time(_ s: TimeInterval?) -> String {
            guard let s else { return "unknown" }
            return Duration.seconds(max(0, s.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
        }
        var parts = [date.formatted(date: .omitted, time: .standard), "\(Int((fraction * 100).rounded()))%",
                     "\(time(shown)) left (estimate \(time(raw)); this step \(time(stepLeft)))"]
        var step = "step \(stepIndex + 1)/\(stepCount), \(time(stepElapsed)) in"
        if let stepFraction { step += ", \(Int((stepFraction * 100).rounded()))% of it" }
        parts.append(step)
        if let detail, !detail.isEmpty { parts.append(detail) }
        return "# " + parts.joined(separator: " · ")
    }
}

/// Time a build takes before it starts: gigabases × the engine's thread-seconds per gigabase
/// ÷ threads. Starts from rough numbers and learns this Mac's real speed from finished runs.
/// Gigabases of a build, from reads or from a BAM's size. Times come from SpeedBook.
public enum BuildTimeEstimator {
    /// Bases per BAM byte (30x human: about 100 Gbp in 70 GB).
    public static let basesPerBAMByte = 1.4

    public static func gigabases(reads: Int, readLength: Int) -> Double { Double(reads) * Double(readLength) / 1e9 }
    public static func gigabases(bamBytes: Int64) -> Double { Double(bamBytes) * basesPerBAMByte / 1e9 }
}
