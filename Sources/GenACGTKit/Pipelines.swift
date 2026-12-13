import Foundation

/// The bundled programs a pipeline calls.
public struct ToolSet: Sendable {
    public var samtools: URL
    public var bcftools: URL
    public var bwa: URL
    public var minibwa: URL?
    public var environment: [String: String]
    /// genacgt-bins (`SortBins`): a build sorts by position in bins when it is here and the switch is on; nil, as before.
    public var bins: URL?
    /// samtools-rs' bcftools when this copy carries it (`SamtoolsRS`), and whether the person turned it on (experimental, off
    /// by default): the whole-genome gVCF's pieces, nothing else.
    public var samtoolsRS: URL?
    public var useSamtoolsRS: Bool

    public init(samtools: URL, bcftools: URL, bwa: URL, minibwa: URL? = nil, environment: [String: String], bins: URL? = nil,
                samtoolsRS: URL? = nil, useSamtoolsRS: Bool = false) {
        self.samtools = samtools
        self.bcftools = bcftools
        self.bwa = bwa
        self.minibwa = minibwa
        self.environment = environment
        self.bins = bins
        self.samtoolsRS = samtoolsRS
        self.useSamtoolsRS = useSamtoolsRS
    }

    /// The tools from a catalog scan, or the names that are missing. samtools-rs is not in the scan (its own folder,
    /// `SamtoolsRS.bcftools(in:)`): it comes as `samtoolsRS`.
    public static func from(_ tools: [BundledTool], environment: [String: String], samtoolsRS: URL? = nil,
                            useSamtoolsRS: Bool = SamtoolsRS.isOn()) -> Result<ToolSet, PipelineError> {
        let names = ["samtools", "bcftools", "bwa"]
        let found = names.map { BinaryCatalog.tool(named: $0, in: tools)?.url }
        let missing = zip(names, found).filter { $0.1 == nil }.map(\.0)
        guard missing.isEmpty, let s = found[0], let b = found[1], let w = found[2] else {
            return .failure(.message("Missing bundled tools: \(missing.joined(separator: ", ")). Run scripts/bundle_binaries.sh."))
        }
        return .success(ToolSet(samtools: s, bcftools: b, bwa: w,
                                minibwa: BinaryCatalog.tool(named: "minibwa", in: tools)?.url,
                                environment: environment, bins: SortBins.locate(),
                                samtoolsRS: samtoolsRS, useSamtoolsRS: useSamtoolsRS))
    }

    public func has(_ engine: AlignerEngine) -> Bool {
        switch engine {
        case .bwaMem: true
        case .minibwa: minibwa != nil
        }
    }
}

/// Short-read aligners GenACGT runs. GenACGT has a pick (`AlignerChoice.pick`); Build BAM lets the person choose another
/// that can run here (`AlignerChoice`).
public enum AlignerEngine: String, Sendable, CaseIterable, Codable {
    /// minibwa (Heng Li, 2026): bwa-mem's successor, about 2.5× faster on this Mac. GenACGT's pick for hg19, GRCh37, GRCh38.
    case minibwa
    /// bwa mem: GenACGT's pick for T2T, any build when chosen (and every build when minibwa is not bundled).
    case bwaMem

    public var title: String {
        switch self {
        case .minibwa: "minibwa"
        case .bwaMem: "bwa mem"
        }
    }

    /// Relative speed against bwa mem (minibwa preprint: about 3.5×).
    public var speedFactor: Double {
        switch self {
        case .minibwa: 2.5
        case .bwaMem: 1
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

    /// A file in its kind's folder, which is made when missing.
    public func file(_ stage: ArtifactStage, _ name: String) -> URL {
        try? FileManager.default.createDirectory(at: folder(for: stage), withIntermediateDirectories: true)
        return folder(for: stage).appending(path: name)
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
    /// 2026), so it goes here too.
    static func cleanup(_ work: URL, partial: URL? = nil) -> PipelineStep {
        var step = PipelineStep("Remove temporary files", .task { context in
            let fm = FileManager.default
            try? fm.removeItem(at: work)
            context.log("removed \(work.path)")
            if let partial {
                for url in [partial] + [".bai", ".crai", ".csi"].map({ URL(fileURLWithPath: partial.path + $0) })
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
        return PipelinePlan(kind: .index, title: "Index \(file.lastPathComponent)", steps: [step], outputs: [],
                            environment: tools.environment, workingDirectory: file.deletingLastPathComponent(),
                            logURL: logURL(folders, .index, runID))
    }

    /// Settings › References: builds the chosen index of one reference now (.fai, bwa, or minibwa), not before a run.
    public static func indexReference(_ reference: ReferenceStatus, engine: AlignerEngine?, folders: RunFolders, tools: ToolSet,
                                      runID: UUID = UUID()) -> PipelinePlan {
        var status = reference
        if engine != nil { status.hasFAI = true }
        let steps = referenceSteps(status, tools: tools, engine: engine)
        let what = engine.map { $0 == .minibwa ? "minibwa" : "bwa" } ?? ".fai"
        return PipelinePlan(kind: .index, title: "Build the \(what) index of \(reference.fasta.lastPathComponent)",
                            steps: [createFolders(folders, work: workFolder(folders, runID))] + steps + [cleanup(workFolder(folders, runID))],
                            outputs: [], environment: tools.environment, workingDirectory: reference.fasta.deletingLastPathComponent(),
                            logURL: logURL(folders, .index, runID))
    }

    static func referenceSteps(_ reference: ReferenceStatus, tools: ToolSet, engine: AlignerEngine?) -> [PipelineStep] {
        var steps: [PipelineStep] = []
        let size = Double(InputScanner.size(reference.fasta)) / 3.1e9
        if !reference.hasFAI {
            steps.append(.run("Index the reference (samtools faidx)", ToolCommand(tools.samtools, ["faidx", reference.fasta.path]),
                              weight: Cost.faidxHuman * size))
        }
        let memory = ProcessInfo.processInfo.physicalMemory
        switch engine {
        case .bwaMem where !reference.hasBWAIndex:
            steps.append(.run("Build the BWA index (\(IndexTime.text(.bwaMem, memory: memory, inBlocks: false)) for a human genome)",
                              ToolCommand(tools.bwa, ["index", reference.fasta.path]),
                              weight: IndexTime.seconds(.bwaMem, memory: memory, inBlocks: false) * size))
        case .minibwa where !reference.hasMinibwaIndex:
            if let minibwa = tools.minibwa {
                // Once per reference. Below 64 GB the default builder swaps for an hour or more; -l builds in blocks.
                let blocks = IndexTime.minibwaInBlocks(memory: memory, minibwa: minibwa)
                steps.append(PipelineStep.run("Build the minibwa index (\(IndexTime.minibwaText(minibwa: minibwa, memory: memory)))",
                                              ToolCommand(minibwa, ["index"] + (blocks ? ["-l"] : []) + [reference.fasta.path, reference.fasta.path]),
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
            return ToolCommand(tools.minibwa ?? tools.bwa, ["map", "-t", threads, "-Y"] + minibwaBatch() + ["-R", readGroup] + headerArgs
                               + [reference.fasta.path] + inputs)
        case .bwaMem:
            return ToolCommand(tools.bwa, ["mem", "-t", threads, "-K", "100000000", "-Y", "-R", readGroup] + headerArgs
                               + (interleaved ? ["-p"] : []) + [reference.fasta.path] + inputs)
        }
    }

    // MARK: Naming and coverage

    /// Measures mean coverage, renames the outputs to [Lab]_[KitID]_[Assembly]_[Coverage].[ext],
    /// and records them next to the log.
    static func finalizeBAM(_ temp: URL, isCRAM: Bool = false, stage: ArtifactStage, assembly: String, kit: KitIdentity,
                            folders: RunFolders, work: URL, tools: ToolSet, log: URL) -> PipelineStep {
        PipelineStep("Measure coverage and name the files", .task { context in
            let idxstats = work.appending(path: "final-idxstats.txt")
            try await context.run([CommandChain([ToolCommand(tools.samtools, ["idxstats", temp.path])], stdout: idxstats)], parallel: 1)
            let reads = ForensicsReader.output(tools.samtools, ["view", temp.path], environment: tools.environment,
                                               limit: 2 << 20, lines: 2000).text
            let sample = InstrumentDetector.sample(samLines: reads)
            let readLength = sample.map { Double($0.minLength + $0.maxLength) / 2 } ?? 150
            let coverage = CoverageEstimator.mean(idxstats: (try? String(contentsOf: idxstats, encoding: .utf8)) ?? "", readLength: readLength)
            let ext = isCRAM ? "cram" : "bam"
            let name = ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: coverage, ext: ext)
            let final = folders.file(stage, name)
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
            context.log("mean coverage \(ArtifactNaming.coverageText(coverage)) (read length \(Int(readLength))) -> \(name)")
            try record(ProducedArtifact(stage: stage, assembly: assembly, path: final.path, companions: companions, coverage: coverage), log: log)
        }, weight: 1)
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
    /// expression), paired, and added to the last part's files (gzip members join). A read whose mate is not in the file stays out, as before.
    /// No name in two parts: nothing is read.
    static func rejoinSplitPairs(singles: [URL], source: URL, reference: URL?, last: (URL, URL), work: URL, tools: ToolSet) -> PipelineStep {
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
            let count = ((try? String(contentsOf: names, encoding: .utf8)) ?? "").split(separator: "\n").count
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
        /// The share of the source's reads with no position (`AlignmentStats.unplacedUnmapped`): they all go to part 1 (`unpackEdges`).
        public var unplacedShare = 0.0
        /// Parts: each part's sort runs beside the next part's alignment (a Mac with no efficiency cores, `HardwareProfile.sortsBesideAligner`),
        /// else alone after its alignment. On an M1 Pro (8P + 2E) a sort of one thread beside minibwa's 8 made the alignment of a slice take
        /// 338 s against 160 alone, and a whole part 32:33 against 21:35; on an M5 Pro (18 performance cores) 15% more, and the whole build
        /// 50:42 against 52:00 with the sorts after (docs/PERFORMANCE.md).
        public var sortBesideAligner = true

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
    public static func align(_ request: AlignRequest, folders: RunFolders, plan: ResourcePlan, sortPlan: ResourcePlan? = nil,
                             tools: ToolSet, runID: UUID = UUID()) -> PipelinePlan {
        let sample = KitIdentity.clean(request.kit.kitID).isEmpty ? "sample" : KitIdentity.clean(request.kit.kitID)
        let shares = Self.pipeThreads(plan.threads)
        let threads = String(shares.aligner)
        let sortThreads = String(shares.collate)
        let work = workFolder(folders, runID)
        let log = logURL(folders, request.stage == .bamT2T ? .alignT2T : .align, runID)
        let temp = folders.results.appending(path: "\(request.kit.prefix)\(request.assembly)_partial.bam")
        let alignCost = Cost.alignPerGB / request.engine.speedFactor
        let header = request.headerLines.isEmpty && request.labHeaderSource == nil && request.labHeaderLines.isEmpty
            ? nil : work.appending(path: "header.txt")
        let headerLines = request.headerLines
        let labSource = request.labHeaderSource
        let keptLab = request.labHeaderLines
        var steps: [PipelineStep] = [createFolders(folders, work: work)]
        if let header {
            steps.append(PipelineStep("Write the kit card into the BAM header", .task { context in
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
        steps += referenceSteps(request.reference, tools: tools, engine: request.engine)
        let alone = sortPlan ?? plan
        let aloneThreads = String(max(1, min(alone.threads, 12)))
        // Sorted in bins (`SortBins`, 14 December 2026): the aligner's records go into bins by position, each sorted whole in
        // memory after the aligning, the sorted bins in order into markdup. No unsorted BAM and sort's parts side by side.
        // Lanes whose read groups share an ID are joined by samtools merge, which renames one and rewrites its reads' RG tags:
        // the bins would keep them as they are, so such lanes sort as before.
        let sharedLaneIDs: Bool = {
            guard case .fastq(let lanes) = request.source, lanes.count > 1 else { return false }
            let ids = lanes.enumerated().map { readGroup(lane: $0.element, index: $0.offset, sample: sample).id }
            return Set(ids).count < ids.count
        }()
        // A BAM or CRAM realigned in parts sorts each part beside the next one's aligning and keeps less on disk (0.61 GB per
        // gigabase against the bins' 0.81): it sorts as before until the bins are measured there.
        let inParts: Bool = { if case .bam = request.source { return request.unpackParts > 1 } else { return false } }()
        let binsTool = request.sortsInAlignerPipe || sharedLaneIDs || inParts ? nil : tools.bins
        let binFiles = SortBins.Files(work: work)
        let expectedUnsortedGB: Double = {
            switch request.source {
            case .fastq(let lanes): return lanes.reduce(0) { $0 + gigabytes($1.input.size) } * 1.2
            case .bam(let url, let size): return gigabytes(size) * (url.isCRAM ? 4 : 1.8)
            }
        }()
        let layout = SortBins.Layout.plan(alone, expectedGB: expectedUnsortedGB)
        var binUnits = 0

        /// aligner | fixmate into an unsorted BAM: the aligning never sorts (5 December 2026, the person's rule: the aligner has
        /// the Mac to itself, the sort its whole memory after). `sortsAfter`: the lane is sorted on its own straight after (lanes
        /// merged later); else its unsorted BAM is the only one and the finishing step sorts it into markdup in one pipe.
        func alignSteps(title: String, head: [ToolCommand], out laneBAM: URL, index: Int, gb: Double, weight: Double, reads: Int?,
                        sortsAfter: Bool) -> [PipelineStep] {
            let fixmate = ToolCommand(tools.samtools, ["fixmate", "-m", "-u", "-", "-"])
            if request.sortsInAlignerPipe {
                return [PipelineStep(title, .chains([CommandChain(head + [fixmate,
                    ToolCommand(tools.samtools, ["sort", "-@", sortThreads, "-m", plan.sortMemoryArgument, "-l", "1",
                                                 "-T", work.appending(path: "sort\(index)").path, "-o", laneBAM.path, "-"]),
                ])], parallel: 1), weight: weight, expectedReads: reads)]
            }
            if let binsTool {
                binUnits += 1
                return [PipelineStep(title, .chains([CommandChain(head + [fixmate,
                    SortBins.split(binsTool, files: binFiles, unit: index, layout: layout, threads: Int(sortThreads) ?? 4),
                ])], parallel: 1), weight: weight - Cost.sortPerGB * gb, expectedReads: reads)]
            }
            let unsorted = work.appending(path: "unsorted\(index).bam")
            let align = PipelineStep(title + " (unsorted BAM)", .chains([CommandChain(head + [fixmate,
                ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", unsorted.path, "-"]),
            ])], parallel: 1), weight: weight - Cost.sortPerGB * gb, expectedReads: reads)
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
            for (index, lane) in lanes.enumerated() {
                var group = readGroup(lane: lane, index: index, sample: sample)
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
            var unpack = PipelineStep("Unpack the reads of \(bam.lastPathComponent) in \(parts) parts side by side",
                                      .chains((0..<parts).map { unpackChain($0, decodeThreads: 2) }, parallel: parts), weight: unpackWeight)
            unpack.probe = unpackProbe(bam, size: size, parts: parts, written: (0..<parts).flatMap { [pair($0).0, pair($0).1] }, work: work)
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
                let fixmate = ToolCommand(tools.samtools, ["fixmate", "-m", "-u", "-", "-"])
                func sortCommand(_ index: Int, threads: String, memory: String) -> ToolCommand {
                    ToolCommand(tools.samtools, ["sort", "-@", threads, "-m", memory, "-l", "1",
                                                 "-T", work.appending(path: "sort\(index + 1)").path, "-o", work.appending(path: "part\(index + 1).bam").path,
                                                 work.appending(path: "unsorted\(index + 1).bam").path])
                }
                var title = "Align part \(i + 1) of \(parts) of the unpacked reads with \(request.engine.title)"
                var chains = [CommandChain([aligner, fixmate, ToolCommand(tools.samtools, ["view", "-b", "-1", "-o", unsorted.path, "-"])])]
                if let binsTool {
                    binUnits += 1
                    chains = [CommandChain([aligner, fixmate,
                        SortBins.split(binsTool, files: binFiles, unit: i + 1, layout: layout, threads: Int(sortThreads) ?? 4)])]
                } else if i > 0, request.sortBesideAligner {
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
                if binsTool == nil, !request.sortBesideAligner, i < parts - 1 { steps.append(aloneSort(i, title: "Sort part \(i + 1) by position")) }
            }
            if binsTool == nil { steps.append(aloneSort(parts - 1, title: "Sort by position")) }
        case .bam(let bam, let size):
            let laneBAM = work.appending(path: "realigned.bam")
            laneBAMs.append(laneBAM)
            inputGB = gigabytes(size) * 1.3
            let group = LabProvenance.adding(request.readGroupFields, to: "@RG\\tID:\(sample).\(request.assembly)\\tSM:\(sample)\\tLB:\(sample)\(platformField(request.sourcePlatform))")
            let aligner = alignerCommand(request.engine, tools: tools, reference: request.reference, threads: threads,
                                         readGroup: group, inputs: ["-"], interleaved: true, header: header)
            steps += alignSteps(title: "Realign \(bam.lastPathComponent) with \(request.engine.title)", head: [
                ToolCommand(tools.samtools, ["collate", "-u", "-O", "-@", sortThreads]
                    + (request.sourceReference.map { ["--reference", $0.path] } ?? []) + [bam.path, work.appending(path: "collate").path]),
                // Pairs interleaved, and single-end reads (no pair flags: Ultima's) as they are; a pair's lone mate goes.
                ToolCommand(tools.samtools, ["fastq", "-n", "-F", "0x900", "-s", "/dev/null", "-"]),
                aligner,
            ], out: laneBAM, index: 1, gb: inputGB, weight: (alignCost / Double(max(1, plan.threads)) + Cost.sortPerGB * 2) * inputGB, reads: request.sourceReads,
               sortsAfter: false)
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
        if let binsTool, binUnits > 0 {
            let last = request.markDuplicates
                ? ToolCommand(tools.samtools, ["markdup", "-@", threads, "--write-index", "-f", markdupStats.path,
                                               "-T", work.appending(path: "markdup").path, "-", indexedTemp])
                : ToolCommand(tools.samtools, ["view", "-b", "-@", threads, "--write-index", "-o", indexedTemp, "-"])
            steps.append(SortBins.finish(title: request.markDuplicates ? "Sort and mark duplicates" : "Sort by position", tool: binsTool,
                                         files: binFiles, units: binUnits, layout: layout, combine: combine, last: last, output: temp,
                                         tools: tools, weight: Cost.sortPerGB * inputGB + (request.markDuplicates ? dupWeight : 0)))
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
                    ToolCommand(tools.samtools, ["markdup", "-@", threads, "--write-index", "-f", markdupStats.path,
                                                 "-T", work.appending(path: "markdup").path, "-", indexedTemp]),
                ])], parallel: 1)
                try? FileManager.default.removeItem(at: unsorted)
            }, weight: Cost.sortPerGB * inputGB + dupWeight)
            finish.probe = sortIntoBAMProbe(unsorted: unsorted, output: temp, doing: "marking duplicates")
            steps.append(finish)
        case (true, nil) where laneBAMs.count == 1:
            // Sorted in the aligner's pipe (the YFull candidates): markdup reads it and writes the index.
            var markdup = PipelineStep.run("Mark duplicates", ToolCommand(tools.samtools, ["markdup", "-@", threads, "--write-index", "-f", markdupStats.path,
                "-T", work.appending(path: "markdup").path, laneBAMs[0].path, indexedTemp]), weight: dupWeight)
            markdup.probe = sortedReadProbe([laneBAMs[0]], doing: "marking duplicates")
            steps.append(markdup)
        case (true, nil):
            steps.append(PipelineStep("Merge lanes and mark duplicates", .chains([CommandChain([
                ToolCommand(tools.samtools, ["merge", "-u", "-@", threads] + combine + ["-o", "-"] + laneBAMs.map(\.path)),
                ToolCommand(tools.samtools, ["markdup", "-@", threads, "--write-index", "-f", markdupStats.path,
                                             "-T", work.appending(path: "markdup").path, "-", indexedTemp]),
            ])], parallel: 1), weight: dupWeight).probing(sortedReadProbe(laneBAMs, doing: "merging and marking duplicates")))
        case (false, let unsorted?):
            var sort = PipelineStep("Sort by position", .task { context in
                let emptying = Pipelines.emptyOnceSorted(unsorted, output: temp, context: context)
                defer { emptying.cancel() }
                try await context.run([CommandChain([ToolCommand(tools.samtools, ["sort", "-@", aloneThreads, "-m", alone.sortMemoryArgument,
                    "--write-index", "-T", work.appending(path: "sort1").path, "-o", indexedTemp, unsorted.path])])], parallel: 1)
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
        case (false, nil):
            steps.append(.run("Merge lanes", ToolCommand(tools.samtools, ["merge", "-@", threads, "-f", "--write-index"] + combine
                                                         + ["-o", indexedTemp] + laneBAMs.map(\.path)),
                              weight: Cost.sortPerGB * inputGB))
        }
        }
        steps.append(finalizeBAM(temp, stage: request.stage, assembly: request.assembly, kit: request.kit,
                                 folders: folders, work: work, tools: tools, log: log))
        steps.append(cleanup(work, partial: temp))

        var result = PipelinePlan(kind: request.stage == .bamT2T ? .alignT2T : .align,
                                  title: AssemblyPart.isCandidates(request.assembly)
                                    ? "YFull step 2 of 2: align the Y and MT reads to T2T (\(request.engine.title))"
                                    : "Build \(request.assembly) with \(request.engine.title)", steps: steps,
                                  outputs: [], environment: tools.environment, workingDirectory: folders.results, logURL: log)
        result.engine = request.engine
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
    /// Kept per file (its path, size, and date): pages ask it while drawing (Make, Build BAM, Export, the goals), and each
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
