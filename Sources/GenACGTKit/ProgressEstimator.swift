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
    public func estimate(index: Int, stepElapsed: TimeInterval, stepFraction: Double?, completedSeconds: TimeInterval) -> Estimate {
        guard index < weights.count else { return Estimate(step: 0, total: 0, fraction: 1) }
        let totalWeight = max(weights.reduce(0, +), 0.000_1)
        let doneWeight = weights[..<index].reduce(0, +)
        let current = weights[index]

        // Seconds per weight unit: from finished steps, else from the current step's progress.
        var rate: Double?
        var observedHere: Double?
        if doneWeight > 0, completedSeconds > 1 { rate = completedSeconds / doneWeight }
        if let f = stepFraction, f > 0.02, current > 0, stepElapsed > 1 {
            let observed = stepElapsed / (f * current)
            observedHere = observed
            rate = rate.map { ($0 + observed * 2) / 3 } ?? observed
        }

        // A step this Mac has timed before (learned) is measured, not guessed: its own rate, else the run's.
        let known = index < learned.count ? learned[index] : nil
        var stepLeft: TimeInterval?
        if let f = stepFraction, f > 0.02, stepElapsed > 1 {
            stepLeft = stepElapsed / f - stepElapsed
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

/// Time a build takes before it starts: gigabases × the engine's thread-seconds per gigabase
/// ÷ threads. Starts from rough numbers and learns this Mac's real speed from finished runs.
/// Gigabases of a build, from reads or from a BAM's size. Times come from SpeedBook.
public enum BuildTimeEstimator {
    /// Bases per BAM byte (30x human: about 100 Gbp in 70 GB).
    public static let basesPerBAMByte = 1.4

    public static func gigabases(reads: Int, readLength: Int) -> Double { Double(reads) * Double(readLength) / 1e9 }
    public static func gigabases(bamBytes: Int64) -> Double { Double(bamBytes) * basesPerBAMByte / 1e9 }
}
