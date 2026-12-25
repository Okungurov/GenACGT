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

    /// Lengths of chromosomes 1–22, X, and Y in each build. A chromosome's length is no other build's, so a file of one
    /// chromosome tells its build too (25 December 2026; until then 1, X, and Y alone).
    static let signatures: [GenomeBuild: [String: Int]] = [
        .ncbi36: lengths([
            247_249_719, 242_951_149, 199_501_827, 191_273_063, 180_857_866, 170_899_992, 158_821_424, 146_274_826,
            140_273_252, 135_374_737, 134_452_384, 132_349_534, 114_142_980, 106_368_585, 100_338_915, 88_827_254,
            78_774_742, 76_117_153, 63_811_651, 62_435_964, 46_944_323, 49_691_432, 154_913_754, 57_772_954,
        ]),
        .grch37: lengths([
            249_250_621, 243_199_373, 198_022_430, 191_154_276, 180_915_260, 171_115_067, 159_138_663, 146_364_022,
            141_213_431, 135_534_747, 135_006_516, 133_851_895, 115_169_878, 107_349_540, 102_531_392, 90_354_753,
            81_195_210, 78_077_248, 59_128_983, 63_025_520, 48_129_895, 51_304_566, 155_270_560, 59_373_566,
        ]),
        .grch38: lengths([
            248_956_422, 242_193_529, 198_295_559, 190_214_555, 181_538_259, 170_805_979, 159_345_973, 145_138_636,
            138_394_717, 133_797_422, 135_086_622, 133_275_309, 114_364_328, 107_043_718, 101_991_189, 90_338_345,
            83_257_441, 80_373_285, 58_617_616, 64_444_167, 46_709_983, 50_818_468, 156_040_895, 57_227_415,
        ]),
        .t2t: lengths([
            248_387_328, 242_696_752, 201_105_948, 193_574_945, 182_045_439, 172_126_628, 160_567_428, 146_259_331,
            150_617_247, 134_758_134, 135_127_769, 133_324_548, 113_566_686, 101_161_492, 99_753_195, 96_330_374,
            84_276_897, 80_542_538, 61_707_364, 66_210_255, 45_090_682, 51_324_926, 154_259_566, 62_460_029,
        ]),
    ]

    private static func lengths(_ values: [Int]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: zip((1...22).map(String.init) + ["X", "Y"], values))
    }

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
    /// Strips "chr" and maps M to MT: "chrM" -> "MT", "chr1" -> "1"; "Chr1" and "CHR1" the same, and NCBI's accession of a
    /// chromosome is its name ("NC_000001.11" -> "1").
    public static func canonical(_ name: String) -> String {
        var core = name.hasPrefix("chr") ? String(name.dropFirst(3)) : name
        if core == "M" { core = "MT" }
        // Only a name longer than any chromosome's own can be one of the rare kinds: this runs for every line of a panel.
        if core.utf8.count > 3 { return rare(core) ?? core }
        return core
    }

    private static func rare(_ name: String) -> String? {
        switch name.utf8.first {
        case UInt8(ascii: "C"), UInt8(ascii: "N"), UInt8(ascii: "J"), UInt8(ascii: "g"): break
        default: return nil
        }
        if name.hasPrefix("Chr") || name.hasPrefix("CHR") {
            let core = String(name.dropFirst(3))
            return core == "M" ? "MT" : primary.contains(core) ? core : nil
        }
        return accession(name)
    }

    /// The chromosome an NCBI accession stands for, whatever its version: RefSeq's and GenBank's of GRCh37, GRCh38 (NC_000001,
    /// CM000663) and T2T-CHM13 (NC_060925, CP068277), the mitochondrion's too, alone or in an old "gi|…|ref|NC_000001.10|".
    static func accession(_ name: String) -> String? {
        let whole = name.hasPrefix("gi|") ? name.split(separator: "|").dropFirst(3).first ?? "" : Substring(name)
        let base = whole.prefix { $0 != "." }
        switch base {
        case "NC_012920", "NC_001807", "J01415", "CP068254": return "MT"
        case "CP068255": return "X"
        case "CP086569": return "Y"
        default: break
        }
        func number(after prefix: String, from first: Int) -> String? {
            guard base.hasPrefix(prefix), let value = Int(base.dropFirst(prefix.count)), (0..<24).contains(value - first) else { return nil }
            return primaryOrder[value - first]
        }
        if let name = number(after: "NC_", from: 1) ?? number(after: "NC_", from: 60_925) ?? number(after: "CM", from: 663) { return name }
        // T2T's autosomes count down: CP068277 is chromosome 1, CP068256 chromosome 22.
        guard base.hasPrefix("CP"), let value = Int(base.dropFirst(2)), (68_256...68_277).contains(value) else { return nil }
        return primaryOrder[68_277 - value]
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
        for contig in contigs {
            let name = canonical(contig.name)
            if primary.contains(name), byCanonical[name] == nil { byCanonical[name] = contig }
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

        // Accessions and "Chr1" are other names: no reference of GenACGT's is written with them.
        let primaryNames = byCanonical.values.map(\.name).filter { $0.hasPrefix("chr") || $0 == "M" || primary.contains($0) }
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
