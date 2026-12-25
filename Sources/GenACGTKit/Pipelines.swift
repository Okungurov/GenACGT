import Foundation

/// The bundled programs a pipeline calls.
public struct ToolSet: Sendable {
    public var samtools: URL
    public var bcftools: URL
    /// bwa-mem4 (`BWAMem4`): the program behind `AlignerEngine.bwaMem`.
    public var mem4: URL
    public var minibwa: URL?
    public var environment: [String: String]
    /// genacgt-bins (`SortBins`): a build sorts by position in bins when it is here and the switch is on; nil, as before.
    public var bins: URL?
    /// samtools-rs while it runs the commands (`samtools` and `bcftools` are then its own); nil: turned off, or not carried.
    public var port: SamtoolsRS.Port?
    /// samtools-rs' minibwa (`SamtoolsRS.minibwa`) and whether its switch is on: for `minibwa map` (`mapper`). It
    /// builds the index either way (`IndexTime`).
    public var minibwaRS: URL?
    public var useMinibwaRS: Bool = false

    /// The program `minibwa map` runs: the port when it is here and turned on, else minibwa's own.
    public var mapper: URL? { useMinibwaRS ? (minibwaRS ?? minibwa) : minibwa }

    public init(samtools: URL, bcftools: URL, mem4: URL, minibwa: URL? = nil, environment: [String: String], bins: URL? = nil,
                port: SamtoolsRS.Port? = nil) {
        self.samtools = samtools
        self.bcftools = bcftools
        self.mem4 = mem4
        self.minibwa = minibwa
        self.environment = environment
        self.bins = bins
        self.port = port
    }

    /// The stock tools of a catalog scan, or the names it lacks; `carried`, the port of the same copy (the scan leaves its
    /// folder out), takes samtools' and bcftools' place while `on`.
    public static func from(_ tools: [BundledTool], environment: [String: String], carried: SamtoolsRS.Port? = nil,
                            on: Bool = SamtoolsRS.isOn()) -> Result<ToolSet, PipelineError> {
        let names = ["samtools", "bcftools", BWAMem4.toolName]
        let found = names.map { BinaryCatalog.tool(named: $0, in: tools)?.url }
        let missing = zip(names, found).filter { $0.1 == nil }.map(\.0)
        guard missing.isEmpty, let s = found[0], let b = found[1], let w = found[2] else {
            return .failure(.message("Missing bundled tools: \(missing.joined(separator: ", ")). Run scripts/bundle_binaries.sh."))
        }
        let port = on ? carried : nil
        return .success(ToolSet(samtools: port?.samtools ?? s, bcftools: port?.bcftools ?? b, mem4: w,
                                minibwa: BinaryCatalog.tool(named: "minibwa", in: tools)?.url,
                                environment: SamtoolsRS.environment(environment, port: port), bins: SortBins.locate(), port: port)
            .with(minibwaRS: carried?.minibwa, on: SamtoolsRS.minibwaIsOn()))
    }

    func with(minibwaRS: URL?, on: Bool) -> ToolSet {
        var tools = self
        tools.minibwaRS = minibwaRS
        tools.useMinibwaRS = on && minibwaRS != nil
        return tools
    }

    public func has(_ engine: AlignerEngine) -> Bool {
        switch engine {
        case .bwaMem: true
        case .minibwa: minibwa != nil
        }
    }
}

/// Short-read aligners GenACGT runs. GenACGT has a pick (`AlignerChoice.pick`); Build CRAM lets the person choose another
/// that can run here (`AlignerChoice`).
public enum AlignerEngine: String, Sendable, CaseIterable, Codable {
    /// minibwa (Heng Li, 2026): bwa mem's successor, GenACGT's pick for every whole build.
    case minibwa
    /// bwa-mem4 (`BWAMem4`): bwa mem's own records; haplogroup data's aligner, and any build's when chosen. Its raw value is
    /// from the time bwa itself ran (until 25 December 2026): settings, speeds and catalogs keep it.
    case bwaMem

    public var title: String {
        switch self {
        case .minibwa: "minibwa"
        case .bwaMem: BWAMem4.toolName
        }
    }

    /// Relative speed against bwa itself; bwa-mem4 took 9% longer than minibwa (30x on the M5 Pro, 24 December 2026).
    public var speedFactor: Double {
        switch self {
        case .minibwa: 2.5
        case .bwaMem: 2.3
        }
    }
}

/// Where a run reads and writes.
public struct RunFolders: Sendable {
    /// The folder that holds the stage folders (`ResultsLayout.root`).
    public var results: URL
    public var scratch: URL
    /// The earlier names (FASTQ, BAM…) for the stage folders, in a kit made before GenACGT-FASTQ, GenACGT-BAM… (`ResultsLayout`).
    public var plainNames = false
    /// The kit's number for the folders' names (`ResultsLayout.kit`).
    public var kit = ""
    /// A run's log while it runs: hidden in Temp; when the run ends it goes into the sessions database (runs.log) and the
    /// file goes, so no logs folder sits beside the kit.
    public var logs: URL {
        let folder = scratch.appending(path: ".genacgt-logs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// <results>/GenACGT-<FASTQ, BAM, CRAM, Microarray, YFull>: one folder per kind of file, so it is clear what each one is for.
    public func folder(for stage: ArtifactStage) -> URL { ResultsLayout(root: results, plainNames: plainNames, kit: kit).folder(for: stage) }
    /// The same for one file: a build's CRAM lies in the CRAM folder (`ResultsLayout.folder(for:file:)`).
    public func folder(for stage: ArtifactStage, file: String) -> URL { ResultsLayout(root: results, plainNames: plainNames, kit: kit).folder(for: stage, file: file) }

    /// A file in its kind's folder, which is made when missing.
    public func file(_ stage: ArtifactStage, _ name: String) -> URL {
        let folder = folder(for: stage, file: name)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    public init(results: URL, scratch: URL, plainNames: Bool = false, kit: String = "") {
        self.kit = kit
        self.results = results
        self.scratch = scratch
        self.plainNames = plainNames
    }
}

/// A FASTQ input with what its headers said.
public struct FASTQLane: Sendable {
    public var input: SequencingInput
    public var forensics: FASTQForensics?
    /// R1 + R2 records, estimated from file sizes (for alignment progress).
    public var estimatedReads: Int?

    public init(input: SequencingInput, forensics: FASTQForensics?, estimatedReads: Int? = nil) {
        self.input = input
        self.forensics = forensics
        self.estimatedReads = estimatedReads
    }
}

public enum Pipelines {
    static func logURL(_ folders: RunFolders, _ kind: RunKind, _ id: UUID) -> URL {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        return folders.logs.appending(path: "\(stamp)-\(kind.rawValue)-\(id.uuidString.prefix(8)).log")
    }

    static func workFolder(_ folders: RunFolders, _ id: UUID) -> URL {
        folders.scratch.appending(path: "genacgt-\(id.uuidString.prefix(8))", directoryHint: .isDirectory)
    }

    static func createFolders(_ folders: RunFolders, work: URL) -> PipelineStep {
        PipelineStep("Create folders", .task { _ in
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folders.results, withIntermediateDirectories: true)
        }, weight: 0)
    }

    /// `partial`: the run's half-written output (x_partial.bam beside the results), with its index. A run that succeeded
    /// moved it into place; one that failed or was cancelled left it, where Source read it as the kit's file (15 December
    /// 2026), so it goes here too, and the CRAM written beside it (x_partial.cram).
    /// `journal`: a build that failed or was stopped keeps what it has aligned, to go on from it (`CarryOn`); one the person
    /// cancelled does not.
    static func cleanup(_ work: URL, partial: URL? = nil, journal: CarryOnJournal? = nil) -> PipelineStep {
        var step = PipelineStep("Remove temporary files", .task { context in
            let fm = FileManager.default
            let wasCut = switch context.ending { case .failed, .stopped: true; default: false }
            if wasCut, let journal, journal.holdsWork {
                _ = try? journal.current.tidy(work)
                context.log("kept \(work.path): \(journal.current.done.count) of \(journal.current.units) parts are aligned, and the build can go on from there")
            } else {
                try? fm.removeItem(at: work)
                context.log("removed \(work.path)")
            }
            if let partial {
                let cram = partial.deletingPathExtension().appendingPathExtension("cram")
                let files = partial == cram ? [partial] : [partial, cram]
                for url in files.flatMap({ file in [file] + [".bai", ".crai", ".csi"].map { URL(fileURLWithPath: file.path + $0) } })
                where (try? url.checkResourceIsReachable()) == true || (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
                    try? fm.removeItem(at: url)
                    context.log("removed \(url.lastPathComponent), left unfinished")
                }
            }
        }, weight: 0)
        step.alwaysRuns = true
        return step
    }

    /// @RG PL for a sequencer vendor: DNBSEQ (MGI), ULTIMA, else ILLUMINA; empty for a sequencer the SAM specification has
    /// no value for (GeneMind's SURFSeq): no PL is written rather than a wrong one.
    public static func platformTag(_ vendor: String?) -> String {
        switch vendor { case "MGI": "DNBSEQ"; case "Ultima": "ULTIMA"; case "GeneMind": ""; default: "ILLUMINA" }
    }

    /// "\tPL:X", or nothing for an empty platform.
    static func platformField(_ platform: String) -> String {
        platform.isEmpty ? "" : "\\tPL:\(platform)"
    }

    /// Read group for one lane: ID, SM, PL, PU, LB from the FASTQ headers.
    public static func readGroup(lane: FASTQLane, index: Int, sample: String) -> (id: String, line: String) {
        let instrument = lane.forensics?.reads.instrument
        let flowcell = instrument?.flowcell
        let laneNumber = instrument?.lane ?? lane.input.lane ?? String(index + 1)
        let id = [flowcell, laneNumber].compactMap { $0 }.joined(separator: ".")
        let platform = platformTag(instrument?.vendor)
        var fields = ["@RG", "ID:\(id.isEmpty ? "lane\(index + 1)" : id)", "SM:\(sample)", "LB:\(sample)"]
        if !platform.isEmpty { fields.append("PL:\(platform)") }
        if let flowcell { fields.append("PU:\(flowcell).\(laneNumber).\(sample)") }
        if let model = instrument?.model { fields.append("PM:\(model)") }
        return (fields[1].dropFirst(3).description, fields.joined(separator: "\\t"))
    }

    /// The lanes' read groups, no two with one ID. One lane of a flow cell comes in several files when the library had more than one
    /// barcode (BGI's and Biocampus's MGI deliveries) or the lab cut it in chunks: those are numbered, "E250000001.1.1", "E250000001.1.2".
    /// Until 25 December 2026 they kept one ID, and such a build went without the bins and could not go on after a crash.
    static func readGroups(_ lanes: [FASTQLane], sample: String) -> [(id: String, line: String)] {
        var groups = lanes.enumerated().map { readGroup(lane: $0.element, index: $0.offset, sample: sample) }
        for same in Dictionary(grouping: groups.indices, by: { groups[$0].id }).values where same.count > 1 {
            for (n, i) in same.enumerated() {
                let id = "\(groups[i].id).\(n + 1)"
                groups[i] = (id, groups[i].line.replacingOccurrences(of: "\\tID:\(groups[i].id)\\t", with: "\\tID:\(id)\\t"))
            }
        }
        return groups
    }

    /// Relative step costs per GB of input, measured roughly on Apple silicon.
    enum Cost {
        /// bwa mem's thread-seconds per GB of reads; divided by the threads, a step's weight is about its seconds on an M1 Pro.
        /// It was 600, which made sorting, markdup, and the index five times the aligning on minibwa: a T2T build on the M1 Pro
        /// said 6 hours while it aligned at 66 minutes' pace, the rest then taking 21 (26 November 2026). Measured there: minibwa
        /// 99 s per GB of FASTQ on 10 threads, sort and markdup about a third of that; bwa mem about 2.5 times minibwa.
        static let alignPerGB = 6500.0
        static let sortPerGB = 40.0
        static let markdupPerGB = 30.0
        static let indexPerGB = 8.0
        static let scanPerGB = 6.0
        static let cramPerGB = 50.0
        static let faidxHuman = 60.0
    }

    static func gigabytes(_ bytes: Int64) -> Double { max(0.001, Double(bytes) / 1e9) }

    // MARK: Reference indexes

    /// A lab BAM or CRAM without an index: samtools index writes x.bam.bai (x.cram.crai) next to it, or into `elsewhere`
    /// when its folder is read-only. Statistics, haplogroups, and builds read the file through it.
    /// samtools index takes no --reference: a CRAM's index needs only its container offsets.
    public static func indexLabFile(_ file: URL, size: Int64, elsewhere: URL, folders: RunFolders, plan: ResourcePlan,
                                    tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let isCRAM = file.isCRAM
        let writable = FileManager.default.isWritableFile(atPath: file.deletingLastPathComponent().path)
        let index = writable ? URL(fileURLWithPath: file.path + (isCRAM ? ".crai" : ".bai")) : elsewhere
        let step = PipelineStep.run("Index \(file.lastPathComponent) (\(isCRAM ? ".crai" : ".bai"))",
                                    ToolCommand(tools.samtools, ["index", "-@", String(plan.threads), "-o", index.path, file.path]),
                                    weight: Cost.indexPerGB * gigabytes(size))
        var indexing = PipelinePlan(kind: .index, title: "Index \(file.lastPathComponent)", steps: [step], outputs: [],
                                    environment: tools.environment, workingDirectory: file.deletingLastPathComponent(),
                                    logURL: logURL(folders, .index, runID))
        // Half an index beside the file would read as its index.
        indexing.partials = [index]
        return indexing
    }

    /// Settings › Genomes: builds the chosen index of one reference now (.fai or minibwa), not before a run.
    public static func indexReference(_ reference: ReferenceStatus, engine: AlignerEngine?, folders: RunFolders, tools: ToolSet,
                                      runID: UUID = UUID()) -> PipelinePlan {
        var status = reference
        if engine != nil { status.hasFAI = true }
        let steps = referenceSteps(status, tools: tools, engine: engine)
        let what = engine?.title ?? ".fai"
        return PipelinePlan(kind: .index, title: "Build the \(what) index of \(reference.fasta.lastPathComponent)",
                            steps: [createFolders(folders, work: workFolder(folders, runID))] + steps + [cleanup(workFolder(folders, runID))],
                            outputs: [], environment: tools.environment, workingDirectory: reference.fasta.deletingLastPathComponent(),
                            logURL: logURL(folders, .index, runID))
    }

    /// Pre-flight (19 December 2026): the reads' measured profile (`ReadProfileDetector`, the first 100,000 records or pairs)
    /// into the run's log, with the Metal kernel width and markdup's optical mode it would choose. Read only, and nothing
    /// is changed by it yet: the aligner, its options and markdup run as before. A profile that can't be made is a log line,
    /// never a failed run.
    static func readProfileStep(_ input: SequencingInput) -> PipelineStep {
        PipelineStep("Profile the reads", .task { context in
            guard let r1 = input.files.first else { return }
            do {
                let p = try ReadProfileDetector.profile(r1: r1, r2: input.files.count > 1 ? input.files[1] : nil)
                context.log("Read profile: \(p.layout.rawValue), \(p.readClass.rawValue), R1 \(p.r1.min)–\(p.r1.max) bp (median \(p.r1.median)), "
                    + "Q30 \(p.qualityFlags.q30Pct)%, \(p.qualityFlags.distinctQ) quality values, poly-G tails \(p.qualityFlags.polyGTailPct)%; "
                    + "kernel \(p.gpuKernelWidth.rawValue), optical duplicates \(p.markdupOpticalMode.rawValue), platform hint \(p.platformHint.rawValue)"
                    + (p.flags.isEmpty ? "" : "; flags: " + p.flags.joined(separator: ", ")))
                context.log("Read profile JSON: \(p.json(pretty: false))")
            } catch {
                context.log("Read profile not made: \(error)")
            }
        }, weight: 0)
    }

    static func referenceSteps(_ reference: ReferenceStatus, tools: ToolSet, engine: AlignerEngine?,
                               memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> [PipelineStep] {
        var steps: [PipelineStep] = []
        let size = Double(InputScanner.size(reference.fasta)) / 3.1e9
        if !reference.hasFAI {
            steps.append(.run("Index the reference (samtools faidx)", ToolCommand(tools.samtools, ["faidx", reference.fasta.path]),
                              weight: Cost.faidxHuman * size))
        }
        switch engine {
        case .bwaMem where !reference.hasMem4Index && BWAMem4.indexesHere(reference.fasta):
            let fasta = reference.fasta, mem4 = tools.mem4
            steps.append(PipelineStep("Build the bwa-mem4 index", .task { context in
                // A run planned before this one may have built it. What is left of a cut-off one, or bwa's own .pac, has to go:
                // bwa-mem4 writes over nothing.
                if BWAMem4.hasIndex(fasta) { return }
                let fm = FileManager.default
                for suffix in BWAMem4.indexSuffixes + BWAMem4.sideSuffixes where fm.fileExists(atPath: fasta.path + suffix) {
                    try fm.removeItem(atPath: fasta.path + suffix)
                }
                try await context.run([CommandChain([ToolCommand(mem4, ["index", fasta.path])])], parallel: 1)
                try? fm.removeItem(atPath: fasta.path + ".0123")
            }, weight: IndexTime.seconds(.bwaMem, memory: memory, inBlocks: false) * size))
        case .minibwa where !reference.hasMinibwaIndex:
            if let minibwa = tools.minibwa {
                // Once per reference, by samtools-rs' minibwa where it is here, whatever its switch says: below 64 GB the
                // default builder swaps for an hour or more, and only the port has -l, in blocks. The files are the same.
                let blocks = IndexTime.minibwaInBlocks(memory: memory, port: tools.minibwaRS)
                steps.append(PipelineStep.run("Build the minibwa index (\(IndexTime.minibwaText(port: tools.minibwaRS, memory: memory)))",
                                              ToolCommand(tools.minibwaRS ?? minibwa, ["index"] + (blocks ? ["-l"] : []) + [reference.fasta.path, reference.fasta.path]),
                                              weight: IndexTime.seconds(.minibwa, memory: memory, inBlocks: blocks) * size).allowingSwap())
            }
        default: break
        }
        return steps
    }

    /// minibwa's batch below 32 GB: 50 Mbp in place of its 100 Mbp growing to 1 Gbp. On an M1 Pro with 16 GB (8M Dante
    /// pairs on GRCh38, 25 November 2026) it took 126 s against 131–134, the kernel's time 14 s against 66–81 (memory
    /// compressed and decompressed), and 8.5 GB at the peak against 9.9; 25 Mbp gained nothing more, `--mmap=lite` was
    /// 16% slower. The whole build there spent about half its CPU in the kernel while aligning.
    static func minibwaBatch(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> [String] {
        memory < 32 << 30 ? ["-K", "50m"] : []
    }

    /// The aligner command. `interleaved` reads pairs from stdin.
    static func alignerCommand(_ engine: AlignerEngine, tools: ToolSet, reference: ReferenceStatus, threads: String,
                               readGroup: String, inputs: [String], interleaved: Bool, header: URL? = nil) -> ToolCommand {
        let headerArgs = header.map { ["-H", $0.path] } ?? []
        switch engine {
        case .minibwa:
            // minibwa pairs two files, or consecutive same-name reads from one stream.
            return ToolCommand(tools.mapper ?? tools.mem4, ["map", "-t", threads, "-Y"] + minibwaBatch() + ["-R", readGroup] + headerArgs
                               + [reference.fasta.path] + inputs)
        case .bwaMem:
            // The same batches (-K) give the same records, whatever the threads.
            return ToolCommand(tools.mem4, ["mem", BWAMem4.fixmateOption, "-t", threads, "-K", "100000000", "-Y", "-R", readGroup] + headerArgs
                               + (interleaved ? ["-p"] : []) + [reference.fasta.path] + inputs)
        }
    }

    // MARK: Naming and coverage

    /// Measures mean coverage, renames the outputs to [Lab]_[KitID]_[Assembly]_[Coverage].[ext],
    /// and records them next to the log. `records`: how many a CRAM written with no BAM must hold (`SortBins.finishCRAM`):
    /// the whole file is checked for its end and its count before it is named, and fails the build.
    static func finalizeBAM(_ temp: URL, isCRAM: Bool = false, stage: ArtifactStage, assembly: String, kit: KitIdentity,
                            folders: RunFolders, work: URL, tools: ToolSet, log: URL, alsoCRAM: URL? = nil, records: URL? = nil,
                            quals: [URL] = []) -> PipelineStep {
        PipelineStep("Measure coverage and name the files", .task { context in
            let idxstats = work.appending(path: "final-idxstats.txt")
            // A BAM's counts are in its index; a CRAM's in every container's header, so they are read with threads.
            let threads = isCRAM ? ["-@", String(ProcessInfo.processInfo.activeProcessorCount)] : []
            if records != nil { try await context.run([CommandChain([ToolCommand(tools.samtools, ["quickcheck", "-v", temp.path])])], parallel: 1) }
            try await context.run([CommandChain([ToolCommand(tools.samtools, ["idxstats"] + threads + [temp.path])], stdout: idxstats)], parallel: 1)
            if let records {
                let held = ((try? String(contentsOf: idxstats, encoding: .utf8)) ?? "").split(separator: "\n").reduce(0) { sum, line in
                    sum + line.split(separator: "\t").dropFirst(2).prefix(2).reduce(0) { $0 + (Int($1) ?? 0) }
                }
                guard let expected = recordCount(records), held == expected else {
                    throw PipelineError.message("The CRAM holds \(held) records of the \(recordCount(records) ?? 0) that went into it.")
                }
                context.log("The CRAM is whole: \(held.formatted(.number.locale(Locale(identifier: "en_US")))) records, as many as went into it")
            }
            let reads = ForensicsReader.output(tools.samtools, ["view", temp.path], environment: tools.environment,
                                               limit: 2 << 20, lines: 2000).text
            let readLength = CoverageEstimator.readLength(samLines: reads)
            let coverage = CoverageEstimator.mean(idxstats: (try? String(contentsOf: idxstats, encoding: .utf8)) ?? "", readLength: readLength)
            let ext = isCRAM ? "cram" : "bam"
            let named = folders.file(stage, ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: ext))
            let final = isCRAM ? besideLabCopy(named) : named, name = final.lastPathComponent
            if final != named { context.log("\(named.lastPathComponent) is the lab’s original reads and stays: the build is \(name)") }
            let fm = FileManager.default
            var companions: [String] = []
            func move(_ from: URL, _ to: URL) throws {
                guard fm.fileExists(atPath: from.path) || (try? fm.destinationOfSymbolicLink(atPath: from.path)) != nil else { return }
                if from.path != to.path {
                    try? fm.removeItem(at: to)
                    try fm.moveItem(at: from, to: to)
                }
            }
            try move(temp, final)
            let index = URL(fileURLWithPath: final.path + (isCRAM ? ".crai" : ".bai"))
            try move(URL(fileURLWithPath: temp.path + (isCRAM ? ".crai" : ".bai")), index)
            if fm.fileExists(atPath: index.path) { companions.append(index.path) }
            // markdup's summary is not kept beside the BAM: GenACGT reads its statistics from the database, and samtools
            // makes it again whenever it is wanted. (No flagstat is run since 6 December 2026; an older run's goes too.)
            for suffix in [".flagstat.txt", ".markdup.txt"] {
                try? fm.removeItem(at: URL(fileURLWithPath: temp.deletingPathExtension().path + suffix))
            }
            context.log("mean coverage \(ArtifactNaming.coverageText(coverage)) (read length \(Int(readLength.rounded()))) -> \(name)")
            // Every unit's count, or none: a share of some of the reads would pass for the whole kit's.
            let counted = quals.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.compactMap(BaseQuality.init)
            let q30 = counted.count == quals.count ? counted.reduce(BaseQuality(), +).share() : nil
            if let q30 { context.log("Q30 or better: \((100 * q30).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US"))))% of the bases") }
            try record(ProducedArtifact(stage: stage, assembly: assembly, path: final.path, companions: companions, coverage: coverage, q30: q30), log: log)
            // The CRAM written in the same pass: named as the BAM, into the CRAM folder, recorded; the app checks it against the BAM.
            if let alsoCRAM {
                if fm.fileExists(atPath: alsoCRAM.path) {
                    let cram = besideLabCopy(folders.file(.cram, ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: "cram")))
                    try? fm.createDirectory(at: cram.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try move(alsoCRAM, cram)
                    let crai = URL(fileURLWithPath: cram.path + ".crai")
                    try move(URL(fileURLWithPath: alsoCRAM.path + ".crai"), crai)
                    context.log("The CRAM archive was written in the same pass: \(cram.lastPathComponent)")
                    try record(ProducedArtifact(stage: .cram, assembly: assembly, path: cram.path,
                                                companions: fm.fileExists(atPath: crai.path) ? [crai.path] : [], coverage: coverage), log: log)
                } else {
                    context.log("The CRAM archive could not be written (the lines above say why); the BAM is whole. Export › CRAM archive makes it.")
                }
            }
        }, weight: 1)
    }

    /// The record count of a file `genacgt-bins` wrote with `--sums` or `--out` ("count sum").
    static func recordCount(_ file: URL) -> Int? {
        (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) }
    }

    /// Appends to the run's artifact list.
    static func record(_ artifact: ProducedArtifact, log: URL) throws {
        try ProducedArtifact.write(ProducedArtifact.read(log: log) + [artifact], log: log)
    }

    /// The index of a prepared BAM or CRAM. No flagstat after it (6 December 2026): its file was removed with the run's other
    /// summaries and nothing read it, while it read the whole file once more (1.7 minutes of PersonC's 54-minute build).
    static func indexStep(_ bam: URL, threads: String, tools: ToolSet, gigabytes gb: Double) -> PipelineStep {
        var index = PipelineStep.run("Index", ToolCommand(tools.samtools, ["index", "-@", threads, bam.path]), weight: Cost.indexPerGB * gb)
        if !bam.isCRAM { index.probe = sortedReadProbe([bam], doing: "indexing") }
        return index
    }

    /// Threads for a `samtools index` outside a run's plan (every core but one): an index reads the whole file, and in one
    /// thread PersonC's 46 GB BAM took about 2 minutes against 39 s on 8 (6 December 2026).
    public static var indexThreads: String { String(max(1, ProcessInfo.processInfo.activeProcessorCount - 1)) }

    /// The unsorted BAM emptied as soon as the sort has read all of it (6 December 2026, the person's wish for less Temp): sort
    /// writes nothing to its output until its input is read to the end (then it merges its parts, or writes its one block), so
    /// the first byte of `output` means the unsorted BAM is no longer needed. It is truncated, not removed: samtools keeps it
    /// open to the end, and a removed file's blocks come back only when it is closed. While sort merges, Temp then holds its
    /// parts and the output, not the unsorted BAM beside them (PersonC's 154 Gbp: about 75 GB less). The returned task is
    /// cancelled when the sort ends.
    static func emptyOnceSorted(_ unsorted: URL, output: URL, context: StepContext) -> Task<Void, Never> {
        // A partial output of an earlier try would read as "sort has begun writing": it goes first, and sort writes it anew.
        try? FileManager.default.removeItem(at: output)
        return Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, InputScanner.size(output) > 0 else { continue }
                let size = InputScanner.size(unsorted)
                guard size > 0, let handle = try? FileHandle(forWritingTo: unsorted) else { return }
                try? handle.truncate(atOffset: 0)
                try? handle.close()
                context.log("The unsorted BAM (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))) was emptied: the sort had read all of it and merges its parts now.")
                return
            }
        }
    }

    /// A sort that writes the sorted BAM itself or through markdup (no sorted file in between): while it reads the unsorted BAM
    /// the step is the first half; then the second half goes along the genome as the output is written, read from its last
    /// whole BGZF block (`SortedBAMPosition`), for the run's strip too.
    static func sortIntoBAMProbe(unsorted: URL, output: URL, doing: String) -> @Sendable ([Int32]) -> RunProgress? {
        let map = SortedBAMPositionOnce(output)
        return { pids in
            guard !pids.isEmpty else { return nil }
            let total = InputScanner.size(unsorted)
            if let read = OpenFiles.readPosition(of: unsorted.path, in: pids), total > 0 {
                return SortProgress.describe(readPosition: read, total: total, written: 0)
            }
            let written = InputScanner.size(output)
            guard written > 0, let positions = map.value else {
                return RunProgress(fraction: 0.5, detail: "\(doing): merging the sorted parts")
            }
            // A block or two before the end: the last one may still be being written.
            guard let point = positions.locate(max(0, written - (4 << 16))),
                  let genome = BAMReadPosition.progress(contigs: positions.contigs, points: [point],
                                                        assembly: BuildDetector.identify(positions.contigs).build?.rawValue) else {
                return RunProgress(fraction: 0.5, detail: "\(doing): \(written.formatted(.byteCount(style: .file))) written")
            }
            let along = genome.totalLength > 0
                ? Double(genome.chromosomes.reduce(0) { $0 + $1.done.reduce(0) { $0 + $1.count } + $1.running.reduce(0) { $0 + $1.count } }) / Double(genome.totalLength)
                : 0
            // The chromosome being written (one writer: the strip shows it done up to there, with nothing "being read").
            let place = point.contig < positions.contigs.count ? " · \(positions.contigs[point.contig].name)" : " · the reads that mapped nowhere"
            return RunProgress(fraction: min(0.99, 0.5 + 0.5 * along),
                               detail: "\(doing): \(Int((100 * along).rounded()))% of the genome written" + place, genome: genome)
        }
    }

    /// A step that reads position-sorted BAMs from start to end (markdup, a merge of sorted lanes, index, flagstat): how far
    /// through them its tools are (their open files' positions against the sizes) and where in the genome that is, for the
    /// run's strip (`SortedBAMPosition`: no index needed, the files are read as they were written).
    static func sortedReadProbe(_ inputs: [URL], doing: String) -> @Sendable ([Int32]) -> RunProgress? {
        let maps = inputs.map { SortedBAMPositionOnce($0) }
        let paths = inputs.map(\.path)
        return { pids in
            guard !pids.isEmpty else { return nil }
            var read: Int64 = 0, total: Int64 = 0
            var points: [(contig: Int, position: Int)] = []
            var contigs: [Contig]?
            for (i, path) in paths.enumerated() {
                let size = InputScanner.size(URL(fileURLWithPath: path))
                total += size
                guard let offset = OpenFiles.readPosition(of: path, in: pids) else { continue }
                read += min(offset, size)
                if let map = maps[i].value, let point = map.locate(offset) {
                    contigs = contigs ?? map.contigs
                    points.append(point)
                }
            }
            guard total > 0, read > 0 else { return nil }
            let genome = contigs.flatMap { list in
                BAMReadPosition.progress(contigs: list, points: points, assembly: BuildDetector.identify(list).build?.rawValue)
            }
            let place = genome?.currentText.map { " · \($0)" } ?? ""
            return RunProgress(fraction: min(0.99, Double(read) / Double(total)),
                               detail: "\(doing): \(Int((100 * Double(read) / Double(total)).rounded()))%" + place, genome: genome)
        }
    }

    /// How a build's threads are shared in the aligning pipe: the aligner takes them all and collate (a BAM or CRAM source) up
    /// to 8 more (measured so), at a lower priority, so the pipe shares the Mac with the person's work.
    static func pipeThreads(_ total: Int) -> (aligner: Int, collate: Int) {
        (total, max(1, min(total, 8)))
    }

    /// Threads that decode the source beside the parts' collates, GENACGT_DECODE_THREADS=N for a test of it.
    static func decodeThreads(_ total: Int, environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
        if let asked = environment["GENACGT_DECODE_THREADS"].flatMap(Int.init), asked > 0 { return asked }
        return max(2, min(6, total / 3))
    }

    /// Threads that decode the source and those that pack its reads into the parts' files beside them (`bins parts --files`): every core between
    /// them. A lab CRAM's chr1 on 18 cores: 6 and 6 took 8.1 s, 10 and 8 6.6, 18 and 12 8.8 (24 December 2026).
    static func readThreads(_ total: Int) -> (decode: Int, pack: Int) {
        let pack = max(2, total * 4 / 9)
        return (max(2, total - pack), pack)
    }
    /// Threads that read a part back beside its aligner (`bins pairs`): 2 on an M5 Pro, 1 on an M1 Pro. One gives 500 MB of FASTQ a second on the
    /// M5 Pro, two 980; the aligner takes some 300. Each has a sheaf of its own in memory: 89 MB with one, 148 with two (24 December 2026).
    static func pairsThreads(_ total: Int) -> Int { max(1, min(6, total / 8)) }

    /// Temporary files `samtools collate` makes per part. The second pass holds one of them in memory (about 9 times its size, 2.4 GB of 270 MB on
    /// a 46 GB BAM), so its memory follows the file's size over the number of files, not the number of parts: 64 up to a 46 GB BAM, more beyond
    /// (the descriptors of one process allow about 250).
    static func collateFiles(forGigabytes gb: Double) -> Int { min(192, max(64, Int((64 * gb / 46).rounded(.up)))) }

    /// What both reads of a pair share without reading their names: the smaller of a read's position and its mate's (the mate's record
    /// says the same pair of numbers the other way round), 0 for a pair with neither read placed. A number, so `samtools view -e` reads it
    /// at the speed of an unfiltered read: a name filter's regular expression took 5 s on chr21 for a plain part and 13 s for the part that
    /// also caught names ending otherwise (`[^0-9][0-9]$`), and the whole unpack waited for that one (an M5 Pro: parts 1–5 read the 46 GB BAM
    /// in 9 to 12 minutes, part 6 alone until 19:30). A pair whose mate fields disagree (a BAM edited without fixmate) is split between
    /// two parts; `rejoinSplitPairs` takes those back.
    static let pairKey = "((pos < mpos) * pos + (pos >= mpos) * mpos) % 100"

    /// The edges of the parts on the pair key's 100 values: part i is [edges[i], edges[i + 1]). Part 1 also gets every pair with no position
    /// (key 0, `unplacedShare` of the reads: 8% of a saliva kit), so it takes fewer values and the parts come out of one size.
    static func unpackEdges(_ parts: Int, unplacedShare: Double = 0) -> [Int] {
        let n = min(max(parts, 1), 20), u = min(max(unplacedShare, 0), 0.9)
        guard n > 1 else { return [0, 100] }
        let first = min(100 - (n - 1), max(1, Int((100 * (1 / Double(n) - u) / (1 - u)).rounded())))
        return [0] + (0..<n).map { first + (100 - first) * $0 / (n - 1) }
    }

    /// How far an unpack in parts is. Two passes: the readers go through the source (collate writes its temporary files,
    /// collate<i>.NNNN.bam, in `work`), then collate merges those files in order, deleting each, while fastq writes. The second
    /// pass is the longer (a 16 GB CRAM on an M1 Pro: 7 minutes reading, then 30 merging), and was told by the FASTQ's size
    /// against nine tenths of the source's: right for a BAM, but a CRAM's FASTQ is several times its size, so the scale stood
    /// at 99%, "less than a minute", for half an hour (25 November 2026). Now it is the temporary files merged of those written.
    /// The readers' place in the genome (`BAMReadPosition`, chromosome by chromosome) is the run's strip. Without `work`, the
    /// FASTQ written so far against nine tenths of the BAM's size (measured on a 46 GB BAM).
    static func unpackProbe(_ bam: URL, size: Int64, parts: Int, written files: [URL], work: URL? = nil) -> @Sendable ([Int32]) -> RunProgress? {
        let map = BAMReadPositionOnce(bam)
        let bamPath = bam.path, bamSize = max(1, size)
        let most = MostSeen()
        return { pids in
            guard !pids.isEmpty else { return nil }
            let reading = pids.compactMap { OpenFiles.readPosition(of: bamPath, in: [$0]) }
            let read = (reading.map { min(1, Double($0) / Double(bamSize)) }.reduce(0, +) + Double(max(0, parts - reading.count))) / Double(parts)
            let written = files.map(InputScanner.size).reduce(0, +)
            let bytes = { (n: Int64) in n.formatted(.byteCount(style: .file)) }
            let genome = reading.isEmpty ? nil : map.value?.progress(reading, assembly: map.value.flatMap { BuildDetector.identify($0.contigs).build?.rawValue })
            let place = genome?.currentText.map { " · reading \($0)" } ?? ""
            let temporary = work.map { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                    .filter { $0.hasPrefix("collate") && $0.hasSuffix(".bam") }.count
            }
            if let temporary {
                let made = most.note(temporary)
                let merged = reading.isEmpty && made > 0 ? Double(made - temporary) / Double(made) : 0
                let detail = reading.isEmpty
                    ? "pairing and writing FASTQ: \(Int((merged * 100).rounded()))% · \(bytes(written)) written"
                    : "reading the source: \(Int((min(1, read) * 100).rounded()))%" + place
                return RunProgress(fraction: min(0.99, 0.2 * min(1, read) + 0.8 * merged), detail: detail, genome: genome)
            }
            let share = min(0.99, Double(written) / (0.9 * Double(bamSize)))
            return RunProgress(fraction: min(0.99, 0.25 * min(1, read) + 0.75 * share),
                               detail: (written > 0 ? "\(bytes(written)) of FASTQ written" : "reading the BAM: \(Int((min(1, read) * 100).rounded()))%") + place,
                               genome: genome)
        }
    }

    /// How far one reader is through the source, and where in the genome.
    static func readingProbe(_ source: URL, size: Int64) -> @Sendable ([Int32]) -> RunProgress? {
        let map = BAMReadPositionOnce(source), path = source.path, size = Double(max(1, size))
        return { pids in
            guard let at = OpenFiles.readPosition(of: path, in: pids) else { return nil }
            let genome = map.value?.progress([at], assembly: map.value.flatMap { BuildDetector.identify($0.contigs).build?.rawValue })
            let share = min(1, Double(at) / size)
            return RunProgress(fraction: min(0.99, share), detail: "reading the source: \(Int((share * 100).rounded()))%"
                               + (genome?.currentText.map { " · reading \($0)" } ?? ""), genome: genome)
        }
    }

    /// The most temporary files seen at once: what the merge has to go through.
    final class MostSeen: @unchecked Sendable {
        private let lock = NSLock()
        private var most = 0
        func note(_ count: Int) -> Int { lock.lock(); defer { lock.unlock() }; most = max(most, count); return most }
    }

    /// `samtools view -e` expressions that cut a BAM or CRAM's reads into `parts` that leave no read out and share none, a pair in one
    /// part (`pairKey`, `unpackEdges`). Fewer than two parts: none.
    static func unpackExpressions(_ parts: Int, unplacedShare: Double = 0) -> [String] {
        guard parts >= 2 else { return [] }
        let edges = unpackEdges(parts, unplacedShare: unplacedShare)
        return (0..<(edges.count - 1)).map { i in
            switch i {
            case 0: "\(pairKey) < \(edges[1])"
            case edges.count - 2: "\(pairKey) >= \(edges[i])"
            default: "\(pairKey) >= \(edges[i]) && \(pairKey) < \(edges[i + 1])"
            }
        }
    }

    /// The read names that the FASTQ files `singles` hold more than once together, sorted: each record's first line, its first
    /// field (up to a space or tab) without its first character.
    static func splitPairNames(_ singles: [URL]) -> [String] {
        var seen: [String: Int] = [:]
        for file in singles {
            var line = 0
            GzipPrefix.forEachLine(in: file) { text in
                defer { line += 1 }
                guard line % 4 == 0, text.count > 1 else { return }
                let end = text.firstIndex(where: { $0 == 0x20 || $0 == 0x09 }) ?? text.endIndex
                guard end > 1 else { return }
                seen[String(decoding: UnsafeBufferPointer(rebasing: text[1..<end]), as: UTF8.self), default: 0] += 1
            }
        }
        return seen.filter { $0.value > 1 }.map(\.key).sorted()
    }

    /// After an unpack in parts: a pair whose mate fields disagree went to two parts, and each part's fastq wrote its read alone. Their names
    /// are the ones found in two parts' lone reads; those pairs are read once more from the source by name (`view -N`, a lookup, no
    /// expression), paired, and added to the last part's files (gzip members join). No name in two parts: nothing is read.
    /// A read whose mate is not in the file goes to `lone` (a FASTQ of the whole genome holds every read); with none, it stays out (a build).
    static func rejoinSplitPairs(singles: [URL], source: URL, reference: URL?, last: (URL, URL), lone: URL? = nil, work: URL,
                                 tools: ToolSet) -> PipelineStep {
        PipelineStep("Find pairs split between the parts", .task { context in
            let names = work.appending(path: "split-pairs.txt")
            let fm = FileManager.default
            let present = singles.filter { fm.fileExists(atPath: $0.path) }
            // The lone reads' names (each record's first line, its first field less its @) that more than one part wrote: read in
            // the app (`GzipPrefix`: samtools writes BGZF, inflated by libdeflate), as cat | gzip -dc | awk | sort | uniq -d did.
            if !present.isEmpty {
                try splitPairNames(present).joined(separator: "\n").appending("\n").write(to: names, atomically: true, encoding: .utf8)
            }
            defer { for file in present { try? fm.removeItem(at: file) }; try? fm.removeItem(at: names) }
            let split = ((try? String(contentsOf: names, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            let count = split.count
            if let lone { try await keepLoneReads(present, except: Set(split), in: lone, work: work, context: context) }
            guard count > 0 else { context.log("no pair was split between the parts"); return }
            context.log("\(count) pairs were split between the parts (their mate fields disagree): read again by name")
            let extra = (work.appending(path: "rejoined_R1.fastq.gz"), work.appending(path: "rejoined_R2.fastq.gz"))
            try await context.run([CommandChain([
                ToolCommand(tools.samtools, ["view", "-u", "-N", names.path] + (reference.map { ["-T", $0.path] } ?? []) + [source.path]),
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-", work.appending(path: "collate-rejoined").path]),
                ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-c", "1", "-1", extra.0.path, "-2", extra.1.path,
                                             "-0", "/dev/null", "-s", "/dev/null", "-"]),
            ])], parallel: 1)
            // Both files grow or neither: R1 grown alone (a full disk between the two) would put every pair after it out of step
            // for the aligner. On a failure each goes back to its size before.
            let before = [(last.0, InputScanner.size(last.0)), (last.1, InputScanner.size(last.1))]
            do {
                for (from, to) in [(extra.0, last.0), (extra.1, last.1)] {
                    let data = try Data(contentsOf: from)
                    let handle = try FileHandle(forWritingTo: to)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                }
            } catch {
                for (file, size) in before {
                    if let handle = try? FileHandle(forWritingTo: file) { try? handle.truncate(atOffset: UInt64(size)); try? handle.close() }
                }
                context.log("the split pairs could not be added to the last part (\(error.localizedDescription)): its files are as they were")
                throw error
            }
            for from in [extra.0, extra.1] { try? fm.removeItem(at: from) }
        }, weight: 0)
    }

    /// The reads of the FASTQ files `singles` whose names are not in `pairs`, in one gzip file (made only when there are any), and their
    /// number in the log. Until 23 December 2026 an unpack in parts left them out without a word.
    static func keepLoneReads(_ singles: [URL], except pairs: Set<String>, in lone: URL, work: URL, context: StepContext) async throws {
        let plain = work.appending(path: "lone-reads.fastq")
        defer { try? FileManager.default.removeItem(at: plain) }
        // An earlier run's, as its R1 and R2 are written over.
        try? FileManager.default.removeItem(at: lone)
        let count = try writeLoneReads(singles, except: pairs, to: plain)
        guard count > 0 else { return }
        try await context.run([CommandChain([ToolCommand(URL(fileURLWithPath: "/usr/bin/gzip"), ["-c", plain.path])], stdout: lone)], parallel: 1)
        context.log("\(count.formatted()) reads whose mate is not in the file went to \(lone.lastPathComponent)")
    }

    /// The records of `singles` whose names are not in `pairs`, into the plain FASTQ `file`; how many.
    static func writeLoneReads(_ singles: [URL], except pairs: Set<String>, to file: URL) throws -> Int {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw PipelineError.message("Could not write \(file.lastPathComponent).")
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var buffer = Data(), failure: Error?, count = 0
        func flush() {
            guard failure == nil, !buffer.isEmpty else { return }
            do { try handle.write(contentsOf: buffer) } catch { failure = error }
            buffer.removeAll(keepingCapacity: true)
        }
        for single in singles {
            var line = 0, keeps = false
            let whole = GzipPrefix.forEachLine(in: single) { text in
                if line % 4 == 0 {
                    let end = text.firstIndex(where: { $0 == 0x20 || $0 == 0x09 }) ?? text.endIndex
                    keeps = text.count > 1 && (pairs.isEmpty || end <= 1
                        || !pairs.contains(String(decoding: UnsafeBufferPointer(rebasing: text[1..<end]), as: UTF8.self)))
                    if keeps { count += 1 }
                }
                line += 1
                guard keeps else { return }
                buffer.append(contentsOf: text)
                buffer.append(0x0A)
                if buffer.count >= 4 << 20 { flush() }
            }
            guard whole else { throw PipelineError.message("Could not read \(single.lastPathComponent).") }
        }
        flush()
        if let failure { throw failure }
        return count
    }

    /// One gzip file added at the end of another (gzip members join); `whole` is made when it is not there, and goes back to its size
    /// before when the disk fills up on the way.
    static func append(_ file: URL, to whole: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: whole.path) { _ = fm.createFile(atPath: whole.path, contents: nil) }
        let from = try FileHandle(forReadingFrom: file), to = try FileHandle(forWritingTo: whole)
        defer { try? from.close(); try? to.close() }
        let before = try to.seekToEnd()
        do {
            while let bytes = try from.read(upToCount: 8 << 20), !bytes.isEmpty { try to.write(contentsOf: bytes) }
        } catch {
            try? to.truncate(atOffset: before)
            throw error
        }
    }

    /// `rejoinSplitPairs` for the streamed parts (B2): the split pairs, interleaved, into `fifo`, which the last part's aligner reads
    /// after its own reads (`cat`). With none, the FIFO is opened and closed, so `cat` ends.
    static func rejoinSplitPairs(singles: [URL], source: URL, reference: URL?, into fifo: URL, work: URL, tools: ToolSet,
                                 bins: URL, context: StepContext) async throws {
        let fm = FileManager.default
        let present = singles.filter { fm.fileExists(atPath: $0.path) }
        let names = present.isEmpty ? [] : splitPairNames(present)
        /// The FIFO opened and closed once its reader (`cat`, after the last part's reads) has it open: asked again each half second,
        /// never a blocking open, which would wait for ever if the aligner had stopped; the step's cancelling ends the wait.
        func release() async throws {
            while true {
                let fd = open(fifo.path, O_WRONLY | O_NONBLOCK)
                if fd >= 0 { close(fd); return }
                guard errno == ENXIO else { throw PipelineError.message("Could not open the pipe \(fifo.lastPathComponent) (errno \(errno)).") }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        guard !names.isEmpty else {
            context.log("no pair was split between the parts")
            try await release()
            return
        }
        context.log("\(names.count) pairs were split between the parts (their mate fields disagree): read again by name")
        let list = work.appending(path: "split-pairs.txt")
        do { try names.joined(separator: "\n").appending("\n").write(to: list, atomically: true, encoding: .utf8) } catch {
            try? await release()
            throw error
        }
        defer { try? fm.removeItem(at: list) }
        try await context.run([CommandChain([
            ToolCommand(tools.samtools, ["view", "-u", "-N", list.path] + (reference.map { ["-T", $0.path] } ?? []) + [source.path]),
            ToolCommand(tools.samtools, ["collate", "-u", "-O", "-", work.appending(path: "collate-rejoined").path]),
            ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-0", "/dev/null", "-s", "/dev/null", "-"]),
            ToolCommand(bins, ["drain", fifo.path, "--hold", "64"]),
        ])], parallel: 1)
    }

    // MARK: Alignment (FASTQ or BAM -> sorted, indexed BAM)

    public enum AlignSource: Sendable {
        case fastq([FASTQLane])
        /// Realign: name-collate the BAM and stream its pairs into the aligner.
        case bam(URL, size: Int64)
    }

    public struct AlignRequest: Sendable {
        public var source: AlignSource
        public var reference: ReferenceStatus
        public var engine: AlignerEngine
        public var markDuplicates: Bool
        /// .bam37 or .bamT2T
        public var stage: ArtifactStage
        public var assembly: String
        public var kit: KitIdentity
        /// The aligner pipes straight into samtools sort: the YFull candidates only (a small set of reads; the person's rule,
        /// 5 December 2026). Every other build aligns into an unsorted BAM and sorts after.
        public var sortsInAlignerPipe = false
        /// Lines for the BAM header: @CO GenACGT kit card, so the BAM carries the session's facts.
        public var headerLines: [String]
        /// The FASTA a CRAM source was written against (realigning reads it directly, no BAM in between).
        public var sourceReference: URL?
        /// Reads in a BAM or CRAM source (its statistics): the realign step's progress and time left follow minibwa's or bwa's
        /// count of reads aligned against it.
        public var sourceReads: Int?
        /// @RG PL of a BAM or CRAM source's reads (its own PL, else its read names': `platformTag`), so a realign of an
        /// Ultima or MGI file does not call its reads Illumina's.
        public var sourcePlatform = "ILLUMINA"
        /// @RG fields from the kit card (`LabProvenance.readGroupFields`: CN, PM, DT), added to every read group written.
        public var readGroupFields: [String] = []
        /// The lab's file whose header goes into the new one as `@CO GenACGT-LabHeader:` lines (or a file GenACGT made,
        /// whose carried lines are kept).
        public var labHeaderSource: URL?
        /// The lab's header lines the database keeps for the kit (`LabProvenance.keptLines`): carried when no file to read
        /// them from is here (a build from GenACGT's own FASTQ once the lab's CRAM is gone), or its header can't be read.
        public var labHeaderLines: [String] = []
        /// A BAM or CRAM of paired reads is unpacked in this many parts side by side (1: one pipe, as before). Each part is
        /// the reads whose names end in some characters, so a pair stays together; `collate` pairs the reads of its part on
        /// its own core, which one pipe could not do fast enough for the aligner (it waited for its input two thirds of the time).
        public var unpackParts = 1
        /// The source's read sample holds no pair (Ultima's reads, MyHeritage's low-pass CRAM): they go into the aligner as the file has
        /// them, and `collate`, which writes every read into Temp once more to put mates together, does not run (25 December 2026).
        public var singleReads = false
        /// The share of the source's reads with no position (`AlignmentStats.unplacedUnmapped`): they all go to part 1 (`unpackEdges`).
        public var unplacedShare = 0.0
        /// Parts: each part's sort runs beside the next part's alignment (a Mac with no efficiency cores, `HardwareProfile.sortsBesideAligner`),
        /// else alone after its alignment. On an M1 Pro (8P + 2E) a sort of one thread beside minibwa's 8 made the alignment of a slice take
        /// 338 s against 160 alone, and a whole part 32:33 against 21:35; on an M5 Pro (18 performance cores) 15% more, and the whole build
        /// 50:42 against 52:00 with the sorts after (docs/PERFORMANCE.md).
        public var sortBesideAligner = true
        /// Parts streamed with no FASTQ on disk (`SortBins.streamPartsKey`): nil follows the defaults; true each part into its
        /// own aligner, one after another. Set by tests, so the shared defaults of the test process stay untouched.
        public var streamsParts: Bool?
        /// Write the CRAM archive in the same pass as the BAM (19 December 2026, the person's choice: a tick in Build BAM):
        /// samtools-rs' markdup with `--rs-also-output`, when the port carries it; the app checks it against the BAM after.
        public var alsoCRAM = false
        /// Keep a CRAM and no BAM (23 December 2026, the person's wish): written straight from the sorted reads, checked against
        /// them, with no BAM on disk at any time (`SortBins.finishCRAM`). Needs the bins tool (`writesCRAMAlone`), else a BAM.
        public var writesCRAM = false
        /// Whether the build can keep a CRAM alone: the check that stands in for the BAM is the bins tool's.
        public func writesCRAMAlone(_ tools: ToolSet) -> Bool { writesCRAM && tools.bins != nil && !sortsInAlignerPipe }
        /// What the app needs to ask for this build again: with it the build keeps a record of what it has aligned (`CarryOn`).
        public var carries: CarryOn.Words?
        /// Go on from this cut-off build: its work folder is taken over, its units left out.
        public var carryOn: CarryOn.Cut?

        public init(source: AlignSource, reference: ReferenceStatus, engine: AlignerEngine, markDuplicates: Bool,
                    stage: ArtifactStage, assembly: String, kit: KitIdentity, headerLines: [String] = [],
                    sourceReference: URL? = nil) {
            self.sourceReference = sourceReference
            self.source = source
            self.reference = reference
            self.engine = engine
            self.markDuplicates = markDuplicates
            self.stage = stage
            self.assembly = assembly
            self.kit = kit
            self.headerLines = headerLines
        }
    }

    /// - Parameters:
    ///   - plan: threads and memory while the aligner runs (its index counted as fixed memory)
    ///   - sortPlan: threads and memory for a sort that runs alone (unsorted-first mode)
    public static func align(_ asked: AlignRequest, folders: RunFolders, plan: ResourcePlan, sortPlan: ResourcePlan? = nil,
                             tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let cut = asked.carryOn
        // A build that goes on is cut into the same parts as the first time, whatever this Mac would choose now.
        let request: AlignRequest = {
            guard let cut else { return asked }
            var request = asked
            request.unpackParts = cut.record.edges.map { $0.count - 1 } ?? 1
            request.streamsParts = cut.record.edges != nil
            return request
        }()
        let sample = KitIdentity.clean(request.kit.kitID).isEmpty ? "sample" : KitIdentity.clean(request.kit.kitID)
        let shares = Self.pipeThreads(plan.threads)
        let threads = String(shares.aligner)
        let sortThreads = String(shares.collate)
        let work = cut?.folder ?? workFolder(folders, runID)
        let log = logURL(folders, request.stage == .bamT2T ? .alignT2T : .align, runID)
        let toCRAM = request.writesCRAMAlone(tools)
        let temp = folders.results.appending(path: "\(request.kit.prefix)\(request.assembly)_partial.\(toCRAM ? "cram" : "bam")")
        let alignCost = Cost.alignPerGB / request.engine.speedFactor
        let header = request.headerLines.isEmpty && request.labHeaderSource == nil && request.labHeaderLines.isEmpty
            ? nil : work.appending(path: "header.txt")
        let headerLines = request.headerLines
        let labSource = request.labHeaderSource
        let keptLab = request.labHeaderLines
        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        let taken = cut.map { CarryOnJournal(work: work, record: $0.record) }
        if let cut, let taken {
            let same = CarryOn.Same(request, tools: tools)
            steps.append(PipelineStep("Look at what was aligned before the build was cut off", .task { context in
                if let reason = cut.record.same.difference(from: same) { throw PipelineError.message("The build can’t go on: \(reason).") }
                // Not whole: nothing to go on from, and the clean-up takes the folder away.
                do { try cut.record.tidy(work) } catch { taken.drop(); throw error }
                context.log("\(cut.record.done.count) of \(cut.record.units) parts were aligned before; the build goes on from there")
            }, weight: 0))
        }
        if let header {
            steps.append(PipelineStep("Write the kit card into the BAM header", .task { context in
                if cut != nil, FileManager.default.fileExists(atPath: header.path) { return }
                // The lab's own header, word for word, so a realign that writes its own read group loses nothing of it.
                var lines = headerLines
                var carried: [String] = []
                if let labSource {
                    let lab = ForensicsReader.output(tools.samtools, ["view", "-H", "--no-PG", labSource.path], environment: tools.environment, limit: 64 << 20)
                    if lab.status == 0 {
                        carried = LabProvenance.labHeaderLines(fromHeader: lab.text)
                        context.log("The lab's header of \(labSource.lastPathComponent) kept: \(carried.count) lines")
                    } else {
                        context.log("The header of \(labSource.lastPathComponent) could not be read" + (keptLab.isEmpty ? ": the lab's header lines are not carried" : ""))
                    }
                }
                // No lab file to read (or no header in it): the lines the database kept from it when the kit was opened.
                if carried.isEmpty, !keptLab.isEmpty {
                    carried = keptLab
                    context.log("The lab's header kept in the database carried: \(carried.count) lines")
                }
                lines += carried
                try lines.joined(separator: "\n").appending("\n").write(to: header, atomically: true, encoding: .utf8)
            }, weight: 0))
        }
        if case .fastq(let lanes) = request.source, let first = lanes.first, first.input.kind == .fastqPair || first.input.kind == .fastqSingle {
            steps.append(readProfileStep(first.input))
        }
        steps += referenceSteps(request.reference, tools: tools, engine: request.engine)
        let alone = sortPlan ?? plan
        let aloneThreads = String(max(1, min(alone.threads, 12)))
        // Sorted in bins (`SortBins`, 14 December 2026): the aligner's records go into bins by position, each sorted whole in
        // memory after the aligning, the sorted bins in order into markdup. No unsorted BAM and sort's parts side by side.
        // A BAM or CRAM realigned in parts unpacked to disk fills the bins too (`SortBins.binsForParts`).
        // Streamed (B2, 21 December 2026) each part goes into its own aligner with no FASTQ on disk, so the build keeps its bins
        // and per-bin marking; the parts on disk only when the bins tool is missing or turned off, or the Mac is not measured.
        let streamParts: Bool = {
            if case .bam = request.source { return request.unpackParts > 1 && tools.bins != nil && !request.sortsInAlignerPipe && (request.streamsParts ?? SortBins.streamsParts()) }
            return false
        }()
        let inParts: Bool = { if case .bam = request.source { return request.unpackParts > 1 && !streamParts } else { return false } }()
        let binsTool = request.sortsInAlignerPipe || (inParts && !SortBins.binsForParts()) ? nil : tools.bins
        // Duplicates marked in each bin side by side (SortBins.marksPerBin); the CRAM then comes from the finished BAM in
        // stretches side by side (`cramByContigs`, 21 December 2026), not from one markdup's --rs-also-output.
        // A CRAM alone is always packed a bin at a time (`SortBins.finishCRAM`), its duplicates marked there too.
        let markPerBin = binsTool != nil && request.markDuplicates && (cut.map { $0.record.halo > 0 } ?? (SortBins.marksPerBin() || toCRAM))
        let halo = markPerBin ? cut?.record.halo ?? SortBins.halo : 0
        let binFiles = SortBins.Files(work: work)
        let expectedUnsortedGB: Double = {
            switch request.source {
            case .fastq(let lanes): return lanes.reduce(0) { $0 + gigabytes($1.input.size) } * 1.2
            case .bam(let url, let size): return gigabytes(size) * (url.isCRAM ? 4 : 1.8)
            }
        }()
        let layout: SortBins.Layout = {
            var layout = SortBins.Layout.plan(alone, expectedGB: expectedUnsortedGB)
            if let cut { layout.bins = cut.record.bins }
            return layout
        }()
        var binUnits = 0
        let edges = streamParts ? cut?.record.edges ?? unpackEdges(request.unpackParts, unplacedShare: request.unplacedShare) : nil
        /// The record of what is aligned, so that the build can go on after a crash: whole builds in bins only.
        let journal: CarryOnJournal? = {
            if let taken { return taken }
            guard let words = request.carries, binsTool != nil, !inParts, !AssemblyPart.isCandidates(request.assembly) else { return nil }
            let units: Int = if let edges { edges.count - 1 } else if case .fastq(let lanes) = request.source { lanes.count } else { 1 }
            return CarryOnJournal(work: work, record: CarryOn(words: words, same: CarryOn.Same(request, tools: tools), units: units, edges: edges,
                                                              bins: layout.bins, halo: halo, started: .now, updated: .now))
        }()
        let done = Set(cut?.record.done.map(\.index) ?? [])
        /// How many bases of each quality a unit had, counted as its records went into the bins.
        @Sendable func quals(_ unit: Int) -> URL { work.appending(path: "quals\(unit).txt") }

        /// aligner | fixmate into an unsorted BAM: the aligning never sorts (5 December 2026, the person's rule: the aligner has
        /// the Mac to itself, the sort its whole memory after). `sortsAfter`: the lane is sorted on its own straight after (lanes
        /// merged later); else its unsorted BAM is the only one and the finishing step sorts it into markdup in one pipe.
        /// `unpaired`: a shorter way for reads without mates, tried first; a paired read it meets goes into `strays`, and then `head` does the work.
        func alignSteps(title: String, head: [ToolCommand], out laneBAM: URL, index: Int, gb: Double, weight: Double, reads: Int?,
                        sortsAfter: Bool, unpaired: (feed: ToolCommand, strays: URL)? = nil) -> [PipelineStep] {
            let fixmate = ToolCommand(tools.samtools, ["fixmate", "-m", "-u", "-", "-"])
            // samtools-rs' minibwa does fixmate itself (0.1.8): one process for both, else the chain.
            let head = head.last.flatMap(SamtoolsRS.fusingFixmate).map { Array(head.dropLast()) + [$0] } ?? head
            let fused = BWAMem4.fixesMates(head.last)
            func withFixmate(_ rest: [ToolCommand]) -> [ToolCommand] { head + (fused ? [] : [fixmate]) + rest }
            if request.sortsInAlignerPipe {
                return [PipelineStep(title, .chains([CommandChain(withFixmate([
                    ToolCommand(tools.samtools, ["sort", "-@", sortThreads, "-m", plan.sortMemoryArgument, "-l", "1",
                                                 "-T", work.appending(path: "sort\(index)").path, "-o", laneBAM.path, "-"]),
                ]))], parallel: 1), weight: weight, expectedReads: reads)]
            }
            if let binsTool {
                binUnits += 1
                if done.contains(index) { return [] }
                let chain = CommandChain(withFixmate([
                    SortBins.split(binsTool, files: binFiles, unit: index, layout: layout, threads: Int(sortThreads) ?? 4, halo: halo, quals: quals(index)),
                ]))
                // The aligner and all after it, fed by one command in place of `collate | fastq`.
                let direct = unpaired.map { CommandChain([$0.feed] + chain.commands.dropFirst(2)) }, strays = unpaired?.strays
                let work: StepWork = journal == nil && direct == nil ? .chains([chain], parallel: 1) : .task { context in
                    var aligned = false
                    if let direct, let strays {
                        try await context.run([direct], parallel: 1)
                        aligned = InputScanner.size(strays) == 0
                        try? FileManager.default.removeItem(at: strays)
                        if !aligned {
                            context.log("note: the file holds read pairs, though its first reads have no mates: aligned again with the pairs put together")
                            binFiles.remove(unit: index)
                        }
                    }
                    if !aligned { try await context.run([chain], parallel: 1) }
                    try journal?.finished(unit: index, extra: [quals(index)])
                }
                return [PipelineStep(title, work, weight: weight - Cost.sortPerGB * gb, expectedReads: reads)]
            }
            let unsorted = work.appending(path: "unsorted\(index).bam")
            let align = PipelineStep(title + " (unsorted BAM)", .chains([CommandChain(withFixmate([
                ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", unsorted.path, "-"]),
            ]))], parallel: 1), weight: weight - Cost.sortPerGB * gb, expectedReads: reads)
            guard sortsAfter else { return [align] }
            var sort = PipelineStep("Sort by position", .task { context in
                let emptying = Pipelines.emptyOnceSorted(unsorted, output: laneBAM, context: context)
                defer { emptying.cancel() }
                try await context.run([CommandChain([ToolCommand(tools.samtools, ["sort", "-@", aloneThreads, "-m", alone.sortMemoryArgument, "-l", "1",
                    "-T", work.appending(path: "sort\(index)").path, "-o", laneBAM.path, unsorted.path])])], parallel: 1)
                try? FileManager.default.removeItem(at: unsorted)
            }, weight: Cost.sortPerGB * gb)
            // samtools prints nothing: while it reads the unsorted BAM the step is the first half, then merging the parts
            // into the sorted file (its size against the unsorted one) the second.
            sort.probe = { pids in
                SortProgress.describe(readPosition: OpenFiles.readPosition(of: unsorted.path, in: pids),
                                      total: InputScanner.size(unsorted), written: InputScanner.size(laneBAM))
            }
            return [align, sort]
        }

        var laneBAMs: [URL] = []
        /// The one unsorted BAM of a single lane or a realign in one pipe: the finishing step sorts it straight into markdup.
        var onlyUnsorted: URL?
        var inputGB = 0.0
        switch request.source {
        case .fastq(let lanes):
            let groups = readGroups(lanes, sample: sample)
            for (index, lane) in lanes.enumerated() {
                var group = groups[index]
                group.line = LabProvenance.adding(request.readGroupFields, to: group.line)
                let laneBAM = work.appending(path: "lane\(index + 1).bam")
                laneBAMs.append(laneBAM)
                let gb = gigabytes(lane.input.size)
                inputGB += gb
                // The card, the facts, and the lab's lines go into the first lane's header only: samtools merge copies
                // every input's @CO lines, so each lane's copy stayed in the merged BAM.
                let aligner = alignerCommand(request.engine, tools: tools, reference: request.reference, threads: threads,
                                             readGroup: group.line, inputs: lane.input.files.map(\.path), interleaved: false,
                                             header: index == 0 ? header : nil)
                steps += alignSteps(title: AssemblyPart.isCandidates(request.assembly)
                                        ? "Align the Y and MT reads to T2T with \(request.engine.title)"
                                        : "Align \(lane.input.name) with \(request.engine.title) (lane \(index + 1) of \(lanes.count))",
                                    head: [aligner], out: laneBAM, index: index + 1, gb: gb,
                                    weight: (alignCost / Double(max(1, plan.threads)) + Cost.sortPerGB) * gb, reads: lane.estimatedReads,
                                    sortsAfter: lanes.count > 1)
            }
            if lanes.count == 1, !request.sortsInAlignerPipe { onlyUnsorted = work.appending(path: "unsorted1.bam") }
        case .bam(let bam, let size) where streamParts:
            // A lab's file read once into parts on disk (`bins parts --files`: names, bases in 2 bits, qualities, a pair in one file), then each
            // part's pairs through a pipe into its own aligner (`bins pairs`), one part after another. The pairs come in the order `collate`
            // and `fastq` gave them (the same number of files, the same hash), minibwa's batches are the same, so are the records. Those two
            // passed them on one core each and the aligner stood waiting: 10 of an M5 Pro's 18 cores at work (24 December 2026). Aligners side
            // by side do not fit: 6.7 GB each, --mmap too (four on the 24 GB M5: 10 GB of swap). The pairs split between parts follow the last
            // part's reads into its aligner.
            let edges = edges ?? []
            let parts = edges.count - 1
            /// The parts not aligned yet: all of them, or the last ones of a build that goes on.
            let left = (0..<parts).filter { !done.contains($0 + 1) }
            binUnits = parts
            inputGB = gigabytes(size) * 1.3
            guard !left.isEmpty else { break }
            let bins = tools.bins!
            let group = LabProvenance.adding(request.readGroupFields, to: "@RG\\tID:\(sample).\(request.assembly)\\tSM:\(sample)\\tLB:\(sample)\(platformField(request.sourcePlatform))")
            let stores = (0..<parts).map { work.appending(path: "part\($0 + 1).reads") }
            let singles = (0..<parts).map { work.appending(path: "part\($0 + 1)_single.fastq.gz") }
            let lastReads = work.appending(path: "part\(parts).fq.fifo"), rejoined = work.appending(path: "rejoined.fq.fifo")
            let files = String(collateFiles(forGigabytes: gigabytes(size)))
            let reads = readThreads(plan.threads)
            var reading = PipelineStep("Read \(bam.lastPathComponent) into \(parts) parts", .chains([CommandChain([
                ToolCommand(tools.samtools, ["view", "-u", "-@", String(reads.decode)] + (request.sourceReference.map { ["-T", $0.path] } ?? []) + [bam.path]),
                ToolCommand(bins, ["parts", "--edges", edges.map(String.init).joined(separator: ","), "--files", files, "--threads", String(reads.pack), "--level", "1"]
                            + (0..<parts).map { left.contains($0) ? stores[$0].path : "/dev/null" }),
            ])], parallel: 1), weight: Cost.sortPerGB * gigabytes(size))
            reading.probe = readingProbe(bam, size: size)
            steps.append(reading)
            /// A part's pairs, interleaved, each of its files deleted once read; its lone mates to its singles, for the split pairs.
            func pairs(_ i: Int, into file: URL? = nil) -> ToolCommand {
                ToolCommand(bins, ["pairs", "--files", files, "--threads", String(pairsThreads(plan.threads)), "--singles", singles[i].path]
                            + (file.map { ["--out", $0.path] } ?? []) + [stores[i].path])
            }
            let aligning = left.map { i -> CommandChain in
                let last = i == parts - 1
                let aligner = alignerCommand(request.engine, tools: tools, reference: request.reference, threads: threads, readGroup: group,
                                             inputs: ["-"], interleaved: true, header: i == 0 ? header : nil)
                let mapping: [ToolCommand] = SamtoolsRS.fusingFixmate(aligner).map { [$0] }
                    ?? [aligner, ToolCommand(tools.samtools, ["fixmate", "-m", "-u", "-", "-"])]
                let feed = last ? ToolCommand(URL(fileURLWithPath: "/bin/cat"), [lastReads.path, rejoined.path]) : pairs(i)
                return CommandChain([feed] + mapping + [
                    SortBins.split(bins, files: binFiles, unit: i + 1, layout: layout, threads: Int(sortThreads) ?? 4, halo: halo, quals: quals(i + 1))])
            }
            let lastPairs = CommandChain([pairs(parts - 1, into: lastReads)]), sourceReference = request.sourceReference
            steps.append(PipelineStep("Align \(bam.lastPathComponent) in \(parts) parts, one after another, with \(request.engine.title)", .task { context in
                for (at, chain) in aligning.enumerated() {
                    let i = left[at]
                    context.progress(Double(at) / Double(left.count), "part \(i + 1) of \(parts)")
                    if i < parts - 1 {
                        try await context.run([chain], parallel: 1)
                    } else {
                        for fifo in [lastReads, rejoined] {
                            try? FileManager.default.removeItem(at: fifo)
                            guard mkfifo(fifo.path, 0o600) == 0 else { throw PipelineError.message("Could not make a pipe in \(work.path).") }
                        }
                        defer { for fifo in [lastReads, rejoined] { try? FileManager.default.removeItem(at: fifo) } }
                        try await withThrowingTaskGroup(of: Void.self) { tasks in
                            tasks.addTask { try await context.run([chain], parallel: 1) }
                            tasks.addTask {
                                try await context.run([lastPairs], parallel: 1)
                                try await Pipelines.rejoinSplitPairs(singles: singles, source: bam, reference: sourceReference, into: rejoined,
                                                                     work: work, tools: tools, bins: bins, context: context)
                            }
                            // Not `waitForAll`: it waits for the other half to end by itself after a failure, and that half may be waiting
                            // for a pipe whose reader is gone (`release`), for ever. The first error thrown here cancels it.
                            while try await tasks.next() != nil {}
                        }
                    }
                    try journal?.finished(unit: i + 1, extra: [singles[i], quals(i + 1)])
                }
                // With a record they stay till the clean-up: the last part needs every part's lone mates.
                if journal == nil { for file in singles { try? FileManager.default.removeItem(at: file) } }
            }, weight: Cost.sortPerGB * gigabytes(size) + alignCost / Double(max(1, plan.threads)) * inputGB * Double(left.count) / Double(parts),
               expectedReads: request.sourceReads.map { $0 / parts * left.count }))
        case .bam(let bam, let size) where request.unpackParts > 1:
            let filters = unpackExpressions(request.unpackParts, unplacedShare: request.unplacedShare)
            let parts = filters.count
            inputGB = gigabytes(size) * 1.3
            let group = LabProvenance.adding(request.readGroupFields, to: "@RG\\tID:\(sample).\(request.assembly)\\tSM:\(sample)\\tLB:\(sample)\(platformField(request.sourcePlatform))")
            func pair(_ i: Int) -> (URL, URL) {
                (work.appending(path: "part\(i + 1)_R1.fastq.gz"), work.appending(path: "part\(i + 1)_R2.fastq.gz"))
            }
            func single(_ i: Int) -> URL { work.appending(path: "part\(i + 1)_single.fastq.gz") }
            /// One part's reads out of the BAM or CRAM: its filter, collate pairing them, fastq writing the pair. Each part reads
            /// the whole file and keeps its own reads, so the parts run side by side on cores the aligner is not using.
            func unpackChain(_ i: Int, decodeThreads: Int) -> CommandChain {
                let (r1, r2) = pair(i)
                let t = String(decodeThreads)
                return CommandChain([
                    ToolCommand(tools.samtools, ["view", "-u", "-@", t, "-e", filters[i]]
                        + (request.sourceReference.map { ["-T", $0.path] } ?? []) + [bam.path]),
                    ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", t, "-n", String(collateFiles(forGigabytes: gigabytes(size))), "-", work.appending(path: "collate\(i + 1)").path]),
                    // Pairs only: a read with no pair flags goes (the app unpacks in parts only when the reads are paired); a lone mate is
                    // kept for `rejoinSplitPairs`.
                    ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-@", "2", "-c", "1", "-1", r1.path, "-2", r2.path,
                                                 "-0", "/dev/null", "-s", single(i).path, "-"]),
                ])
            }
            let gb = inputGB / Double(parts)
            let alignWeight = alignCost / Double(max(1, plan.threads)) * gb
            let unpackWeight = Cost.sortPerGB * 2 * gigabytes(size) / Double(parts)
            // All parts are unpacked first, side by side: reading the CRAM is the limit (one part alone took 7 minutes, four
            // together 8), and unpacking beside an alignment slowed it from 10 minutes to 25 (measured on a 30x CRAM). Each
            // part's sort does run beside the next part's alignment; only the last sort stands alone.
            let title = "Unpack the reads of \(bam.lastPathComponent) in \(parts) parts side by side"
            var unpack: PipelineStep
            if let split = tools.bins {
                // The source read once (19 December 2026): genacgt-bins parts hands each record to its part's collate through a
                // FIFO by the same pair key the filters used. Six `view -e` each decoded the whole file: 2.6 times the CPU, the
                // same FASTQ byte for byte.
                let edges = unpackEdges(request.unpackParts, unplacedShare: request.unplacedShare)
                let fifos = (0..<parts).map { work.appending(path: "part\($0 + 1).fifo") }
                let decode = String(decodeThreads(plan.threads))
                let reader = CommandChain([
                    ToolCommand(tools.samtools, ["view", "-u", "-@", decode]
                        + (request.sourceReference.map { ["-T", $0.path] } ?? []) + [bam.path]),
                    ToolCommand(split, ["parts", "--edges", edges.map(String.init).joined(separator: ","), "--level", "0"] + fifos.map(\.path)),
                ])
                let pairing = (0..<parts).map { i in
                    let (r1, r2) = pair(i)
                    return CommandChain([
                        ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", "2", "-n", String(collateFiles(forGigabytes: gigabytes(size))),
                                                     fifos[i].path, work.appending(path: "collate\(i + 1)").path]),
                        ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-@", "2", "-c", "1", "-1", r1.path, "-2", r2.path,
                                                     "-0", "/dev/null", "-s", single(i).path, "-"]),
                    ])
                }
                unpack = PipelineStep(title, .task { context in
                    for fifo in fifos {
                        try? FileManager.default.removeItem(at: fifo)
                        guard mkfifo(fifo.path, 0o600) == 0 else { throw PipelineError.message("Could not make a pipe in \(work.path).") }
                    }
                    defer { for fifo in fifos { try? FileManager.default.removeItem(at: fifo) } }
                    try await context.run([reader] + pairing, parallel: parts + 1)
                }, weight: unpackWeight)
                unpack.probe = unpackProbe(bam, size: size, parts: 1, written: (0..<parts).flatMap { [pair($0).0, pair($0).1] }, work: work)
            } else {
                unpack = PipelineStep(title, .chains((0..<parts).map { unpackChain($0, decodeThreads: 2) }, parallel: parts), weight: unpackWeight)
                unpack.probe = unpackProbe(bam, size: size, parts: parts, written: (0..<parts).flatMap { [pair($0).0, pair($0).1] }, work: work)
            }
            steps.append(unpack)
            steps.append(rejoinSplitPairs(singles: (0..<parts).map(single), source: bam, reference: request.sourceReference,
                                          last: pair(parts - 1), work: work, tools: tools))
            /// Part i's unsorted BAM sorted with the whole sort plan, nothing beside it.
            func aloneSort(_ i: Int, title: String) -> PipelineStep {
                let partUnsorted = work.appending(path: "unsorted\(i + 1).bam"), partBAM = laneBAMs[i]
                var sort = PipelineStep(title, .task { context in
                    let emptying = Pipelines.emptyOnceSorted(partUnsorted, output: partBAM, context: context)
                    defer { emptying.cancel() }
                    try await context.run([CommandChain([ToolCommand(tools.samtools, ["sort", "-@", aloneThreads, "-m", alone.sortMemoryArgument, "-l", "1",
                        "-T", work.appending(path: "sort\(i + 1)").path, "-o", partBAM.path, partUnsorted.path])])], parallel: 1)
                    try? FileManager.default.removeItem(at: partUnsorted)
                }, weight: Cost.sortPerGB * gb)
                sort.probe = { pids in
                    SortProgress.describe(readPosition: OpenFiles.readPosition(of: partUnsorted.path, in: pids),
                                          total: InputScanner.size(partUnsorted), written: InputScanner.size(partBAM))
                }
                return sort
            }
            for i in 0..<parts {
                let laneBAM = work.appending(path: "part\(i + 1).bam")
                laneBAMs.append(laneBAM)
                let (r1, r2) = pair(i)
                let unsorted = work.appending(path: "unsorted\(i + 1).bam")
                // The header's @CO lines into part 1 only, as with lanes; the parts share one read group, which the merge keeps once (-c).
                let aligner = alignerCommand(request.engine, tools: tools, reference: request.reference, threads: threads,
                                             readGroup: group, inputs: [r1.path, r2.path], interleaved: false, header: i == 0 ? header : nil)
                let fused = SamtoolsRS.fusingFixmate(aligner) ?? (BWAMem4.fixesMates(aligner) ? aligner : nil)
                // samtools-rs' minibwa does fixmate itself (0.1.8), and so does bwa-mem4; else the chain.
                let mapping: [ToolCommand] = fused.map { [$0] } ?? [aligner, ToolCommand(tools.samtools, ["fixmate", "-m", "-u", "-", "-"])]
                if let binsTool {
                    binUnits += 1
                    steps.append(PipelineStep("Align part \(i + 1) of \(parts) of the unpacked reads with \(request.engine.title)", .chains([CommandChain(mapping + [
                        SortBins.split(binsTool, files: binFiles, unit: i + 1, layout: layout, threads: Int(sortThreads) ?? 4, halo: halo, quals: quals(i + 1)),
                    ])], parallel: 1), weight: alignWeight, expectedReads: request.sourceReads.map { $0 / parts }))
                    steps.append(PipelineStep("Remove the unpacked reads of part \(i + 1)", .task { _ in
                        for file in [r1, r2] { try? FileManager.default.removeItem(at: file) }
                    }, weight: 0))
                    continue
                }
                func sortCommand(_ index: Int, threads: String, memory: String) -> ToolCommand {
                    ToolCommand(tools.samtools, ["sort", "-@", threads, "-m", memory, "-l", "1",
                                                 "-T", work.appending(path: "sort\(index + 1)").path, "-o", work.appending(path: "part\(index + 1).bam").path,
                                                 work.appending(path: "unsorted\(index + 1).bam").path])
                }
                var title = "Align part \(i + 1) of \(parts) of the unpacked reads with \(request.engine.title)"
                var chains = [CommandChain(mapping + [ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", unsorted.path, "-"])])]
                if i > 0, request.sortBesideAligner {
                    chains.append(CommandChain([sortCommand(i - 1, threads: sortThreads, memory: ResourcePlanner.besideAlignerSortArgument(plan))]))
                    title += ", sorting part \(i) beside it"
                }
                steps.append(PipelineStep(title, .chains(chains, parallel: chains.count), weight: alignWeight,
                                          expectedReads: request.sourceReads.map { $0 / parts }))
                let previous = i > 0 && request.sortBesideAligner ? i - 1 : nil
                steps.append(PipelineStep("Remove the unpacked reads of part \(i + 1)", .task { _ in
                    try? FileManager.default.removeItem(at: r1)
                    try? FileManager.default.removeItem(at: r2)
                    if let previous { try? FileManager.default.removeItem(at: work.appending(path: "unsorted\(previous + 1).bam")) }
                }, weight: 0))
                // With efficiency cores, each part is sorted alone once it is aligned (the last part always is).
                if !request.sortBesideAligner, i < parts - 1 { steps.append(aloneSort(i, title: "Sort part \(i + 1) by position")) }
            }
            if binsTool == nil { steps.append(aloneSort(parts - 1, title: "Sort by position")) }
        case .bam(let bam, let size):
            let laneBAM = work.appending(path: "realigned.bam")
            laneBAMs.append(laneBAM)
            inputGB = gigabytes(size) * 1.3
            let group = LabProvenance.adding(request.readGroupFields, to: "@RG\\tID:\(sample).\(request.assembly)\\tSM:\(sample)\\tLB:\(sample)\(platformField(request.sourcePlatform))")
            let aligner = alignerCommand(request.engine, tools: tools, reference: request.reference, threads: threads,
                                         readGroup: group, inputs: ["-"], interleaved: true, header: header)
            let sourceReference = request.sourceReference.map { ["--reference", $0.path] } ?? []
            let strays = work.appending(path: "paired.fq")
            let unpaired = request.singleReads ? (feed: ToolCommand(tools.samtools, ["fastq", "-@", sortThreads, "-n", "-F", "0x900", "-s", strays.path]
                                                                    + sourceReference + [bam.path]), strays: strays) : nil
            steps += alignSteps(title: "Realign \(bam.lastPathComponent) with \(request.engine.title)", head: [
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", sortThreads] + sourceReference + [bam.path, work.appending(path: "collate").path]),
                // Pairs interleaved, and single-end reads (no pair flags: Ultima's) as they are; a pair's lone mate goes.
                ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-s", "/dev/null", "-"]),
                aligner,
            ], out: laneBAM, index: 1, gb: inputGB, weight: (alignCost / Double(max(1, plan.threads)) + Cost.sortPerGB * 2) * inputGB, reads: request.sourceReads,
               sortsAfter: false, unpaired: unpaired)
            if !request.sortsInAlignerPipe { onlyUnsorted = work.appending(path: "unsorted1.bam") }
        }

        let markdupStats = URL(fileURLWithPath: temp.deletingPathExtension().path + ".markdup.txt")
        let dupWeight = Cost.markdupPerGB * inputGB
        // Parts of one file are one read group and one program: merged once (-c -p), not as copies with random suffixes
        // (5 December 2026: a Dante GRCh38 BAM in six parts had six @RG IDs, GFX….GRCh38-133449DD…, its reads split among them).
        // Lanes keep a read group each, as the lab ran them.
        let combine: [String] = if case .bam = request.source, request.unpackParts > 1 { ["-c", "-p"] } else { [] }
        // The index is written by the tool that writes the BAM (--write-index, the .bai named as `finalizeBAM` moves it): no
        // Index step reading the whole file again.
        let indexedTemp = temp.path + "##idx##" + temp.path + ".bai"
        // The CRAM beside the BAM in one pass: samtools-rs' markdup writes both (`--rs-also-output`, the same bytes as
        // markdup then `view -O cram`; --write-index makes its .crai too). Optional: a failed CRAM is a warning, the BAM stays.
        let alsoTool = request.alsoCRAM && !toCRAM && request.markDuplicates && !markPerBin ? SamtoolsRS.alsoOutputSamtools(tools.port) : nil
        let cramFromBAM = request.alsoCRAM && !toCRAM && markPerBin
        let cramTemp = alsoTool != nil || cramFromBAM ? temp.deletingPathExtension().appendingPathExtension("cram") : nil
        @Sendable func markdup(_ input: String) -> ToolCommand {
            let common = ["markdup", "-@", threads, "--output-fmt-option", "level=1", "--write-index", "-f", markdupStats.path,
                          "-T", work.appending(path: "markdup").path]
            guard let alsoTool, let cramTemp else { return ToolCommand(tools.samtools, common + [input, indexedTemp]) }
            return ToolCommand(alsoTool, common + ["--reference", request.reference.fasta.path, "--rs-also-output", cramTemp.path,
                                                   "--rs-also-output-fmt", "cram,version=3.1,embed_ref=1", "--rs-also-output-optional",
                                                   input, indexedTemp])
        }
        // A CRAM alone where the bins do not hold the reads (parts unpacked on disk): what comes out of
        // the sort or markdup is counted and summed on its way into the CRAM, and the whole CRAM read back against that after.
        let records = work.appending(path: "cram-records.txt")
        let cramTail: [ToolCommand] = toCRAM ? [
            ToolCommand(tools.bins!, ["sums", "--pass", "--out", records.path]),
            ToolCommand(tools.samtools, ["view", "--no-PG", "-@", threads] + SortBins.cramArguments(request.reference.fasta) + ["-o", temp.path, "-"]),
        ] : []
        /// The last commands of a build with no bins: markdup into the BAM, or through the sums into the CRAM.
        @Sendable func marked() -> [ToolCommand] {
            toCRAM ? [ToolCommand(tools.samtools, ["markdup", "-u", "-@", threads, "-T", work.appending(path: "markdup").path, "-", "-"])] + cramTail : [markdup("-")]
        }
        // Every command that writes the final BAM does it at level 1 (16 December 2026, George Gaál's issue #29, after markdup's
        // own measurement the same day): more than half the CPU of sort | markdup was deflating the output; the file is about
        // 8.5% bigger, the records, flagstat, and duplicate statistics the same (samtools 1.25 with libdeflate). A CRAM or a
        // later Optimize packs it small again.
        if let binsTool, binUnits > 0, toCRAM {
            steps.append(SortBins.finishCRAM(title: request.markDuplicates ? "Sort, mark duplicates, and write the CRAM" : "Sort by position and write the CRAM",
                                             tool: binsTool, files: binFiles, units: binUnits, layout: layout, combine: combine,
                                             reference: request.reference.fasta, assembly: request.assembly, output: temp, records: records, tools: tools,
                                             weight: (Cost.sortPerGB + Cost.cramPerGB) * inputGB + (request.markDuplicates ? dupWeight : 0),
                                             mark: request.markDuplicates, journal: journal))
        } else if let binsTool, binUnits > 0 {
            let pack = ToolCommand(tools.samtools, ["view", "-b", "-@", threads, "--output-fmt-option", "level=1", "--write-index", "-o", indexedTemp, "-"])
            let last = request.markDuplicates && !markPerBin ? markdup("-") : pack
            steps.append(SortBins.finish(title: request.markDuplicates ? "Sort and mark duplicates" : "Sort by position", tool: binsTool,
                                         files: binFiles, units: binUnits, layout: layout, combine: combine, last: last, output: temp,
                                         tools: tools, weight: Cost.sortPerGB * inputGB + (request.markDuplicates ? dupWeight : 0),
                                         markEach: markPerBin ? ["markdup"] : nil, journal: journal))
        } else {
        switch (request.markDuplicates, onlyUnsorted) {
        case (true, let unsorted?):
            // One unsorted BAM: sorted straight into markdup, no sorted BAM written and read again (5 December 2026, HG002
            // chromosome 20: sort, markdup, and Index 7.7 s, the pipe 6.4 s, the same reads, duplicates, and flagstat).
            var finish = PipelineStep("Sort and mark duplicates", .task { context in
                let emptying = Pipelines.emptyOnceSorted(unsorted, output: temp, context: context)
                defer { emptying.cancel() }
                try await context.run([CommandChain([
                    ToolCommand(tools.samtools, ["sort", "-u", "-@", aloneThreads, "-m", alone.sortMemoryArgument,
                                                 "-T", work.appending(path: "sort1").path, "-o", "-", unsorted.path]),
                ] + marked())], parallel: 1)
                try? FileManager.default.removeItem(at: unsorted)
            }, weight: Cost.sortPerGB * inputGB + dupWeight)
            finish.probe = sortIntoBAMProbe(unsorted: unsorted, output: temp, doing: "marking duplicates")
            steps.append(finish)
        case (true, nil) where laneBAMs.count == 1:
            // Sorted in the aligner's pipe (the YFull candidates): markdup reads it and writes the index.
            var mark = PipelineStep.run("Mark duplicates", markdup(laneBAMs[0].path), weight: dupWeight)
            mark.probe = sortedReadProbe([laneBAMs[0]], doing: "marking duplicates")
            steps.append(mark)
        case (true, nil):
            steps.append(PipelineStep("Merge lanes and mark duplicates", .chains([CommandChain([
                ToolCommand(tools.samtools, ["merge", "-u", "-@", threads] + combine + ["-o", "-"] + laneBAMs.map(\.path)),
            ] + marked())], parallel: 1), weight: dupWeight).probing(sortedReadProbe(laneBAMs, doing: "merging and marking duplicates")))
        case (false, let unsorted?):
            var sort = PipelineStep("Sort by position", .task { context in
                let emptying = Pipelines.emptyOnceSorted(unsorted, output: temp, context: context)
                defer { emptying.cancel() }
                let sort = ["sort", "-@", aloneThreads, "-m", alone.sortMemoryArgument, "-T", work.appending(path: "sort1").path]
                try await context.run([CommandChain(toCRAM
                    ? [ToolCommand(tools.samtools, sort + ["-u", "-o", "-", unsorted.path])] + cramTail
                    : [ToolCommand(tools.samtools, sort + ["--output-fmt-option", "level=1", "--write-index", "-o", indexedTemp, unsorted.path])])], parallel: 1)
                try? FileManager.default.removeItem(at: unsorted)
            }, weight: Cost.sortPerGB * inputGB)
            sort.probe = sortIntoBAMProbe(unsorted: unsorted, output: temp, doing: "sorting")
            steps.append(sort)
        case (false, nil) where laneBAMs.count == 1:
            let only = laneBAMs[0]
            steps.append(PipelineStep("Move the BAM to Results", .task { _ in
                try? FileManager.default.removeItem(at: temp)
                try FileManager.default.moveItem(at: only, to: temp)
            }, weight: 0))
            steps.append(PipelineStep.run("Index", ToolCommand(tools.samtools, ["index", "-@", threads, temp.path]), weight: Cost.indexPerGB * inputGB)
                .probing(sortedReadProbe([temp], doing: "indexing")))
        case (false, nil) where toCRAM:
            steps.append(PipelineStep("Merge lanes and write the CRAM", .chains([CommandChain([
                ToolCommand(tools.samtools, ["merge", "-u", "-@", threads] + combine + ["-o", "-"] + laneBAMs.map(\.path)),
            ] + cramTail)], parallel: 1), weight: (Cost.sortPerGB + Cost.cramPerGB) * inputGB).probing(sortedReadProbe(laneBAMs, doing: "merging and writing the CRAM")))
        case (false, nil):
            steps.append(.run("Merge lanes", ToolCommand(tools.samtools, ["merge", "-@", threads, "-f", "--output-fmt-option", "level=1", "--write-index"] + combine
                                                         + ["-o", indexedTemp] + laneBAMs.map(\.path)),
                              weight: Cost.sortPerGB * inputGB))
        }
        if toCRAM {
            steps.append(.run("Index the CRAM", ToolCommand(tools.samtools, ["index", "-@", threads, temp.path]), weight: Cost.indexPerGB * inputGB))
            steps.append(.run("Read the CRAM back against the reads that went into it",
                              ToolCommand(tools.samtools, ["view", "-u", "-@", threads, temp.path]),
                              ToolCommand(tools.bins!, ["sums", "--expect", records.path]), weight: Cost.indexPerGB * inputGB))
        }
        }
        if cramFromBAM, let cramTemp {
            steps.append(cramByContigs(bam: temp, output: cramTemp, reference: request.reference.fasta, tools: tools, work: work,
                                       parallel: max(2, ProcessInfo.processInfo.activeProcessorCount / 2),
                                       weight: Cost.cramPerGB * inputGB))
        }
        if request.writesCRAM, !toCRAM {
            steps.append(PipelineStep("Keep a BAM", .task { context in
                context.log("A BAM is kept, not a CRAM: \(tools.bins == nil ? "the genacgt-bins tool, which checks the CRAM, is missing" : "this build is sorted in the aligner's pipe")")
            }, weight: 0))
        }
        steps.append(finalizeBAM(temp, isCRAM: toCRAM, stage: request.stage, assembly: request.assembly, kit: request.kit,
                                 folders: folders, work: work, tools: tools, log: log, alsoCRAM: cramTemp, records: toCRAM ? records : nil,
                                 quals: binUnits > 0 ? (1...binUnits).map(quals) : []))
        steps.append(cleanup(work, partial: temp, journal: journal))

        var result = PipelinePlan(kind: request.stage == .bamT2T ? .alignT2T : .align,
                                  title: AssemblyPart.isCandidates(request.assembly)
                                    ? "Haplogroup data, step 2 of 2: align the Y and MT reads to T2T (\(request.engine.title))"
                                    // The Live Activity's card names the build by this (`LiveGroup.words`).
                                    : "Build \(request.assembly) \(toCRAM ? "CRAM " : "")with \(request.engine.title)", steps: steps,
                                  outputs: [], environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.engine = request.engine
        result.journal = journal
        result.carriedOn = cut != nil
        result.threads = plan.threads
        result.buildTarget = request.stage == .bamT2T ? "T2T" : "GRCh37"
        result.reference = request.assembly
        switch request.source {
        case .fastq: result.buildSource = "fastq"
        case .bam(let url, _): result.buildSource = url.isCRAM ? "cram" : "bam"
        }
        switch request.source {
        case .fastq(let lanes):
            let reads = lanes.compactMap(\.estimatedReads).reduce(0, +)
            let length = lanes.compactMap { $0.forensics?.reads.maxLength }.max() ?? 150
            result.gigabases = reads > 0 ? BuildTimeEstimator.gigabases(reads: reads, readLength: length) : nil
        case .bam(_, let size):
            result.gigabases = BuildTimeEstimator.gigabases(bamBytes: size)
        }
        var facts = SpeedRun.Facts(builtOn: request.assembly, tempInternal: SpeedRun.Facts.isInternal(folders.scratch))
        switch request.source {
        case .fastq(let lanes):
            result.buildInput = lanes.first?.input.files.first
            facts.sourceBytes = lanes.map(\.input.size).reduce(0, +)
            facts.reads = lanes.compactMap(\.estimatedReads).reduce(0, +)
            facts.readLength = lanes.compactMap { $0.forensics?.reads.maxLength }.max().map(Double.init)
        case .bam(let url, let size):
            result.buildInput = url
            facts.sourceBytes = size
        }
        facts.sourceInternal = result.buildInput.flatMap(SpeedRun.Facts.isInternal)
        facts.generation = SpeedBook.generation(tools: tools, engine: request.engine)
        result.speedFacts = facts
        return result
    }

    // MARK: BAM-Lab -> BAM-37 when the lab already aligned to GRCh37

    /// quickcheck, sort if needed (else link), index, name. The input file is never changed.
    public static func prepare(input: SequencingInput, forensics: BAMForensics, reference: ReferenceStatus?, kit: KitIdentity,
                               folders: RunFolders, plan: ResourcePlan, tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let source = input.files[0]
        let threads = String(plan.threads)
        let isCRAM = input.kind == .cram
        let assembly = forensics.identity.isHg19 ? "hg19" : forensics.identity.build?.rawValue ?? "unknown"
        let temp = folders.results.appending(path: "\(kit.prefix)\(assembly)_partial.\(isCRAM ? "cram" : "bam")")
        let work = workFolder(folders, runID)
        let log = logURL(folders, .prepare, runID)
        let gb = gigabytes(input.size)
        let referenceArgs = isCRAM ? reference.map { ["--reference", $0.fasta.path] } ?? [] : []

        var steps: [PipelineStep] = [
            createFolders(folders, work: work),
            .run("Check the file is complete (quickcheck)", ToolCommand(tools.samtools, ["quickcheck", "-v", source.path]), weight: 1),
        ]
        if forensics.isCoordinateSorted {
            steps.append(PipelineStep("Link the sorted file into Results", .task { context in
                let fm = FileManager.default
                try? fm.removeItem(at: temp)
                try fm.createSymbolicLink(at: temp, withDestinationURL: source)
                context.log("linked \(temp.lastPathComponent) -> \(source.path)")
            }, weight: 0))
        } else {
            steps.append(.run("Sort by position", ToolCommand(tools.samtools, ["sort", "-@", threads, "-m", plan.sortMemoryArgument,
                "-T", work.appending(path: "sort").path, "-o", temp.path] + referenceArgs + [source.path]), weight: Cost.sortPerGB * gb))
        }
        steps.append(indexStep(temp, threads: threads, tools: tools, gigabytes: gb))
        let stage: ArtifactStage = forensics.identity.build == .grch37 ? .bam37 : forensics.identity.build == .t2t ? .bamT2T : .bamLab
        steps.append(finalizeBAM(temp, isCRAM: isCRAM, stage: stage, assembly: assembly, kit: kit,
                                 folders: folders, work: work, tools: tools, log: log))
        steps.append(cleanup(work, partial: temp))
        return PipelinePlan(kind: .prepare, title: "Prepare \(source.lastPathComponent)", steps: steps, outputs: [],
                            environment: tools.environment, workingDirectory: folders.results, logURL: log)
    }
}

/// Read counts of FASTQ files without reading them whole: decompress the first
/// 4 MB, count records, and scale by file size.
public enum FASTQSizer {
    /// About how many records a FASTQ holds, from its first 4 MB: the records there, scaled to the file's size. nil
    /// when the file is missing, empty, or holds no whole record.
    ///
    /// Kept per file (its path, size, and date): pages ask it while drawing (Make, Build CRAM, Export, the goals), and each
    /// asking read 4 MB and inflated about 16 MB; on a test store 240 of them at launch left 270 MB the allocator kept
    /// (5 December 2026). A file still being written changes size, and is read again.
    public static func estimateRecords(_ file: URL) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let key = "\(file.path)|\((attributes?[.size] as? NSNumber)?.int64Value ?? -1)|\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        if let known = estimates.value(key) { return known }
        let counted = countRecords(file)
        estimates.keep(key, counted)
        return counted
    }

    private static let estimates = Estimates()

    /// What was counted, by file stamp; at most 512 files kept (the oldest asked go first).
    private final class Estimates: @unchecked Sendable {
        private var counts: [String: Int?] = [:]
        private var order: [String] = []
        private let lock = NSLock()
        func value(_ key: String) -> Int?? { lock.withLock { counts[key] } }
        func keep(_ key: String, _ value: Int?) {
            lock.withLock {
                if counts.updateValue(value, forKey: key) == nil { order.append(key) }
                while order.count > 512 { counts[order.removeFirst()] = nil }
            }
        }
    }

    static func countRecords(_ file: URL) -> Int? {
        let size = InputScanner.size(file)
        guard size > 0, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let sample = 4 << 20
        guard let head = try? handle.read(upToCount: sample), !head.isEmpty else { return nil }
        // A gzip head is inflated here (`GzipPrefix`): a head cut at 4 MB ends inside a member.
        let text = head.starts(with: [0x1F, 0x8B]) ? GzipPrefix.inflate(head) : head
        let newlines = text.withUnsafeBytes { raw in raw.reduce(into: 0) { count, byte in if byte == 0x0A { count += 1 } } }
        // A last record without its newline still counts, as it did when the lines were split.
        let records = (newlines + (text.last == 0x0A || text.isEmpty ? 0 : 1)) / 4
        guard records > 0 else { return nil }
        if Int64(head.count) >= size { return records }
        return Int(Double(records) * Double(size) / Double(head.count))
    }

    /// What a run that wrote a pair and a file of unpaired reads made.
    public enum Written: Equatable, Sendable {
        case nothing
        /// Pairs in R1 and R2, about so many (nil: not counted).
        case pairs(Int?)
        /// Single-end reads in the unpaired file.
        case single(Int?)
    }

    /// A file this big holds reads whatever its count says.
    static let surelyReads: Int64 = 1 << 20

    /// Whether a FASTQ holds any read (samtools leaves an empty gzip file where it had none to write).
    public static func holdsReads(_ file: URL) -> Bool {
        estimateRecords(file) != nil || InputScanner.size(file) >= surelyReads
    }

    /// Read from the files' heads; where no count can be read, the sizes decide, so a count that fails never fails a
    /// run that wrote its reads (a 40x kit's pick, 618 MB of FASTQ, ended "No candidate reads were written").
    public static func written(r1: URL, unpaired: URL) -> Written {
        let pairs = estimateRecords(r1), single = estimateRecords(unpaired)
        let pairBytes = InputScanner.size(r1), singleBytes = InputScanner.size(unpaired)
        if pairs == nil, single == nil, pairBytes < surelyReads, singleBytes < surelyReads { return .nothing }
        if (single ?? 0) > (pairs ?? 0) || (pairs == nil && single == nil && singleBytes > pairBytes) { return .single(single) }
        return .pairs(pairs)
    }
}

/// The sort step's progress: the first half is samtools reading the unsorted BAM (its open file's position), the
/// second the merge of the sorted parts into the output (its size against the unsorted one).
public enum SortProgress {
    public static func describe(readPosition: Int64?, total: Int64, written: Int64) -> RunProgress {
        let total = max(1, total)
        let bytes = { (n: Int64) in n.formatted(.byteCount(style: .file)) }
        if let readPosition {
            let read = min(readPosition, total)
            return RunProgress(fraction: min(0.49, 0.5 * Double(read) / Double(total)),
                               detail: "sorting: \(bytes(read)) of \(bytes(total)) read")
        }
        let merged = min(1, Double(written) / Double(total))
        return RunProgress(fraction: min(0.99, 0.5 + 0.5 * merged),
                           detail: "merging the sorted parts: \(bytes(written)) written")
    }
}
