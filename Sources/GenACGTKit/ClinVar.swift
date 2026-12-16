import Foundation

// Health reports, part (b): known disease variants. ClinVar (NCBI, public domain) lists variants with their clinical
// classification; GenACGT keeps the germline ones classified pathogenic or likely pathogenic with at least one review star
// (criteria provided), about 340,000 per build, and reads the kit's genotype at each: a genome's reads (bcftools at those
// sites), or a chip's genotypes at its positions. What it shows is no diagnosis: a chip's call of a rare variant is wrong
// more often than right (Weedon et al., BMJ 2021), and one copy of a recessive variant makes a carrier, not a patient.

/// One ClinVar variant GenACGT looks for.
public struct ClinVarSite: Sendable, Equatable, Codable {
    /// Canonical: "1"…"22", "X", "Y", "MT".
    public var chrom: String
    public var position: Int
    public var ref: String
    public var alt: String
    public var rsid: String?
    public var gene: String?
    /// ClinVar's preferred disease name, underscores as spaces ("Hereditary breast ovarian cancer syndrome").
    public var condition: String
    /// "Pathogenic", "Likely pathogenic", "Pathogenic/Likely pathogenic".
    public var significance: String
    /// ClinVar's review stars: 1 one submitter with criteria, 2 several without conflict, 3 an expert panel, 4 a guideline.
    public var stars: Int
    /// ClinVar's Variation ID: clinvar's page is ncbi.nlm.nih.gov/clinvar/variation/<id>/.
    public var variation: String
    /// How common the variant is in people (the highest of ExAC, 1000 Genomes, ESP), when ClinVar gives it.
    public var frequency: Double? = nil

    public init(chrom: String, position: Int, ref: String, alt: String, rsid: String? = nil, gene: String? = nil, condition: String,
                significance: String, stars: Int, variation: String, frequency: Double? = nil) {
        self.chrom = chrom; self.position = position; self.ref = ref; self.alt = alt; self.rsid = rsid; self.gene = gene
        self.condition = condition; self.significance = significance; self.stars = stars; self.variation = variation; self.frequency = frequency
    }

    public var isSNV: Bool { ref.count == 1 && alt.count == 1 }
    /// A/T or C/G: the same on both strands, so a chip's genotype can't tell which one it was read on.
    public var isPalindromic: Bool { isSNV && ["AT", "TA", "CG", "GC"].contains(ref + alt) }
    /// Under 1 in 1,000 people (or not measured): where chips are wrong more often than right.
    public var isRare: Bool { (frequency ?? 0) < 0.001 }
}

/// A ClinVar variant the kit carries.
public struct HealthFinding: Sendable, Equatable, Codable, Identifiable {
    public var site: ClinVarSite
    /// Copies of the variant: 1 (one of the two chromosomes; a carrier of a recessive condition), 2 (both).
    public var copies: Int
    /// Reads over the site and reads with the variant (a genome); nil from a chip.
    public var depth: Int?
    public var altReads: Int?
    public var fromChip: Bool
    public var id: String { site.variation + "|" + site.alt }

    public init(site: ClinVarSite, copies: Int, depth: Int? = nil, altReads: Int? = nil, fromChip: Bool) {
        self.site = site; self.copies = copies; self.depth = depth; self.altReads = altReads; self.fromChip = fromChip
    }

    /// Reads a genome's call needs before it says anything (GenACGT's mark): under it one read error is a variant, and one
    /// copy reads as two (a low-pass kit's one read of one called "two copies" of Hb SS disease).
    public static let fewestReads = 10

    /// Why it may not be real: a rare variant on a chip (Weedon et al.), a genome's site read by too few reads, or a
    /// variant on too few of the reads for one copy (under 30%: another person's DNA in the sample, or a misread) or for
    /// two (under 80%).
    public var doubt: String? {
        if fromChip, site.isRare { return "a rare variant on a chip: more often a chip error than real" }
        if let depth, depth < Self.fewestReads {
            return "only \(depth) read\(depth == 1 ? "" : "s") at this site: too few to tell a variant from a read error, or one copy from two"
        }
        if let depth, let alt = altReads, depth > 0 {
            let share = Double(alt) / Double(depth)
            if copies == 1, share < 0.3 { return "only \(alt) of \(depth) reads carry it (one copy reads about half): another person’s DNA in the sample, or a misread" }
            if copies == 2, share < 0.8 { return "\(alt) of \(depth) reads for two copies" }
        }
        return nil
    }
}

/// What a health report found, kept with the file (file_results kind health).
public struct HealthReport: Sendable, Equatable, Codable {
    /// ClinVar's release ("2026-11-02").
    public var clinvar: String
    public var build: String
    /// ClinVar sites looked at, and those the file read (a genome: covered by reads; a chip: one of its SNPs, called).
    public var checked: Int
    public var read: Int
    public var findings: [HealthFinding]
    public var fromChip: Bool
    public var madeAt: Date
    /// Set when the report was made from the reads kept earlier (not from the file): the day those reads were made.
    public var keptReadsFrom: Date?
    /// The rule a genome's calls were matched to ClinVar by (`currentRule`); nil is 1, before 22 November 2026.
    public var rule: Int?

    /// 2: a site and a call are one variant when their shortest forms are (`MinimalVariant`). Rule 1 matched their letters
    /// as written and met 7.8% of a genome's indels.
    public static let currentRule = 2
    /// A genome's report matched by an older rule: made again from the reads kept with it, no file read.
    public var isOlderRule: Bool { !fromChip && (rule ?? 1) < Self.currentRule }

    public init(clinvar: String, build: String, checked: Int, read: Int, findings: [HealthFinding], fromChip: Bool, madeAt: Date = .now,
                keptReadsFrom: Date? = nil) {
        self.clinvar = clinvar
        self.build = build
        self.checked = checked
        self.read = read
        self.findings = findings
        self.fromChip = fromChip
        self.madeAt = madeAt
        self.keptReadsFrom = keptReadsFrom
        self.rule = Self.currentRule
    }

    public static func cached(for file: URL) -> HealthReport? {
        // A report of no site read is a reading that never happened (a file gone before 13 December 2026 was kept so): none.
        FileResults.read("health", for: file).flatMap { try? JSONDecoder().decode(HealthReport.self, from: $0) }.flatMap { $0.read > 0 ? $0 : nil }
    }

    public func save(for file: URL) {
        if let data = try? JSONEncoder().encode(self) { FileResults.write("health", data, for: file) }
    }
}

public enum ClinVar {
    /// The pathogenic classifications kept (the first of CLNSIG's values).
    static let kept: Set<String> = ["Pathogenic", "Likely_pathogenic", "Pathogenic/Likely_pathogenic"]

    static func stars(_ review: String) -> Int {
        switch review {
        case "practice_guideline": 4
        case "reviewed_by_expert_panel": 3
        case "criteria_provided,_multiple_submitters,_no_conflicts": 2
        case "criteria_provided,_single_submitter": 1
        default: 0
        }
    }

    /// One line of ClinVar's VCF, when GenACGT keeps it: germline, pathogenic or likely pathogenic, one star or more.
    public static func site(_ line: Substring) -> ClinVarSite? {
        guard !line.hasPrefix("#") else { return nil }
        let f = line.split(separator: "\t", maxSplits: 8, omittingEmptySubsequences: false)
        guard f.count >= 8, let position = Int(f[1]) else { return nil }
        var info: [Substring: Substring] = [:]
        for item in f[7].split(separator: ";") {
            if let eq = item.firstIndex(of: "=") { info[item[..<eq]] = item[item.index(after: eq)...] }
        }
        // A modifier after a comma: low penetrance is still pathogenic (HFE, CHEK2, GBA1) and is kept, said in its
        // significance; any other (risk factor, …) is not a pathogenic finding (Valery Metov's review, 14 December 2026).
        guard let raw = info["CLNSIG"]?.split(separator: "|").first else { return nil }
        let parts = raw.split(separator: ",").map(String.init)
        guard let base = parts.first, kept.contains(base), parts.dropFirst().allSatisfy({ $0 == "_low_penetrance" }) else { return nil }
        let sig = parts.joined(separator: ",")
        let stars = stars(String(info["CLNREVSTAT"] ?? ""))
        guard stars >= 1 else { return nil }
        // ORIGIN is a bit field: 1 germline. A variant known only from tumours is no germline finding.
        if let origin = info["ORIGIN"].flatMap({ Int($0) }), origin != 0, origin & 1 == 0 { return nil }
        let alt = String(f[4])
        guard alt != ".", !alt.contains(","), !alt.contains("<") else { return nil }
        let condition = (info["CLNDN"].map(String.init) ?? "not provided")
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "|", with: "; ")
        let frequency = ["AF_EXAC", "AF_TGP", "AF_ESP"].compactMap { info[Substring($0)].flatMap { Double($0) } }.max()
        return ClinVarSite(chrom: BuildDetector.canonical(String(f[0])), position: position, ref: String(f[3]), alt: alt,
                           rsid: info["RS"].map { "rs" + $0.split(separator: "|")[0] },
                           gene: info["GENEINFO"].map { String($0.split(separator: ":")[0]) },
                           condition: condition, significance: sig.replacingOccurrences(of: ",_", with: ", ").replacingOccurrences(of: "_", with: " "),
                           stars: stars, variation: String(f[2]), frequency: frequency)
    }

    /// ClinVar's release date, from its header (##fileDate=2026-11-02).
    public static func release(_ line: Substring) -> String? {
        line.hasPrefix("##fileDate=") ? String(line.dropFirst("##fileDate=".count)) : nil
    }

    // MARK: Kept list

    static func line(_ s: ClinVarSite) -> String {
        [s.chrom, String(s.position), s.ref, s.alt, s.rsid ?? "", s.gene ?? "", s.condition, s.significance, String(s.stars), s.variation,
         s.frequency.map { String($0) } ?? ""]
            .map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t")
    }

    static func parse(line: Substring) -> ClinVarSite? {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 10, let position = Int(f[1]), let stars = Int(f[8]) else { return nil }
        return ClinVarSite(chrom: String(f[0]), position: position, ref: String(f[2]), alt: String(f[3]),
                           rsid: f[4].isEmpty ? nil : String(f[4]), gene: f[5].isEmpty ? nil : String(f[5]),
                           condition: String(f[6]), significance: String(f[7]), stars: stars, variation: String(f[9]),
                           frequency: f.count > 10 ? Double(f[10]) : nil)
    }

    /// Reads ClinVar's VCF (gzip) and keeps GenACGT's list, compressed (LZFSE): the sites and the release.
    /// `progress`: about how far through the file (0…1), every 100,000 lines, from its size: ClinVar's VCF packs about 51
    /// bytes a line. The step took minutes on an M1 Pro with nothing moving on screen, and read as hung (26 November 2026).
    public static func prepare(_ vcf: URL, to list: URL, progress: (@Sendable (Double) -> Void)? = nil) throws -> (count: Int, release: String) {
        var lines: [String] = []
        var benign: [UInt64] = []
        var release = "unknown"
        let expected = max(1.0, Double(InputScanner.size(vcf)) / 51)
        var read = 0
        try GzipLines.forEach(vcf) { line in
            read += 1
            if read % 100_000 == 0 { progress?(min(0.99, Double(read) / expected)) }
            if line.hasPrefix("#") {
                if let date = Self.release(line) { release = date }
                return
            }
            if let site = site(line) { lines.append(Self.line(site)) }
            else if let key = ClinVarBenign.key(line) { benign.append(key) }
        }
        guard lines.count > 10_000 else { throw HaplogroupFinder.Failure.tool("ClinVar gave only \(lines.count) pathogenic variants.") }
        let text = "# ClinVar \(release)\n" + lines.joined(separator: "\n") + "\n"
        let packed = try (Data(text.utf8) as NSData).compressed(using: .lzfse) as Data
        try FileManager.default.createDirectory(at: list.deletingLastPathComponent(), withIntermediateDirectories: true)
        try packed.write(to: list, options: .atomic)
        try ClinVarBenign.write(benign, to: ClinVarBenign.file(beside: list))
        return (lines.count, release)
    }

    /// GenACGT's list and ClinVar's release.
    public static func load(_ list: URL) -> (sites: [ClinVarSite], release: String)? {
        guard let packed = try? Data(contentsOf: list), let data = try? (packed as NSData).decompressed(using: .lzfse) as Data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        var release = "unknown"
        var sites: [ClinVarSite] = []
        sites.reserveCapacity(350_000)
        for line in text.split(separator: "\n") {
            if line.hasPrefix("# ClinVar ") { release = String(line.dropFirst("# ClinVar ".count)); continue }
            if let site = parse(line: line) { sites.append(site) }
        }
        return (sites, release)
    }

    // MARK: A genome

    /// bcftools' region list (-R): chromosome and position, in the file's own names ("chr1" or "1") and in its order.
    public static func regions(_ sites: [ClinVarSite], contigs: [String]) -> String {
        var name: [String: String] = [:]
        var order: [String: Int] = [:]
        for (i, contig) in contigs.enumerated() {
            let canonical = BuildDetector.canonical(contig)
            if name[canonical] == nil { name[canonical] = contig; order[canonical] = i }
        }
        let placed = sites.filter { name[$0.chrom] != nil }
            .sorted { (order[$0.chrom]!, $0.position) < (order[$1.chrom]!, $1.position) }
        var seen = Set<String>()
        var lines: [String] = []
        for site in placed {
            let line = "\(name[site.chrom]!)\t\(site.position)"
            if seen.insert(line).inserted { lines.append(line) }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The genome's calls at the sites (bcftools call -m, every site, with FORMAT/AD): what it carries, and how many sites
    /// it read (a call with reads over it).
    public static func findings(calls: String, sites: [ClinVarSite]) -> (read: Int, findings: [HealthFinding]) {
        findings(reads: HealthReads.parse(calls), sites: sites)
    }

    // MARK: A chip

    /// A chip's genotypes at its positions ("A", "G": its two alleles), and the variants it carries. Only single-base
    /// variants: a chip reads no insertions or deletions by position. A raw-data text file (23andMe, AncestryDNA,
    /// MyHeritage, FTDNA) says no strand: A/T and C/G sites are left out (a TT there was AA on the other strand in a
    /// converted 23andMe file, where Genotek's VCF read 0/0), and so is a genotype with a base that is neither the
    /// reference's nor the variant's. A VCF's genotypes are against the reference: all are read.
    public static func findings(genotypes: [String: [Character]], sites: [ClinVarSite], isVCF: Bool = false) -> (read: Int, findings: [HealthFinding]) {
        var read = 0
        var found: [HealthFinding] = []
        for site in sites where site.isSNV && (isVCF || !site.isPalindromic) {
            guard let alleles = genotypes["\(site.chrom):\(site.position)"], !alleles.isEmpty else { continue }
            let ref = Character(site.ref), alt = Character(site.alt)
            guard alleles.allSatisfy({ $0 == ref || $0 == alt }) else { continue }
            read += 1
            let copies = alleles.filter { $0 == alt }.count
            if copies > 0 { found.append(HealthFinding(site: site, copies: min(copies, 2), depth: nil, altReads: nil, fromChip: true)) }
        }
        return (read, sorted(found))
    }

    /// The ones without doubt first, then best reviewed, then two copies before one.
    static func sorted(_ findings: [HealthFinding]) -> [HealthFinding] {
        findings.sorted { ($0.doubt == nil ? 1 : 0, $0.site.stars, $0.copies, $0.site.gene ?? "") > ($1.doubt == nil ? 1 : 0, $1.site.stars, $1.copies, $1.site.gene ?? "") }
    }
}

extension ChipTest {
    /// Every called genotype, by "chrom:position" (canonical names), with the file's rsIDs beside them.
    public static func genotypes(_ file: File) -> (byPosition: [String: [Character]], positions: [String: (chrom: String, position: Int)])? {
        guard let text = try? String(contentsOf: file.url, encoding: .utf8) else { return nil }
        var byPosition: [String: [Character]] = [:]
        var positions: [String: (String, Int)] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == "," }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            var chrom: String, position: Int, alleles: [Character], rsid: String
            if file.isVCF {
                guard f.count >= 10, let p = Int(f[1]) else { continue }
                chrom = BuildDetector.canonical(f[0]); position = p; rsid = f[2]
                let options = [f[3]] + f[4].split(separator: ",").map(String.init)
                let gt = f[9].split(separator: ":").first.map(String.init) ?? "."
                alleles = gt.split(whereSeparator: { $0 == "/" || $0 == "|" }).compactMap { Int($0).flatMap { $0 < options.count ? options[$0] : nil } }
                    .compactMap { $0.count == 1 ? $0.first : nil }
            } else {
                guard f.count >= 4, let p = Int(f[2]) else { continue }
                chrom = BuildDetector.chipChromosome(f[1]); position = p; rsid = f[0]
                alleles = Array(f.count >= 5 && f[3].count == 1 ? f[3] + f[4] : f[3]).filter { "ACGT".contains($0) }
            }
            if rsid.hasPrefix("rs") { positions[rsid] = (chrom, position) }
            guard !alleles.isEmpty else { continue }
            byPosition["\(chrom):\(position)"] = alleles
        }
        return (byPosition, positions)
    }

    /// The build a chip's positions are on, from the positions themselves (not its header): its rsIDs against a panel's
    /// GRCh37 positions (23andMe v5). Most at the panel's position: GRCh37; most elsewhere: another build (GRCh38 or
    /// NCBI36). Nil with too few rsIDs in common.
    public static func buildByPositions(_ positions: [String: (chrom: String, position: Int)], panel: SNPPanel)
        -> (onPanelBuild: Bool, matching: Int, compared: Int)? {
        var matching = 0, compared = 0
        for snp in panel.snps where !["X", "Y", "MT"].contains(snp.chrom) {
            guard let mine = positions[snp.rsid], mine.chrom == snp.chrom else { continue }
            compared += 1
            if mine.position == snp.position { matching += 1 }
            if compared >= 20_000 { break }
        }
        guard compared >= 500 else { return nil }
        let share = Double(matching) / Double(compared)
        return (share >= 0.95, matching, compared)
    }
}

extension Pipelines {
    /// The genome's genotype at every ClinVar site: bcftools mpileup at those positions only (-R, through the index, so
    /// not the whole file) and bcftools call (diploid, every site, allele depths). Progress is how far bcftools has read
    /// into the file (the sites go in order). The calls stay in the work folder for the report; the caller removes it.
    /// The same from a VCF of the whole genome the lab made (Sequencing's snp-indel.genome.vcf.gz, a gVCF on GRCh38): its records
    /// at ClinVar's sites (bcftools view -T, no index needed), read as a BAM's calls are.
    public static func healthReport(vcf: URL, sites: [ClinVarSite], contigs: [String], folders: RunFolders, tools: ToolSet,
                                    runID: UUID = UUID()) throws -> (plan: PipelinePlan, calls: URL, work: URL) {
        let work = workFolder(folders, runID)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let regions = work.appending(path: "clinvar_sites.tsv")
        try ClinVar.regions(sites, contigs: contigs).write(to: regions, atomically: true, encoding: .utf8)
        let calls = work.appending(path: "clinvar_calls.vcf")
        var step = PipelineStep.run("Read the lab’s genotype at \(sites.count.formatted()) ClinVar sites",
                                    ToolCommand(tools.bcftools, ["view", "-T", regions.path, "-Ov", vcf.path]), stdout: calls,
                                    weight: Double(InputScanner.size(vcf)) / 1e9)
        let size = InputScanner.size(vcf)
        step.probe = { pids in
            guard size > 0, let position = OpenFiles.readPosition(of: vcf.path, in: pids) else { return nil }
            return RunProgress(fraction: min(1, Double(position) / Double(size)), detail: "through \(vcf.lastPathComponent)")
        }
        let plan = PipelinePlan(kind: .health, title: "Health report of \(vcf.lastPathComponent)", steps: [step], outputs: [],
                                environment: tools.environment, workingDirectory: work, logURL: logURL(folders, .health, runID))
        return (plan, calls, work)
    }

    public static func healthReport(_ file: URL, reference: URL, sites: [ClinVarSite], contigs: [String], folders: RunFolders,
                                    tools: ToolSet, threads: Int, sample: String? = nil, male: Bool? = nil,
                                    runID: UUID = UUID()) throws -> (plan: PipelinePlan, calls: URL, work: URL) {
        let work = workFolder(folders, runID)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // A man's X outside the PARs and his Y are called with one copy (a woman has no Y), by the sample's @RG SM; the
        // mitochondrion stays diploid, so a heteroplasmy reads as one copy of two. Sex unknown: every site diploid, as before.
        let ploidy = work.appending(path: "ploidy.txt"), samples = work.appending(path: "samples.txt")
        let sexed = try MicroarrayExport.writePloidy(ploidy, samples: samples, sample: sample, male: male, reference: reference, diploidMT: true)
        let calling = sexed ? ["--ploidy-file", ploidy.path, "-S", samples.path] : []
        let regions = work.appending(path: "clinvar_sites.tsv")
        try ClinVar.regions(sites, contigs: contigs).write(to: regions, atomically: true, encoding: .utf8)
        let calls = work.appending(path: "clinvar_calls.vcf")
        // The index beside the file, else GenACGT's cached one (the lab's folder stays untouched).
        let input = HaplogroupFinder.hasIndex(file) ? file.path
            : HaplogroupFinder.cachedIndex(for: file).map { file.path + "##idx##" + $0.path } ?? file.path
        // mpileup works on one core, and on a CRAM every jump to a site decodes the slice around it: 285,632 sites of a
        // 4.8x MyHeritage CRAM took half an hour in one piece. The sites go in pieces along the genome, read side by side.
        let lines = try String(contentsOf: regions, encoding: .utf8).split(separator: "\n")
        let parallel = max(1, min(threads, 12))
        let pieceCount = max(1, min(lines.count, parallel * 2))
        let perPiece = (lines.count + pieceCount - 1) / max(1, pieceCount)
        var pieces: [URL] = []
        var chains: [CommandChain] = []
        var pieceSites: [[(chrom: String, position: Int)]] = []
        for (index, start) in stride(from: 0, to: lines.count, by: max(1, perPiece)).enumerated() {
            let piece = work.appending(path: String(format: "clinvar_sites_%02d.tsv", index))
            let slice = lines[start..<min(lines.count, start + perPiece)]
            pieceSites.append(slice.compactMap { line in
                let fields = line.split(separator: "\t")
                guard fields.count >= 2, let position = Int(fields[1]) else { return nil }
                return (String(fields[0]), position)
            })
            try (slice.joined(separator: "\n") + "\n").write(to: piece, atomically: true, encoding: .utf8)
            let out = work.appending(path: String(format: "clinvar_calls_%02d.vcf", index))
            pieces.append(out)
            chains.append(CommandChain([
                ToolCommand(tools.bcftools, ["mpileup", "-f", reference.path, "-R", piece.path, "-a", "FORMAT/AD,FORMAT/DP",
                                             "-q", "20", "-Q", "20", "-d", "500", "-Ou", input]),
                ToolCommand(tools.bcftools, ["call", "-m"] + calling + ["-Ov"]),
            ], stdout: out))
        }
        let total = chains.count
        let (pieceFiles, pieceChains) = (pieces, chains)
        // The genome the pieces walk along, for the run's strip (the reference's own lengths, from its .fai).
        let lengths = FastaIndex.read(URL(fileURLWithPath: reference.path + ".fai")) ?? []
        let stretches = GenomeProgress.siteStretches(pieceSites, contigs: lengths)
        let assembly = BuildDetector.identify(lengths).build?.rawValue
        let step = PipelineStep("Read the genotype at \(sites.count.formatted()) ClinVar sites", .task { context in
            @Sendable func report(_ pieces: PieceProgress) {
                let map = lengths.isEmpty ? nil
                    : GenomeProgress.pieces(stretches: stretches, contigs: lengths, progress: pieces, assembly: assembly)
                let done = pieces.finished
                context.progress(Double(done) / Double(total), "\(done) of \(total) pieces" + (map?.currentText.map { " · reading \($0)" } ?? ""), genome: map)
            }
            report(PieceProgress(total: total, running: Set(0..<min(total, parallel))))
            try await context.run(pieceChains, parallel: parallel, onPieces: report)
            // One VCF: the first piece's header, then every piece's calls in genome order.
            var joined = ""
            for (index, piece) in pieceFiles.enumerated() {
                let text = (try? String(contentsOf: piece, encoding: .utf8)) ?? ""
                joined += index == 0 ? text : text.split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.hasPrefix("#") && !$0.isEmpty }.joined(separator: "\n") + "\n"
                try? FileManager.default.removeItem(at: piece)
            }
            try joined.write(to: calls, atomically: true, encoding: .utf8)
        }, weight: Double(InputScanner.size(file)) / 1e9 / Double(parallel))
        let plan = PipelinePlan(kind: .health, title: "Health report of \(file.lastPathComponent)", steps: [step], outputs: [],
                                environment: tools.environment, workingDirectory: work, logURL: logURL(folders, .health, runID))
        return (plan, calls, work)
    }
}

/// A VCF of the whole genome from the lab (Sequencing's ….snp-indel.genome.vcf.gz): its build from its ##contig lengths.
/// Small VCFs (structural variants, copy number, a chip's) are not one.
public struct LabGenomeVCF: Sendable, Equatable {
    public var url: URL
    public var build: GenomeBuild
    public var contigs: [String]

    public static let minimumSize: Int64 = 50_000_000

    /// Reads the header (gzip, the first MB): nil when it is no whole-genome VCF on a known build. Starts a process: not on the main thread.
    public static func read(_ url: URL) -> LabGenomeVCF? {
        let name = url.lastPathComponent.lowercased()
        guard name.hasSuffix(".vcf.gz") || name.hasSuffix(".vcf"), InputScanner.size(url) >= minimumSize,
              ![".sv.", ".cnv.", "structural"].contains(where: name.contains) else { return nil }
        let header = ForensicsReader.head(of: url, bytes: 1 << 20)
        let contigs = parseContigs(header)
        guard let build = BuildDetector.identify(contigs).build, build == .grch37 || build == .grch38 else { return nil }
        return LabGenomeVCF(url: url, build: build, contigs: contigs.map(\.name))
    }

    /// ##contig=<ID=1,length=248956422> lines.
    public static func parseContigs(_ header: String) -> [Contig] {
        header.split(separator: "\n").prefix { $0.hasPrefix("#") }.filter { $0.hasPrefix("##contig=<") }.compactMap { line -> Contig? in
            let body = line.dropFirst("##contig=<".count).dropLast(line.hasSuffix(">") ? 1 : 0)
            var id: String?, length: Int?
            for field in body.split(separator: ",") {
                let pair = field.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                if pair[0] == "ID" { id = String(pair[1]) }
                if pair[0] == "length" { length = Int(pair[1]) }
            }
            guard let id, let length else { return nil }
            return Contig(name: id, length: length)
        }
    }
}


/// Single-base changes ClinVar classes benign or likely benign (one review star or more), or that it says are common (1% or
/// more in ExAC, 1000 Genomes, or ESP): made from the same VCF as the pathogenic list, beside it. AlphaMissense's
/// predictions leave them out (Valery Metov's review, 14 December 2026: a 3-star benign polymorphism AlphaMissense scores
/// high was shown as unclassified). A VUS or a 0-star benign record hides nothing. Each change is one number (chromosome,
/// position, ref, alt), sorted: about a million are 8 MB, looked up by binary search.
public struct ClinVarBenign: Sendable {
    let keys: [UInt64]

    static let benign: Set<String> = ["Benign", "Likely_benign", "Benign/Likely_benign"]
    static let chromosomes: [String: UInt64] = Dictionary(uniqueKeysWithValues: BuildDetector.primaryOrder.enumerated().map { ($1, UInt64($0 + 1)) })
    static let bases: [Character: UInt64] = ["A": 0, "C": 1, "G": 2, "T": 3]

    public static func file(beside list: URL) -> URL { list.deletingPathExtension().deletingPathExtension().appendingPathExtension("benign") }

    public static func pack(chrom: String, position: Int, ref: String, alt: String) -> UInt64? {
        guard let c = chromosomes[BuildDetector.canonical(chrom)], position > 0, position < 1 << 32, ref.count == 1, alt.count == 1,
              let r = bases[Character(ref.uppercased())], let a = bases[Character(alt.uppercased())] else { return nil }
        return c << 40 | UInt64(position) << 4 | r << 2 | a
    }

    /// The key of a VCF line that is such a change, else nil.
    static func key(_ line: Substring) -> UInt64? {
        guard !line.hasPrefix("#") else { return nil }
        let f = line.split(separator: "\t", maxSplits: 8, omittingEmptySubsequences: false)
        guard f.count >= 8, f[3].count == 1, f[4].count == 1, let position = Int(f[1]) else { return nil }
        var info: [Substring: Substring] = [:]
        for item in f[7].split(separator: ";") {
            if let eq = item.firstIndex(of: "=") { info[item[..<eq]] = item[item.index(after: eq)...] }
        }
        let sig = info["CLNSIG"].map { String($0.split(separator: "|").first ?? "") } ?? ""
        let classed = benign.contains(sig) && ClinVar.stars(String(info["CLNREVSTAT"] ?? "")) >= 1
        let common = ["AF_EXAC", "AF_TGP", "AF_ESP"].contains { info[Substring($0)].flatMap { Double($0) }.map { $0 >= 0.01 } ?? false }
        guard classed || common else { return nil }
        return pack(chrom: String(f[0]), position: position, ref: String(f[3]), alt: String(f[4]))
    }

    static func write(_ keys: [UInt64], to url: URL) throws {
        let sorted = Array(Set(keys)).sorted()
        let raw = sorted.withUnsafeBytes { Data($0) }
        try ((raw as NSData).compressed(using: .lzfse) as Data).write(to: url, options: .atomic)
    }

    public static func load(_ url: URL) -> ClinVarBenign? {
        guard let packed = try? Data(contentsOf: url), let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              raw.count % 8 == 0 else { return nil }
        return ClinVarBenign(keys: raw.withUnsafeBytes { Array($0.bindMemory(to: UInt64.self)) })
    }

    public init(keys: [UInt64]) { self.keys = keys.sorted() }

    public func contains(chrom: String, position: Int, ref: String, alt: String) -> Bool {
        guard let key = Self.pack(chrom: chrom, position: position, ref: ref, alt: alt) else { return false }
        var low = 0, high = keys.count
        while low < high {
            let middle = (low + high) / 2
            if keys[middle] < key { low = middle + 1 } else { high = middle }
        }
        return low < keys.count && keys[low] == key
    }
}
