import Foundation

/// The time left a run shows: generous at first, then shorter as the run goes (6 December 2026, the person's rule: better
/// to promise more and finish early than to promise less and keep adding). The estimate itself (`ProgressEstimator`) is
/// the best guess, too short as often as too long; this rule puts a margin on it that melts as the run goes, and the time
/// shown only counts down: a new estimate below it brings it down, one above it is ignored while the margin already
/// covers it, and it rises only when the run is slower than even the margin allowed.
public final class CautiousTimeLeft: @unchecked Sendable {
    /// The margin at the start, on a run's whole estimate: 10% (30% until 19 December 2026, when the person saw 2 h for a
    /// build of 1 h 45 min and judged a first time that much too long as bad as one too short: a person with one kit gives up).
    /// The measured step rates the app now ships for whole builds (BundledResources/speedbook/stepspeeds.json) make the
    /// estimate itself close; builds on a kit of a size not yet timed were off by up to about a quarter before them.
    public static let startMargin = 0.1

    /// The estimate with the margin the run's progress still leaves: 10% at the start, none at the end.
    public static func padded(_ seconds: TimeInterval, fraction: Double) -> TimeInterval {
        seconds * (1 + startMargin * (1 - min(1, max(0, fraction))))
    }

    private let lock = NSLock()
    private var last: (date: Date, shown: TimeInterval)?

    public init() {}

    /// The time to show at `date` for an estimate of `seconds` left with `fraction` of the run done (nil while unknown).
    public func shown(_ seconds: TimeInterval?, fraction: Double, at date: Date) -> TimeInterval? {
        guard let seconds else { return last.map { max(0, $0.shown - date.timeIntervalSince($0.date)) } }
        let padded = Self.padded(seconds, fraction: fraction)
        lock.lock()
        defer { lock.unlock() }
        guard let last else {
            self.last = (date, padded)
            return padded
        }
        // Views ask at their own moments: an earlier moment than the last one changes nothing.
        guard date >= last.date else { return max(0, last.shown - date.timeIntervalSince(last.date)) }
        let countdown = max(0, last.shown - date.timeIntervalSince(last.date))
        let value: TimeInterval
        if padded <= countdown { value = padded }            // better than shown: shorten
        else if seconds <= countdown { value = countdown }   // within the margin: keep counting down
        else { value = padded }                              // slower than the margin allowed: say so, with a margin again
        self.last = (date, value)
        return value
    }
}
