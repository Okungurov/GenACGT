import Foundation

/// A microarray (chip) test's raw data: not a genome but some 600,000 chosen SNPs, as 23andMe, AncestryDNA,
/// MyHeritage, FTDNA, and Genotek deliver them. What GenACGT reads from it: the lab, the build, how many SNPs were
/// called, the sex (Y calls, X heterozygosity), the mtDNA haplogroup (on YFull's MTree), and a man's Y haplogroup (YFull's tree on
/// the chip's Y SNPs).
public enum ChipTest {
    public struct File: Sendable, Equatable, Codable {
        public var path: String
        /// 23andMe, AncestryDNA, MyHeritage, FTDNA, Genotek.
        public var lab: String
        /// GRCh37, hg19 (Genotek's VCF: chrM is hg19's Yoruba sequence).
        public var build: String?
        public var isVCF: Bool
        public var url: URL { URL(fileURLWithPath: path) }
    }

    public struct Summary: Sendable, Equatable, Codable {
        public var snps: Int
        public var called: Int
        public var callRate: Double { snps == 0 ? 0 : Double(called) / Double(snps) }
        public var yCalled: Int
        public var ySites: Int
        public var xCalled: Int
        public var xHeterozygous: Int
        /// Female when Y is all but uncalled and X has heterozygous sites; male the other way.
        public var sex: ChromosomalSex? {
            if ySites > 50, Double(yCalled) / Double(ySites) > 0.5, xHeterozygous * 100 < max(1, xCalled) { return .male }
            if (ySites == 0 || Double(yCalled) / Double(max(1, ySites)) < 0.1), xHeterozygous * 20 > xCalled { return .female }
            return nil
        }
        /// The mitochondrion against rCRS (haplogrep's notation), and its haplogroup.
        public var mtVariants: [String]
        public var mt: MTHaplogroup?
        /// A man's branch on YFull's tree.
        public var y: YFullHaplogroup? { yfull ?? earlierY?.onYFull }
        public var yfull: YFullHaplogroup?
        /// The name yleaf gave in a summary of version 4 or earlier: shown while the chip's file is not here to be read again.
        var earlierY: YFullHaplogroup.Earlier?

        // Source Health of a chip (ChipQuality), from version 2 on; older summaries are read again.
        public var version: Int? = nil
        // 5 (24 December 2026): the Y on YFull's tree.
        // 4 (14 December 2026): AncestryDNA's 23–26 read as X, Y, X, MT (they were counted as autosomes).
        public static let currentVersion = 5
        /// SNPs and called ones per chromosome ("1"…"22", "X", "Y", "MT").
        public var chromosomes: [Chromosome]? = nil
        public var autosomalCalled: Int? = nil
        public var autosomalHeterozygous: Int? = nil
        /// The same position twice with different genotypes (two probes disagreeing).
        public var conflicting: Int? = nil
        /// Genotypes that are neither bases, insertions and deletions (I, D), nor no-calls.
        public var unreadable: Int? = nil
        public var mtSites: Int? = nil
        public var mtCalled: Int? = nil
        /// The rCRS positions the chip called (version 3 on): its mitochondrion is named from these alone.
        public var mtPositions: [Int]? = nil
        /// Its rsIDs at 23andMe v5's GRCh37 positions, of those compared (the build, by position).
        public var buildMatching: Int? = nil
        public var buildCompared: Int? = nil
        /// Share of 23andMe v5's SNPs (by rsID) the file holds: which chip, and what an upload keeps.
        public var panelShare: Double? = nil

        private enum CodingKeys: String, CodingKey {
            case snps, called, yCalled, ySites, xCalled, xHeterozygous, mtVariants, mt, yfull, earlierY = "y", version, chromosomes, autosomalCalled,
                 autosomalHeterozygous, conflicting, unreadable, mtSites, mtCalled, mtPositions, buildMatching, buildCompared, panelShare
        }

        public struct Chromosome: Sendable, Equatable, Codable {
            public var name: String
            public var snps: Int
            public var called: Int
            public var callRate: Double { snps == 0 ? 0 : Double(called) / Double(snps) }
        }

        /// Read by these rules, and a man's Y on this YFull tree (nil: no tree is downloaded, any will do).
        public func isCurrent(yTree: String?) -> Bool {
            version == Self.currentVersion && (yfull == nil || yTree == nil || yfull?.treeVersion == yTree)
        }
        public var heterozygosity: Double? {
            guard let called = autosomalCalled, let het = autosomalHeterozygous, called > 0 else { return nil }
            return Double(het) / Double(called)
        }
    }

    /// The first lines of a text file tell a chip's raw data (nil for anything else).
    public static func detect(_ url: URL) -> File? {
        let ext = url.pathExtension.lowercased()
        guard ["txt", "csv", "tsv", "vcf"].contains(ext), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self).lowercased()
        let build37 = head.contains("build 37") || head.contains("grch37") ? "GRCh37" : nil
        if head.contains("generated by 23andme") { return File(path: url.path, lab: "23andMe", build: build37, isVCF: false) }
        if head.contains("ancestrydna") { return File(path: url.path, lab: "AncestryDNA", build: build37, isVCF: false) }
        if head.contains("myheritage") { return File(path: url.path, lab: "MyHeritage", build: build37, isVCF: false) }
        if head.hasPrefix("rsid,chromosome,position,result") { return File(path: url.path, lab: "FTDNA", build: "GRCh37", isVCF: false) }
        if head.hasPrefix("##fileformat=vcf"), head.contains("##source=genotek") {
            return File(path: url.path, lab: "Genotek", build: head.contains("reference=hg19") ? "hg19" : nil, isVCF: true)
        }
        return nil
    }

    /// hg19's chrM (Yoruba, NC_001807) onto rCRS: the same to 309, 2 more bases up to rCRS's 3107N, 1 more to 16193,
    /// then 2 more.
    static func rCRSPosition(hg19 p: Int) -> Int {
        p <= 309 ? p : p <= 3108 ? p - 2 : p <= 16193 ? p - 1 : p - 2
    }

    /// Reads every genotype. rCRS is the mitochondrion's sequence (to name its variants); placeY names a man's Y from the
    /// base called at each GRCh37 position.
    public static func summarize(_ file: File, rCRS: String, panel: SNPPanel? = nil, placeY: ([Int: Character]) -> YFullHaplogroup? = { _ in nil }) -> Summary? {
        guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { return nil }
        let rcrs = Array(rCRS.uppercased())
        var snps = 0, called = 0, yCalled = 0, ySites = 0, xCalled = 0, xHet = 0
        var mt: [String] = []
        var mtRead = Set<Int>()
        var yBases: [Int: Character] = [:]
        var perChromosome: [String: (snps: Int, called: Int)] = [:]
        var autoCalled = 0, autoHet = 0, conflicting = 0, unreadable = 0, mtSites = 0, mtCalled = 0
        var seen: [String: String] = [:]
        var rsPositions: [String: (String, Int)] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == "," }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            var chrom: String, position: Int, alleles: [Character]
            if file.isVCF {
                guard f.count >= 10, let p = Int(f[1]) else { continue }
                chrom = BuildDetector.canonical(f[0]); position = p
                let options = [f[3]] + f[4].split(separator: ",").map(String.init)
                let gt = f[9].split(separator: ":").first.map(String.init) ?? "."
                alleles = gt.split(whereSeparator: { $0 == "/" || $0 == "|" }).compactMap { Int($0).flatMap { $0 < options.count ? options[$0] : nil } }
                    .compactMap { $0.count == 1 ? $0.first : nil }
            } else {
                guard f.count >= 4, let p = Int(f[2]) else { continue }
                chrom = BuildDetector.chipChromosome(f[1]); position = p
                let raw = f.count >= 5 && f[3].count == 1 ? f[3] + f[4] : f[3]
                alleles = Array(raw).filter { "ACGT".contains($0) }
                // Neither bases, I/D, nor a no-call ("--", "00"): a broken line.
                if !raw.isEmpty, !["--", "00", "NC", "0", "-"].contains(raw), !raw.allSatisfy({ "ACGTID".contains($0) }) { unreadable += 1 }
                if f[0].hasPrefix("rs") { rsPositions[f[0]] = (chrom, position) }
                let key = "\(chrom):\(position)"
                if let before = seen[key] { if before != raw, !alleles.isEmpty, before != "--" { conflicting += 1 } } else { seen[key] = raw }
            }
            if file.isVCF, f.count > 2, f[2].hasPrefix("rs") { rsPositions[f[2]] = (chrom, position) }
            snps += 1
            perChromosome[chrom, default: (0, 0)].snps += 1
            if chrom == "Y" { ySites += 1 }
            if chrom == "MT" { mtSites += 1 }
            guard !alleles.isEmpty else { continue }
            called += 1
            perChromosome[chrom, default: (0, 0)].called += 1
            if chrom == "MT" { mtCalled += 1 }
            if Int(chrom) != nil {
                autoCalled += 1
                if Set(alleles).count > 1 { autoHet += 1 }
            }
            switch chrom {
            case "Y":
                yCalled += 1
                if let base = alleles.first, alleles.allSatisfy({ $0 == base }) { yBases[position] = base }
            case "X":
                xCalled += 1
                if Set(alleles).count > 1 { xHet += 1 }
            case "MT":
                guard let base = alleles.first else { continue }
                let p = file.isVCF && file.build == "hg19" ? rCRSPosition(hg19: position) : position
                if p >= 1, p <= rcrs.count { mtRead.insert(p) }
                if p >= 1, p <= rcrs.count, base != rcrs[p - 1] { mt.append("\(p)\(base)") }
            default: break
            }
        }
        var summary = Summary(snps: snps, called: called, yCalled: yCalled, ySites: ySites, xCalled: xCalled, xHeterozygous: xHet,
                              mtVariants: mt)
        summary.version = Summary.currentVersion
        let order = (1...22).map(String.init) + ["X", "Y", "MT"]
        summary.chromosomes = perChromosome.map { Summary.Chromosome(name: $0.key, snps: $0.value.snps, called: $0.value.called) }
            .sorted { (order.firstIndex(of: $0.name) ?? 99) < (order.firstIndex(of: $1.name) ?? 99) }
        summary.autosomalCalled = autoCalled
        summary.autosomalHeterozygous = autoHet
        summary.conflicting = conflicting
        summary.unreadable = unreadable
        summary.mtSites = mtSites
        summary.mtCalled = mtCalled
        summary.mtPositions = mtRead.sorted()
        // The build by position, and how much of 23andMe v5 it holds.
        if let panel {
            if let check = buildByPositions(rsPositions, panel: panel) { (summary.buildMatching, summary.buildCompared) = (check.matching, check.compared) }
            let held = panel.snps.lazy.filter { rsPositions[$0.rsid] != nil }.count
            summary.panelShare = panel.snps.isEmpty ? nil : Double(held) / Double(panel.snps.count)
        }
        if summary.sex == .male { summary.yfull = placeY(yBases) }
        return summary
    }
}

extension ChipTest {
    /// The chip's mtDNA haplogroup (YFull's MTree, `MTNamer`), and a man's Y by `placeY` (`HaplogroupFinder.chipY`; one for
    /// several files loads the tree once): data is BundledResources/haplogroups.
    /// panel: 23andMe v5's GRCh37 SNPs, to check the build by position and say which chip it is.
    public static func read(_ file: File, data: URL, panel: SNPPanel? = nil, placeY: (([Int: Character]) -> YFullHaplogroup?)? = nil) -> Summary? {
        guard let rcrs = try? String(contentsOf: data.appending(path: "rCRS.fa"), encoding: .utf8) else { return nil }
        let sequence = rcrs.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }.joined()
        guard var summary = summarize(file, rCRS: sequence, panel: panel, placeY: placeY ?? HaplogroupFinder.chipY(data: data)) else { return nil }
        // Named on YFull's MTree from the positions the chip read (no Java: haplogrep did this until November 2026).
        if !summary.mtVariants.isEmpty, let namer = MTNamer.bundled(in: data) {
            summary.mt = namer.name(summary.mtVariants, covered: Set(summary.mtPositions ?? []))
        }
        return summary
    }
}
