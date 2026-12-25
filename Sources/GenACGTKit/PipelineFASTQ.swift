import Foundation

/// FASTQ runs: lanes joined, a pair put in step, a BAM or CRAM unpacked into reads.
extension Pipelines {
    // MARK: Lanes -> one FASTQ pair

    /// Joins every lane's R1 and R2 into one pair (gzip members can be joined as they are) and
    /// keeps the kit card with them in the database, so the facts from the lanes travel on.
    public static func mergeLanes(_ lanes: [SequencingInput], card: KitCard, kit: KitIdentity, coverage: Double?,
                                  folders: RunFolders, runID: UUID = UUID()) -> PipelinePlan {
        let log = logURL(folders, .merge, runID)
        let work = workFolder(folders, runID)
        let gz = lanes.allSatisfy { $0.files.allSatisfy { $0.pathExtension == "gz" } }
        let ext = gz ? "fastq.gz" : "fastq"
        let base = ArtifactNaming.fileName(kit: kit, assembly: "FASTQ", coverage: coverage, ext: "")
        let r1 = folders.file(.fastq, base + "R1." + ext)
        let r2 = folders.file(.fastq, base + "R2." + ext)
        let cat = URL(fileURLWithPath: "/bin/cat")
        let ordered = lanes.sorted { ($0.lane ?? $0.name).localizedStandardCompare($1.lane ?? $1.name) == .orderedAscending }
        let gb = gigabytes(lanes.map(\.size).reduce(0, +))
        let steps: [PipelineStep] = [
            createFolders(folders, work: work),
            PipelineStep("Join \(lanes.count) lanes into R1 and R2", .chains([
                CommandChain([ToolCommand(cat, ordered.map { $0.files[0].path })], stdout: r1),
                CommandChain([ToolCommand(cat, ordered.compactMap { $0.files.count > 1 ? $0.files[1].path : nil })], stdout: r2),
            ], parallel: 2), weight: Cost.scanPerGB * gb),
            PipelineStep("Keep the kit card", .task { context in
                card.keep(with: r1)
                context.log("\(card.facts.count) facts kept with \(r1.lastPathComponent) in the database")
                try record(ProducedArtifact(stage: .fastq, assembly: "FASTQ", path: r1.path, companions: [r2.path], coverage: coverage), log: log)
            }, weight: 0),
            cleanup(work),
        ]
        var plan = PipelinePlan(kind: .merge, title: "Join lanes into FASTQ", steps: steps, outputs: [],
                                environment: [:], workingDirectory: folders.results, logURL: log)
        plan.partials = [r1, r2]
        return plan
    }

    // MARK: A FASTQ pair out of step -> mates side by side again

    /// R1 and R2 whose records are not in the same order: both files go into one unaligned stream
    /// (samtools import reads READ1/READ2 from "/1", "/2" or the Casava comment), collate groups each
    /// read with its mate, and samtools fastq writes a new pair in step. The lab's files stay as they are.
    public static func repairPair(_ pair: SequencingInput, card: KitCard, kit: KitIdentity, coverage: Double?,
                                  folders: RunFolders, plan: ResourcePlan, tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let threads = String(plan.threads)
        let log = logURL(folders, .repair, runID)
        let work = workFolder(folders, runID)
        let base = ArtifactNaming.fileName(kit: kit, assembly: "FASTQ", coverage: coverage, ext: "")
        let r1 = folders.file(.fastq, base + "R1.fastq.gz")
        let r2 = folders.file(.fastq, base + "R2.fastq.gz")
        let singles = folders.file(.fastq, base + "singles.fastq.gz")
        // Reads whose names say neither R1 nor R2: no pair can be made of them, so they join the reads without a mate.
        let unmarked = work.appending(path: "unmarked.fastq.gz")
        let gb = gigabytes(pair.size)
        var regroup = PipelineStep("Put each read next to its mate", .chains([CommandChain([
                ToolCommand(URL(fileURLWithPath: "/bin/cat"), pair.files.map(\.path)),
                ToolCommand(tools.samtools, ["import", "-u", "-i", "-s", "-"]),
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", threads, "-", work.appending(path: "collate").path]),
                ToolCommand(tools.samtools, ["fastq", "-@", threads, "-c", "6",
                                             "-1", r1.path, "-2", r2.path, "-0", unmarked.path, "-s", singles.path, "-"]),
            ])], parallel: 1), weight: (Cost.sortPerGB + 2 * Cost.scanPerGB) * gb)
        // No tool prints progress here: reading (how far cat is in R1, then R2) is about two thirds of the time,
        // writing the new pair (its size against the old one) the rest.
        let inputs = pair.files.map { ($0.path, InputScanner.size($0)) }
        let total = max(1, inputs.map(\.1).reduce(0, +))
        regroup.probe = { pids in
            var read: Int64 = total
            for (index, input) in inputs.enumerated() {
                if let position = OpenFiles.readPosition(of: input.0, in: pids) {
                    read = inputs[..<index].map(\.1).reduce(0, +) + position
                    break
                }
            }
            let written = InputScanner.size(r1) + InputScanner.size(r2)
            let fraction = 0.65 * Double(read) / Double(total) + 0.35 * min(1, Double(written) / Double(total))
            let detail = read < total
                ? "\(read.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file))) read"
                : "writing the new pair: \(written.formatted(.byteCount(style: .file)))"
            return RunProgress(fraction: min(0.99, fraction), detail: detail)
        }
        let steps: [PipelineStep] = [
            createFolders(folders, work: work),
            regroup,
            PipelineStep("Check the new pair", .task { context in
                let check = FASTQPairCheck.problems(r1: r1, r2: r2, r1Text: ForensicsReader.head(of: r1, bytes: 64 << 10),
                                                    r2Text: ForensicsReader.head(of: r2, bytes: 64 << 10))
                if let problem = check.first { throw PipelineError.message("The new pair is still wrong: \(problem)") }
                if FASTQSizer.holdsReads(unmarked) {
                    guard FASTQSizer.holdsReads(r1) else {
                        throw PipelineError.message("The reads’ names say neither R1 nor R2, so they can’t be put side by side.")
                    }
                    try append(unmarked, to: singles)
                    context.log("reads marked neither R1 nor R2 went to \(singles.lastPathComponent)")
                }
                card.keep(with: r1)
                if let records = FASTQSizer.estimateRecords(r1) { context.log("about \(records.formatted()) pairs in \(r1.lastPathComponent), mates in step") }
                let lost = InputScanner.size(singles)
                if lost > 0 { context.log("\(lost.formatted(.byteCount(style: .file))) of reads without a mate went to \(singles.lastPathComponent)") }
                try record(ProducedArtifact(stage: .fastq, assembly: "FASTQ", path: r1.path,
                                            companions: [r2.path, singles.path], coverage: coverage), log: log)
            }, weight: 0),
            cleanup(work),
        ]
        var result = PipelinePlan(kind: .repair, title: "Fix the FASTQ pair \(pair.name)", steps: steps, outputs: [],
                                  environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.partials = [r1, r2, singles]
        return result
    }

    // MARK: BAM or CRAM -> FASTQ (the whole genome as reads again)

    /// Every primary read of a BAM or CRAM back to paired FASTQ (R1, R2, singles), for a new build
    /// or for services that want FASTQ. Pairs are grouped by name with collate; the kit card is kept with the FASTQ in the database.
    /// The files a BAM turned back into FASTQ is written to (R1, R2, singles, and the one file of single-end reads), by the kit's naming.
    public static func fastqOutputs(kit: KitIdentity, coverage: Double?, folders: RunFolders) -> [URL] {
        let base = ArtifactNaming.fileName(kit: kit, assembly: "FASTQ", coverage: coverage, ext: "")
        return ["R1.fastq.gz", "R2.fastq.gz", "singles.fastq.gz", "fastq.gz"].map { folders.file(.fastq, base + $0) }
    }

    /// `replacing`: files of an earlier run with these names, removed when this one starts (the person said so), so their room is free for the work.
    public static func bamToFASTQ(_ bam: URL, size: Int64, reference: URL?, card: KitCard, kit: KitIdentity, coverage: Double?,
                                  folders: RunFolders, plan: ResourcePlan, tools: ToolSet, parts: Int = 1, unplacedShare: Double = 0,
                                  replacing: [URL] = [], runID: UUID = UUID()) -> PipelinePlan {
        let threads = String(plan.threads)
        let log = logURL(folders, .unalign, runID)
        let work = workFolder(folders, runID)
        let ref = reference.map { ["--reference", $0.path] } ?? []
        let base = ArtifactNaming.fileName(kit: kit, assembly: "FASTQ", coverage: coverage, ext: "")
        let r1 = folders.file(.fastq, base + "R1.fastq.gz")
        let r2 = folders.file(.fastq, base + "R2.fastq.gz")
        let singles = folders.file(.fastq, base + "singles.fastq.gz")
        // Reads that are no pair at all (Ultima's single-end reads, MyHeritage's): one FASTQ.
        let unpaired = folders.file(.fastq, base + "fastq.gz")
        let gb = gigabytes(size)
        // One pipe has collate pair the reads on one core once its first pass is done (a 46 GB BAM: 8 cores for a minute and a
        // half, then one for the best part of an hour). For paired reads the pairs are split in parts by their positions
        // (`unpackExpressions`: no read left out, none shared, a pair in one part) and unpacked side by side, then joined (gzip members join by cat).
        let filters = unpackExpressions(parts, unplacedShare: unplacedShare)
        let partFiles = filters.indices.map { (work.appending(path: "part\($0 + 1)_R1.fastq.gz"), work.appending(path: "part\($0 + 1)_R2.fastq.gz")) }
        let partSingles = filters.indices.map { work.appending(path: "part\($0 + 1)_single.fastq.gz") }
        let partUnpaired = filters.indices.map { work.appending(path: "part\($0 + 1)_unpaired.fastq.gz") }
        let each = String(max(2, plan.threads / max(1, parts)))
        // The second pass is the compression: collate waits on fastq (9% busy against fastq's 220% on an M1 Pro with 2 threads a part).
        // fastq sits idle while the readers work, so its threads cost the first pass nothing.
        let fastqThreads = String(max(3, plan.threads / max(1, parts) + 2))
        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        if !replacing.isEmpty {
            steps.append(PipelineStep("Remove the earlier FASTQ", .task { _ in
                for file in replacing { try? FileManager.default.removeItem(at: file) }
            }, weight: 0))
        }
        if filters.isEmpty {
            steps.append(PipelineStep("Group pairs and write FASTQ", .chains([CommandChain([
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", threads] + ref + [bam.path, work.appending(path: "collate").path]),
                ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-@", threads, "-c", "6",
                                             "-1", r1.path, "-2", r2.path, "-0", unpaired.path, "-s", singles.path, "-"]),
            ])], parallel: 1), weight: (Cost.sortPerGB + Cost.scanPerGB) * gb))
        } else {
            let chains = filters.indices.map { i in
                CommandChain([
                    ToolCommand(tools.samtools, ["view", "-u", "-@", each, "-e", filters[i]] + (reference.map { ["-T", $0.path] } ?? []) + [bam.path]),
                    ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", each, "-n", String(collateFiles(forGigabytes: gb)), "-", work.appending(path: "collate\(i + 1)").path]),
                    // Nearly every read is paired (the app unpacks in parts only then); a lone mate is kept for `rejoinSplitPairs`, and a
                    // read marked neither R1 nor R2 for the end (until 23 December 2026 those went to /dev/null without a word).
                    ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-@", fastqThreads, "-c", "6", "-1", partFiles[i].0.path, "-2", partFiles[i].1.path,
                                                 "-0", partUnpaired[i].path, "-s", partSingles[i].path, "-"]),
                ])
            }
            let cat = URL(fileURLWithPath: "/bin/cat")
            var unpack = PipelineStep("Group pairs and write FASTQ in parts side by side", .chains(chains, parallel: parts),
                                      weight: (Cost.sortPerGB + Cost.scanPerGB) * gb * 0.8)
            // samtools prints nothing here: how far the parts' readers are through the source (each reads it whole), then how many of
            // collate's temporary files are merged (`unpackProbe`), say how far it is and so how long it takes.
            unpack.probe = unpackProbe(bam, size: size, parts: parts, written: partFiles.flatMap { [$0.0, $0.1] }, work: work)
            steps.append(unpack)
            if let last = partFiles.last {
                steps.append(rejoinSplitPairs(singles: partSingles, source: bam, reference: reference, last: last, lone: singles, work: work, tools: tools))
            }
            steps.append(PipelineStep("Join the parts into R1 and R2", .chains([
                CommandChain([ToolCommand(cat, partFiles.map(\.0.path))], stdout: r1),
                CommandChain([ToolCommand(cat, partFiles.map(\.1.path))], stdout: r2),
                CommandChain([ToolCommand(cat, partUnpaired.map(\.path))], stdout: unpaired),
            ], parallel: 2), weight: Cost.scanPerGB * gb * 0.3))
            steps.append(PipelineStep("Remove the parts", .task { _ in
                for file in partFiles.flatMap({ [$0.0, $0.1] }) + partUnpaired { try? FileManager.default.removeItem(at: file) }
            }, weight: 0))
        }
        steps += [
            PipelineStep("Keep the kit card", .task { context in
                switch FASTQSizer.written(r1: r1, unpaired: unpaired) {
                case .nothing:
                    throw PipelineError.message("No reads came out of \(bam.lastPathComponent).")
                case .single(let single):
                    // Single-end: the pair's files are empty, the reads are all in one file. A file that has reads stays (a BAM of both kinds).
                    let others = [r1, r2, singles].filter(FASTQSizer.holdsReads)
                    for empty in [r1, r2, singles] where !others.contains(empty) { try? FileManager.default.removeItem(at: empty) }
                    if !others.isEmpty { context.log("paired reads too: \(others.map(\.lastPathComponent).joined(separator: ", "))") }
                    context.log("\(single.map { "about \($0.formatted())" } ?? "the") single-end reads in \(unpaired.lastPathComponent)")
                    card.keep(with: unpaired)
                    try record(ProducedArtifact(stage: .fastq, assembly: "FASTQ", path: unpaired.path,
                                                companions: others.map(\.path), coverage: coverage), log: log)
                case .pairs(let pairs):
                    // Reads marked neither R1 nor R2 join the reads without a mate.
                    if FASTQSizer.holdsReads(unpaired) {
                        try append(unpaired, to: singles)
                        context.log("reads marked neither R1 nor R2 went to \(singles.lastPathComponent)")
                    }
                    try? FileManager.default.removeItem(at: unpaired)
                    context.log("\(pairs.map { "about \($0.formatted())" } ?? "the") pairs in \(r1.lastPathComponent)")
                    card.keep(with: r1)
                    try record(ProducedArtifact(stage: .fastq, assembly: "FASTQ", path: r1.path,
                                                companions: [r2, singles].filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.path),
                                                coverage: coverage), log: log)
                }
            }, weight: 0),
            cleanup(work),
        ]
        var result = PipelinePlan(kind: .unalign, title: "Turn \(bam.lastPathComponent) back into FASTQ", steps: steps, outputs: [],
                                  environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.partials = [r1, r2, singles, unpaired]
        return result
    }
}
