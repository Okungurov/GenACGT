import Foundation

/// AI predictions: AlphaMissense (Google DeepMind; Cheng et al., Science 2023; Zenodo record 10813168, CC BY 4.0) scores
/// every possible single-letter change to the amino acids of human proteins for how likely it is to harm the protein.
/// GenACGT reads the genome at the coding bases AlphaMissense covers (its 71 million changes' positions, joined into
/// exons), calls its single-base variants, and looks each up in AlphaMissense's table, all on this Mac: nothing is sent
/// anywhere. Shown are the variants ClinVar classes neither pathogenic nor benign (one star or more) nor common, scored likely pathogenic at 0.9 or more, in genes linked
/// to disease (Orphanet), read by 10 reads or more: a model's prediction, not a clinical classification.
public enum AlphaMissense {
    public static let table = "AlphaMissense_hg38.tsv.gz"
    public static let regions = "regions_hg38.tsv"
    /// The map of the table's blocks (`AlphaMissenseIndex`), made once beside it.
    public static let index = "AlphaMissense_hg38.blocks.json"
    public static let url = URL(string: "https://zenodo.org/api/records/10813168/files/AlphaMissense_hg38.tsv.gz/content")!
    public static let source = "AlphaMissense (Google DeepMind; Cheng et al., Science 2023), Zenodo record 10813168, CC BY 4.0"
    /// The score from which a change is shown (AlphaMissense calls 0.564 and up likely pathogenic).
    public static let shownFrom = 0.9

    public static func isInstalled(in folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: table).path) }

    /// Below this the list of coding stretches is cut short (a whole one, about 178,000 lines, is 3–4 MB): `plan` makes it again.
    static let regionsLeast: Int64 = 2 << 20

    /// The coding stretches AlphaMissense covers, its positions joined where 101 bases apart or less (about 178,000 exons,
    /// 33 million bases): what mpileup reads. Made once from the table by `AlphaMissenseIndex.codingStretches` (2.4 s, every
    /// core, libdeflate); until 5 December 2026 by this program through gzip -dc (94 s), kept as the rule the tests hold it to.
    static let regionsProgram = #"NR>4 { if ($1==c && $2<=e+101) { if ($2>e) e=$2 } else { if (c!="") print c"\t"s"\t"e; c=$1; s=$2; e=$2 } } END { if (c!="") print c"\t"s"\t"e }"#


    public static func plan(file: URL, reference: URL, sample: String?, male: Bool?, data folder: URL, folders: RunFolders,
                            tools: ToolSet, threads: Int, runID: UUID = UUID()) throws -> PipelinePlan {
        let work = Pipelines.workFolder(folders, runID)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let tableFile = folder.appending(path: table), regionsFile = folder.appending(path: regions)
        let ploidy = work.appending(path: "ploidy.txt"), samples = work.appending(path: "samples.txt")
        let sexed = try MicroarrayExport.writePloidy(ploidy, samples: samples, sample: sample, male: male, reference: reference)
        let input = PharmCAT.input(file)
        let parallel = max(1, min(threads, 12))
        var steps: [PipelineStep] = []
        // The list is written beside itself and put in place only whole: written in place, a cancel left a cut list that every
        // later report took as made and read the genome at part of the exons, with no word of it. A list below
        // `regionsLeast` is one such cut list (whole, about 178,000 lines, 3–4 MB): made again.
        let partialRegions = folder.appending(path: regions + ".partial")
        if InputScanner.size(regionsFile) < regionsLeast {
            steps.append(PipelineStep("Find the coding bases AlphaMissense covers (once)", .task { _ in
                try AlphaMissenseIndex.codingStretches(table: tableFile, to: partialRegions)
            }, weight: 3))
            steps.append(PipelineStep("Keep the list of coding bases", .task { context in
                let fm = FileManager.default
                guard InputScanner.size(partialRegions) >= regionsLeast else {
                    throw PipelineError.message("The list of coding bases AlphaMissense covers came out short "
                        + "(\(InputScanner.size(partialRegions).formatted(.byteCount(style: .file)))): its table may be incomplete; download it again.")
                }
                try? fm.removeItem(at: regionsFile)
                try fm.moveItem(at: partialRegions, to: regionsFile)
                context.log("\(regions): \(InputScanner.size(regionsFile).formatted(.byteCount(style: .file)))")
            }, weight: 0))
        }
        let keys = work.appending(path: "keys.tsv"), matches = work.appending(path: "matches.tsv")
        steps.append(PipelineStep("Read the genome’s coding variants", .task { context in
            // The exons in pieces along the genome, read side by side (mpileup works on one core).
            let lines = try String(contentsOf: regionsFile, encoding: .utf8).split(separator: "\n")
            let perPiece = (lines.count + parallel - 1) / parallel
            var chains: [CommandChain] = [], pieces: [URL] = []
            for (index, start) in stride(from: 0, to: lines.count, by: max(1, perPiece)).enumerated() {
                let piece = work.appending(path: String(format: "regions_%02d.tsv", index)), out = work.appending(path: String(format: "calls_%02d.vcf", index))
                try (lines[start..<min(lines.count, start + perPiece)].joined(separator: "\n") + "\n").write(to: piece, atomically: true, encoding: .utf8)
                pieces.append(out)
                chains.append(CommandChain([
                    ToolCommand(tools.bcftools, ["mpileup", "-f", reference.path, "-R", piece.path, "-a", "FORMAT/AD,FORMAT/DP",
                                                 "-q", "20", "-Q", "20", "-d", "500", "-Ou", input]),
                    ToolCommand(tools.bcftools, ["call", "-mv", "-V", "indels"] + (sexed ? ["--ploidy-file", ploidy.path, "-S", samples.path] : ["--ploidy", "GRCh38"])
                                + ["-Ov", "-o", out.path]),
                ]))
            }
            let total = chains.count
            try await context.run(chains, parallel: parallel) { done in context.progress(Double(done) / Double(total), "\(done) of \(total) pieces") }
            var out = ""
            for piece in pieces { out += variantKeys(vcf: (try? String(contentsOf: piece, encoding: .utf8)) ?? "") }
            try out.write(to: keys, atomically: true, encoding: .utf8)
        }, weight: 30))
        // Only the table's blocks the variants fall in are inflated, through the map of its blocks (made once, about 1.5 s).
        let indexFile = folder.appending(path: index)
        steps.append(PipelineStep("Look each variant up in AlphaMissense", .task { context in
            let (map, made) = try AlphaMissenseIndex.load(table: tableFile, kept: indexFile)
            if made { context.log("\(index): the map of the table's \(map.offsets.count) blocks, made once") }
            let found = try map.matches(keys: String(contentsOf: keys, encoding: .utf8), table: tableFile)
            try found.write(to: matches, atomically: true, encoding: .utf8)
            context.log("AlphaMissense's lines for the variants: \(found.split(separator: "\n").count)")
        }, weight: 4))
        steps.append(PipelineStep("Keep the AI predictions with \(file.lastPathComponent)", .task { _ in
            let text = (try? String(contentsOf: matches, encoding: .utf8)) ?? ""
            PredictionsReport(source: source, hits: Self.hits(fromMatches: text)).save(for: file)
        }, weight: 1))
        var plan = PipelinePlan(kind: .health, title: "AI predictions of \(file.lastPathComponent) (AlphaMissense)", steps: steps + [Pipelines.cleanup(work)],
                                outputs: [], environment: tools.environment, workingDirectory: work, logURL: Pipelines.logURL(folders, .health, runID))
        plan.threads = parallel
        plan.partials = [partialRegions, indexFile.appendingPathExtension("partial")]
        return plan
    }

    /// One line per called single-base variant: CHROM:POS:REF:ALT, copies, reads, reads with it.
    public static func variantKeys(vcf: String) -> String {
        var out = ""
        for line in vcf.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10 else { continue }
            let format = f[8].split(separator: ":"), values = f[9].split(separator: ":")
            func field(_ name: String) -> Substring? { format.firstIndex(of: Substring(name)).flatMap { $0 < values.count ? values[$0] : nil } }
            let gt = field("GT") ?? "."
            let alleles = gt.split(whereSeparator: { $0 == "/" || $0 == "|" }).compactMap { Int($0) }
            let depth = field("DP").flatMap { Int($0) } ?? 0
            let ad = (field("AD") ?? "").split(separator: ",").compactMap { Int($0) }
            for (index, alt) in f[4].split(separator: ",").enumerated() where alt.count == 1 && f[3].count == 1 {
                let copies = alleles.filter { $0 == index + 1 }.count
                guard copies > 0 else { continue }
                // A haploid call (a man's X) is one copy of one.
                let altReads = index + 1 < ad.count ? ad[index + 1] : 0
                out += "\(f[0]):\(f[1]):\(f[3]):\(alt)\t\(alleles.count == 1 ? 2 : copies)\t\(depth)\t\(altReads)\n"
            }
        }
        return out
    }

    /// AlphaMissense's matched rows (its ten columns, then copies, reads, reads with it) as hits, likely pathogenic only.
    public static func hits(fromMatches text: String) -> [PredictionsReport.Hit] {
        text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 13, f[9] == "likely_pathogenic", let position = Int(f[1]), let score = Double(f[8]) else { return nil }
            return PredictionsReport.Hit(chrom: String(f[0]), position: position, ref: String(f[2]), alt: String(f[3]), uniprot: String(f[5]),
                                         transcript: String(f[6]), protein: String(f[7]), score: score, copies: Int(f[10]) ?? 1,
                                         depth: Int(f[11]) ?? 0, altReads: Int(f[12]) ?? 0)
        }
    }
}

/// What AlphaMissense predicts for the person's variants: every likely pathogenic one, kept with the file (file_results
/// kind alphamissense); what the report shows is chosen from them (`HealthReportDocument.predictions`).
public struct PredictionsReport: Sendable, Equatable, Codable {
    public struct Hit: Sendable, Equatable, Codable, Identifiable {
        public var chrom: String
        public var position: Int
        public var ref: String
        public var alt: String
        public var uniprot: String
        public var transcript: String
        /// "C988F": the amino acid, its place in the protein, the one it becomes.
        public var protein: String
        public var score: Double
        public var copies: Int
        public var depth: Int
        public var altReads: Int
        public var id: String { "\(chrom):\(position):\(ref):\(alt)" }

        public init(chrom: String, position: Int, ref: String, alt: String, uniprot: String, transcript: String, protein: String,
                    score: Double, copies: Int, depth: Int, altReads: Int) {
            self.chrom = chrom; self.position = position; self.ref = ref; self.alt = alt; self.uniprot = uniprot; self.transcript = transcript
            self.protein = protein; self.score = score; self.copies = copies; self.depth = depth; self.altReads = altReads
        }

        /// Read clearly enough to show: 10 reads or more, and one copy on 30% of them or more (two copies on 80%).
        public var isClear: Bool {
            guard depth >= HealthFinding.fewestReads, depth > 0 else { return false }
            let share = Double(altReads) / Double(depth)
            return copies == 2 ? share >= 0.8 : share >= 0.3
        }

        public var uniProtURL: URL? { URL(string: "https://www.uniprot.org/uniprotkb/\(uniprot)/entry") }
        /// AlphaFold's page of the protein, which draws AlphaMissense's scores along it.
        public var alphaFoldURL: URL? { URL(string: "https://alphafold.ebi.ac.uk/entry/\(uniprot)") }
    }

    public var source: String
    public var hits: [Hit]
    public var madeAt: Date

    public init(source: String, hits: [Hit], madeAt: Date = .now) { self.source = source; self.hits = hits; self.madeAt = madeAt }

    public static func cached(for file: URL) -> PredictionsReport? {
        FileResults.read("alphamissense", for: file).flatMap { try? JSONDecoder().decode(PredictionsReport.self, from: $0) }
    }

    public func save(for file: URL) {
        if let data = try? JSONEncoder().encode(self) { FileResults.write("alphamissense", data, for: file) }
    }
}

/// Protein accessions to gene names (UniProt, CC BY 4.0; `scripts/build_alphamissense_genes.py`), shipped in
/// BundledResources/health/alphamissense_genes.tsv.
public struct ProteinGenes: Sendable, Equatable {
    public var genes: [String: String]
    public init(genes: [String: String]) { self.genes = genes }

    public static func load(_ url: URL) -> ProteinGenes? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var genes: [String: String] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t")
            if f.count == 2 { genes[String(f[0])] = String(f[1]) }
        }
        return genes.isEmpty ? nil : ProteinGenes(genes: genes)
    }
}
