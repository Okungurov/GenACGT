import Foundation

/// What a message to the person's phone says about a run, and when one is sent (a pure rule: no sending here). The app
/// sends it through Messages to the number or Apple ID the person gave (Settings › General › Phone), never anywhere else.
public struct PhoneUpdates: Sendable, Equatable {
    /// The last quarter (0…3) a message went out for.
    public private(set) var lastQuarter = 0
    private var lastFraction: Double
    private var lastMoveAt: Date
    private var stallSent = false
    /// Whether the message that a run started has gone out: it carries the time, so it waits until the time is known.
    private var startSent = false
    /// When the run started, and whether it is a short one: under `shortRun` in all, it gets no start or quarter messages,
    /// only the one at its end with how long it took (20 December 2026, the person's rule). A failure is always told at once.
    private let startedAt: Date
    private var short = false
    public static let shortRun: TimeInterval = 5 * 60
    /// Seconds without progress before the run is said to stand still.
    public let stallAfter: TimeInterval
    /// The zone the time of readiness is told in (the person's own).
    public let timeZone: TimeZone

    public init(now: Date = .now, fraction: Double = 0, stallAfter: TimeInterval = 30 * 60, timeZone: TimeZone = .current) {
        self.timeZone = timeZone
        startedAt = now
        lastFraction = fraction
        lastMoveAt = now
        lastQuarter = Int(fraction * 4)
        self.stallAfter = stallAfter
    }

    /// The message for this moment, or nil. Called every few seconds while the run goes and is not paused.
    public mutating func tick(title: String, fraction: Double, remaining: TimeInterval?, now: Date = .now) -> String? {
        if fraction > lastFraction + 0.001 {
            lastFraction = fraction
            lastMoveAt = now
            stallSent = false
        }
        // Started, said once, with its time: a message that says "time not known yet" tells nothing.
        if !startSent, let remaining {
            startSent = true
            if now.timeIntervalSince(startedAt) + remaining < Self.shortRun { short = true; return nil }
            return "Started: \(title). Ready \(Self.readyAt(remaining, now: now, in: timeZone)) (about \(Self.duration(remaining))). Best to keep the Mac free until then. Next message at every quarter, and when it is done."
        }
        let quarter = Int(min(fraction, 0.999) * 4)
        if quarter > lastQuarter, short { lastQuarter = quarter }
        if quarter > lastQuarter {
            lastQuarter = quarter
            return "\(title): \(quarter * 25)%" + (remaining.map { ", ready \(Self.readyAt($0, now: now, in: timeZone)) (about \(Self.duration($0)) left)" } ?? "")
        }
        if !stallSent, now.timeIntervalSince(lastMoveAt) >= stallAfter {
            stallSent = true
            return "\(title) has not moved for \(Self.duration(now.timeIntervalSince(lastMoveAt))) (\(Int(fraction * 100))%). The Mac may be asleep or the step stuck."
        }
        return nil
    }

    public static func finished(_ title: String, status: RunRecord.Status, elapsed: TimeInterval, failure: String?) -> String {
        switch status {
        case .succeeded: "Done: \(title), \(duration(elapsed))"
        case .cancelled: "Cancelled: \(title)"
        default: "Failed: \(title)" + (failure.map { ". \($0)" } ?? "")
        }
    }

    /// What a run makes, said first in every message (20 December 2026, the person's wish: the phone says whether GenACGT is
    /// making a BAM, a CRAM or something else): "BAM", "CRAM", "FASTQ"…
    public static func product(_ kind: RunKind) -> String {
        switch kind {
        case .align, .alignT2T, .merge, .reheader: "BAM"
        case .cram: "CRAM"
        case .unalign, .repair, .extract: "FASTQ"
        case .export: "VCF and microarray files"
        case .yfull: "haplogroup data"
        case .health: "Health Report"
        case .index: "index"
        case .prepare, .pack: "reference"
        }
    }

    /// The words every message names the run by (20 December 2026, the person's wording): GenACGT, what it makes and on
    /// which build ("38", "T2T", as the app's tags say), the kit, the run's title:
    /// "GenACGT makes a BAM on 38 · DN123456 · Build GRCh38 with minibwa".
    public static func label(kind: RunKind, kit: String?, title: String, build: String? = nil) -> String {
        // Plain words (20 December 2026, the person's): "GenACGT: Make 38 BAM".
        let what = "GenACGT: Make " + (build.map { "\($0) " } ?? "") + product(kind)
        return ([what] + [kit, title].compactMap { $0 }).joined(separator: " · ")
    }

    /// "around 20:45", "around 02:10 tomorrow", "around 02:10 on Thursday": when a run that has `remaining` seconds left will be ready.
    public static func readyAt(_ remaining: TimeInterval, now: Date = .now, in zone: TimeZone = .current) -> String {
        let end = now.addingTimeInterval(remaining)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let time = String(format: "%02d:%02d", calendar.component(.hour, from: end), calendar.component(.minute, from: end))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day ?? 0
        switch days {
        case 0: return "around \(time)"
        case 1: return "around \(time) tomorrow"
        default:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.timeZone = zone
            formatter.dateFormat = "EEEE"
            return "around \(time) on \(formatter.string(from: end))"
        }
    }

    /// "1 h 30 min", "42 min", "50 s".
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 90 { return "\(total) s" }
        let minutes = (total + 30) / 60
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
