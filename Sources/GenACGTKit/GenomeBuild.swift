import Foundation

/// A contig name and length, from a BAM @SQ line, a .fai, or FASTA headers.
public struct Contig: Sendable, Equatable, Hashable {
    public var name: String
    public var length: Int
    public init(name: String, length: Int) {
        self.name = name
        self.length = length
    }
}

/// Human reference assemblies GenACGT recognizes.
public enum GenomeBuild: String, Sendable, CaseIterable, Codable {
    case ncbi36 = "NCBI36"
    case grch37 = "GRCh37"
    case grch38 = "GRCh38"
    case t2t = "T2T-CHM13"

    /// The build in a caption: just "T2T" for T2T-CHM13.
    public var short: String { self == .t2t ? "T2T" : rawValue }

    public var title: String {
        switch self {
        case .ncbi36: "NCBI36 (hg18)"
        case .grch37: "GRCh37 (hg19)"
        case .grch38: "GRCh38 (hg38)"
        case .t2t: "T2T-CHM13"
        }
    }

    /// Lengths of chromosomes 1, X, and Y that tell the builds apart.
    static let signatures: [GenomeBuild: [String: Int]] = [
        .ncbi36: ["1": 247_249_719, "X": 154_913_754, "Y": 57_772_954],
        .grch37: ["1": 249_250_621, "X": 155_270_560, "Y": 59_373_566],
        .grch38: ["1": 248_956_422, "X": 156_040_895, "Y": 57_227_415],
        .t2t: ["1": 248_387_328, "X": 154_259_566, "Y": 62_460_029],
    ]

    /// Pseudo-autosomal regions on X and the full Y and MT, 1-based inclusive,
    /// for the bcftools ploidy file. Same numbers bcftools ships for GRCh37/GRCh38.
    public var haploidRegions: (xNonPAR: [ClosedRange<Int>], y: ClosedRange<Int>, mt: ClosedRange<Int>) {
        switch self {
        case .grch37, .ncbi36:
            ([1...60_000, 2_699_521...154_931_043], 1...59_373_566, 1...16_569)
        case .grch38:
            ([1...9_999, 2_781_480...155_701_381], 1...57_227_415, 1...16_569)
        case .t2t:
            ([2_394_411...153_925_834], 1...62_460_029, 1...16_569)
        }
    }
}

/// How contigs are named: "chr1" (UCSC) or "1" (Ensembl/NCBI).
public enum ContigNaming: String, Sendable, Codable {
    case ucsc, ensembl, mixed, unknown

    public var example: String {
        switch self {
        case .ucsc: "chr1"
        case .ensembl: "1"
        case .mixed: "chr1 and 1"
        case .unknown: "other names"
        }
    }
}

/// What a set of contigs says about the reference it came from.
public struct BuildIdentity: Sendable, Equatable {
    public var build: GenomeBuild?
    public var naming: ContigNaming
    /// hg19 rather than b37/GRCh37: UCSC names and the 16,571 bp chrM.
    public var isHg19: Bool
    /// Extra sequence sets: "hs37d5 decoy", "ALT contigs", "HLA contigs", "decoys", "EBV".
    public var extras: [String]
    public var primaryContigs: Int
    public var totalContigs: Int
    /// Mitochondrial contig length (16,569 rCRS or 16,571 Yoruba).
    public var mitochondrionLength: Int?

    /// "GRCh38 (hg38) · chr1 names · ALT contigs"
    public var summary: String {
        var parts = [isHg19 ? "hg19" : (build?.title ?? "Unknown build")]
        parts.append("\(naming.example) names")
        parts += extras
        return parts.joined(separator: " · ")
    }
}

public enum BuildDetector {
    /// Strips "chr" and maps M to MT: "chrM" -> "MT", "chr1" -> "1".
    public static func canonical(_ name: String) -> String {
        var core = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        if core == "M" { core = "MT" }
        return core
    }

    /// A chip's raw-data chromosome: AncestryDNA numbers X, Y, the pseudo-autosomal X/Y, and MT as 23, 24, 25, 26
    /// (25 and XY are read as X, where the probes sit); else as `canonical`.
    public static func chipChromosome(_ name: String) -> String {
        switch name.uppercased() {
        case "23", "25", "XY": "X"
        case "24": "Y"
        case "26", "M": "MT"
        default: canonical(name)
        }
    }

    public static let primary: Set<String> = Set((1...22).map(String.init) + ["X", "Y", "MT"])
    /// 1–22, X, Y, MT in karyotype order.
    public static let primaryOrder: [String] = (1...22).map(String.init) + ["X", "Y", "MT"]
    /// Each of `primaryOrder`'s names with its place, made once (views sort a file's chromosomes at every redraw).
    public static let primaryRank: [String: Int] = Dictionary(uniqueKeysWithValues: primaryOrder.enumerated().map { ($1, $0) })

    public static func identify(_ contigs: [Contig]) -> BuildIdentity {
        var byCanonical: [String: Contig] = [:]
        for contig in contigs where primary.contains(canonical(contig.name)) {
            byCanonical[canonical(contig.name)] = byCanonical[canonical(contig.name)] ?? contig
        }

        var build: GenomeBuild?
        var bestScore = 0
        for (candidate, signature) in GenomeBuild.signatures {
            let score = signature.filter { byCanonical[$0.key]?.length == $0.value }.count
            if score > bestScore {
                bestScore = score
                build = candidate
            }
        }

        let primaryNames = byCanonical.values.map(\.name)
        let ucsc = primaryNames.filter { $0.hasPrefix("chr") }.count
        let naming: ContigNaming = primaryNames.isEmpty ? .unknown
            : ucsc == primaryNames.count ? .ucsc
            : ucsc == 0 ? .ensembl : .mixed

        let mt = byCanonical["MT"]?.length
        let names = contigs.map(\.name)
        var extras: [String] = []
        if names.contains("hs37d5") { extras.append("hs37d5 decoy") }
        if names.contains(where: { $0.hasSuffix("_alt") }) { extras.append("ALT contigs") }
        if names.contains(where: { $0.hasPrefix("HLA-") }) { extras.append("HLA contigs") }
        if names.contains(where: { $0.hasSuffix("_decoy") }) { extras.append("decoys") }
        if names.contains(where: { $0 == "chrEBV" || $0 == "NC_007605" }) { extras.append("EBV") }

        return BuildIdentity(
            build: build,
            naming: naming,
            isHg19: build == .grch37 && naming == .ucsc && mt == 16_571,
            extras: extras,
            primaryContigs: byCanonical.count,
            totalContigs: contigs.count,
            mitochondrionLength: mt
        )
    }

    /// The name a canonical contig ("1", "MT") has among these contigs, if any.
    public static func name(for canonicalName: String, in contigs: [Contig]) -> String? {
        contigs.first { canonical($0.name) == canonicalName }?.name
    }
}

/// Contigs of a FASTA index (.fai).
public enum FastaIndex {
    public static func read(_ fai: URL) -> [Contig]? {
        guard let text = try? String(contentsOf: fai, encoding: .utf8) else { return nil }
        return parse(text)
    }

    public static func parse(_ text: String) -> [Contig] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t")
            guard fields.count >= 2, let length = Int(fields[1]) else { return nil }
            return Contig(name: String(fields[0]), length: length)
        }
    }
}
