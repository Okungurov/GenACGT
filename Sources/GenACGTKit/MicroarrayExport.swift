import Foundation

/// Output formats of the microarray export.
public enum MicroarrayFormat: String, Sendable, CaseIterable, Codable {
    /// 23andMe v5 raw data: rsid, chromosome, position, genotype.
    case twentyThreeAndMeV5
    /// The same table, zipped, as GEDmatch takes uploads.
    case gedmatch

    public var title: String {
        switch self {
        case .twentyThreeAndMeV5: "23andMe v5"
        case .gedmatch: "GEDmatch"
        }
    }

    public var fileSuffix: String {
        switch self {
        case .twentyThreeAndMeV5: "23andMe_v5"
        case .gedmatch: "GEDmatch"
        }
    }
}

public enum ChromosomalSex: String, Sendable, Codable, CaseIterable {
    case male = "M"
    case female = "F"

    public var title: String { self == .male ? "Male (XY)" : "Female (XX)" }
}

/// One SNP of a manifest.
public struct ManifestSite: Sendable, Equatable {
    public var rsid: String
    /// Contig as written in the manifest.
    public var chrom: String
    /// 1-based position in the input's coordinates.
    public var position: Int
    /// What the output file says (columns 5–6, or the same as above).
    public var outputChrom: String
    public var outputPosition: Int
    /// Lifted onto the other strand: complement the called alleles.
    public var reverseStrand: Bool = false
}

/// A BED manifest of SNP positions.
///   chrom  start(0-based)  end  rsid  [output_chrom  output_position]
/// Comment lines may say "# build=GRCh38" and "# output_build=GRCh37".
public struct MicroarrayManifest: Sendable, Equatable {
    public var sites: [ManifestSite]
    public var build: GenomeBuild?
    public var outputBuild: GenomeBuild?
    public var hasOutputPositions: Bool
    /// Lines that were not single-base BED intervals.
    public var skippedLines: Int

    public static func parse(_ text: String, fileName: String = "") -> MicroarrayManifest {
        var sites: [ManifestSite] = []
        var build: GenomeBuild?
        var outputBuild: GenomeBuild?
        var skipped = 0
        var outputColumns = false

        // Read without a copy of each line and field: the manifest is 638,466 sites, and a String per field left about
        // 150 MB of freed pieces in the app's memory (PersonC's export, 8 December 2026).
        sites.reserveCapacity(text.utf8.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } })
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.drop(while: { $0 == " " || $0 == "\t" })
            if line.isEmpty { continue }
            if line.hasPrefix("#") || line.hasPrefix("track") || line.hasPrefix("browser") {
                let lower = line.lowercased()
                if let value = lower.firstMatch(of: /output_build\s*[=:]\s*(\S+)/) {
                    outputBuild = Self.build(named: String(value.1))
                } else if let value = lower.firstMatch(of: /build\s*[=:]\s*(\S+)/) {
                    build = Self.build(named: String(value.1))
                }
                continue
            }
            let fields = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard fields.count >= 3, let start = Int(fields[1]), let end = Int(fields[2]), end - start == 1 else {
                skipped += 1
                continue
            }
            let chrom = String(fields[0])
            let rsid = fields.count >= 4 ? String(fields[3]) : "\(chrom):\(end)"
            var site = ManifestSite(rsid: rsid, chrom: chrom, position: end,
                                    outputChrom: BuildDetector.canonical(chrom), outputPosition: end)
            if fields.count >= 6, let outPosition = Int(fields[5]) {
                site.outputChrom = BuildDetector.canonical(String(fields[4]))
                site.outputPosition = outPosition
                outputColumns = true
            }
            sites.append(site)
        }
        build = build ?? Self.build(named: fileName.lowercased())
        return MicroarrayManifest(sites: sites, build: build,
                                  outputBuild: outputColumns ? outputBuild : (outputBuild ?? build),
                                  hasOutputPositions: outputColumns, skippedLines: skipped)
    }

    /// "GRCh37", "hg19", "b37", "hg38", "chm13" anywhere in the text.
    static func build(named text: String) -> GenomeBuild? {
        let lower = text.lowercased()
        if lower.contains("chm13") || lower.contains("t2t") || lower.contains("hs1") { return .t2t }
        if lower.contains("grch38") || lower.contains("hg38") || lower.contains("hs38") || lower.contains("b38") { return .grch38 }
        if lower.contains("grch37") || lower.contains("hg19") || lower.contains("b37") || lower.contains("hs37") { return .grch37 }
        if lower.contains("ncbi36") || lower.contains("hg18") { return .ncbi36 }
        return nil
    }
}

/// Sex from read depth on chrY and chrX against the autosomes.
public struct SexEstimate: Sendable, Equatable, Codable {
    public var sex: ChromosomalSex
    /// chrY reads per base divided by autosome reads per base.
    public var yRatio: Double
    public var xRatio: Double

    /// Reads `samtools idxstats` output: name, length, mapped, unmapped.
    public static func estimate(idxstats text: String) -> SexEstimate? {
        estimate(counts: idxstatsCounts(text))
    }

    /// The same from each chromosome's name, length, and mapped reads.
    public static func estimate<C: Sequence>(counts: C) -> SexEstimate? where C.Element == (String, Double, Double) {
        guard let (yRatio, xRatio, yReads) = ratios(counts: counts) else { return nil }
        return classify(yRatio: yRatio, xRatio: xRatio, yCutOut: yReads == 0)
    }

    /// Whether the counts sit between a man's and a woman's: a weak Y (over a woman's mismapped reads, under a man's) with
    /// an X above one copy and below two. No sex is said then, and no Y is searched by itself (a woman's mismapped Y reads
    /// would be placed on the tree as a man's); the person can still ask for it.
    public static func isUnclear(idxstats text: String) -> Bool {
        isUnclear(counts: idxstatsCounts(text))
    }

    public static func isUnclear<C: Sequence>(counts: C) -> Bool where C.Element == (String, Double, Double) {
        guard let (yRatio, xRatio, yReads) = ratios(counts: counts), yReads > 0 else { return false }
        return isBetween(yRatio: yRatio, xRatio: xRatio)
    }

    static func isBetween(yRatio: Double, xRatio: Double) -> Bool {
        yRatio > 0.06 && yRatio < 0.2 && xRatio > 0.65 && xRatio < 0.8
    }

    /// The reads mapped on Y, from idxstats (a Y-only file, whose autosomes give no estimate).
    public static func readsOnY(idxstats text: String) -> Double {
        idxstatsCounts(text).filter { BuildDetector.canonical($0.0) == "Y" }.reduce(0) { $0 + $1.2 }
    }

    /// Y's and X's reads per base over the autosomes', and Y's reads.
    /// idxstats' lines as name, length, mapped reads.
    static func idxstatsCounts(_ text: String) -> [(String, Double, Double)] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t")
            guard f.count >= 3, let length = Double(f[1]), let mapped = Double(f[2]) else { return nil }
            return (String(f[0]), length, mapped)
        }
    }

    static func ratios<C: Sequence>(counts: C) -> (y: Double, x: Double, yReads: Double)? where C.Element == (String, Double, Double) {
        var autosomeReads = 0.0, autosomeLength = 0.0
        var x: (Double, Double)?, y: (Double, Double)?
        for (contig, length, mapped) in counts {
            guard length > 0 else { continue }
            let name = BuildDetector.canonical(contig)
            if let n = Int(name), (1...22).contains(n) {
                autosomeReads += mapped
                autosomeLength += length
            } else if name == "X" {
                x = (mapped, length)
            } else if name == "Y" {
                y = (mapped, length)
            }
        }
        guard autosomeReads > 0, let x, let y else { return nil }
        let autosome = autosomeReads / autosomeLength
        return ((y.0 / y.1) / autosome, (x.0 / x.1) / autosome, y.0)
    }

    static func classify(yRatio: Double, xRatio: Double, yCutOut: Bool) -> SexEstimate? {
        // No read on chrY at all: the lab cut Y out (MyHeritage's CRAMs without Y and MT; a woman's Y still gets a few
        // mismapped reads), so only X tells: two X's (PersonL's 1.02) a woman, one (PersonK's 0.53) a man.
        if yCutOut {
            if xRatio >= 0.8 { return SexEstimate(sex: .female, yRatio: 0, xRatio: xRatio) }
            if xRatio >= 0.35, xRatio <= 0.65 { return SexEstimate(sex: .male, yRatio: 0, xRatio: xRatio) }
            return nil
        }
        // Male chrY sits around 0.25–0.5 of autosome depth and X near 0.5; female Y near 0 (mismapped reads only), but
        // on GRCh38 with alt contigs a woman's Y can read 0.1: two X's (X at 0.8 or more) with a weak Y are a woman.
        // Between the two (a weak Y with an X of 0.65–0.8) nothing is said: neither rule tells.
        if isBetween(yRatio: yRatio, xRatio: xRatio) { return nil }
        let female = yRatio <= 0.06 || (xRatio >= 0.8 && yRatio < 0.2)
        return SexEstimate(sex: female ? .female : .male, yRatio: yRatio, xRatio: xRatio)
    }
}

/// What an export wrote.
public struct ExportSummary: Sendable, Equatable, Codable {
    public var sites: Int
    public var called: Int
    public var noCalls: Int
    public var heterozygous: Int
    public var sex: ChromosomalSex
    public var outputBuild: String
    public var output: String
    /// The rule its genotypes were read by (`MicroarrayExport.currentRule`); nil is 1, before 22 November 2026.
    public var rule: Int? = MicroarrayExport.currentRule
    public var callRate: Double { sites == 0 ? 0 : Double(called) / Double(sites) }
    /// Made by an older rule: rule 1 turned a SNP where an indel starts into "--" (about 0.2% of the chip).
    public var isOlderRule: Bool { (rule ?? 1) < MicroarrayExport.currentRule }

    public init(sites: Int, called: Int, noCalls: Int, heterozygous: Int, sex: ChromosomalSex, outputBuild: String, output: String,
                rule: Int? = MicroarrayExport.currentRule) {
        self.sites = sites; self.called = called; self.noCalls = noCalls; self.heterozygous = heterozygous
        self.sex = sex; self.outputBuild = outputBuild; self.output = output; self.rule = rule
    }
}

public enum MicroarrayExport {
    /// Calls below this depth become "--".
    public static let minDepth = 4
    /// 2: the pileup reads no indels, and a position's first record is its genotype (`parseCalls`).
    public static let currentRule = 2

    /// For bcftools call on a genome's health reads: X, Y (and MT unless `diploidMT`) by sex, named as the reference names its
    /// contigs (its .fai: chrX or X; GRCh38's UCSC names when it has none), and the sample's sex by its @RG SM name, written
    /// into a run's work folder. True when the sex is known (the samples file was written).
    static func writePloidy(_ ploidy: URL, samples: URL, sample: String?, male: Bool?, reference: URL?, build: GenomeBuild = .grch38,
                            diploidMT: Bool = false) throws -> Bool {
        let contigs = reference.flatMap { FastaIndex.read(URL(fileURLWithPath: $0.path + ".fai")) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? [Contig(name: "chrX", length: 156_040_895), Contig(name: "chrY", length: 57_227_415), Contig(name: "chrM", length: 16_569)]
        var text = ploidyFile(build: BuildDetector.identify(contigs).build ?? build, contigs: contigs)
        if diploidMT, let mt = BuildDetector.name(for: "MT", in: contigs) {
            text = text.split(separator: "\n").filter { !$0.hasPrefix(mt + "\t") }.joined(separator: "\n") + "\n"
        }
        try text.write(to: ploidy, atomically: true, encoding: .utf8)
        guard let sample, let male else { return false }
        try "\(sample)\t\(male ? "M" : "F")\n".write(to: samples, atomically: true, encoding: .utf8)
        return true
    }

    /// A ploidy file for `bcftools call --ploidy-file`, named like the input's contigs.
    public static func ploidyFile(build: GenomeBuild?, contigs: [Contig]) -> String {
        let regions = (build ?? .grch38).haploidRegions
        var lines: [String] = []
        if let x = BuildDetector.name(for: "X", in: contigs) {
            if build == nil {
                // Unknown assembly: PAR coordinates unknown, so all of X is haploid in males.
                let length = contigs.first { $0.name == x }?.length ?? 1
                lines.append("\(x)\t1\t\(length)\tM\t1")
            } else {
                for range in regions.xNonPAR { lines.append("\(x)\t\(range.lowerBound)\t\(range.upperBound)\tM\t1") }
            }
        }
        if let y = BuildDetector.name(for: "Y", in: contigs) {
            let length = contigs.first { $0.name == y }?.length ?? regions.y.upperBound
            lines.append("\(y)\t1\t\(length)\tM\t1")
            lines.append("\(y)\t1\t\(length)\tF\t0")
        }
        if let mt = BuildDetector.name(for: "MT", in: contigs) {
            let length = contigs.first { $0.name == mt }?.length ?? regions.mt.upperBound
            lines.append("\(mt)\t1\t\(length)\tM\t1")
            lines.append("\(mt)\t1\t\(length)\tF\t1")
        }
        lines.append("*\t*\t*\tM\t2")
        lines.append("*\t*\t*\tF\t2")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Manifest sites renamed to the input's contigs and sorted in its order.
    /// Sites on contigs the input lacks are dropped.
    public static func regions(for manifest: MicroarrayManifest, contigs: [Contig]) -> [(contig: String, position: Int)] {
        var order: [String: Int] = [:]
        for (index, contig) in contigs.enumerated() { order[BuildDetector.canonical(contig.name)] = index }
        var seen = Set<String>()
        return manifest.sites.compactMap { site -> (String, Int, Int)? in
            let canonical = BuildDetector.canonical(site.chrom)
            guard let index = order[canonical], seen.insert("\(canonical):\(site.position)").inserted else { return nil }
            return (contigs[index].name, site.position, index)
        }
        .sorted { ($0.2, $0.1) < ($1.2, $1.1) }
        .map { ($0.0, $0.1) }
    }

    /// The positions to read, as `regions(for:contigs:)` gives them, from the panel and the extra Y and mitochondrial sites
    /// at once, each one integer (its contig's index in the header and its position), sorted and once each: no copy of the
    /// panel with the extra sites added, no "1:12345" key per position (PersonC's 1,070,155: about 150 MB, 8 December 2026).
    public static func regionKeys(manifest: MicroarrayManifest, extra: [(chrom: String, position: Int)], contigs: [Contig]) -> [UInt64] {
        var order: [String: Int] = [:]
        for (index, contig) in contigs.enumerated() { order[BuildDetector.canonical(contig.name)] = index }
        var keys: [UInt64] = []
        keys.reserveCapacity(manifest.sites.count + extra.count)
        func add(_ chrom: String, _ position: Int) {
            guard let index = order[BuildDetector.canonical(chrom)], position >= 0, position <= Int(UInt32.max) else { return }
            keys.append(UInt64(index) << 32 | UInt64(position))
        }
        for site in manifest.sites { add(site.chrom, site.position) }
        for site in extra { add(site.chrom, site.position) }
        keys.sort()
        var unique = 0
        for key in keys where unique == 0 || keys[unique - 1] != key {
            keys[unique] = key
            unique += 1
        }
        keys.removeLast(keys.count - unique)
        return keys
    }

    /// A key of `regionKeys` as the contig's name in the header and the position.
    public static func region(_ key: UInt64, contigs: [Contig]) -> (contig: String, position: Int) {
        (contigs[Int(key >> 32)].name, Int(key & 0xFFFF_FFFF))
    }

    /// The index ranges `chunks(_:count:)` cuts `total` positions into, without copying them.
    public static func chunkRanges(_ total: Int, count: Int) -> [Range<Int>] {
        guard total > 0 else { return [] }
        let size = max(1, Int((Double(total) / Double(max(1, count))).rounded(.up)))
        return stride(from: 0, to: total, by: size).map { $0..<min($0 + size, total) }
    }

    /// The lines of bcftools' -R file for sorted positions: each run of neighbouring positions is one range (chrM: every base
    /// of it, one line). A line per position made mpileup read again every read over it for each of them: all 16,569 of chrM
    /// at 5,000x held the last chunk back for more than six minutes while the other 33 took two.
    public static func regionLines(_ chunk: [(contig: String, position: Int)]) -> [String] {
        var lines: [String] = []
        var current: (contig: String, from: Int, to: Int)?
        func flush() {
            guard let c = current else { return }
            lines.append(c.from == c.to ? "\(c.contig)\t\(c.from)" : "\(c.contig)\t\(c.from)\t\(c.to)")
        }
        for r in chunk {
            if let c = current, c.contig == r.contig, r.position == c.to + 1 { current?.to = r.position; continue }
            flush()
            current = (r.contig, r.position, r.position)
        }
        flush()
        return lines
    }

    /// Splits sorted regions into about `count` chunks of equal size, keeping a contig's
    /// neighbouring positions together.
    public static func chunks(_ regions: [(contig: String, position: Int)], count: Int) -> [[(contig: String, position: Int)]] {
        guard !regions.isEmpty else { return [] }
        let size = max(1, Int((Double(regions.count) / Double(max(1, count))).rounded(.up)))
        return stride(from: 0, to: regions.count, by: size).map { Array(regions[$0..<min($0 + size, regions.count)]) }
    }

    /// "A", "AG", or "--" from REF, ALT, GT, and depth.
    public static func genotype(ref: String, alt: String, gt: String, depth: Int?) -> String {
        if let depth, depth < minDepth { return "--" }
        let alleles = [ref] + (alt == "." ? [] : alt.split(separator: ",").map(String.init))
        let indices = gt.split(whereSeparator: { $0 == "/" || $0 == "|" })
        guard !indices.isEmpty else { return "--" }
        var letters: [String] = []
        for index in indices {
            guard let i = Int(index), i < alleles.count else { return "--" }
            let allele = alleles[i].uppercased()
            guard allele.count == 1, "ACGT".contains(allele) else { return "--" }
            letters.append(allele)
        }
        return letters.sorted().joined()
    }

    /// Reads `bcftools query -f '%CHROM\t%POS\t%REF\t%ALT\t[%GT]\t[%DP]\n'` output.
    /// Each position's first record: an indel starting at a chip's SNP is a second record at its position, and keeping the
    /// last turned the SNP into "--" (HG002 chromosome 20: 27 of 14,774 SNPs called at 4 reads or more). The pileup reads
    /// no indels (`mpileup -I`); this keeps an older or other caller's text right too.
    public static func parseCalls(_ text: String) -> [String: String] {
        var calls: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5 else { continue }
            let key = "\(BuildDetector.canonical(f[0])):\(f[1])"
            guard calls[key] == nil else { continue }
            calls[key] = genotype(ref: f[2], alt: f[3], gt: f[4], depth: f.count >= 6 ? Int(f[5]) : nil)
        }
        return calls
    }

    /// Why a chip export read nothing, or nil: no call at all among a panel of 100 SNPs or more.
    public static func nothingRead(calls: [String: String], sites: Int, source: URL, reference: URL) -> String? {
        nothingRead(anyCalled: calls.values.contains(where: { $0 != "--" }), sites: sites, source: source, reference: reference)
    }

    public static func nothingRead(anyCalled: Bool, sites: Int, source: URL, reference: URL) -> String? {
        guard sites >= 100, !anyCalled else { return nil }
        return "Not one of the panel's \(sites.formatted()) SNPs was read from \(source.lastPathComponent) with \(reference.lastPathComponent): their chromosomes are named or built differently, or the file holds no reads there. No file was written."
    }

    /// What a gVCF keeps of the BAM it was read from (`FileResults` kind gvcf.source): its name and size.
    public static func gvcfSource(_ bam: URL) -> String {
        "\(bam.lastPathComponent)\t\(InputScanner.size(bam))"
    }

    /// A gVCF the chip's files can be read from: bcftools' own header line says its blocks part at the chip's 4 reads
    /// (`--gvcf 1,4,10`, from 22 November 2026). One made before (1,10) lumps 4–9 reads with 1–3 and would lose calls.
    public static func gvcfServesChip(header: String) -> Bool {
        header.split(whereSeparator: \.isNewline).contains { line in
            line.hasPrefix("##bcftools_callCommand=") && line.contains("--gvcf 1,\(minDepth),")
        }
    }

    /// The gVCF's records at the chip's positions as a pileup without indels reads them (`mpileup -I`): where an indel starts
    /// at the position and no SNP record does, the position is the indel's first base, which every allele shares (VCF's
    /// anchor), so it reads as that base in each copy the genotype has; a SNP record at the same position wins. Without this
    /// 24 of HG002's 14,781 chromosome 20 SNPs were "--" from the gVCF and called from the reads.
    /// One record (CHROM POS REF ALT GT …) as `anchorIndels` reads it: an indel becomes its anchor base in each copy. An
    /// anchor only when every allele starts with REF's first base; a change of that base itself (an MNP, AT>CG) says another
    /// base there, which is no call, never the reference's. Returns whether the record was a SNP (left as it was).
    @discardableResult
    static func anchor(_ f: inout [String]) -> Bool {
        let alleles = [f[2]] + (f[3] == "." ? [] : f[3].split(separator: ",").map(String.init))
        guard !alleles.allSatisfy({ $0.count == 1 || $0 == "<*>" }), let first = f[2].first else { return true }
        let copies = f[4].split(whereSeparator: { $0 == "/" || $0 == "|" })
        let anchored = alleles.allSatisfy { $0 == "<*>" || $0.first == first }
        f[2] = String(first)
        f[3] = "."
        f[4] = copies.map { _ in copies.contains(".") || !anchored ? "." : "0" }.joined(separator: "/")
        return false
    }

    public static func anchorIndels(_ text: String) -> String {
        var lines: [String] = []
        var index: [String: Int] = [:]
        var isSNP: [Bool] = []
        for line in text.split(whereSeparator: \.isNewline) {
            var f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5 else { continue }
            let snp = anchor(&f)
            let key = "\(f[0]):\(f[1])"
            let row = f.joined(separator: "\t")
            if let at = index[key] {
                if snp, !isSNP[at] { lines[at] = row; isSNP[at] = true }
                continue
            }
            index[key] = lines.count
            lines.append(row)
            isSNP.append(snp)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    /// "AG" on the minus strand -> "CT" (sorted again).
    public static func complement(_ genotype: String) -> String {
        String(genotype.map { base -> Character in
            switch base {
            case "A": "T"
            case "T": "A"
            case "C": "G"
            case "G": "C"
            default: base
            }
        }.sorted())
    }

    static let chromosomeOrder: [String: Int] = {
        var order: [String: Int] = [:]
        for n in 1...22 { order[String(n)] = n }
        order["X"] = 23; order["Y"] = 24; order["XY"] = 25; order["MT"] = 26
        return order
    }()

    /// The raw data text in 23andMe v5 layout.
    /// The same table with its format's name on the "# Format:" line (23andMe v5 and GEDmatch differ in that line only).
    public static func named(_ text: String, _ format: MicroarrayFormat) -> String {
        guard let start = text.range(of: "# Format: "), let end = text[start.upperBound...].firstIndex(of: ",") else { return text }
        return text[..<start.upperBound] + format.title + text[end...]
    }

    public static func render(manifest: MicroarrayManifest, calls: [String: String], sex: ChromosomalSex,
                              format: MicroarrayFormat, source: String, origin: [String]? = nil, date: Date = .now) -> (text: String, summary: ExportSummary) {
        var lines = tableHeader(manifest: manifest, sex: sex, format: format, source: source, origin: origin, date: date)
        var counts = TableCounts()
        for index in tableOrder(manifest) {
            let site = manifest.sites[Int(index)]
            let genotype = tableGenotype(site, sex: sex) { calls["\($0):\($1)"] }
            counts.add(genotype)
            lines.append("\(site.rsid)\t\(site.outputChrom)\t\(site.outputPosition)\t\(genotype)")
        }
        return (lines.joined(separator: "\n") + "\n", counts.summary(manifest: manifest, sex: sex))
    }

    /// The table written to `url` a line at a time, the same bytes as `render`: the export's panel step held the whole text,
    /// a String per line, and a sorted copy of the sites (about 100 MB of PersonC's 638,466). `lookup` gives a position's
    /// genotype ("AG") by its canonical chromosome and position, nil when it was not read. Returns the header too, so a
    /// second format can be made from the file (`copyTable`).
    public static func writeTable(manifest: MicroarrayManifest, sex: ChromosomalSex, format: MicroarrayFormat, source: String,
                                  origin: [String]? = nil, date: Date = .now, to url: URL,
                                  lookup: (String, Int) -> String?) throws -> (summary: ExportSummary, header: String) {
        let header = tableHeader(manifest: manifest, sex: sex, format: format, source: source, origin: origin, date: date)
            .map { $0 + "\n" }.joined()
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var buffer = Data(header.utf8)
        buffer.reserveCapacity(1 << 21)
        var counts = TableCounts()
        for index in tableOrder(manifest) {
            let site = manifest.sites[Int(index)]
            let genotype = tableGenotype(site, sex: sex, lookup: lookup)
            counts.add(genotype)
            buffer.append(contentsOf: "\(site.rsid)\t\(site.outputChrom)\t\(site.outputPosition)\t\(genotype)\n".utf8)
            if buffer.count >= 1 << 20 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try handle.write(contentsOf: buffer)
        return (counts.summary(manifest: manifest, sex: sex), header)
    }

    /// The table of `source` (written by `writeTable` with `header`) under `format`'s name: its own header, then the same
    /// lines, copied in pieces (23andMe v5 and GEDmatch differ only on line 5).
    public static func copyTable(_ source: URL, header: String, as format: MicroarrayFormat, to url: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(header.utf8.count))
        // Written beside it and moved into place, as an atomic write: a run cut off leaves no half table in the kit's folder.
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let partial = scratch.appending(path: url.lastPathComponent)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let output = try FileHandle(forWritingTo: partial)
        do {
            try output.write(contentsOf: Data(named(header, format).utf8))
            while let chunk = try input.read(upToCount: 8 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: url)
        }
    }

    static func tableHeader(manifest: MicroarrayManifest, sex: ChromosomalSex, format: MicroarrayFormat, source: String,
                            origin: [String]?, date: Date) -> [String] {
        let outputBuild = manifest.outputBuild ?? manifest.build
        let build37 = outputBuild == .grch37
        return [
            "# This data file generated by GenACGT at: \(date.formatted(.iso8601))",
            "#",
        ] + (origin ?? [
            "# Genotypes were called from whole-genome sequencing data (\(source))",
            "# at \(manifest.sites.count.formatted()) SNP positions with bcftools mpileup and call.",
        ]) + [
            "# Format: \(format.title), compatible with 23andMe v5 raw data.",
            "# Positions: \(outputBuild?.title ?? "unknown build")\(build37 ? " (build 37), as 23andMe v5 and GEDmatch expect" : "").",
            "# Chromosomal sex: \(sex.title). No-calls and positions below \(minDepth)x depth are '--'.",
            "#",
            "# rsid\tchromosome\tposition\tgenotype",
        ]
    }

    /// The sites' order in the table: by output chromosome, then position, then as listed (indices, not a copy of the sites).
    static func tableOrder(_ manifest: MicroarrayManifest) -> [Int32] {
        let sites = manifest.sites
        return (0..<Int32(sites.count)).sorted { i, j in
            let a = sites[Int(i)], b = sites[Int(j)]
            let ca = chromosomeOrder[a.outputChrom] ?? 99, cb = chromosomeOrder[b.outputChrom] ?? 99
            return ca != cb ? ca < cb : (a.outputPosition, i) < (b.outputPosition, j)
        }
    }

    /// A site's genotype in the table: what was read ("--" when nothing), none on Y for a woman, complemented on the other strand.
    static func tableGenotype(_ site: ManifestSite, sex: ChromosomalSex, lookup: (String, Int) -> String?) -> String {
        var genotype = site.chrom.isEmpty ? "--" : lookup(BuildDetector.canonical(site.chrom), site.position) ?? "--"
        if site.outputChrom == "Y", sex == .female { genotype = "--" }
        if site.reverseStrand, genotype != "--" { genotype = complement(genotype) }
        return genotype
    }

    struct TableCounts {
        var called = 0, het = 0
        mutating func add(_ genotype: String) {
            guard genotype != "--" else { return }
            called += 1
            if genotype.count == 2, genotype.first != genotype.last { het += 1 }
        }
        func summary(manifest: MicroarrayManifest, sex: ChromosomalSex) -> ExportSummary {
            let outputBuild = manifest.outputBuild ?? manifest.build
            return ExportSummary(sites: manifest.sites.count, called: called, noCalls: manifest.sites.count - called,
                                 heterozygous: het, sex: sex, outputBuild: outputBuild?.rawValue ?? "unknown", output: "")
        }
    }
}
