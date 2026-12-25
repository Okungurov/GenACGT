import Foundation

/// How many bases a genome's reads have at each quality, every read once: counted by `genacgt-bins split --quals` while a
/// build's reads pass (23 December 2026), so Q30 costs no second reading of the file. On a small lab BAM the same numbers as
/// `samtools stats` (FFQ and LFQ).
public struct BaseQuality: Codable, Sendable, Equatable {
    public var reads: Int64 = 0
    /// Bases of reads kept without their qualities.
    public var missing: Int64 = 0
    /// Bases by quality (Phred).
    public var bases: [Int: Int64] = [:]

    public init(reads: Int64 = 0, missing: Int64 = 0, bases: [Int: Int64] = [:]) {
        (self.reads, self.missing, self.bases) = (reads, missing, bases)
    }

    /// The tool's file: "name TAB number" lines. nil for anything else, a file cut short in its first lines included.
    public init?(_ text: String) {
        var seen: Set<Substring> = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count == 2, let number = Int64(parts[1]), number >= 0, seen.insert(parts[0]).inserted else { return nil }
            switch parts[0] {
            case "reads": reads = number
            case "missing": missing = number
            default:
                guard let quality = Int(parts[0]), (0...255).contains(quality) else { return nil }
                bases[quality] = number
            }
        }
        guard seen.contains("reads"), seen.contains("missing") else { return nil }
    }

    /// All the parts of one build together.
    public static func + (a: BaseQuality, b: BaseQuality) -> BaseQuality {
        BaseQuality(reads: a.reads + b.reads, missing: a.missing + b.missing, bases: a.bases.merging(b.bases, uniquingKeysWith: +))
    }

    /// The bases that have a quality.
    public var total: Int64 { bases.values.reduce(0, +) }

    /// The share of bases at `quality` or better (Q30: one error in a thousand or fewer). nil when no base has a quality.
    public func share(atLeast quality: Int = 30) -> Double? {
        let total = total
        guard total > 0 else { return nil }
        return Double(bases.reduce(0) { $1.key >= quality ? $0 + $1.value : $0 }) / Double(total)
    }
}
