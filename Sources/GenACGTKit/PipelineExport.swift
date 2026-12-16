import Foundation

/// Microarray raw data and VCFs from a BAM.
extension Pipelines {
    // MARK: BAM -> microarray raw data and VCFs (Scenario 9)

    /// What an export writes. Several in one run read the file once at the chip's positions (with every Y and
    /// mitochondrial site for the panel VCF); the whole-genome VCF reads the genome in pieces, in parallel.
    public enum ExportOutput: String, Sendable, CaseIterable, Codable, Hashable, Identifiable {
        /// 23andMe v5 raw data (rsid, chromosome, position, genotype).
        case twentyThreeAndMeV5
        /// The same table, and zipped, as GEDmatch takes uploads.
        case gedmatch
        /// Genotek's style: the chip's positions, every Y marker (yleaf's and YFull's), and the whole mitochondrion.
        case panelVCF
        /// Every variant of the genome, for health reports (Gene2Rx and GenVue take GRCh37 or GRCh38), bgzipped and indexed.
        case genomeVCF
        /// Every base read, the variants and blocks of the reference between them (gVCF: read by 1–9 reads, or by 10 or
        /// more; a stretch with no line was not read): what tells "not read" from "the reference's base". No consumer
        /// service takes it; it is for the person's archive, research, and calling again with other kits.
        case genomeGVCF

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .twentyThreeAndMeV5: "23andMe v5"
            case .gedmatch: "GEDmatch"
            case .panelVCF: "Panel VCF"
            case .genomeVCF: "Whole-genome VCF"
            case .genomeGVCF: "Whole-genome gVCF"
            }
        }

        /// What a run that writes it is called: the file and what it is for, where the name alone does not say
        /// ("Whole-genome VCF export" read as a mystery; it is for health reports).
        public var runTitle: String {
            switch self {
            case .genomeVCF: "the whole-genome VCF for health reports"
            case .genomeGVCF: "the whole-genome gVCF for the archive"
            case .panelVCF: "the panel VCF"
            default: title
            }
        }

        /// The microarray table of a text output.
        public var microarray: MicroarrayFormat? {
            switch self {
            case .twentyThreeAndMeV5: .twentyThreeAndMeV5
            case .gedmatch: .gedmatch
            case .panelVCF, .genomeVCF, .genomeGVCF: nil
            }
        }

        public var fileExtension: String {
            switch self {
            case .twentyThreeAndMeV5: "\(MicroarrayFormat.twentyThreeAndMeV5.fileSuffix).txt"
            case .gedmatch: "\(MicroarrayFormat.gedmatch.fileSuffix).zip"
            case .panelVCF: "panel.vcf"
            case .genomeVCF: "genome.vcf.gz"
            case .genomeGVCF: "genome.g.vcf.gz"
            }
        }

        /// Read at the panel's positions (one pileup serves them all); the whole-genome VCFs are not.
        public var readsPanelSites: Bool { !readsGenome }
        /// Reads the whole genome in pieces.
        public var readsGenome: Bool { self == .genomeVCF || self == .genomeGVCF }

        /// bcftools call's arguments after -m: variants only, or every site read with the reference's in blocks.
        // The gVCF's blocks part at 1, the chip's 4 reads, and 10: a block's MIN_DP then tells every base in it was read
        // 4 times or more, so the chip files read from it keep their rule (`MicroarrayExport.minDepth`).
        var callArguments: [String] { self == .genomeGVCF ? ["--gvcf", "1,\(MicroarrayExport.minDepth),10"] : ["-v"] }
    }

    public struct ExportRequest: Sendable {
        public var bam: URL
        public var contigs: [Contig]
        public var build: GenomeBuild?
        public var reference: ReferenceStatus
        public var manifest: MicroarrayManifest
        public var manifestName: String
        /// What the run writes, in `ExportOutput.allCases` order.
        public var outputs: [ExportOutput]
        /// The panel VCF's sites beyond the chip's, in the input's coordinates with canonical names ("Y", "MT"):
        /// `VCFPanel.extraSites`.
        public var panelSites: [(chrom: String, position: Int)]
        /// nil: estimate from chrY depth.
        public var sex: ChromosomalSex?
        public var kit: KitIdentity
        public var coverage: Double?
        /// A gVCF of this BAM made before: the chip's files are read from it, not from the reads.
        public var gvcf: URL?

        public init(bam: URL, contigs: [Contig], build: GenomeBuild?, reference: ReferenceStatus, manifest: MicroarrayManifest,
                    manifestName: String, outputs: [ExportOutput], panelSites: [(chrom: String, position: Int)] = [],
                    sex: ChromosomalSex?, kit: KitIdentity, coverage: Double?) {
            self.bam = bam
            self.contigs = contigs
            self.build = build
            self.reference = reference
            self.manifest = manifest
            self.manifestName = manifestName
            self.outputs = ExportOutput.allCases.filter(outputs.contains)
            self.panelSites = panelSites
            self.sex = sex
            self.kit = kit
            self.coverage = coverage
        }

        /// One microarray table.
        public init(bam: URL, contigs: [Contig], build: GenomeBuild?, reference: ReferenceStatus, manifest: MicroarrayManifest,
                    manifestName: String, format: MicroarrayFormat, sex: ChromosomalSex?, kit: KitIdentity, coverage: Double?) {
            self.init(bam: bam, contigs: contigs, build: build, reference: reference, manifest: manifest, manifestName: manifestName,
                      outputs: [format == .gedmatch ? .gedmatch : .twentyThreeAndMeV5], sex: sex, kit: kit, coverage: coverage)
        }

        /// Positions in the output file: the panel's for the microarray tables (GRCh37 for 23andMe v5 and GEDmatch), the
        /// input's for the VCFs.
        public func assembly(for output: ExportOutput) -> String {
            output.microarray != nil ? (manifest.outputBuild ?? manifest.build)?.rawValue ?? "unknown" : build?.rawValue ?? "unknown"
        }

        /// The VCFs' sample name: the kit ID, letters, digits, "-", "_", "." only (bcftools' read-group file splits at spaces).
        public var sampleName: String {
            let clean = String(kit.kitID.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "_" })
            return clean.isEmpty ? "SAMPLE" : clean
        }
    }

    /// Dante_DN000001_GRCh37_32.5x.23andMe_v5.txt, …panel.vcf, …genome.vcf.gz
    public static func exportOutput(_ request: ExportRequest, _ output: ExportOutput, folders: RunFolders) -> URL {
        folders.file(.export, ArtifactNaming.fileName(kit: request.kit, assembly: request.assembly(for: output),
                                                     coverage: request.coverage, ext: output.fileExtension))
    }

    /// The file itself when its path has no white space, else a link to it (and links to its index beside it: x.bam.bai,
    /// x.bai, x.cram.crai, x.csi) in a folder of the system's temporary directory, which has none.
    static func spacelessLink(_ file: URL, runID: UUID) throws -> URL {
        guard file.path.contains(where: \.isWhitespace) else { return file }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "genacgt-input-\(runID.uuidString.prefix(8))")
        guard !folder.path.contains(where: \.isWhitespace) else { return file }
        let manager = FileManager.default
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appending(path: "input.\(file.pathExtension.isEmpty ? "bam" : file.pathExtension)")
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        for suffix in [".bai", ".crai", ".csi"] where manager.fileExists(atPath: file.path + suffix) {
            try manager.createSymbolicLink(atPath: link.path + suffix, withDestinationPath: file.path + suffix)
        }
        let bare = file.deletingPathExtension().path + ".bai"
        if manager.fileExists(atPath: bare) {
            try manager.createSymbolicLink(atPath: link.deletingPathExtension().path + ".bai", withDestinationPath: bare)
        }
        return link
    }

    /// The whole-genome VCF's pieces: the main chromosomes (1–22, X, Y, MT) cut into stretches of `size` bases, in the
    /// file's order, so 18 bcftools keep busy to the end.
    public static func genomeRegions(_ contigs: [Contig], size: Int = 20_000_000) -> [String] {
        let main = Set((1...22).map(String.init) + ["X", "Y", "MT"])
        var regions: [String] = []
        for contig in contigs where main.contains(BuildDetector.canonical(contig.name)) && contig.length > 0 {
            var start = 1
            while start <= contig.length {
                let end = min(contig.length, start + size - 1)
                regions.append("\(contig.name):\(start)-\(end)")
                start = end + 1
            }
        }
        return regions
    }

    /// idxstats -> sex -> parallel mpileup | call | query at the panel's positions -> 23andMe v5, GEDmatch (+ zip), the
    /// panel VCF; then, when asked, the whole genome in pieces -> one bgzipped, indexed VCF.
    public static func export(_ request: ExportRequest, folders: RunFolders, plan: ResourcePlan, tools: ToolSet,
                              runID: UUID = UUID()) -> PipelinePlan {
        let work = workFolder(folders, runID)
        let log = logURL(folders, .export, runID)
        let idxstats = work.appending(path: "idxstats.txt")
        let parallel = max(1, plan.threads)
        let outputs = request.outputs
        let sample = request.sampleName
        let ploidy = work.appending(path: "ploidy.txt")
        let samples = work.appending(path: "samples.txt")

        // A step's weight follows the file (gigabytes), so a rate learned on one kit carries to another (`StepSpeedBook`).
        let bamGB = gigabytes(InputScanner.size(request.bam))
        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        steps += referenceSteps(request.reference, tools: tools, engine: nil)
        if !FileManager.default.fileExists(atPath: request.bam.path + ".bai"),
           !FileManager.default.fileExists(atPath: request.bam.deletingPathExtension().path + ".bai"),
           !FileManager.default.fileExists(atPath: request.bam.path + ".crai") {
            steps.append(.run("Index the BAM", ToolCommand(tools.samtools, ["index", "-@", Pipelines.indexThreads, request.bam.path])))
        }
        steps.append(.run("Measure chromosome depth (idxstats)", ToolCommand(tools.samtools, ["idxstats", request.bam.path]), stdout: idxstats))

        // The sex the calls use (X and Y ploidy), once for every output.
        steps.append(PipelineStep("Decide the chromosomal sex", .task { context in
            let counts = try? String(contentsOf: idxstats, encoding: .utf8)
            let estimate = counts.flatMap(SexEstimate.estimate)
            // No estimate (a Y-only file has no autosomes to compare with): reads on Y are a man's, never zeroed as a woman's.
            let sex = request.sex ?? estimate?.sex ?? ((counts.map { SexEstimate.readsOnY(idxstats: $0) } ?? 0) > 0 ? .male : .female)
            if request.sex == nil, estimate == nil { context.log("sex not estimated from the depths: \(sex == .male ? "reads on Y, so male" : "no read on Y, so female")") }
            if let estimate {
                context.log("chrY depth \(estimate.yRatio.formatted(.number.precision(.fractionLength(3)))) × autosomes, chrX \(estimate.xRatio.formatted(.number.precision(.fractionLength(2)))) × -> \(estimate.sex.title)")
            }
            context.log("sex used: \(sex.title)\(request.sex == nil ? " (estimated)" : " (chosen)")")
            try MicroarrayExport.ploidyFile(build: request.build, contigs: request.contigs).write(to: ploidy, atomically: true, encoding: .utf8)
            try "\(sample)\t\(sex.rawValue)\n".write(to: samples, atomically: true, encoding: .utf8)
        }, weight: 1))
        @Sendable func sexUsed() -> ChromosomalSex {
            (try? String(contentsOf: samples, encoding: .utf8)).flatMap { $0.split(separator: "\t").last.map { $0.hasPrefix("M") ? .male : .female } } ?? .female
        }

        // The chip's files are read from the gVCF when one is made in this run or was made before (`request.gvcf`): the
        // genome is read once, and its blocks give the reference's genotype where nothing differs from it.
        let chipFromGVCF: URL? = request.gvcf ?? (outputs.contains(.genomeGVCF) ? exportOutput(request, .genomeGVCF, folders: folders) : nil)
        var chipSteps: [PipelineStep] = []
        if outputs.contains(where: \.readsPanelSites) {
            chipSteps.append(PipelineStep(chipFromGVCF == nil ? "Call genotypes at the panel's positions" : "Read the panel's positions from the gVCF", .task { context in
                let sex = sexUsed()
                // bcftools splits the read-group file's lines at spaces: a kit folder named "@Folder_J Anna …" matched no
                // file, and every mpileup stopped ("failed to find a file header with usable read groups").
                let input = try spacelessLink(request.bam, runID: runID)
                defer { if input != request.bam { try? FileManager.default.removeItem(at: input.deletingLastPathComponent()) } }
                let groups = work.appending(path: "readgroups.txt")
                try "*\t\(input.path)\t\(sample)\n".write(to: groups, atomically: true, encoding: .utf8)

                // The chip's sites, and for the panel VCF every Y and mitochondrial one too: one pileup for all outputs. Kept as
                // one integer a position, sorted and once each (`regionKeys`: the same positions as `regions(for:contigs:)`).
                let keys = MicroarrayExport.regionKeys(manifest: request.manifest, extra: outputs.contains(.panelVCF) ? request.panelSites : [],
                                                       contigs: request.contigs)
                context.log("\(keys.count.formatted()) positions to read (\(request.manifest.sites.count.formatted()) on the panel\(outputs.contains(.panelVCF) ? ", \(request.panelSites.count.formatted()) Y and mitochondrial" : ""))")
                guard !keys.isEmpty else { throw PipelineError.message("No manifest position lies on the input's chromosomes. Check the manifest's contig names and build.") }

                let chunks = MicroarrayExport.chunkRanges(keys.count, count: parallel * 2)
                var chains: [CommandChain] = []
                for (index, range) in chunks.enumerated() {
                    let chunk = keys[range].map { MicroarrayExport.region($0, contigs: request.contigs) }
                    let regionFile = work.appending(path: String(format: "regions_%03d.tsv", index))
                    let calls = work.appending(path: String(format: "calls_%03d.tsv", index))
                    try MicroarrayExport.regionLines(chunk).joined(separator: "\n").appending("\n")
                        .write(to: regionFile, atomically: true, encoding: .utf8)
                    if let gvcf = chipFromGVCF {
                        // Blocks are written out base by base with the reference's base (--gvcf2vcf), then only the chip's
                        // positions are kept (-T): the same columns as the pileup's calls. Every line names its end: view
                        // takes a file's columns from its first line, and a "chrM 57 58" after a "chrM 10" kept 57 alone
                        // (754 of HG002's 4,301 mitochondrial rows were lost).
                        let spans = work.appending(path: String(format: "spans_%03d.tsv", index))
                        try MicroarrayExport.regionLines(chunk).map { line in
                            let f = line.split(separator: "\t")
                            return f.count == 2 ? "\(f[0])\t\(f[1])\t\(f[1])" : line
                        }.joined(separator: "\n").appending("\n").write(to: spans, atomically: true, encoding: .utf8)
                        chains.append(CommandChain([
                            ToolCommand(tools.bcftools, ["view", "-R", spans.path, "-Ou", gvcf.path]),
                            ToolCommand(tools.bcftools, ["convert", "--gvcf2vcf", "-f", request.reference.fasta.path, "-Ou"]),
                            ToolCommand(tools.bcftools, ["view", "-T", spans.path, "-Ou"]),
                            ToolCommand(tools.bcftools, ["query", "-f", "%CHROM\\t%POS\\t%REF\\t%ALT\\t[%GT]\\t[%DP]\\n"]),
                        ], stdout: calls))
                        // The panel VCF's depths come from the reads themselves: a gVCF's block gives one depth for all of its
                        // bases (chr1:630128 read 47 times, its block said 10), so the file would differ from the reads' own.
                        if outputs.contains(.panelVCF) {
                            let depth = work.appending(path: String(format: "depth_%03d.tsv", index))
                            chains.append(CommandChain([
                                ToolCommand(tools.bcftools, ["mpileup", "-f", request.reference.fasta.path, "-R", regionFile.path, "-G", groups.path,
                                                             "-q", "20", "-Q", "20", "-d", "500", "-I", "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input.path]),
                                ToolCommand(tools.bcftools, ["call", "-m", "--ploidy-file", ploidy.path, "-S", samples.path, "-Ou"]),
                                ToolCommand(tools.bcftools, ["query", "-f", "%CHROM\\t%POS\\t%REF\\t%ALT\\t[%GT]\\t[%DP]\\n"]),
                            ], stdout: depth))
                        }
                        continue
                    }
                    // -I: no indels. A chip's genotype is two letters, and an indel starting at its SNP was a second record
                    // that hid it; the SNP records come out the same byte for byte (HG002 chromosome 20), 10% sooner.
                    chains.append(CommandChain([
                        ToolCommand(tools.bcftools, ["mpileup", "-f", request.reference.fasta.path, "-R", regionFile.path, "-G", groups.path,
                                                     "-q", "20", "-Q", "20", "-d", "500", "-I", "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input.path]),
                        ToolCommand(tools.bcftools, ["call", "-m", "--ploidy-file", ploidy.path, "-S", samples.path, "-Ou"]),
                        ToolCommand(tools.bcftools, ["query", "-f", "%CHROM\\t%POS\\t%REF\\t%ALT\\t[%GT]\\t[%DP]\\n"]),
                    ], stdout: calls))
                }
                let total = chains.count
                context.progress(0, "0 of \(total) chunks")
                try await context.run(chains, parallel: parallel) { done in
                    context.progress(Double(done) / Double(total), "\(done) of \(total) chunks")
                }

                context.log(memoryNote("before reading the panel's chunks"))
                let readsOnly = chipFromGVCF == nil
                let callFiles = (0..<chunks.count).map { work.appending(path: String(format: "calls_%03d.tsv", $0)) }
                let depthFiles = (0..<chunks.count).map { work.appending(path: String(format: "depth_%03d.tsv", $0)) }
                // The chip's genotypes kept small and sorted (`PanelGenotypes`); one chromosome under two names, or a call of
                // more than two letters, is read into the dictionary as before.
                let genotypes = PanelGenotypes.read(callFiles, anchorIndels: !readsOnly)
                let calls: [String: String] = genotypes == nil
                    ? PanelCalls.read(callFiles, anchorIndels: !readsOnly, manifest: nil, minDepth: MicroarrayExport.minDepth).calls : [:]
                let lookup: (String, Int) -> String? = { chrom, position in
                    if let genotypes { return genotypes.genotype(chrom, position) }
                    return calls["\(chrom):\(position)"]
                }
                if let genotypes {
                    context.log("The chip's genotypes: \(genotypes.count.formatted()) positions read")
                } else {
                    context.log("The chip's genotypes: read as before (a chromosome under two names, or a call of more than two letters)")
                }
                context.log(memoryNote("after reading the panel's chunks"))
                // Not one SNP read is no file to hand on: a reference whose chromosomes are named or built unlike the BAM's
                // reads nothing, and bcftools says nothing about it (a 23andMe file of 638,466 "--" once passed as made).
                if let why = MicroarrayExport.nothingRead(anyCalled: genotypes?.anyCalled ?? calls.values.contains(where: { $0 != "--" }),
                                                          sites: request.manifest.sites.count, source: request.bam,
                                                          reference: request.reference.fasta) {
                    throw PipelineError.message(why)
                }
                // 23andMe v5 and GEDmatch are one table (they differ in the format's name on line 5): written once, a line at
                // a time, beside the work, and each format's file is that table under its own header.
                var table: (url: URL, header: String, summary: ExportSummary)?
                for output in outputs {
                    let file = exportOutput(request, output, folders: folders)
                    if let format = output.microarray {
                        if table == nil {
                            let url = work.appending(path: "chip-table.txt")
                            let written = try MicroarrayExport.writeTable(manifest: request.manifest, sex: sex, format: .twentyThreeAndMeV5,
                                                                          source: "\(request.bam.lastPathComponent), panel \(request.manifestName)",
                                                                          to: url, lookup: lookup)
                            table = (url, written.header, written.summary)
                            context.log(memoryNote("after writing the chip's table"))
                        }
                        guard let table else { continue }
                        var summary = table.summary
                        // GEDmatch's file is its zip alone: the table is written beside the work, zipped under its own name, and
                        // the text goes (no second copy of the same table in the kit's folder).
                        let text = format == .gedmatch ? work.appending(path: file.deletingPathExtension().lastPathComponent + ".txt") : file
                        try MicroarrayExport.copyTable(table.url, header: table.header, as: format, to: text)
                        summary.output = file.path
                        // The summary goes into the database with the file (file_results kind export), not beside it.
                        FileResults.write("export", try JSONEncoder().encode(summary), for: file)
                        context.log("\(output.title): \(summary.called.formatted()) of \(summary.sites.formatted()) SNPs called (\(summary.callRate.formatted(.percent.precision(.fractionLength(1))))), \(summary.heterozygous.formatted()) heterozygous")
                        if format == .gedmatch {
                            try? FileManager.default.removeItem(at: file)
                            try await context.run([CommandChain([ToolCommand(URL(fileURLWithPath: "/usr/bin/zip"), ["-j", "-q", file.path, text.path])])], parallel: 1)
                            try? FileManager.default.removeItem(at: text)
                        }
                        try record(ProducedArtifact(stage: .export, assembly: request.assembly(for: output), path: file.path,
                                                    coverage: request.coverage), log: log)
                    } else if output == .panelVCF {
                        let contigs = VCFExport.mainContigs(request.contigs)
                        let header = VCFExport.header(sample: sample, build: request.build?.title ?? "unknown", contigs: contigs,
                                                      source: "\(request.bam.lastPathComponent), panel \(request.manifestName) with Y and MT", kind: "panel VCF",
                                                      sites: "the chip's positions (\(request.manifestName)); Y markers of yleaf (Erasmus MC, GPL-3.0) and of YFull's YTree (YFull, CC BY 4.0) placed by YBrowse (YSEQ); the mitochondrion on rCRS (NCBI)")
                        // The panel VCF's lines: from the reads' pileup of the same positions (the depth chunks beside a gVCF, the
                        // calls themselves without one), written as they are read.
                        let lines = readsOnly ? callFiles : depthFiles
                        let streamed = try PanelVCFStream.write(header: header, files: lines, manifest: request.manifest,
                                                                minDepth: MicroarrayExport.minDepth, order: contigs.map(\.name), to: file)
                        if let disorder = streamed.outOfOrder {
                            // The chunks were out of the genome's order: the records are gathered and sorted as before.
                            context.log("Panel VCF: the chunks are out of the genome's order (\(disorder)); gathered and sorted instead")
                            let records = PanelCalls.read(lines, anchorIndels: false, manifest: request.manifest,
                                                          minDepth: MicroarrayExport.minDepth, wantCalls: false).records
                            try VCFExport.write(header: header, records: records, order: contigs.map(\.name), to: file)
                            let called = records.filter { $0.genotype != nil }.count
                            context.log("Panel VCF: \(records.count.formatted()) sites with reads, \(called.formatted()) called")
                        } else {
                            context.log("Panel VCF: \(streamed.sites.formatted()) sites with reads, \(streamed.called.formatted()) called (streamed)")
                        }
                        context.log(memoryNote("after the panel VCF"))
                        try record(ProducedArtifact(stage: .export, assembly: request.assembly(for: output), path: file.path,
                                                    coverage: request.coverage), log: log)
                    }
                }
            }, weight: max(1, chipFromGVCF == nil ? bamGB * 0.9 : bamGB * 0.05)))
        }
        if chipFromGVCF == nil { steps += chipSteps }

        // Both asked: the gVCF is read once and the variants file is taken out of it (validated on HG002 chromosome 20: every
        // record of `call -mv` came out the same, byte for byte), instead of reading the whole BAM twice.
        let variantsFromGVCF = outputs.contains(.genomeVCF) && outputs.contains(.genomeGVCF)
        for genome in outputs where genome.readsGenome {
            if genome == .genomeVCF && variantsFromGVCF { continue }
            let output = exportOutput(request, genome, folders: folders)
            let name = genome == .genomeGVCF ? "gvcf" : "genome"
            steps.append(PipelineStep(genome == .genomeGVCF ? "Call every base of the genome (gVCF)" : "Call the whole genome's variants", .task { context in
                let input = try spacelessLink(request.bam, runID: runID)
                defer { if input != request.bam { try? FileManager.default.removeItem(at: input.deletingLastPathComponent()) } }
                let groups = work.appending(path: "readgroups_\(name).txt")
                try "*\t\(input.path)\t\(sample)\n".write(to: groups, atomically: true, encoding: .utf8)
                let regions = genomeRegions(request.contigs)
                guard !regions.isEmpty else { throw PipelineError.message("The file has none of the main chromosomes (1–22, X, Y, MT).") }
                // As the validation against GIAB's HG002 calls (docs/VALIDATION.md): mpileup -q 20 -Q 20 | call -mv.
                var pieces: [URL] = []
                var chains: [CommandChain] = []
                for (index, region) in regions.enumerated() {
                    let piece = work.appending(path: String(format: "\(name)_%04d.vcf.gz", index))
                    pieces.append(piece)
                    chains.append(CommandChain([
                        ToolCommand(tools.bcftools, ["mpileup", "-f", request.reference.fasta.path, "-r", region, "-G", groups.path,
                                                     "-q", "20", "-Q", "20", "-d", "500", "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input.path]),
                        ToolCommand(tools.bcftools, ["call", "-m"] + genome.callArguments + ["--ploidy-file", ploidy.path, "-S", samples.path,
                                                                                         "-Oz", "-o", piece.path]),
                    ]))
                }
                let total = chains.count
                let assembly = request.assembly(for: genome)
                @Sendable func report(_ pieces: PieceProgress) {
                    let map = GenomeProgress.pieces(regions, contigs: request.contigs, progress: pieces, assembly: assembly)
                    let done = pieces.finished
                    context.progress(Double(done) / Double(total), "\(done) of \(total) pieces" + (map.currentText.map { " · reading \($0)" } ?? ""), genome: map)
                }
                report(PieceProgress(total: total, running: Set(0..<min(total, parallel))))
                try await context.run(chains, parallel: parallel, onPieces: report)
                let list = work.appending(path: "\(name)_pieces.txt")
                try pieces.map(\.path).joined(separator: "\n").appending("\n").write(to: list, atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(at: output)
                try await context.run([CommandChain([ToolCommand(tools.bcftools, ["concat", "--naive", "-f", list.path, "-Oz", "-o", output.path])])], parallel: 1)
                try await context.run([CommandChain([ToolCommand(tools.bcftools, ["index", "-f", "-t", output.path])])], parallel: 1)
                let count = work.appending(path: "\(name)_records.txt")
                try await context.run([CommandChain([ToolCommand(tools.bcftools, ["index", "-n", output.path])], stdout: count)], parallel: 1)
                if Int(((try? String(contentsOf: count, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) == 0 {
                    try? FileManager.default.removeItem(at: output)
                    try? FileManager.default.removeItem(at: URL(fileURLWithPath: output.path + ".tbi"))
                    throw PipelineError.message("The \(genome == .genomeGVCF ? "gVCF" : "VCF") has no line: nothing of \(request.bam.lastPathComponent) was read against \(request.reference.fasta.lastPathComponent). Their chromosomes are named or built differently.")
                }
                if genome == .genomeGVCF {
                    // Which BAM this gVCF reads, kept with it: a later export reads its chip files from it only for that BAM.
                    FileResults.write("gvcf.source", Data(MicroarrayExport.gvcfSource(request.bam).utf8), for: output)
                }
                try record(ProducedArtifact(stage: .export, assembly: request.assembly(for: genome), path: output.path,
                                            companions: [output.path + ".tbi"], coverage: request.coverage), log: log)
            }, weight: max(1, bamGB * 8.6)).timedByItself())
            if genome == .genomeGVCF && variantsFromGVCF {
                let variants = exportOutput(request, .genomeVCF, folders: folders)
                steps.append(PipelineStep("Take the whole genome's variants out of the gVCF", .task { context in
                    try? FileManager.default.removeItem(at: variants)
                    // Reference blocks go; -a trims the <*> allele, so each record is what bcftools call -mv writes.
                    try await context.run([CommandChain([
                        ToolCommand(tools.bcftools, ["view", "-e", "ALT=\"<*>\"", "-Ou", output.path]),
                        ToolCommand(tools.bcftools, ["view", "-a", "-v", "snps,indels,mnps,other", "-Oz", "-o", variants.path]),
                    ])], parallel: 1)
                    try await context.run([CommandChain([ToolCommand(tools.bcftools, ["index", "-f", "-t", variants.path])])], parallel: 1)
                    try record(ProducedArtifact(stage: .export, assembly: request.assembly(for: .genomeVCF), path: variants.path,
                                                companions: [variants.path + ".tbi"], coverage: request.coverage), log: log)
                }, weight: max(1, bamGB * 0.07)))
            }
        }
        if chipFromGVCF != nil { steps += chipSteps }
        steps.append(cleanup(work))

        var result = PipelinePlan(kind: .export, title: "Export " + outputs.map(\.runTitle).joined(separator: ", "), steps: steps, outputs: [],
                                  environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.reference = request.build?.rawValue
        return result
    }
}


/// The app's own memory now, for the run's log: where in a step the footprint grows (7 December 2026: PersonC's export
/// panel step went from 174 to 1,046 MB, and the log could not say which part).
func memoryNote(_ stage: String) -> String {
    // Both what the app holds and what is left once malloc gives its freed pages back: the gap is memory nothing uses.
    let held = (MemoryPeak.footprintBytes(of: getpid()) ?? 0) >> 20
    malloc_zone_pressure_relief(nil, 0)
    let live = (MemoryPeak.footprintBytes(of: getpid()) ?? 0) >> 20
    return "   GenACGT's memory \(stage): \(held) MB, \(live) MB once freed memory went back"
}
