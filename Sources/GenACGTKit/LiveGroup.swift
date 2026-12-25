import Foundation

/// The groups GenACGT's work falls into, each with its own rules in the Live Activity (22 December 2026, the person: "look
/// at what activity we can show, maybe split it into groups, with rules for each"). The card is one, so every group has the
/// same places; the rules say what stands in them, how the strand flows, and how long the end is shown.
///
/// - make: what leaves a file behind (a build, an export, a CRAM, FASTQ, an index). The steps are stops on the bar.
/// - read: what leaves an answer behind (statistics, haplogroups, MD5, health). The end shows the answer.
/// - move: bytes on their way (downloads, the archive). From and to under the bar, the rate under the name.
/// - service: GenACGT's own upkeep (the speed test, a new YFull tree). Gone the moment it ends.
public enum LiveGroup: String, Sendable, Codable, CaseIterable {
    case make, read, move, service

    /// Active's kind ("Run", "Download", …) and, for a run, what kind of run.
    public init(kind: String, run: RunKind? = nil) {
        switch kind {
        case "Run", "Paused": self = run == .health ? .read : .make
        case "Download", "Move": self = .move
        case "Speed test": self = .service
        default: self = .read
        }
    }

    /// How long the finished card stays: a file or an answer is news, a download's end hardly, upkeep's end not at all.
    public var staysFor: TimeInterval {
        switch self {
        case .make, .read: 600
        case .move: 60
        case .service: 0
        }
    }

    /// The strand's pace in bases a second: the Mac's load for what computes, an even flow for bytes while they come; `waits`
    /// (paused, no network): at rest. Never slow while it works (22 December 2026, the person: at 1 to 3 "it seems the app
    /// works slowly"; reading the haplogroups loads a few cores of 18 and crept at 1.3).
    public static let slowest = 6.0, fastest = 10.0
    public func pace(cpuLoad: Double, waits: Bool) -> Double {
        if waits { return 0 }
        if self == .move { return 8 }
        return Self.slowest + (Self.fastest - Self.slowest) * min(1, max(0, cpuLoad.isFinite ? cpuLoad : 0))
    }

    /// The card's name for a run ("Make 38 BAM", "Find Y and MT reads") and the pill's one word ("38", "CRAM").
    /// `build`: the reference it writes, as its tag says it ("T2T", "38").
    public static func words(run: RunKind, title: String, build: String?) -> (name: String, short: String) {
        let cram = title.localizedCaseInsensitiveContains("CRAM")
        switch run {
        case .align, .alignT2T, .prepare:
            guard let build, !title.hasPrefix("Prepare ") else { return (title, "Files") }
            return ("Make \(build) \(cram ? "CRAM" : "BAM")", build)
        case .cram: return title.hasPrefix("Check") ? ("Check CRAM", "CRAM") : ("Make \(build.map { $0 + " " } ?? "")CRAM", build ?? "CRAM")
        case .export: return (title, "Export")
        case .extract: return ("Find Y and MT reads", "Y MT")
        case .yfull: return ("Cut Y and MT", "Y MT")
        case .merge: return ("Join lanes", "FASTQ")
        case .unalign: return ("Make FASTQ", "FASTQ")
        case .repair: return ("Fix FASTQ pair", "FASTQ")
        case .pack: return ("Pack FASTQ", "FASTQ")
        case .reheader: return ("Write kit card", "Card")
        case .index: return ("Make index", "Index")
        case .health:
            return title.contains("PharmCAT") ? ("Medicines", "Health") : title.contains("AlphaMissense") ? ("AI predictions", "Health") : ("Health report", "Health")
        }
    }
}
