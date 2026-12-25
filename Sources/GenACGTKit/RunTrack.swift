import Foundation

/// A run as one line, for the Live Activity (22 December 2026, the person: the steps' track and the ACGT bar said the same
/// thing twice, and the steps stood evenly though GenACGT knows how much of the run each takes). The line is the run's
/// time: each step's stop stands where the step starts, so a step that takes most of the run has most of the line, and the
/// lit part reaches a stop exactly when its step begins.
public struct RunTrack: Sendable, Equatable {
    public struct Step: Sendable {
        public var title: String
        public var weight: Double
        /// Seconds per weight unit this Mac has measured for it, nil when not timed yet.
        public var learned: Double?
        public init(title: String, weight: Double, learned: Double? = nil) {
            self.title = title
            self.weight = weight
            self.learned = learned
        }
    }

    /// The steps in short words, those that take time, neighbours of the same word as one.
    public var stops: [String] = []
    /// Where each stop stands, 0…1.
    public var shares: [Double] = []
    /// The stop the run is at.
    public var index = 0
    /// How far the line is lit, 0…1.
    public var fraction = 0.0

    /// The least of the line a stop gets, so that two dots never lie on each other.
    static let least = 0.04

    /// `stepFraction`: the current step's own progress; when it tells none, its time against what it took before.
    public init(_ steps: [Step], at current: Int, stepFraction: Double?, stepElapsed: TimeInterval = 0) {
        // Seconds expected: the step's own rate, else the mean of the rates known. Nothing the run measures as it goes
        // counts, so the stops never move.
        let timed = steps.filter { $0.weight > 0 && ($0.learned ?? 0) > 0 }
        let weight = timed.reduce(0) { $0 + $1.weight }
        let mean = weight > 0 ? timed.reduce(0) { $0 + $1.weight * ($1.learned ?? 0) } / weight : 1
        let seconds = steps.map { step in
            max(0, step.weight) * (step.learned.flatMap { $0 > 0 ? $0 : nil } ?? mean)
        }
        var stopOf: [Int] = []
        var lengths: [Double] = []
        for (step, time) in zip(steps, seconds) {
            if time > 0 {
                let word = Self.word(step.title)
                if stops.last != word { stops.append(word); lengths.append(0) }
                lengths[lengths.count - 1] += time
            }
            stopOf.append(stops.count - 1)
        }
        guard !stops.isEmpty else { return }

        let total = lengths.reduce(0, +)
        let least = min(Self.least, 1 / Double(stops.count))
        var widths = lengths.map { $0 / total }
        // What the short ones are given comes from the others, by how much each has over the least.
        let over = widths.reduce(0) { $0 + max(0, $1 - least) }
        let room = 1 - least * Double(stops.count)
        widths = widths.map { least + (over > 0 ? max(0, $0 - least) / over * room : 0) }
        var x = 0.0
        for width in widths { shares.append(x); x += width }

        guard current < steps.count else { index = stops.count - 1; fraction = 1; return }
        guard current >= 0 else { return }
        // A step without a weight stands at the end of the one before it.
        let stop = max(0, stopOf[current])
        index = stop
        let before = steps.indices.filter { $0 < current && stopOf[$0] == stop }.reduce(0) { $0 + seconds[$1] }
        var own = stepFraction ?? 0
        if stepFraction == nil, seconds[current] > 0, (steps[current].learned ?? 0) > 0 { own = min(0.95, stepElapsed / seconds[current]) }
        if !own.isFinite { own = 0 }
        let done = min(1, (before + seconds[current] * min(1, max(0, own))) / lengths[stop])
        fraction = min(1, shares[stop] + widths[stop] * done)
    }

    /// A step's title in a word: "Align with minibwa" → "align", "Sort and mark duplicates" → "sort".
    static func word(_ title: String) -> String {
        let word = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? title
        return String(word.lowercased().prefix(9))
    }
}
