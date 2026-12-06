import Foundation

/// FTDNA's Big Y raw data download (free, apart from the BAM it sells): variants.vcf (GRCh38, chrY, its own caller
/// "aengine") and regions.bed, the stretches it read and passed. The VCF holds a line at every SNP site FTDNA tests,
/// reference calls (0/0) too, each with its reads per allele (AD), so it is read as the reads at the Y markers: derived
/// and ancestral both, and the Y walks YFull's tree from it as from a BAM.
public enum BigYVCF {
    /// FTDNA's VCF, from its first lines: its caller (##source=aengine) on hg38, with chrY records.
    public static func isBigY(head: String) -> Bool {
        let lines = head.split(whereSeparator: \.isNewline).prefix(400)
        return lines.contains { $0.hasPrefix("##source=aengine") } && lines.contains { $0.hasPrefix("##reference=") && $0.contains("hg38") }
    }

    /// Whether the file is FTDNA's Big Y VCF (its first 64 KB read).
    public static func isBigY(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "vcf", let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 65_536)) ?? Data()
        return isBigY(head: String(decoding: data, as: UTF8.self))
    }

    /// The reads at every chrY SNP line, as a pileup gives them (A, C, G, T): AD's counts on REF and each ALT.
    /// A line without AD counts its genotype's allele once per DP read. Indels and other contigs are left out.
    public static func pileup(_ text: String) -> [Int: PileupCall] {
        var calls: [Int: PileupCall] = [:]
        let bases = Array("ACGT")
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("chrY\t") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, let position = Int(f[1]) else { continue }
            let alleles = [String(f[3])] + f[4].split(separator: ",").map(String.init)
            guard alleles.allSatisfy({ $0.count == 1 }) else { continue }
            let keys = f[8].split(separator: ":"), values = f[9].split(separator: ":", omittingEmptySubsequences: false)
            func value(_ key: String) -> Substring? { keys.firstIndex(of: Substring(key)).flatMap { $0 < values.count ? values[$0] : nil } }
            var counts = [0, 0, 0, 0]
            if let ad = value("AD")?.split(separator: ",").compactMap({ Int($0) }), ad.count == alleles.count {
                for (allele, n) in zip(alleles, ad) {
                    if let i = bases.firstIndex(of: Character(allele.uppercased())) { counts[i] += n }
                }
            } else if let gt = value("GT")?.split(whereSeparator: { "/|".contains($0) }).first.flatMap({ Int($0) }), gt < alleles.count,
                      let i = bases.firstIndex(of: Character(alleles[gt].uppercased())) {
                counts[i] = max(1, Int(value("DP") ?? "") ?? 1)
            }
            let depth = counts.reduce(0, +)
            guard depth > 0 else { continue }
            calls[position] = PileupCall(depth: depth, counts: counts)
        }
        return calls
    }

    /// Big Y-700 reads about 15 Mb of Y and passes it; Big Y-500 (to 2018) about 10–12 Mb. Without the BAM (whose read
    /// length tells: 150 bp for Y-700, 100 bp before) the BED's total is the sign. A first guess: no Big Y-500 checked yet.
    public static let bigY700Bases = 13_500_000

    public static func test(regionBases: Int?) -> String {
        guard let bases = regionBases, bases > 0 else { return "Big Y" }
        return bases >= bigY700Bases ? "Big Y-700" : "Big Y-500"
    }

    /// regions.bed's total: the bases of Y FTDNA read and passed.
    public static func regionBases(_ bed: String) -> Int {
        bed.split(whereSeparator: \.isNewline).reduce(0) { sum, line in
            let f = line.split(separator: "\t")
            guard f.count >= 3, let start = Int(f[1]), let end = Int(f[2]) else { return sum }
            return sum + max(0, end - start)
        }
    }
}

extension HaplogroupFinder {
    /// The Y of FTDNA's Big Y VCF: its reads at the markers, on GRCh38, walked as a BAM's would be.
    @concurrent
    public static func findY(bigYVCF url: URL, data: URL, yfull: YFullData? = nil, chip: ChipPanel? = nil) async throws -> YCalls {
        let text = try String(contentsOf: url, encoding: .utf8)
        let pileup = BigYVCF.pileup(text)
        return try callY(build: .grch38, data: data, yfull: yfull, chip: chip) { _ in pileup }
    }
}
