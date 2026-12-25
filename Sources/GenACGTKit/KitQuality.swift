import Foundation

/// How good a kit's whole-genome file is, and what it is good enough for: coverage, how much of the genome is read,
/// mapping, duplicates, read and mapping quality, insert size, the sex chromosomes, the mitochondrion, chromosomes
/// read far less or more than the rest, and whether the lab's file is whole (MD5). From the statistics GenACGT already
/// measures (idxstats and a read sample; samtools coverage when Full Statistics ran). Thresholds are the usual ones for
/// 30x short-read genomes; they say what to expect, not a diagnosis.
public enum KitQuality {
    /// Y depth (single copy) that reads every SNP, and the depth under which the deepest branches go missing. GenACGT's
    /// own marks: YFull states none.
    public static let plentyY = 6.0, thinY = 3.0

    /// Share of the Y's sequence read at least once that YFull's reports show for a full Y (Big Y-700 on T2T reads 43–46%,
    /// 76% of GRCh38's), and under which only part of the branch's SNPs are read (a good Strelka capture on T2T: 26%, 1,173
    /// positive SNPs against about 3,000; a failed one 3%, 247). GenACGT's own marks from a forum table of YFull reports
    /// (`docs/BIGY.md`): YFull states none. Depth alone says too little for a capture: 13.7x mean, 2x median.
    public static let fullYRead = 0.40, partYRead = 0.15

    /// Bases of the Y's sequence, its gaps (N) left out: GRCh38's analysis set (PARs masked, as YFull's 23.6 Mb region),
    /// T2T's whole Y. Nil for a build not measured (GRCh37): then the Y's length.
    static func ySequence(_ build: GenomeBuild?) -> Double? {
        switch build {
        case .grch38?: 23_636_355
        case .t2t?: 62_460_029
        default: nil
        }
    }

    /// Share of the Y's sequence read at least once (Full Statistics only).
    public static func yRead(_ stats: AlignmentStats, build: GenomeBuild? = nil) -> Double? {
        guard stats.isFull, let y = stats.primary.first(where: { BuildDetector.canonical($0.name) == "Y" }),
              let covered = y.coveredBases, y.length > 0 else { return nil }
        return min(1, Double(covered) / (ySequence(build ?? stats.build) ?? Double(y.length)))
    }

    /// A Y-only file's health in one line (a Big Y, a Y capture, a Y and MT cut): its depth, and the share of the Y read
    /// when Full Statistics measured it.
    public static func yOnlySummary(_ y: Double, read: Double? = nil) -> String {
        let share = read.map { String(format: ", %.0f%% of it read", $0 * 100) } ?? ""
        if let read, read < partYRead {
            return String(format: "Little of the Y read · %.1fx", y) + share + ": the branch may stay shallow"
        }
        if let read, read < fullYRead {
            return String(format: "Part of the Y read · %.1fx", y) + share + ": fewer SNPs than a full Y"
        }
        return String(format: y >= plentyY ? "Good for YFull · Y at %.1fx" : "Thin Y · %.1fx: the deepest branches may be missed", y) + share
    }

    public enum Verdict: Int, Sendable, Comparable, Codable {
        case good, fair, poor, unknown
        public static func < (a: Verdict, b: Verdict) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Check: Sendable, Equatable, Identifiable {
        public var id: String
        public var title: String
        public var value: String
        public var verdict: Verdict
        /// What the number means and what to do about it.
        public var note: String
        /// Not every kit can have it (only some labs publish an MD5): shown grey and left out of the counts until done.
        public var optional = false
    }

    /// What the kit is good enough for.
    public struct Use: Sendable, Equatable, Identifiable {
        public var id: String { title }
        public var title: String
        public var verdict: Verdict
        public var note: String
    }

    public struct Report: Sendable, Equatable {
        public var checks: [Check]
        public var uses: [Use]
        /// Measured with samtools coverage (breadth, base and mapping quality per chromosome).
        public var isFull: Bool

        public var worst: Verdict { checks.map(\.verdict).filter { $0 != .unknown }.max() ?? .unknown }
        /// The test can't stand for one person (DNA of more than one): unusable whatever the other numbers say.
        public var isUnusable: Bool { checks.contains { $0.id == "mixture" && $0.verdict == .poor } }
        /// One line for the kit card, which outlives the files: "Good · 14 good, 2 fair", "Unusable · more than one person's DNA".
        public var summary: String {
            if isUnusable { return "Unusable · more than one person’s DNA" }
            let word = switch worst { case .good: "Good"; case .fair: "Fair"; case .poor: "Poor"; case .unknown: "Not measured" }
            let counts = [(Verdict.good, "good"), (.fair, "fair"), (.poor, "poor")].compactMap { verdict, name in
                count(verdict) > 0 ? "\(count(verdict)) \(name)" : nil
            }
            return ([word] + (counts.isEmpty ? [] : [counts.joined(separator: ", ")]) + (isFull ? [] : ["sample only"])).joined(separator: " · ")
        }
        public func count(_ verdict: Verdict) -> Int { checks.filter { $0.verdict == verdict && !($0.optional && $0.verdict == .unknown) }.count }
    }

    /// md5Matches: the lab's file checked against the lab's sum (nil: not checked).
    /// Share of chromosomes 1–22, X, Y that is sequence, not gaps (N): counted in hs37d5 and GRCh38 (GDC's d1.vd1);
    /// T2T has no gaps. Reads can only land on sequence, so breadth is measured against it.
    public static func readableShare(_ build: GenomeBuild?) -> Double? {
        switch build {
        case .grch37?: 2_858_658_097.0 / 3_095_677_412.0
        case .grch38?: 2_923_716_080.0 / 3_088_269_832.0
        case .t2t?: 1
        default: nil
        }
    }

    /// build: the reference the file is aligned to (breadth against its sequence, not its gaps).
    /// file: how the file is laid out (sorted, indexed), when the caller knows its header.
    public static func report(_ stats: AlignmentStats, md5Matches: Bool? = nil, build: GenomeBuild? = nil, file: AlignmentFileStatus? = nil) -> Report {
        var checks: [Check] = []
        func add(_ id: String, _ title: String, _ value: String, _ verdict: Verdict, _ note: String) {
            checks.append(Check(id: id, title: title, value: value, verdict: verdict, note: note))
        }
        let percent = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(1))

        // Coverage: how many reads lie over each base, on average.
        let depth = stats.meanDepth
        if let depth {
            // The mean takes in X and Y, so a male "30x" kit reads 27–29x: 25x and up is a full genome.
            let verdict: Verdict = depth >= 25 ? .good : depth >= 15 ? .fair : .poor
            add("coverage", "Coverage", String(format: "%.1fx", depth), verdict,
                depth >= 25 ? "A full 30x genome: enough for every use, medical reports included."
                : depth >= 15 ? "Enough for genealogy and microarray files; medical calls want 30x."
                : depth >= 4 ? "Low: microarray files will miss SNPs (shown as --); fine for haplogroups if Y and MT read well."
                : "Low-pass: needs imputation for a full microarray file.")
        } else {
            add("coverage", "Coverage", "—", .unknown, "Measured once a whole-genome BAM or CRAM is in the session.")
        }

        // Breadth: share of the genome read at least once (Full Statistics only).
        if let raw = stats.breadth {
            // GRCh37 is 7.7% gaps (N), GRCh38 5.3%: against its sequence, 92.3% of GRCh37 is all of it.
            let readable = readableShare(build)
            let breadth = readable.map { min(1, raw / $0) } ?? raw
            add("breadth", "Genome read", breadth.formatted(percent) + (readable.map { $0 < 1 ? " of its sequence" : "" } ?? ""),
                breadth >= 0.95 ? .good : breadth >= 0.9 ? .fair : .poor,
                breadth >= 0.95 ? "Nearly every base was read at least once"
                    + (readable.map { $0 < 1 ? String(format: " (%.1f%% of the reference's length; the rest is gaps, N)", raw * 100) : "" } ?? "") + "."
                : "Parts of the genome were not read: check coverage per chromosome (Stats › per chromosome).")
        } else if stats.coversGenome {
            add("breadth", "Genome read", "—", .unknown, "Session › Measure Full Statistics (⌥⇧⌘S) reads it: a few minutes on a 30x file.")
        }

        // Mapping: reads placed on the reference.
        if stats.totalReads > 0 {
            let share = stats.mappedShare
            add("mapped", "Reads mapped", share.formatted(percent), share >= 0.95 ? .good : share >= 0.85 ? .fair : .poor,
                share >= 0.95 ? "Almost every read found its place on the reference."
                : share >= 0.85 ? "Some reads did not map: usual for saliva kits, which carry 5–15% bacterial DNA from the mouth."
                : "Many reads did not map: much non-human DNA in the sample, or a reference that does not fit.")
        }

        if let sample = stats.sample {
            let dup = sample.duplicateShare
            add("duplicates", "Duplicates", dup.formatted(percent), dup <= 0.1 ? .good : dup <= 0.2 ? .fair : .poor,
                dup == 0 ? "None marked: the BAM may not have gone through duplicate marking (GenACGT's builds mark them)."
                : dup <= 0.1 ? "Few PCR or optical copies of the same fragment."
                : "Many copies of the same fragments: real coverage is lower than the reads suggest.")
            let mapq = sample.highMappingQualityShare
            add("mapq", "Mapping quality", "\(mapq.formatted(percent)) at MAPQ 30+", mapq >= 0.9 ? .good : mapq >= 0.8 ? .fair : .poor,
                mapq >= 0.9 ? "Reads are placed with confidence." : "Many reads could lie in more than one place (repeats, a poor reference fit).")
            if let insert = sample.medianInsertSize {
                add("insert", "Insert size", "\(insert) bp", (200...700).contains(insert) ? .good : .fair,
                    (200...700).contains(insert) ? "The usual fragment length for short-read genomes." : "Unusual fragment length: the library may be odd, the reads still work.")
            }
            add("reads", "Read length", String(format: "%.0f bp", sample.meanReadLength), sample.meanReadLength >= 100 ? .good : .fair,
                sample.meanReadLength >= 100 ? "Standard paired-end reads." : "Short reads map less well in repeats.")
        }

        // Base quality (Full Statistics).
        let nuclear = stats.primary.filter { BuildDetector.canonical($0.name) != "MT" }
        let qualities = nuclear.compactMap(\.meanBaseQuality)
        if !qualities.isEmpty {
            let q = qualities.reduce(0, +) / Double(qualities.count)
            add("baseq", "Base quality", String(format: "Q%.0f", q), q >= 30 ? .good : q >= 25 ? .fair : .poor,
                q >= 30 ? "One wrong base in a thousand or fewer." : "More sequencing errors than usual: calls need more reads to be sure.")
        }

        // Sex chromosomes.
        if let sex = stats.sex {
            let xy = sex.sex
            // XY reads X at about half the autosomes' depth and Y at about 0.3–0.5; XX reads X at about 1 and Y near 0.
            let usual = xy == .male ? (0.35...0.7).contains(sex.xRatio) : (0.75...1.25).contains(sex.xRatio) && sex.yRatio < 0.05
            add("sex", "Sex chromosomes", "\(xy.title) · X \(String(format: "%.2f", sex.xRatio)), Y \(String(format: "%.2f", sex.yRatio))",
                usual ? .good : .fair,
                usual ? "X and Y read at the depth \(xy.title) expects, against the autosomes."
                : "X or Y depth is unusual for \(xy.title): low coverage, a mixed sample, or worth a closer look.")
        }
        if let y = stats.yDepth, stats.sex?.sex == .male {
            // Y is single-copy: a male 30x kit reads it at 10–15x and every SNP is still called. GRCh37's and GRCh38's Y is half
            // gaps (N), which pulls the mean over its whole length down; T2T's has none (YFull's figures come from T2T).
            add("y", "Y chromosome", String(format: "%.1fx", y), y >= plentyY ? .good : y >= thinY ? .fair : .poor,
                y >= plentyY ? "Plenty for a Y search and YFull: one copy of Y, so its SNPs are called at far lower depth than the autosomes'. (6x is GenACGT's own mark; YFull states none.)"
                : y >= thinY ? "Thin but usable: most Y SNPs are called; the deepest branches may be missed."
                : "Too thin for YFull's deeper branches.")
            // A capture reads its targets deep and the rest thin, so its depth is no promise: the share of the Y read is.
            if let read = yRead(stats, build: build), read < fullYRead {
                add("yRead", "Y read", read.formatted(percent), read >= partYRead ? .fair : .poor,
                    read >= partYRead ? "Part of the Y was read: the branch is placed, with fewer of its SNPs than a full Y gives (a Big Y-700 reads 43–46% of T2T's Y)."
                    : "Little of the Y was read: the Y call may stay shallow, whatever the depth on the parts that were read.")
            }
        }
        if let mt = stats.primary.first(where: { BuildDetector.canonical($0.name) == "MT" }), let mtDepth = stats.depth(mt) {
            add("mt", "Mitochondrion", String(format: "%.0fx", mtDepth), mtDepth >= 50 ? .good : mtDepth >= 20 ? .fair : .poor,
                mtDepth >= 50 ? "Plenty for the mtDNA haplogroup and heteroplasmy." : "Thin mitochondrion: the mtDNA haplogroup may be less sure.")
        }

        // Chromosomes read far less or more than the rest: a failed region, a sample mix-up, or reference gaps.
        let autosomes = nuclear.filter { Int(BuildDetector.canonical($0.name)).map { (1...22).contains($0) } ?? false }
        let depths = autosomes.compactMap { c in stats.depth(c).map { (BuildDetector.canonical(c.name), $0) } }
        if depths.count >= 20 {
            let median = depths.map(\.1).sorted()[depths.count / 2]
            let odd = depths.filter { median > 0 && abs($0.1 / median - 1) > 0.35 }
            add("even", "Evenness", odd.isEmpty ? "all autosomes within 35%" : "chr" + odd.map(\.0).joined(separator: ", chr"),
                odd.isEmpty ? .good : .fair,
                odd.isEmpty ? "Every autosome is read about as deeply as the others."
                : "Read far from the others' depth: often gaps in the reference (GRCh37's short arms), sometimes worth a closer look.")
        }

        // One person's DNA, or a mix (a lab mixed samples or a sample was contaminated).
        if let mixture = stats.mixture {
            let share = mixture.oddShare.formatted(percent)
            if mixture.duplicatesUnmarked == true {
                add("mixture", "One person", "not judged · duplicates not marked", .unknown,
                    "No read in this file is marked a duplicate, so copies of one fragment count as several reads and a copied error looks like another person’s allele. Judged on a build of GenACGT’s, which marks duplicates.")
            } else if mixture.isMixed {
                add("mixture", "One person", "mixed · \(share) odd sites", .poor,
                    "The reads come from more than one person: alleles read at every share, not about 50% and 100%. The lab mixed samples or the sample was contaminated. Don’t upload its microarray file; ask the lab for a new test.")
            } else if mixture.isDoubtful {
                add("mixture", "One person", "\(share) odd sites", .fair,
                    "More sites read at odd shares than one person gives: possibly a little DNA of someone else. Worth a look.")
            } else {
                add("mixture", "One person", "\(share) odd sites", .good, "Alleles read at about 50% and 100%, as one person’s do.")
            }
        }

        // Laid out for reading by region: sorted by position, and indexed.
        if let file {
            switch file.sort {
            case .coordinate: add("sorted", "Sorted", "by position", .good, "Reads in genome order (@HD SO:coordinate), as an index needs.")
            case .queryname: add("sorted", "Sorted", "by read name", .poor, "Reads in pairs, not in genome order: it can’t be indexed or read by region. Sort it by position (samtools sort) for statistics, haplogroups, and exports.")
            case .unsorted: add("sorted", "Sorted", "no", .poor, "Reads in the aligner’s order: it can’t be indexed or read by region. Sort it by position (samtools sort) first.")
            case .unknown: add("sorted", "Sorted", "not stated", .fair, "The header gives no sort order (@HD SO). samtools treats it as unsorted; if it indexes, the reads are in order.")
            }
            switch file.index {
            case .beside(let url): add("indexed", "Indexed", url.pathExtension, .good, "\(url.lastPathComponent) beside it: reads by region go straight to their place.")
            case .cached: add("indexed", "Indexed", "GenACGT’s cache", .good, "GenACGT made an index in its cache, as the file’s folder stays untouched.")
            case .stale(let url): add("indexed", "Indexed", "older than the file", .fair, "\(url.lastPathComponent) is older than the file: the file changed after it was indexed, and reads by region may miss reads. Index it again.")
            case .none: add("indexed", "Indexed", "no", file.isSorted ? .fair : .poor, file.isSorted ? "No index yet: GenACGT builds one when the session opens (Run window)." : "Not sorted by position, so it can’t be indexed.")
            }
        }

        // The lab's file, whole.
        switch md5Matches {
        case true?: add("md5", "File checked", "MD5 ✓", .good, "The file matches the checksum the lab published.")
        case false?: add("md5", "File checked", "MD5 differs", .poor, "The file is not what the lab sent: download it again.")
        case nil:
            add("md5", "File checked", "no lab sum", .unknown,
                "Some labs (Dante) publish an MD5 for each file: right-click the file in Source › Verify MD5… to check it is whole. Others (Nebula) publish none.")
            checks[checks.count - 1].optional = true
        }

        return Report(checks: checks, uses: uses(stats, checks: checks), isFull: stats.isFull)
    }

    private static func uses(_ stats: AlignmentStats, checks: [Check]) -> [Use] {
        func verdict(_ id: String) -> Verdict { checks.first { $0.id == id }?.verdict ?? .unknown }
        guard let depth = stats.meanDepth else { return [] }
        var uses: [Use] = []
        let dup = stats.sample?.duplicateShare ?? 0
        // A mix of people is good for nothing that reads one person's genotypes.
        if stats.mixture?.isMixed == true {
            return ["Genealogy", "Health reports"].map { Use(title: $0, verdict: .poor, note: "The sample holds DNA of more than one person.") }
                + [Use(title: "Haplogroup Data", verdict: .fair, note: "Each man’s Y can be told apart, but not from this file alone.")]
        }
        uses.append(Use(title: "Genealogy", verdict: depth >= 10 ? .good : depth >= 4 ? .fair : .poor,
                        note: depth >= 10 ? "GEDmatch, MyHeritage, FTDNA: a full 23andMe v5 file." : "Microarray files will have gaps; imputation helps."))
        if stats.sex?.sex == .male {
            let y = checks.contains { $0.id == "yRead" } ? max(verdict("y"), verdict("yRead")) : verdict("y")
            uses.append(Use(title: "Haplogroup Data", verdict: y, note: y == .good ? "Deep Y for new branches." : "The Y call may stay shallow."))
        }
        uses.append(Use(title: "mtDNA", verdict: verdict("mt") == .unknown ? .fair : verdict("mt"), note: "Haplogroup from the mitochondrion."))
        let medical: Verdict = depth >= 25 && dup <= 0.15 && verdict("breadth") != .poor && verdict("mapped") != .poor ? .good : depth >= 20 ? .fair : .poor
        uses.append(Use(title: "Health reports", verdict: medical,
                        note: medical == .good ? "Deep and even enough for variant calls." : "Calls will miss variants: 30x is the usual floor."))
        return uses
    }
}
