import Foundation

/// A chip test's genotypes in another chip's file: Genotek's VCF (hg19, GT only, about 630,000 sites) written as 23andMe v5 raw
/// data, the file GEDmatch, MyHeritage, and FTDNA take. The positions are the same build (hg19 is GRCh37 for chromosomes 1–22, X, Y),
/// so each of 23andMe v5's SNPs takes the genotype the VCF holds at its position, and is "--" where the VCF has none. The
/// mitochondrion is the one place that differs: Genotek's chrM is hg19's Yoruba sequence, 2 bases longer than rCRS, which
/// 23andMe's positions follow (`ChipTest.rCRSPosition`).
public enum ChipConverter {
    public struct Calls: Sendable {
        public var genotypes: [String: String] = [:]
        public var sites = 0
        public var yCalled = 0
        /// A man has haploid Y calls; a Genotek VCF of a woman has none (or a handful of stray ones).
        public var sex: ChromosomalSex { yCalled >= 50 ? .male : .female }
    }

    /// Every genotype of a chip VCF, keyed "chromosome:position" in 23andMe's names and positions.
    public static func calls(vcf text: String) -> Calls {
        var result = Calls()
        let hg19 = text.prefix(4_000).lowercased().contains("reference=hg19")
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, let position = Int(f[1]) else { continue }
            let chrom = BuildDetector.canonical(String(f[0]))
            let gt = f[9].split(separator: ":").first.map(String.init) ?? "."
            let genotype = MicroarrayExport.genotype(ref: String(f[3]), alt: String(f[4]), gt: gt, depth: nil)
            result.sites += 1
            let place = chrom == "MT" && hg19 ? ChipTest.rCRSPosition(hg19: position) : position
            if genotype != "--" {
                result.genotypes["\(chrom):\(place)"] = genotype
                if chrom == "Y" { result.yCalled += 1 }
            }
        }
        return result
    }

    /// The 23andMe v5 file made from a chip VCF, with 23andMe v5's SNP list (`panel`, GRCh37).
    public static func twentyThreeAndMeV5(fromVCF text: String, panel: SNPPanel, source: String, date: Date = .now)
        -> (text: String, summary: ExportSummary, vcfSites: Int)? {
        guard panel.build == .grch37 else { return nil }
        let calls = calls(vcf: text)
        guard calls.sites > 0, let manifest = panel.manifest(for: .grch37, chain: nil)?.manifest else { return nil }
        let origin = [
            "# Genotypes were converted from \(source), a chip test's VCF,",
            "# onto 23andMe v5's \(manifest.sites.count.formatted()) SNP positions. No-calls and positions the VCF does not hold are '--'.",
        ]
        let out = MicroarrayExport.render(manifest: manifest, calls: calls.genotypes, sex: calls.sex, format: .twentyThreeAndMeV5,
                                          source: source, origin: origin, date: date)
        return (out.text, out.summary, calls.sites)
    }
}
