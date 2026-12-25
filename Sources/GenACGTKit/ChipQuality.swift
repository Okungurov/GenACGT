import Foundation

/// Source Health of a chip test: the same checks and uses a genome gets (KitQuality), from its raw data. A chip reads
/// about 600,000 chosen SNPs: what matters is how many it called, on which build, how evenly, whether one person's
/// DNA reads as one person's (heterozygosity: about 18% of a chip's autosomal SNPs, as 23andMe v5 and MyHeritage read),
/// and what its uploads keep.
public enum ChipQuality {
    public static func report(_ s: ChipTest.Summary, lab: String, isVCF: Bool) -> KitQuality.Report {
        var checks: [KitQuality.Check] = []
        func add(_ id: String, _ title: String, _ value: String, _ verdict: KitQuality.Verdict, _ note: String) {
            checks.append(KitQuality.Check(id: id, title: title, value: value, verdict: verdict, note: note))
        }
        let percent = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(1))

        // SNPs called: a good chip calls 97% and more.
        let rate = s.callRate
        add("called", "SNPs called", "\(s.called.formatted()) of \(s.snps.formatted())", rate >= 0.97 ? .good : rate >= 0.93 ? .fair : .poor,
            rate.formatted(percent) + (rate >= 0.97 ? " called: a good chip." : rate >= 0.93 ? " called: fewer than a good chip gives (97% and up)." : " called: a weak sample (little DNA, or a degraded one)."))

        // The build, by position: what every comparison with another file or a database needs.
        if let matching = s.buildMatching, let compared = s.buildCompared, compared > 0 {
            let share = Double(matching) / Double(compared)
            add("build", "Build", share >= 0.95 ? "GRCh37" : "not GRCh37", share >= 0.95 ? .good : .poor,
                share >= 0.95 ? "\(matching.formatted()) of \(compared.formatted()) positions where 23andMe v5 has them on GRCh37 (hg19): uploads and reports line up."
                : "Only \(matching.formatted()) of \(compared.formatted()) positions are GRCh37’s: the file is on another build (GRCh38 or NCBI36), and comparisons on GRCh37 won’t line up.")
        } else {
            add("build", "Build", "not checked", .unknown, "Too few rsIDs in common with 23andMe v5 to check the build by position.")
        }

        // Which chip, by what it shares with 23andMe v5's 640,000 SNPs.
        if let share = s.panelShare {
            let kind = share >= 0.9 ? "23andMe v5’s SNPs" : share >= 0.5 ? "mostly 23andMe v5’s" : "a different chip’s"
            add("chip", "Chip", "\(lab) · \(share.formatted(.percent.precision(.fractionLength(0)))) of 23andMe v5", .good,
                "It holds \(share.formatted(percent)) of 23andMe v5’s SNPs: \(kind). GEDmatch takes any chip; matches between two chips are read on the SNPs both share, so the more the better.")
        }

        // Every chromosome read: the weakest autosome.
        let autosomes = (s.chromosomes ?? []).filter { Int($0.name) != nil && $0.snps >= 100 }
        if let weakest = autosomes.min(by: { $0.callRate < $1.callRate }) {
            add("even", "Every chromosome", "chr\(weakest.name) lowest, \(weakest.callRate.formatted(percent))",
                weakest.callRate >= 0.95 ? .good : weakest.callRate >= 0.9 ? .fair : .poor,
                weakest.callRate >= 0.95 ? "Every autosome called alike." : "Chromosome \(weakest.name) is called less than the rest: a part of the chip that read poorly, or a stretch the person carries once (a deletion).")
        }

        // One person's DNA: heterozygous autosomal SNPs.
        if let het = s.heterozygosity {
            let verdict: KitQuality.Verdict = (0.12...0.26).contains(het) ? .good : (0.08...0.32).contains(het) ? .fair : .poor
            add("het", "One person", "\(het.formatted(percent)) heterozygous", verdict,
                verdict == .good ? "Heterozygous SNPs as one person’s DNA reads on a chip (about 18%)."
                : het > 0.26 ? "More heterozygous SNPs than one person has: DNA of two people in the sample, or a chip that misread."
                : "Fewer heterozygous SNPs than usual: parents related to each other, or a chip that called one allele only.")
        }

        // Sex from X and Y.
        if let sex = s.sex {
            add("sex", "Sex chromosomes", sex.title, .good,
                (s.ySites == 0 ? "No Y SNPs in the file (the lab leaves them out for a woman)" : "\(s.yCalled.formatted()) of \(s.ySites.formatted()) Y SNPs called")
                + ", \(s.xHeterozygous.formatted()) of \(s.xCalled.formatted()) X SNPs heterozygous.")
        } else {
            add("sex", "Sex chromosomes", "unclear", .fair, "Y and X don’t say one way: \(s.yCalled) of \(s.ySites) Y SNPs called, \(s.xHeterozygous) of \(s.xCalled) X SNPs heterozygous.")
        }

        // Y: a man's Y SNPs (the chip's haplogroup).
        if s.sex != .female, s.ySites > 0 {
            let yRate = Double(s.yCalled) / Double(s.ySites)
            add("y", "Y chromosome", s.y.map { "\($0.branch) · \(s.yCalled.formatted()) SNPs" } ?? "\(s.yCalled.formatted()) SNPs",
                yRate >= 0.9 ? .good : yRate >= 0.5 ? .fair : .poor,
                "\(s.yCalled.formatted()) of \(s.ySites.formatted()) Y SNPs called: the chip's Y haplogroup is its main branch; the deep one needs a genome or Big Y.")
        }

        // The mitochondrion.
        if let sites = s.mtSites, sites > 0 {
            let called = s.mtCalled ?? 0
            add("mt", "Mitochondrion", s.mt.map { "\($0.haplogroup) · \(String(format: "%.2f", $0.quality))" } ?? "\(called) SNPs",
                s.mt.map { $0.quality >= 0.8 ? .good : .fair } ?? .unknown,
                "\(called.formatted()) of \(sites.formatted()) mtDNA SNPs called, \(s.mtVariants.count) differ from rCRS: the main branch is sure, the deepest one may not be.")
        }

        // The file itself: lines that disagree or can't be read.
        let conflicting = s.conflicting ?? 0, unreadable = s.unreadable ?? 0
        let bad = Double(conflicting + unreadable) / Double(max(1, s.snps))
        add("file", "File", conflicting + unreadable == 0 ? "clean" : "\((conflicting + unreadable).formatted()) odd lines", bad < 0.002 ? .good : bad < 0.01 ? .fair : .poor,
            conflicting + unreadable == 0 ? "Every line reads, and no position is read twice two ways."
            : "\(conflicting.formatted()) positions are read twice with different genotypes (two probes disagreeing), \(unreadable.formatted()) genotypes are neither bases nor no-calls. "
                + (bad < 0.002 ? "A few are usual: some positions have two probes." : isVCF ? "" : "Many: often a file converted to another chip’s format (23andMe’s made from Genotek’s, say)."))

        let uses = [
            KitQuality.Use(title: "Genealogy", verdict: rate >= 0.93 ? .good : .fair, note: "Its raw data uploads to GEDmatch, MyHeritage, and FTDNA as it is."),
            KitQuality.Use(title: "mtDNA", verdict: s.mt.map { $0.quality >= 0.8 ? .good : .fair } ?? .unknown, note: "From the chip’s mtDNA SNPs: the main branch is sure, the deepest one may not be."),
            KitQuality.Use(title: "Haplogroup Data", verdict: .poor, note: "YFull and sites like it take a genome (BAM or CRAM), not a chip."),
            KitQuality.Use(title: "Health reports", verdict: .fair, note: "A chip’s calls of rare variants are often wrong: confirm anything important by a genome or a clinical test."),
        ]
        return KitQuality.Report(checks: checks, uses: uses, isFull: true)
    }
}
