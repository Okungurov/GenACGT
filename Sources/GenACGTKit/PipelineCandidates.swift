import Foundation

/// Haplogroup candidates: the read pairs the T2T build for YFull needs, picked by a whole-genome minibwa T2T alignment.
extension Pipelines {
    // MARK: reads -> FASTQ-hg (haplogroup candidates)

    /// Where on T2T a pair goes into the candidates: a primary read on chrY, chrM, or chrX's X-transposed region
    /// (87–92 Mb, X and Y alike; minibwa and bwa mem part ways there). Measured on PersonC (Sequencing.com, 27.5x) against
    /// a whole-genome bwa mem T2T build: 0.05% of the reads at YFull's markers lost at MAPQ 20 or more, no marker on the
    /// kit's path (docs/CANDIDATES.md).
    /// The longest whole-genome bwa mem T2T build (seconds, this Mac's estimate) that is made instead of the candidates:
    /// up to an hour the whole genome loses nothing and costs little more.
    public static let quickWholeGenomeT2T: Double = 1200

    public static let t2tCandidateRegions = ["chrY", "chrM", "chrX:87000000-92000000"]

    /// samtools' filter expression for `t2tCandidateRegions` (the unsorted BAM has no index to ask by region).
    static var candidateFilter: String {
        t2tCandidateRegions.map { region -> String in
            let parts = region.split(separator: ":")
            guard parts.count == 2 else { return "rname==\"\(region)\"" }
            let range = parts[1].split(separator: "-")
            return "(rname==\"\(parts[0])\" && endpos>=\(range[0]) && pos<=\(range[1]))"
        }.joined(separator: " || ")
    }

    /// Every read against the whole T2T with minibwa (about 40 minutes for 30x: bwa mem takes six hours), an unsorted
    /// BAM in the run's work folder; the pairs with a primary read in `t2tCandidateRegions` are written as FASTQ-hg,
    /// for bwa mem to align alone (`align`, stage .bamT2T, assembly T2T-hg). The whole-genome alignment is not kept.
    /// - Parameter sourceReference: the FASTA a CRAM source was written against.
    public static func extractCandidates(source: AlignSource, t2t: ReferenceStatus, kit: KitIdentity, coverage: Double?,
                                         folders: RunFolders, plan: ResourcePlan, tools: ToolSet,
                                         sourceReference: URL? = nil, expectedReads: Int? = nil, runID: UUID = UUID()) -> PipelinePlan {
        // As in a build (`pipeThreads`).
        let shares = pipeThreads(plan.threads)
        let threads = String(shares.aligner)
        let sideThreads = String(shares.collate)
        let work = workFolder(folders, runID)
        let log = logURL(folders, .extract, runID)
        let names = work.appending(path: "names.txt")
        let assembly = "T2T" + AssemblyPart.candidates
        let base = ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: "")
        let r1 = folders.file(.fastqHG, base + "R1.fastq.gz")
        let r2 = folders.file(.fastqHG, base + "R2.fastq.gz")
        let singles = folders.file(.fastqHG, base + "singles.fastq.gz")
        let unpaired = folders.file(.fastqHG, base + "fastq.gz")
        let sort = URL(fileURLWithPath: "/usr/bin/sort")
        let cut = URL(fileURLWithPath: "/usr/bin/cut")
        let alignCost = Cost.alignPerGB / AlignerEngine.minibwa.speedFactor
        // The read group goes nowhere (the FASTQ carries none): minibwa wants one.
        let group = "@RG\\tID:candidates\\tSM:sample"
        func minibwa(_ inputs: [String]) -> ToolCommand {
            alignerCommand(.minibwa, tools: tools, reference: t2t, threads: threads, readGroup: group, inputs: inputs, interleaved: inputs == ["-"])
        }

        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        steps += referenceSteps(t2t, tools: tools, engine: .minibwa)
        var unsorted: [URL] = []
        var inputGB = 0.0
        switch source {
        case .fastq(let lanes):
            for (index, lane) in lanes.enumerated() {
                let out = work.appending(path: "unsorted\(index + 1).bam")
                unsorted.append(out)
                let gb = gigabytes(lane.input.size)
                inputGB += gb
                steps.append(PipelineStep("Align every read to T2T with minibwa (lane \(index + 1) of \(lanes.count))", .chains([CommandChain([
                    minibwa(lane.input.files.map(\.path)),
                    ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", out.path, "-"]),
                ])], parallel: 1), weight: alignCost / Double(max(1, plan.threads)) * gb, expectedReads: lane.estimatedReads))
            }
        case .bam(let bam, let size):
            let out = work.appending(path: "unsorted1.bam")
            unsorted.append(out)
            inputGB = gigabytes(size) * 1.3
            // The title names no file, so the time this Mac took (`StepSpeedBook`) carries to the next kit's.
            steps.append(PipelineStep("Align every read to T2T with minibwa (to find the Y, MT, and X-transposed ones)", .chains([CommandChain([
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", sideThreads]
                    + (sourceReference.map { ["--reference", $0.path] } ?? []) + [bam.path, work.appending(path: "collate").path]),
                ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-s", "/dev/null", "-"]),
                minibwa(["-"]),
                ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", out.path, "-"]),
            ])], parallel: 1), weight: (alignCost / Double(max(1, plan.threads)) + Cost.sortPerGB) * inputGB, expectedReads: expectedReads))
        }
        let lists = unsorted.indices.map { work.appending(path: "names\($0 + 1).txt") }
        steps += [
            // A read whose alignment starts or ends in the region counts, as a region query of the sorted build would.
            PipelineStep("List the pairs that landed on Y, MT, or the X-transposed region", .chains(zip(unsorted, lists).map { file, list in
                CommandChain([
                    ToolCommand(tools.samtools, ["view", "-@", sideThreads, "-F", "0x900", "-e", candidateFilter, file.path]),
                    ToolCommand(cut, ["-f1"]),
                    ToolCommand(sort, ["-u", "-S", "1G", "-T", work.path]),
                ], stdout: list)
            }, parallel: 1), weight: Cost.scanPerGB * inputGB * 0.2),
            PipelineStep("Count those pairs", .task { context in
                try await context.run([CommandChain([ToolCommand(sort, ["-u", "-m", "-T", work.path] + lists.map(\.path))], stdout: names)], parallel: 1)
                let count = ((try? String(contentsOf: names, encoding: .utf8)) ?? "").split(separator: "\n").count
                context.log("\(count.formatted()) pairs with a read on \(t2tCandidateRegions.joined(separator: ", "))")
                if count == 0 { throw PipelineError.message("minibwa put no read on T2T's chrY, chrM, or X-transposed region.") }
            }, weight: 1),
            PipelineStep("Write those pairs as FASTQ-hg (R1 + R2)", .chains([CommandChain([
                ToolCommand(tools.samtools, ["cat", "-o", "-"] + unsorted.map(\.path)),
                ToolCommand(tools.samtools, ["view", "-@", sideThreads, "-u", "-F", "0x900", "-N", names.path, "-"]),
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", sideThreads, "-", work.appending(path: "collate").path]),
                ToolCommand(tools.samtools, ["fastq", "-n", "-1", r1.path, "-2", r2.path, "-0", unpaired.path, "-s", singles.path, "-"]),
            ])], parallel: 1), weight: Cost.scanPerGB * inputGB * 0.3),
            saveCandidates(r1: r1, r2: r2, singles: singles, unpaired: unpaired, assembly: assembly, coverage: coverage, log: log),
            cleanup(work),
        ]
        var result = PipelinePlan(kind: .extract, title: "Haplogroup data, step 1 of 2: find the Y and MT reads among all reads (minibwa on T2T)", steps: steps, outputs: [],
                                  environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.engine = .minibwa
        result.threads = plan.threads
        return result
    }

    /// FASTQ-hg written: recorded as the kit's (pairs, or Ultima's single-end reads), or the run fails when nothing came.
    static func saveCandidates(r1: URL, r2: URL, singles: URL, unpaired: URL, assembly: String, coverage: Double?, log: URL) -> PipelineStep {
        PipelineStep("Save the FASTQ-hg files", .task { context in
                switch FASTQSizer.written(r1: r1, unpaired: unpaired) {
                case .nothing:
                    throw PipelineError.message("No candidate reads were written.")
                case .single(let single):
                    // Single-end reads (Ultima's, MyHeritage's): one FASTQ-hg.
                    for empty in [r1, r2, singles] { try? FileManager.default.removeItem(at: empty) }
                    context.log("\(single.map { "about \($0.formatted())" } ?? "the") single-end reads in \(unpaired.lastPathComponent)")
                    try record(ProducedArtifact(stage: .fastqHG, assembly: assembly, path: unpaired.path, coverage: coverage), log: log)
                case .pairs(let pairs):
                    try? FileManager.default.removeItem(at: unpaired)
                    context.log("\(pairs.map { "about \($0.formatted())" } ?? "the") pairs in \(r1.lastPathComponent)")
                    try record(ProducedArtifact(stage: .fastqHG, assembly: assembly, path: r1.path,
                                                companions: [r2.path, singles.path], coverage: coverage), log: log)
                }
            }, weight: 0)
    }

    /// The candidates taken from a whole-genome T2T BAM minibwa already made (sorted, indexed): the pairs with a primary
    /// read on `t2tCandidateRegions` are the ones the pick would find, since it is the same alignment, so their names come
    /// from the index and one pass over the BAM writes them (26 November 2026: on the M1 Pro, minutes in place of the
    /// 77 minutes of aligning every read again). `reference`: the genome a CRAM is read with (nil: a BAM, or it carries its own).
    public static func extractCandidates(fromT2T bam: URL, reference: URL? = nil, kit: KitIdentity, coverage: Double?, folders: RunFolders,
                                         plan: ResourcePlan, tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let threads = String(max(1, min(plan.threads, 8)))
        let work = workFolder(folders, runID)
        let log = logURL(folders, .extract, runID)
        let names = work.appending(path: "names.txt")
        let assembly = "T2T" + AssemblyPart.candidates
        let base = ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: "")
        let r1 = folders.file(.fastqHG, base + "R1.fastq.gz")
        let r2 = folders.file(.fastqHG, base + "R2.fastq.gz")
        let singles = folders.file(.fastqHG, base + "singles.fastq.gz")
        let unpaired = folders.file(.fastqHG, base + "fastq.gz")
        let gb = gigabytes(InputScanner.size(bam))
        let genome = bam.isCRAM ? reference.map { ["-T", $0.path] } ?? [] : []
        let what = bam.isCRAM ? "CRAM" : "BAM"
        let steps: [PipelineStep] = [
            createFolders(folders, work: work),
            PipelineStep("List the pairs on Y, MT, or the X-transposed region (from \(bam.lastPathComponent))", .chains([CommandChain([
                ToolCommand(tools.samtools, ["view", "-@", threads, "-F", "0x900"] + genome + [bam.path] + t2tCandidateRegions),
                ToolCommand(URL(fileURLWithPath: "/usr/bin/cut"), ["-f1"]),
                ToolCommand(URL(fileURLWithPath: "/usr/bin/sort"), ["-u", "-S", "1G", "-T", work.path]),
            ], stdout: names)], parallel: 1), weight: Cost.scanPerGB * gb * 0.05),
            PipelineStep("Count those pairs", .task { context in
                let count = ((try? String(contentsOf: names, encoding: .utf8)) ?? "").split(separator: "\n").count
                context.log("\(count.formatted()) pairs with a read on \(t2tCandidateRegions.joined(separator: ", ")), from \(bam.lastPathComponent)")
                if count == 0 { throw PipelineError.message("\(bam.lastPathComponent) has no read on T2T's chrY, chrM, or X-transposed region.") }
            }, weight: 0),
            PipelineStep("Write those pairs as FASTQ-hg (R1 + R2)", .chains([CommandChain([
                ToolCommand(tools.samtools, ["view", "-@", threads, "-u", "-F", "0x900", "-N", names.path] + genome + [bam.path]),
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", threads, "-", work.appending(path: "collate").path]),
                ToolCommand(tools.samtools, ["fastq", "-n", "-1", r1.path, "-2", r2.path, "-0", unpaired.path, "-s", singles.path, "-"]),
            ])], parallel: 1), weight: Cost.scanPerGB * gb).probing(sortedReadProbe([bam], doing: "reading the T2T \(what)")),
            saveCandidates(r1: r1, r2: r2, singles: singles, unpaired: unpaired, assembly: assembly, coverage: coverage, log: log),
            cleanup(work),
        ]
        var result = PipelinePlan(kind: .extract, title: "Haplogroup data, step 1 of 2: take the Y and MT reads from the T2T \(what)", steps: steps, outputs: [],
                                  environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.threads = plan.threads
        return result
    }
}
