import Foundation

/// Statistics of a BAM or CRAM, like WGS Extract's Stats page: a summary (reads, mapped share,
/// read length, insert size, depth, breadth) and one row per chromosome.
///   - Quick: `samtools idxstats` (from the index, instant) and a sample of the first reads.
///   - Full: adds `samtools coverage` (reads the whole file): covered bases, depth, base and mapping quality.
public struct AlignmentStats: Sendable, Equatable, Codable {
    public struct Contig: Sendable, Equatable, Codable, Identifiable {
        public var id: String { name }
        public var name: String
        public var length: Int
        public var mapped: Int
        public var unmapped: Int
        /// From `samtools coverage`, nil in quick stats.
        public var coveredBases: Int?
        public var meanDepth: Double?
        public var meanBaseQuality: Double?
        public var meanMappingQuality: Double?

        public init(name: String, length: Int, mapped: Int, unmapped: Int, coveredBases: Int? = nil,
                    meanDepth: Double? = nil, meanBaseQuality: Double? = nil, meanMappingQuality: Double? = nil) {
            self.name = name
            self.length = length
            self.mapped = mapped
            self.unmapped = unmapped
            self.coveredBases = coveredBases
            self.meanDepth = meanDepth
            self.meanBaseQuality = meanBaseQuality
            self.meanMappingQuality = meanMappingQuality
        }

        /// Share of the chromosome covered by at least one read (0...1).
        public var breadth: Double? { coveredBases.map { length > 0 ? Double($0) / Double(length) : 0 } }
    }

    /// What the first reads say.
    public struct Sample: Sendable, Equatable, Codable {
        public var reads: Int
        public var meanReadLength: Double
        /// Median template length of proper pairs; nil for single-end reads.
        public var medianInsertSize: Int?
        public var pairedShare: Double
        public var duplicateShare: Double
        /// Share of mapped reads with MAPQ 30 or more.
        public var highMappingQualityShare: Double

        public init(reads: Int, meanReadLength: Double, medianInsertSize: Int?, pairedShare: Double,
                    duplicateShare: Double, highMappingQualityShare: Double) {
            self.reads = reads
            self.meanReadLength = meanReadLength
            self.medianInsertSize = medianInsertSize
            self.pairedShare = pairedShare
            self.duplicateShare = duplicateShare
            self.highMappingQualityShare = highMappingQualityShare
        }
    }

    public var contigs: [Contig]
    /// Reads with no position at all (the "*" line of idxstats).
    public var unplacedUnmapped: Int
    public var sample: Sample?
    /// Whether the reads come from one person (allele balance at variable sites in the sample windows); nil without a reference.
    public var mixture: Mixture?

    /// One person's sites read about 50% or 100% of the other allele; a mix of people reads every share in between.
    public struct Mixture: Sendable, Equatable, Codable {
        /// Sites with a second allele (3 reads and 10% or more).
        public var variableSites: Int
        /// Of those, read 10–35% or 65–90%: few for one person (about 14% in a clean 30x kit), many in a mix (54% in a
        /// kit of three people).
        public var oddShare: Double
        /// No read in the sample is marked a duplicate: the file never went through duplicate marking (WGS Extract's
        /// T2T CRAM of TSAB0001: fixmate, sort, no markdup; 63% copies). A PCR or sequencer error copied onto three reads
        /// of one strand passes for another person's allele (43% odd sites as it is, 12% with the copies marked), so the
        /// share tells nothing. nil: measured before this was asked (`cached` fills it in from the sample).
        public var duplicatesUnmarked: Bool?

        public init(variableSites: Int, oddShare: Double, duplicatesUnmarked: Bool? = nil) {
            self.variableSites = variableSites
            self.oddShare = oddShare
            self.duplicatesUnmarked = duplicatesUnmarked
        }

        /// Whether the share can be judged at all.
        public var isJudged: Bool { duplicatesUnmarked != true && variableSites >= 200 }
        public var isMixed: Bool { isJudged && oddShare >= 0.3 }
        public var isDoubtful: Bool { isJudged && oddShare >= 0.2 && !isMixed }

        /// samtools mpileup (with the reference) over the sample windows.
        public static func read(pileup text: String) -> Mixture {
            var counter = Counter()
            for line in text.split(whereSeparator: \.isNewline) { counter.add(line) }
            return counter.mixture
        }

        /// The same, a line at a time as samtools writes it: the windows' pileup (45 MB at 50x) is never held whole.
        public struct Counter: Sendable {
            var variable = 0, odd = 0
            public init() {}
            public var mixture: Mixture { Mixture(variableSites: variable, oddShare: variable == 0 ? 0 : Double(odd) / Double(variable)) }

            public mutating func add(_ line: Substring) {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard f.count >= 5, let ref = f[2].uppercased().first, "ACGT".contains(ref) else { return }
                var counts: [Character: Int] = ["A": 0, "C": 0, "G": 0, "T": 0]
                var chars = Array(f[4]); var i = 0
                while i < chars.count {
                    let c = chars[i]
                    if c == "^" { i += 2; continue }
                    if c == "+" || c == "-" {
                        var j = i + 1, n = 0
                        while j < chars.count, let d = chars[j].wholeNumberValue { n = n * 10 + d; j += 1 }
                        i = j + n; continue
                    }
                    if c == "." || c == "," { counts[ref, default: 0] += 1 }
                    else if let u = c.uppercased().first, counts[u] != nil { counts[u]! += 1 }
                    i += 1
                }
                chars.removeAll()
                let total = counts.values.reduce(0, +)
                guard total >= 15, let alt = counts.filter({ $0.key != ref }).max(by: { $0.value < $1.value }), alt.value >= 3 else { return }
                let share = Double(alt.value) / Double(total)
                guard share >= 0.1 else { return }
                variable += 1
                if share < 0.9, Self.isOdd(alt: alt.value, of: total) { odd += 1 }
            }

            /// Odd for one person's heterozygous site: its allele count lies in a 5% tail of the binomial at half (14
            /// December 2026). At 30 reads that is 10 or fewer, or 20 or more: the 35% and 65% this was calibrated with (a
            /// clean 30x kit about 14%, a mix of three 54%). Fixed shares made thinner kits look mixed: at 15 reads a clean
            /// heterozygote falls outside 35–65% 30% of the time.
            static func isOdd(alt: Int, of total: Int) -> Bool {
                let cut = lowTail(total)
                return alt <= cut || alt >= total - cut
            }

            /// The largest k with P(X ≤ k) ≤ 0.05 for X ~ Binomial(n, 0.5).
            static func lowTail(_ n: Int) -> Int {
                var term = pow(0.5, Double(n)), sum = 0.0, k = -1
                if term == 0 {   // n over about 1,000: the normal approximation
                    return Int((Double(n) / 2 - 1.645 * sqrt(Double(n)) / 2).rounded(.down))
                }
                for i in 0...n {
                    sum += term
                    if sum > 0.05 { break }
                    k = i
                    term *= Double(n - i) / Double(i + 1)
                }
                return k
            }
        }
    }
    /// True when `samtools coverage` ran.
    public var isFull: Bool
    public var measuredAt: Date

    public init(contigs: [Contig], unplacedUnmapped: Int = 0, sample: Sample? = nil, isFull: Bool = false, measuredAt: Date = .now) {
        self.contigs = contigs
        self.unplacedUnmapped = unplacedUnmapped
        self.sample = sample
        self.isFull = isFull
        self.measuredAt = measuredAt
    }

    // MARK: Summary

    public var mappedReads: Int { contigs.map(\.mapped).reduce(0, +) }
    public var unmappedReads: Int { contigs.map(\.unmapped).reduce(0, +) + unplacedUnmapped }
    public var totalReads: Int { mappedReads + unmappedReads }
    public var mappedShare: Double { totalReads == 0 ? 0 : Double(mappedReads) / Double(totalReads) }

    /// Chromosomes 1–22, X, Y, MT in karyotype order, then everything else (alts, decoys, unplaced).
    public var primary: [Contig] {
        let order = BuildDetector.primaryRank
        return contigs.compactMap { contig in order[BuildDetector.canonical(contig.name)].map { (contig, $0) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }
    public var other: [Contig] {
        let names = Set(primary.map(\.name))
        return contigs.filter { !names.contains($0.name) }
    }

    /// Reads on the autosomes: false for a cut like WGS Extract's Y and MT BAM for YFull, whose depth,
    /// sex, and coverage say nothing about the genome (its Y depth still holds).
    public var coversGenome: Bool {
        let autosomes = primary.filter { Int(BuildDetector.canonical($0.name)) != nil }.map(\.mapped).reduce(0, +)
        return mappedReads > 0 && Double(autosomes) / Double(mappedReads) > 0.2
    }

    /// A cut of Y (and MT) alone, whatever its depth: nearly every mapped read on chrY or chrM (WGS Extract's
    /// _chrYM.bam of a 2x Ultima genome reads Y at 0.5x and is still a Y and MT cut, not a low-pass genome).
    public var isYMTCut: Bool {
        let ym = primary.filter { ["Y", "MT"].contains(BuildDetector.canonical($0.name)) }.map(\.mapped).reduce(0, +)
        return mappedReads > 0 && ym > 0 && Double(ym) / Double(mappedReads) >= 0.95
    }

    /// Primary chromosomes without MT: what "coverage" of a genome means.
    private var nuclear: [Contig] { primary.filter { BuildDetector.canonical($0.name) != "MT" } }

    /// The build the file is aligned to, from its chromosome lengths.
    public var build: GenomeBuild? {
        BuildDetector.identify(contigs.map { GenACGTKit.Contig(name: $0.name, length: $0.length) }).build
    }

    /// Mean depth over the sequence of chromosomes 1–22, X, Y (measured when full, else mapped reads × read length),
    /// as labs quote it: the reference's gaps (N, 7.7% of GRCh37, 5.3% of GRCh38) hold no reads, so they are left out.
    public var meanDepth: Double? {
        let length = Double(nuclear.map(\.length).reduce(0, +))
        guard length > 0 else { return nil }
        let sequence = KitQuality.readableShare(build) ?? 1
        if isFull {
            let weighted = nuclear.compactMap { c in c.meanDepth.map { $0 * Double(c.length) } }.reduce(0, +)
            return weighted / length / sequence
        }
        guard let readLength = sample?.meanReadLength, readLength > 0 else { return nil }
        return Double(nuclear.map(\.mapped).reduce(0, +)) * readLength / length / sequence
    }

    /// Share of chromosomes 1–22, X, Y covered by at least one read (full stats only).
    public var breadth: Double? {
        guard isFull else { return nil }
        let length = nuclear.map(\.length).reduce(0, +)
        guard length > 0 else { return nil }
        return Double(nuclear.compactMap(\.coveredBases).reduce(0, +)) / Double(length)
    }

    /// Chromosomal sex from the X and Y reads against the autosomes.
    /// Read from the counts themselves: written out as idxstats text and parsed back, it was a tenth of the main thread
    /// while the kit's page was drawn again and again.
    public var sex: SexEstimate? {
        SexEstimate.estimate(counts: contigs.lazy.map { ($0.name, Double($0.length), Double($0.mapped)) })
    }

    /// The X and Y reads sit between a man's and a woman's (`SexEstimate.isUnclear`): no sex, and no Y searched by itself.
    public var sexIsUnclear: Bool {
        coversGenome && SexEstimate.isUnclear(counts: contigs.lazy.map { ($0.name, Double($0.length), Double($0.mapped)) })
    }

    /// Enough reads on the mitochondrion to call it: false for a Y-only file (FTDNA's Big Y), and for a Y capture whose
    /// chrM holds only off-target reads (Genopoisk's Strelka00: 1,062 reads, under 1x after duplicates; some Strelka kits
    /// capture the mitochondrion, some don't). The call takes a base from 10 reads or more, so a few stray reads found
    /// no branch on the MTree and stood as a Problem. A genome at 0.5x reads its mitochondrion at about 75x.
    public var hasMitochondrion: Bool {
        contigs.contains { contig in
            guard BuildDetector.canonical(contig.name) == "MT", contig.mapped > 0, contig.length > 0 else { return false }
            let depth = depth(contig) ?? Double(contig.mapped) * 150 / Double(contig.length)
            return depth >= Self.readableMTDepth
        }
    }

    /// The mitochondrion's depth (from the counts) below which it is not called.
    public static let readableMTDepth = 20.0

    /// Y and MT in a genome's header with no read on them: the lab cut them out (MyHeritage's CRAM of @PersonK:
    /// 4.8x on chr1, nothing on Y or MT), so the file tells no Y or mtDNA haplogroup, and no sex. Empty for a file that
    /// holds them, and for one that does not cover the genome (a Y and MT cut).
    public var cutOut: [String] {
        guard coversGenome else { return [] }
        return ["Y", "MT"].filter { part in primary.contains { BuildDetector.canonical($0.name) == part && $0.mapped == 0 } }
    }

    /// Depth of chromosome Y (chrY, Y): measured when full, else estimated. Nil when the build has no Y.
    public var yDepth: Double? {
        primary.first { BuildDetector.canonical($0.name) == "Y" }.flatMap(depth)
    }

    /// Mapped gigabases (mapped reads × mean read length).
    public var mappedGigabases: Double? {
        sample.map { Double(mappedReads) * $0.meanReadLength / 1e9 }
    }

    /// Gigabases the file holds, mapped or not (every read × mean read length): what a realign reads. A file's size says
    /// less: a CRAM with lossless qualities (WGS Extract's) holds half as many bases a byte again as a lab's.
    public var totalGigabases: Double? {
        guard let length = sample?.meanReadLength, length > 0, totalReads > 0 else { return nil }
        return Double(totalReads) * length / 1e9
    }

    /// Depth of one chromosome: measured when full, else estimated from its mapped reads.
    public func depth(_ contig: Contig) -> Double? {
        if let depth = contig.meanDepth { return depth }
        guard let readLength = sample?.meanReadLength, contig.length > 0 else { return nil }
        return Double(contig.mapped) * readLength / Double(contig.length)
    }

    // MARK: Parsing

    /// `samtools idxstats`: name, length, mapped, unmapped.
    public static func parse(idxstats text: String) -> (contigs: [Contig], unplaced: Int) {
        var contigs: [Contig] = []
        var unplaced = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 4, let length = Int(f[1]), let mapped = Int(f[2]), let unmapped = Int(f[3]) else { continue }
            if f[0] == "*" { unplaced += unmapped; continue }
            contigs.append(Contig(name: String(f[0]), length: length, mapped: mapped, unmapped: unmapped))
        }
        return (contigs, unplaced)
    }

    /// `samtools coverage`: #rname startpos endpos numreads covbases coverage meandepth meanbaseq meanmapq.
    public static func merge(coverage text: String, into contigs: [Contig]) -> [Contig] {
        var rows: [String: [Substring]] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(separator: "\t")
            if f.count >= 9 { rows[String(f[0])] = f }
        }
        return contigs.map { contig in
            guard let f = rows[contig.name] else { return contig }
            var c = contig
            c.coveredBases = Int(f[4])
            c.meanDepth = Double(f[6])
            c.meanBaseQuality = Double(f[7])
            c.meanMappingQuality = Double(f[8])
            return c
        }
    }

    /// SAM records (no header): read length, insert size, pairing, duplicates, mapping quality.
    /// Secondary and supplementary records are skipped.
    public static func sample(samLines text: String) -> Sample? {
        var counter = SampleCounter()
        for line in text.split(whereSeparator: \.isNewline) { counter.add(line) }
        return counter.sample
    }

    /// The read sample counted a line at a time as samtools writes it: 200,000 SAM lines (67 MB at 50x) are never held
    /// whole (6 December 2026: held as text, then split and joined, they took the app to 629 MB for a minute).
    public struct SampleCounter: Sendable {
        var reads = 0, bases = 0, paired = 0, duplicates = 0, mapped = 0, highQuality = 0
        var inserts: [Int] = []
        public init() {}

        public mutating func add(_ line: Substring) {
            let f = line.split(separator: "\t", maxSplits: 10, omittingEmptySubsequences: false)
            guard f.count >= 10, let flag = Int(f[1]) else { return }
            if flag & 0x900 != 0 { return }
            reads += 1
            let sequence = f[9]
            // A CRAM read without its reference has no SEQ: the CIGAR still gives the length.
            bases += sequence == "*" ? queryLength(cigar: f[5]) : sequence.count
            if flag & 0x1 != 0 { paired += 1 }
            if flag & 0x400 != 0 { duplicates += 1 }
            if flag & 0x4 == 0 {
                mapped += 1
                if let mapq = Int(f[4]), mapq >= 30, mapq != 255 { highQuality += 1 }
            }
            if flag & 0x2 != 0, flag & 0x40 != 0, let tlen = Int(f[8]), tlen != 0, abs(tlen) < 10_000 {
                inserts.append(abs(tlen))
            }
        }

        public var sample: Sample? {
            guard reads > 0 else { return nil }
            let sorted = inserts.sorted()
            return Sample(reads: reads, meanReadLength: Double(bases) / Double(reads),
                          medianInsertSize: sorted.isEmpty ? nil : sorted[sorted.count / 2],
                          pairedShare: Double(paired) / Double(reads), duplicateShare: Double(duplicates) / Double(reads),
                          highMappingQualityShare: mapped == 0 ? 0 : Double(highQuality) / Double(mapped))
        }
    }

    /// Read length from a CIGAR: M, I, S, =, X consume the read.
    public static func queryLength(cigar: Substring) -> Int {
        var total = 0, number = 0
        for c in cigar.utf8 {
            if c >= 48 && c <= 57 { number = number * 10 + Int(c - 48); continue }
            if [77, 73, 83, 61, 88].contains(c) { total += number }  // M I S = X
            number = 0
        }
        return total
    }

    /// True when every primary chromosome has its row from samtools coverage.
    public var hasCoverageRows: Bool { isFull && !primary.isEmpty && primary.allSatisfy { $0.coveredBases != nil } }

    // MARK: Measuring

    public enum Failure: Error, LocalizedError {
        case noIndex(String)
        case tool(String)
        public var errorDescription: String? {
            switch self {
            case .noIndex(let name): "\(name) has no index (.bai, .crai, or .csi). Prepare or index the file first."
            case .tool(let message): message
            }
        }
    }

    /// Reads the statistics with the bundled samtools. `full` reads the whole file (minutes on a 30x genome).
    /// A CRAM needs its reference FASTA for the sample and for `coverage`.
    /// Where a measurement is, for its progress: the index and the read sample, the whole file (full only), then the
    /// mixture check's windows.
    public enum Phase: Sendable, Equatable {
        case sample
        /// The whole file, read in pieces side by side: the pieces that ended hold `done` of the `of` mapped reads.
        case coverage(done: Int, of: Int)
        case mixture(done: Int, of: Int)
    }

    @concurrent
    public static func measure(_ file: URL, samtools: URL, environment: [String: String], reference: URL? = nil,
                               full: Bool, threads: Int = 4, sampleReads: Int = 200_000,
                               phase: (@Sendable (Phase) -> Void)? = nil,
                               quick: (@Sendable (AlignmentStats) -> Void)? = nil) async throws -> AlignmentStats {
        phase?(.sample)
        // A file without an index (a Y/MT BAM from WGS Extract, say) gets one in GenACGT's cache.
        let path: String
        do { path = try HaplogroupFinder.indexedPath(file, samtools: samtools, environment: environment) }
        catch { throw Failure.noIndex(file.lastPathComponent) }
        let ref = reference.map { ["--reference", $0.path] } ?? []
        var environment = environment
        // Without its FASTA, htslib would fetch a CRAM's reference from the EBI, a few GB, silently.
        if reference == nil, file.isCRAM { environment["REF_PATH"] = "/nonexistent/%s" }
        // A CRAM without its reference cannot decode SEQ: ask for every other field (flags, CIGAR, TLEN).
        let fields = reference == nil && file.isCRAM ? ["--input-fmt-option", "required_fields=0x1FF"] : []
        let idx = ForensicsReader.output(samtools, ["idxstats", path], environment: environment, limit: 64 << 20)
        guard idx.status == 0 else { throw Failure.tool("samtools idxstats could not read \(file.lastPathComponent).") }
        var (contigs, unplaced) = parse(idxstats: idx.text)
        // The read sample comes from 44 small windows across the autosomes (30% and 70% along each), not the file's
        // start: that is chromosome 1's telomere, all repeats, which reads as poor mapping quality.
        var counter = SampleCounter()
        ForensicsReader.forEachLine(samtools, ["view"] + fields + ref + [path] + sampleRegions(contigs), environment: environment,
                                    lines: sampleReads) { counter.add($0) }
        var sample = counter.sample
        // A small or sparse file (a synthetic test genome, a low-pass kit) may have too few reads there: take its start.
        if (sample?.reads ?? 0) < 1_000 {
            var start = SampleCounter()
            ForensicsReader.forEachLine(samtools, ["view"] + fields + ref + [path], environment: environment, lines: sampleReads) { start.add($0) }
            sample = start.sample ?? sample
        }
        if full {
            // What the counts and the sample tell (sex, coverage, Y depth) in seconds, before the whole file is read.
            quick?(AlignmentStats(contigs: contigs, unplacedUnmapped: unplaced, sample: sample, isFull: false))
            // samtools coverage has no thread option: one pass over a 43 GB BAM kept one core of ten busy for about
            // 18 minutes. The chromosomes are read side by side through the index instead (`coveragePieces`).
            let text = try coverageSideBySide(path, contigs: contigs, samtools: samtools, reference: reference,
                                              environment: environment, workers: threads, phase: phase)
            contigs = merge(coverage: text, into: contigs)
            guard contigs.contains(where: { $0.coveredBases != nil }) else {
                throw Failure.tool(reference == nil && file.isCRAM
                    ? "samtools coverage needs the CRAM's reference FASTA. Put it in the Reference Genome folder."
                    : "samtools coverage gave no rows for \(file.lastPathComponent).")
            }
        }
        var stats = AlignmentStats(contigs: contigs, unplacedUnmapped: unplaced, sample: sample, isFull: full)
        // One person or a mix: allele balance in the same windows (needs the reference to tell the other allele).
        let windows = sampleRegions(contigs)
        if let reference, !windows.isEmpty {
            // One region at a time through the index: a BED list (-l) makes samtools read the whole file (minutes).
            var counter = Mixture.Counter(), anyLine = false
            for (i, region) in windows.enumerated() {
                phase?(.mixture(done: i, of: windows.count))
                // A window counts only when samtools read it without an error (as its whole output did before); no pileup
                // line in any window leaves the mixture unknown, as before.
                var window = Mixture.Counter(), lines = 0
                let status = ForensicsReader.forEachLine(samtools, ["mpileup", "-A", "-Q", "20", "-q", "30", "-f", reference.path, "-r", region, path],
                                                         environment: environment, bytes: 16 << 20) { window.add($0); lines += 1 }
                if status == 0, lines > 0 { counter.variable += window.variable; counter.odd += window.odd; anyLine = true }
            }
            if anyLine {
                stats.mixture = counter.mixture
                stats.mixture?.duplicatesUnmarked = sample.map { $0.duplicateShare == 0 }
            }
        }
        return stats
    }

    /// One piece of the whole-file read: a primary chromosome on its own (`coverage -r`), or every other contig in one
    /// pipe (`view -u` of their regions into `coverage -`: a GRCh38 analysis set has 2,700 alts and decoys, a process
    /// each would cost more than their reads). `weight` is its mapped reads, for the order and the progress.
    struct CoveragePiece: Equatable {
        enum Kind: Equatable { case contig(String), others([String]) }
        let kind: Kind
        let weight: Int
    }

    /// The pieces, the heaviest first, so the longest one (chromosome 1) starts at once and the small ones fill in.
    static func coveragePieces(_ contigs: [Contig]) -> [CoveragePiece] {
        let primary = Set(BuildDetector.primaryOrder)
        var pieces: [CoveragePiece] = []
        var others: [Contig] = []
        for contig in contigs {
            if primary.contains(BuildDetector.canonical(contig.name)) { pieces.append(.init(kind: .contig(contig.name), weight: contig.mapped)) }
            else { others.append(contig) }
        }
        if !others.isEmpty {
            pieces.append(.init(kind: .others(others.map(\.name)), weight: others.map(\.mapped).reduce(0, +)))
        }
        return pieces.sorted { $0.weight > $1.weight }
    }

    /// A contig named as a region: htslib reads `HLA-A*01:01:01:01` as a position unless it is in braces.
    static func region(_ name: String) -> String { name.contains(":") ? "{\(name)}" : name }

    /// `samtools coverage` over the whole file, in pieces run `workers` at a time; their rows in one text for `merge`.
    /// The others' pipe also prints the primary chromosomes (no reads in it): it goes first, so their own rows win.
    static func coverageSideBySide(_ path: String, contigs: [Contig], samtools: URL, reference: URL?,
                                   environment: [String: String], workers: Int,
                                   phase: (@Sendable (Phase) -> Void)?) throws -> String {
        let pieces = coveragePieces(contigs)
        let total = max(1, pieces.map(\.weight).reduce(0, +))
        let ref = reference.map { ["--reference", $0.path] } ?? []
        final class Results: @unchecked Sendable {
            let lock = NSLock()
            var next = 0, done = 0
            var texts: [String?]
            var failure: String?
            init(_ count: Int) { texts = Array(repeating: nil, count: count) }
        }
        let results = Results(pieces.count)
        phase?(.coverage(done: 0, of: total))
        DispatchQueue.concurrentPerform(iterations: max(1, min(workers, pieces.count))) { _ in
            while true {
                results.lock.lock()
                let i = results.next
                results.next += 1
                let stop = results.failure != nil
                results.lock.unlock()
                guard i < pieces.count, !stop else { return }
                let out: (text: String, status: Int32)
                switch pieces[i].kind {
                case .contig(let name):
                    out = ForensicsReader.output(samtools, ["coverage"] + ref + ["-r", region(name), path],
                                                 environment: environment, limit: 16 << 20)
                case .others(let names):
                    // $0 samtools, $1 the file, $2 the reference or "", then the regions.
                    let script = """
                        set -o pipefail; s="$0"; p="$1"; r="$2"; shift 2
                        if [ -n "$r" ]; then "$s" view -u --reference "$r" "$p" "$@" | "$s" coverage --reference "$r" -
                        else "$s" view -u "$p" "$@" | "$s" coverage -; fi
                        """
                    out = ForensicsReader.output(URL(fileURLWithPath: "/bin/bash"),
                                                 ["-c", script, samtools.path, path, reference?.path ?? ""] + names.map(region),
                                                 environment: environment, limit: 64 << 20)
                }
                results.lock.lock()
                if out.status == 0 {
                    results.texts[i] = out.text
                    results.done += pieces[i].weight
                } else if results.failure == nil {
                    results.failure = String(out.text.suffix(200))
                }
                let done = results.done
                results.lock.unlock()
                phase?(.coverage(done: done, of: total))
            }
        }
        if let failure = results.failure { throw Failure.tool("samtools coverage stopped: \(failure)") }
        let isOthers = pieces.map { if case .others = $0.kind { true } else { false } }
        let order = pieces.indices.filter { isOthers[$0] } + pieces.indices.filter { !isOthers[$0] }
        return order.compactMap { results.texts[$0] }.joined(separator: "\n")
    }

    /// 10 kb windows at 30% and 70% along chromosomes 1–22 (away from telomeres and most centromeres); none when the file
    /// has no autosomes (a Y and MT cut), so its reads are taken from the start.
    static func sampleRegions(_ contigs: [Contig]) -> [String] {
        contigs.filter { Int(BuildDetector.canonical($0.name)).map { (1...22).contains($0) } ?? false }
            .flatMap { contig in [0.3, 0.7].map { fraction in
                let start = Int(Double(contig.length) * fraction)
                return "\(contig.name):\(start)-\(start + 10_000)"
            } }
    }

    /// Full statistics are kept in the sessions database (FileResults), found again after a rename or a move.
    public static func cached(for file: URL) -> AlignmentStats? {
        FileResults.read("stats", for: file).flatMap(read(kept:))
    }

    /// Kept packed since 23 December 2026 (a file's statistics are 90 kB of JSON); a row written before is the JSON itself.
    static func read(kept: Data) -> AlignmentStats? {
        let data = kept.first == UInt8(ascii: "{") ? kept : Deflate.unpackKept(kept) ?? kept
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Older full stats without coverage rows (samtools coverage did not run): measure again.
        guard var stats = try? decoder.decode(AlignmentStats.self, from: data), !stats.isFull || stats.hasCoverageRows else { return nil }
        if stats.mixture != nil, stats.mixture?.duplicatesUnmarked == nil {
            stats.mixture?.duplicatesUnmarked = stats.sample.map { $0.duplicateShare == 0 }
        }
        return stats
    }

    public func save(for file: URL) {
        if let data = try? kept() { FileResults.write("stats", data, for: file) }
    }

    func kept() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        return Deflate.pack(data) ?? data
    }
}
