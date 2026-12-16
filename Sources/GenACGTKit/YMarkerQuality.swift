import Foundation

/// Quality of the Y's markers (14 December 2026, the person's wish, after Valery Metov's per-locus quality reference): no
/// score, a status with its reasons, as his design has it. Two levels.
///
/// The list: markers that mislead whatever kit reads them, set aside per build with the reason
/// (BundledResources/ymarkers/quality.tsv, made by tools/ymarkers/build_quality.py from the kept readings of men and from
/// women's genomes; docs/YQUALITY.md). POLARITY: the list's alleles do not fit the tree there (derived in most men off the
/// branch, or ancestral in most men on it: A00, A0-T, IJ's PF35xx, which led an N man into IJ). FEMALE_READS: women read
/// it, so its reads come from X or an autosome. TWO_ALLELES: a man reads two bases, a paralog. MULTICOPY: 2.5 times the
/// man's Y depth, copies gathering there.
///
/// The site in one kit: a marker counts in the walk only when 3 reads or more show A, C, G, or T there with 90% one base
/// (deletions against it, `PileupCall.called`); 1 or 2 reads are kept for review, not counted, unless the whole Y is read
/// thinly (a low pass or ancient kit, `isThin`), where they are all there is. Valery's own gate is 10 reads; this
/// compromise keeps low pass kits callable (the person's choice, 14 December 2026).
public struct YMarkerQuality: Sendable {
    public enum Reason: String, CaseIterable, Sendable, Codable {
        case polarity = "POLARITY", femaleReads = "FEMALE_READS", twoAlleles = "TWO_ALLELES", multicopy = "MULTICOPY"

        public var words: String {
            switch self {
            case .polarity: "alleles that do not fit the tree"
            case .femaleReads: "read in women too"
            case .twoAlleles: "two alleles in a man"
            case .multicopy: "copies elsewhere on Y"
            }
        }
    }

    /// Reads a counted site needs on a Y read at depth; a thin Y counts every site it read.
    public static let minReads = 3
    /// A Y whose median depth over the markers it read is under this is thin: low pass, ancient, a chip-like depth.
    public static let thinDepth = 4

    /// Off: the rules before it (every marker, one read a site), for the checks that compare the two.
    @TaskLocal static var isOff = false

    /// build → "position|ancestral|derived" → reasons.
    var aside: [String: [String: [Reason]]]

    public init(aside: [String: [String: [Reason]]] = [:]) { self.aside = aside }

    /// How many markers the list sets aside in a build.
    public func count(build: String) -> Int { aside[build]?.count ?? 0 }

    /// The list in a BundledResources folder (beside haplogroups/), or none when that copy carries none: nothing set aside.
    public static func url(besideHaplogroups data: URL) -> URL {
        data.deletingLastPathComponent().appending(path: "ymarkers/quality.tsv")
    }

    public static func load(_ url: URL) -> YMarkerQuality {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return YMarkerQuality() }
        return parse(text)
    }

    public static func parse(_ text: String) -> YMarkerQuality {
        var aside: [String: [String: [Reason]]] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 6, Int(f[1]) != nil else { continue }
            let reasons = f[5].split(separator: ",").compactMap { Reason(rawValue: String($0)) }
            guard !reasons.isEmpty else { continue }
            aside[String(f[0]), default: [:]]["\(f[1])|\(f[2])|\(f[3])"] = reasons
        }
        return YMarkerQuality(aside: aside)
    }

    /// Why this marker is set aside in this build; empty: it counts.
    public func reasons(_ marker: YFullMarker, build: String) -> [Reason] {
        aside[build]?["\(marker.position)|\(marker.ancestral)|\(marker.derived)"] ?? []
    }

    /// The markers that count, and how many were set aside for each reason.
    public func screen(_ markers: [YFullMarker], build: String) -> (kept: [YFullMarker], setAside: [Reason: Int]) {
        guard !Self.isOff, let list = aside[build], !list.isEmpty else { return (markers, [:]) }
        var kept: [YFullMarker] = [], setAside: [Reason: Int] = [:]
        kept.reserveCapacity(markers.count)
        for marker in markers {
            if let reasons = list["\(marker.position)|\(marker.ancestral)|\(marker.derived)"], let first = reasons.first {
                setAside[first, default: 0] += 1
            } else {
                kept.append(marker)
            }
        }
        return (kept, setAside)
    }

    /// The Y read thinly: the median of A, C, G, T reads over the markers read at all is under `thinDepth`.
    public static func isThin(_ pileup: [Int: PileupCall]) -> Bool {
        let depths = pileup.values.map(\.informative).filter { $0 > 0 }.sorted()
        guard !depths.isEmpty else { return true }
        return depths[depths.count / 2] < thinDepth
    }

    /// Reads a site needs to count in this kit.
    public static func minReads(for pileup: [Int: PileupCall]) -> Int { isOff || isThin(pileup) ? 1 : minReads }
}
