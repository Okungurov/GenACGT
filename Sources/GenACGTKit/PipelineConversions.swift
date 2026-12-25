import Foundation

/// Kit card written into files, the Y and MT cut for YFull, a lab CRAM made a BAM.
extension Pipelines {
    // MARK: Corrections into the files

    /// Writes the session's kit card into each file: the @CO GenACGT-KitCard line of a BAM or CRAM
    /// header (old card lines replaced, everything else kept), or the card kept with a FASTQ in the database.
    /// A CRAM is changed in place (samtools reheader -i); a BAM is rewritten beside itself, then indexed.
    /// A file GenACGT made (`madeFiles`) also takes @RG CN, PM, DT from the card and, when it carries none yet, the lab's
    /// header from `labHeaderSource` (`LabProvenance`); a lab's own file keeps its read groups as the lab wrote them.
    /// `labHeaderLines`: the lab's lines the database keeps for the kit, for a made file that carries none when no lab file is here.
    /// Each @CO line is written once (`LabProvenance.uniqueComments`): a build merged from lanes or parts carried every
    /// lane's copy, and writing its card again leaves one.
    public static func writeKitCard(into files: [URL], card: KitCard, folders: RunFolders, tools: ToolSet, madeFiles: Set<URL> = [],
                                    labHeaderSource: URL? = nil, labHeaderLines: [String] = [], runID: UUID = UUID()) -> PipelinePlan {
        let log = logURL(folders, .reheader, runID)
        let work = workFolder(folders, runID)
        let cardLines = (card.headerLine.map { [$0] } ?? []) + LabProvenance.factLines(card)
        let fields = LabProvenance.readGroupFields(card)
        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        for (index, file) in files.enumerated() {
            let name = file.lastPathComponent
            if [".fastq", ".fq"].contains(where: { name.lowercased().hasSuffix($0) || name.lowercased().hasSuffix($0 + ".gz") }) {
                steps.append(PipelineStep("Keep the kit card with \(name)", .task { _ in card.keep(with: file) }, weight: 0))
                continue
            }
            let header = work.appending(path: "header\(index).sam")
            let isCRAM = file.isCRAM
            steps.append(PipelineStep("Write the kit card into \(name)", .task { context in
                let current = ForensicsReader.output(tools.samtools, ["view", "-H", "--no-PG", file.path], environment: tools.environment, limit: 64 << 20)
                guard current.status == 0, !current.text.isEmpty else { throw PipelineError.message("samtools could not read the header of \(name).") }
                let made = madeFiles.contains(file)
                // The lab's lines a made file carries stay; card and fact lines are written anew.
                var kept = current.text.split(separator: "\n").map(String.init)
                    .filter { !KitCard.isCardLine($0) && !$0.hasPrefix("@CO\t" + LabProvenance.factPrefix) }
                if made {
                    kept = kept.map { line in
                        guard line.hasPrefix("@RG\t") else { return line }
                        let sample = card[.kitID].map { LabProvenance.sampleFields($0, in: line) } ?? []
                        return LabProvenance.setting(fields + sample, in: line)
                    }
                    if !kept.contains(where: LabProvenance.isCarried) {
                        var lab: [String] = []
                        if let labHeaderSource, labHeaderSource != file {
                            let read = ForensicsReader.output(tools.samtools, ["view", "-H", "--no-PG", labHeaderSource.path], environment: tools.environment, limit: 64 << 20)
                            if read.status == 0 { lab = LabProvenance.labHeaderLines(fromHeader: read.text) }
                        }
                        kept += lab.isEmpty ? labHeaderLines : lab
                    }
                }
                try LabProvenance.uniqueComments(kept + cardLines).joined(separator: "\n").appending("\n").write(to: header, atomically: true, encoding: .utf8)
                if isCRAM {
                    // In place: only the header container changes, the .crai stays valid.
                    try await context.run([CommandChain([ToolCommand(tools.samtools, ["reheader", "--no-PG", "-i", header.path, file.path])])], parallel: 1)
                } else {
                    let temp = URL(fileURLWithPath: file.path + ".reheader.tmp")
                    let bai = URL(fileURLWithPath: file.path + ".bai")
                    // The old index fits the old file when it is not older than it (an index older than its file is read again).
                    let freshIndex = Self.modified(bai).map { index in Self.modified(file).map { index >= $0 } ?? false } ?? false
                    let firstBlock = freshIndex ? BAIShift.firstDataBlock(bai: bai, bam: file) : nil
                    try await context.run([CommandChain([ToolCommand(tools.samtools, ["reheader", "--no-PG", header.path, file.path])], stdout: temp)], parallel: 1)
                    _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
                    // The header changed size: every record moved by the same bytes. The index is moved with them (`BAIShift`,
                    // a fraction of a second) when it fitted the old file; else the file is indexed again on every core.
                    if let firstBlock, let delta = BAIShift.shiftIndex(bai, of: file, from: firstBlock) {
                        context.log("\(name): its index moved by \(delta) bytes with the new header, not read again")
                    } else {
                        try await context.run([CommandChain([ToolCommand(tools.samtools, ["index", "-@", Pipelines.indexThreads, file.path])])], parallel: 1)
                    }
                }
                context.log("\(name): kit card written (\(card.facts.count) facts)")
            }, weight: isCRAM ? 1 : Cost.indexPerGB * gigabytes(InputScanner.size(file))))
        }
        steps.append(cleanup(work))
        return PipelinePlan(kind: .reheader, title: "Write the kit card into \(files.count) \(files.count == 1 ? "file" : "files")", steps: steps,
                            outputs: [], environment: tools.environment, workingDirectory: folders.results, logURL: log)
    }

    /// A file's modification date, nil when it is not there.
    static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: Y + MT for YFull

    /// The Y chromosome and the mitochondrion of a BAM or CRAM, as a small sorted, indexed BAM
    /// for YFull (and mtDNA services). Names follow the source: chrY/chrM or Y/MT.
    public static func yfullCut(_ bam: URL, contigs: [Contig], assembly: String, reference: URL?, kit: KitIdentity, coverage: Double?,
                                folders: RunFolders, plan: ResourcePlan, tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let threads = String(plan.threads)
        let log = logURL(folders, .yfull, runID)
        let ref = reference.map { ["--reference", $0.path] } ?? []
        let regions = yfullRegions(contigs)
        let output = folders.file(.yfull, ArtifactNaming.fileName(kit: kit, assembly: assembly + AssemblyPart.yAndMT, coverage: coverage, ext: "bam"))
        let steps: [PipelineStep] = [
            PipelineStep("Create folders", .task { _ in
                try FileManager.default.createDirectory(at: folders.results, withIntermediateDirectories: true)
            }, weight: 0),
            // A region is read through an index: the lab's own beside the file, else GenACGT's in the cache, made here when
            // missing (a lab CRAM with no .crai: samtools stopped with "Random alignment retrieval only works for indexed files").
            PipelineStep("Cut \(regions.joined(separator: " and "))", .task { context in
                var input = bam.path
                if !HaplogroupFinder.hasIndex(bam) {
                    let index = HaplogroupFinder.cachedIndexURL(for: bam)
                    if !FileManager.default.fileExists(atPath: index.path) { HaplogroupFinder.restoreIndex(for: bam, to: index) }
                    if !FileManager.default.fileExists(atPath: index.path) {
                        try FileManager.default.createDirectory(at: HaplogroupFinder.indexCache, withIntermediateDirectories: true)
                        // A search of the same file may be making it too (`HaplogroupFinder.indexedPath`).
                        let part = index.path + ".\(UUID().uuidString.prefix(8)).part"
                        defer { try? FileManager.default.removeItem(atPath: part) }
                        try await context.run([CommandChain([ToolCommand(tools.samtools, ["index", "-@", threads, "-o", part, bam.path])])], parallel: 1)
                        if !FileManager.default.fileExists(atPath: index.path) { try FileManager.default.moveItem(atPath: part, toPath: index.path) }
                    }
                    HaplogroupFinder.keepIndex(index, for: bam)
                    input = bam.path + "##idx##" + index.path
                }
                try await context.run([CommandChain([ToolCommand(tools.samtools, ["view", "-@", threads, "-b"] + ref
                    + ["-o", output.path, input] + regions)])], parallel: 1)
            }, weight: Cost.scanPerGB),
            .run("Index", ToolCommand(tools.samtools, ["index", "-@", threads, output.path]), weight: Cost.indexPerGB * 0.1),
            PipelineStep("Record the haplogroup data", .task { context in
                context.log("\(output.lastPathComponent): \(InputScanner.size(output).formatted(.byteCount(style: .file)))")
                try record(ProducedArtifact(stage: .yfull, assembly: assembly, path: output.path,
                                            companions: [output.path + ".bai"], coverage: coverage), log: log)
            }, weight: 0),
        ]
        var plan = PipelinePlan(kind: .yfull, title: "Cut Haplogroup Data (Y and MT)", steps: steps, outputs: [],
                                environment: tools.environment, workingDirectory: folders.results, logURL: log)
        plan.partials = [output, URL(fileURLWithPath: output.path + ".bai")]
        return plan
    }

    /// The Y and MT contigs as the file names them ("chrY", "chrM" or "Y", "MT").
    public static func yfullRegions(_ contigs: [Contig]) -> [String] {
        ["Y", "MT"].compactMap { wanted in contigs.first { BuildDetector.canonical($0.name) == wanted }?.name }
    }}
