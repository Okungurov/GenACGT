import Foundation

/// How long a BAM-to-CRAM takes on this Mac, learned from its own runs: each step's seconds per gigabyte of BAM, kept
/// as a running average in the app's preferences. Until a run has measured a step, a rough default says so.
public enum CRAMSpeed {
    public static let convertTitle = "Convert to CRAM with the reference embedded"
    public static let compareTitle = "Compare every read, piece by piece"
    /// The steps the estimate adds up, with their defaults (seconds per GB of BAM) until this Mac has measured them:
    /// a 51 GB 30x BAM converted in 75 s and counted in 29 s (BAM) and 15 s (CRAM) on an M5 Pro; the comparison is
    /// compared in 191 s (230 pieces in parallel, the unplaced reads by a filter).
    public static let defaults: [(title: String, seconds: Double)] = [
        (convertTitle, 1.5), ("Count the BAM's reads", 0.6), ("Count the CRAM's reads", 0.3), (compareTitle, 3.8),
    ]

    private static func key(_ title: String) -> String { "cram.speed.\(title)" }

    /// Seconds per GB of BAM for a step: this Mac's measurement, else the default.
    public static func secondsPerGB(_ title: String) -> Double {
        let measured = UserDefaults.standard.double(forKey: key(title))
        return measured > 0 ? measured : (defaults.first { $0.title == title }?.seconds ?? 2)
    }

    /// Whether this Mac has measured the conversion (the estimate then says it is measured, not guessed).
    public static var measured: Bool { UserDefaults.standard.double(forKey: key(convertTitle)) > 0 }

    /// Keeps a step's measurement: the new one weighs as much as the average so far, so one odd run does not decide.
    public static func record(_ title: String, seconds: Double, gigabytes gb: Double) {
        guard defaults.contains(where: { $0.title == title }), gb >= 0.5, seconds > 0 else { return }
        let rate = seconds / gb
        let old = UserDefaults.standard.double(forKey: key(title))
        UserDefaults.standard.set(old > 0 ? (old + rate) / 2 : rate, forKey: key(title))
    }

    /// The time a CRAM of a BAM this size takes: the sum of its steps, in minutes.
    public static func estimate(bytes: Int64) -> String {
        let gb = Double(bytes) / 1e9
        let seconds = defaults.map { secondsPerGB($0.title) * gb }.reduce(0, +)
        let m = max(1, Int((seconds / 60).rounded()))
        return m < 90 ? "about \(m) min" : String(format: "about %.1f h", Double(m) / 60)
    }
}
