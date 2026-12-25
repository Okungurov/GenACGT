import AppKit
import Foundation
import GenACGTKit
import SwiftUI

/// Runs: what each build needs, the plans, and starting them (one at a time, `RunController`).
extension AppModel {
    // MARK: Runs

    var toolSet: ToolSet? {
        switch ToolSet.from(tools.tools, environment: tools.environment, carried: tools.port) {
        case .success(let set): return set
        case .failure(let error):
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func blocked(_ findings: [GuardianFinding]) -> Bool {
        guard let block = findings.first(where: { $0.level == .blocking }) else { return false }
        errorMessage = "\(block.title). \(block.detail)"
        return true
    }

    /// Context every run needs; nil (with an alert) when something is missing.
    func runContextForSources(work: Int64 = 0, output: Int64 = 0, what: String? = nil, goingOn cut: CarryOn.Cut? = nil) -> (WGSSession, SessionWorkspace, RunFolders, ToolSet)? {
        runContext(work: work, output: output, what: what, goingOn: cut)
    }

    /// - Parameter work: bytes the run writes into Temp (`DiskRoom`): checked against the room there before it starts.
    /// - Parameter output: bytes its result writes into Results, counted too when Results is on Temp's disk.
    /// - Parameter cut: the build goes on from this one, in its folder (`roomToGoOn`).
    private func runContext(work: Int64 = 0, output: Int64 = 0, what: String? = nil, goingOn cut: CarryOn.Cut? = nil) -> (WGSSession, SessionWorkspace, RunFolders, ToolSet)? {
        guard !runs.isRunning, let session = selectedSession, let workspace else { return nil }
        guard let folders = workspace.folders(for: session) else {
            // No Results folder, and the Reads folder is read-only: ask where to save, starting at the reads.
            askForResultsFolder(session)
            return nil
        }
        guard let tools = toolSet, let roomy = cut.map({ roomToGoOn($0, work: work, output: output, in: folders, what: what) })
                ?? roomForWork(work, output: output, in: folders, session: session, what: what) else { return nil }
        return (session, workspace, roomy, tools)
    }

    /// Temp when it has room for the work; else Results' disk when that has it (said at the top of the run's log); else nil,
    /// with why.
    /// `output` (the result in Results) is counted with the work when both are on one disk: it is written while the work is there.
    /// `what`: the run, named in the refusal ("Build T2T"), so a refusal says which run did not fit (26 November 2026: ⇧⌥⌘T
    /// started the whole build where ⌥⌘T, the candidates, was meant, and the message did not say so).
    func roomForWork(_ work: Int64, output: Int64 = 0, in folders: RunFolders, session: WGSSession, what: String? = nil) -> RunFolders? {
        guard let chosen = fitWork(work, output: output, in: folders, session: session, what: what) else { return nil }
        // What the run will take on its work's disk, for the bottom bar: a frame of that size, filled as it is written.
        let need = DiskRoom.sameDisk(chosen.scratch, chosen.results) ? DiskRoom.atPeak(work: work, output: output) : work
        if need > 0, let free = DiskRoom.free(at: chosen.scratch) {
            workReservation = WorkReservation(folder: chosen.scratch, bytes: need, freeAtStart: free)
        }
        return chosen
    }

    private func fitWork(_ work: Int64, output: Int64, in folders: RunFolders, session: WGSSession, what: String?) -> RunFolders? {
        let oneDisk = DiskRoom.sameDisk(folders.scratch, folders.results)
        let need = oneDisk ? DiskRoom.atPeak(work: work, output: output) : work
        guard need > 0, let free = DiskRoom.free(at: folders.scratch), free < need else { return folders }
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
        let there = oneDisk ? nil : DiskRoom.free(at: folders.results)
        if let there, there >= DiskRoom.atPeak(work: work, output: output) {
            // Temp is the Mac's own SSD and the work would go to a USB disk or flash drive: several times slower (a FASTQ unpack at
            // 25 MB/s against a few hundred), so the person decides, never a silent move. An NVMe disk on Thunderbolt writes at
            // internal speeds and is used with no question (27 November 2026: the M1's 2TB on Thunderbolt was called slower).
            let link = DiskLink.of(folders.results)
            if SpeedRun.Facts.isInternal(folders.scratch) == true, link?.isFast != true {
                let alert = NSAlert()
                alert.messageText = "Run the work on the slower disk?"
                alert.informativeText = "The run needs about \(size(need)) for its work and the Mac’s own disk (Temp) has \(size(free)) free. "
                    + "The work would go to \(folders.results.path) instead, "
                    + (link == .usb ? "on a USB disk, which writes several times slower than the Mac’s own: " : "a disk whose speed macOS doesn’t say, perhaps slower: ")
                    + "the run can take several times longer. Freeing space on the Mac’s disk first makes it fast."
                alert.addButton(withTitle: "Use the Slower Disk")
                alert.addButton(withTitle: "Cancel")
                guard answersFirstButton(alert) else { return nil }
            }
            runs.noteNextRun("Temp is short of room: the run needs about \(size(need)) for its work and Temp (\(folders.scratch.path)) has \(size(free)) free, "
                             + "so its work goes beside Results this time (\(size(there)) free there).")
            return RunFolders(results: folders.results, scratch: folders.results)
        }
        // Neither: GenACGT's own Reference folder on another disk (the 2TB beside the M1's internal one, 26 November 2026: a T2T
        // build was refused with 1.3 TB free there). A Thunderbolt disk is about as fast as the internal one; a USB one asks.
        let outputFits = !oneDisk || (DiskRoom.free(at: folders.results) ?? 0) >= output
        if outputFits, let reference = session.folders[.reference]?.url ?? sharedFolder(.reference),
           !DiskRoom.sameDisk(reference, folders.scratch), let room = DiskRoom.free(at: reference), room >= work {
            let link = DiskLink.of(reference)
            if link?.isFast != true {
                let alert = NSAlert()
                alert.messageText = "Run the work on the slower disk?"
                alert.informativeText = "The run needs about \(size(work)) for its work and the Mac’s own disk (Temp) has \(size(free)) free. "
                    + "The work would go to \(reference.path), " + (link == .usb ? "on a USB disk" : "a disk whose speed macOS doesn’t say, perhaps slower")
                    + ": the run can take several times longer."
                alert.addButton(withTitle: "Use the Slower Disk")
                alert.addButton(withTitle: "Cancel")
                guard answersFirstButton(alert) else { return nil }
            }
            runs.noteNextRun("Temp is short of room: the run needs about \(size(work)) for its work and Temp (\(folders.scratch.path)) has \(size(free)) free, "
                             + "so its work goes into the Reference folder's disk this time (\(reference.path), \(size(room)) free).")
            return RunFolders(results: folders.results, scratch: reference)
        }
        errorMessage = "Not enough room for " + (what ?? "this run") + ": its work needs about \(size(need))" + (oneDisk && output > 0 ? ", the new file included" : "")
            + ", Temp has \(size(free)) free"
            + (there.map { " and Results \(size($0))" } ?? "") + ". Free some space, or choose another Temp folder in Settings › Folders."
        return nil
    }

    /// A build's speed facts, filled from the session: its lab, and for a BAM or CRAM its counted reads, read length,
    /// coverage, and build (its statistics), which also correct the gigabases its size gave.
    func fillSpeedFacts(_ plan: inout PipelinePlan, session id: UUID) {
        guard var facts = plan.speedFacts, let session = sessions.first(where: { $0.id == id }) else { return }
        let card = kitCard(for: session)
        facts.lab = card.knownLab
        if let input = plan.buildInput, let stats = statsStore.stats[input.path] {
            if let gbp = stats.totalGigabases { plan.gigabases = gbp }
            facts.reads = stats.totalReads
            facts.readLength = stats.sample?.meanReadLength
            facts.paired = stats.sample.map { $0.pairedShare > 0.5 }
            facts.coverage = stats.coversGenome ? stats.meanDepth : nil
            if let workspace, let source = StatsSource.all(workspace).first(where: { $0.url == input }) {
                facts.sourceBuild = source.build?.short
            }
        }
        if facts.coverage == nil { facts.coverage = card.coverage }
        plan.speedFacts = facts
    }

    /// How many parts a BAM or CRAM of paired reads is unpacked in at once: four when its statistics say nearly every read is
    /// paired and the Mac has the cores to feed them, else one pipe.
    func unpackParts(of source: Pipelines.AlignSource) -> Int {
        guard case .bam(let url, _) = source, hardware.profile.totalCores >= 8, (pairedShare(of: url) ?? 0) > 0.98 else { return 1 }
        // Every part's reader decodes the whole BAM, so the decoding grows with the parts as the free cores do: an M5 Pro took 22:18 with six
        // parts and 22:38 with nine (92% busy). A part for every three cores, four to six.
        // For experiments: defaults unpack.parts (2 to 12) sets the number, to time one against another (docs/PERFORMANCE.md).
        let forced = UserDefaults.standard.integer(forKey: "unpack.parts")
        if (2...12).contains(forced) { return forced }
        return min(6, max(4, hardware.profile.totalCores / 3))
    }

    /// No read of the sample is paired: the build then puts no mates together (`AlignRequest.singleReads`).
    func hasSingleReads(_ source: Pipelines.AlignSource) -> Bool {
        if case .bam(let url, _) = source { pairedShare(of: url) == 0 } else { false }
    }

    /// The share of a BAM's or CRAM's primary reads that are paired: its statistics' read sample, else what `readPairedShares` read
    /// of the file when the session loaded. GenACGT's own BAM of a FASTQ kit (PersonC's) has no statistics, since the first analysis
    /// reads the lab's files, and was unpacked in one pipe for it. Reads no file: Build CRAM's sheet asks it while drawing (its Temp
    /// line), and a Process waited for there hung the window on a slow disk (and a view must start none).
    func pairedShare(of url: URL) -> Double? {
        statsStore.stats[url.path]?.sample?.pairedShare ?? pairedShares[url.path]
    }

    /// Reads the paired share of the session's BAMs that have no statistics, off the main thread: the first 2,000 primary reads
    /// of each (a fraction of a second). A CRAM is read only with its reference here or embedded (else it would fetch it).
    func readPairedShares(_ workspace: SessionWorkspace, session: WGSSession) async {
        guard let samtools = toolSet?.samtools else { return }
        let environment = toolSet?.environment ?? [:]
        // A CRAM only when its reference is here already (or embedded), read with it: then nothing is fetched. Leaving every CRAM out
        // made a CRAM built before its statistics were read unpack in one pipe (19 December 2026: tellmeGen's 38.6x CRAM took
        // 1 h 58 min at 6 cores and swapped 8 GB, where Wegen's and Nebula's, whose statistics had come, took 37-49 min in six parts).
        let sources = alignedSources(workspace, session: session).filter { source in
            let url = source.url
            return (!url.isCRAM || !source.waitsForReference) && statsStore.stats[url.path]?.sample == nil
                && pairedShares[url.path] == nil && !pairedShareReads.contains(url.path)
        }
        for source in sources {
            let url = source.url
            let referenceArgs = url.isCRAM ? (source.reference.map { ["-T", $0.path] } ?? []) : []
            pairedShareReads.insert(url.path)
            let share = await Task.detached(priority: .utility) {
                let head = ForensicsReader.output(samtools, ["view", "-F", "0x900"] + referenceArgs + [url.path], environment: environment, limit: 4 << 20, lines: 2000)
                return AlignmentStats.sample(samLines: head.text).map(\.pairedShare)
            }.value
            pairedShareReads.remove(url.path)
            if let share { pairedShares[url.path] = share }
        }
    }

    /// The share of a BAM's or CRAM's reads with no position (both of a pair unmapped): they all go to the first part (`Pipelines.unpackEdges`).
    func unplacedShare(of source: Pipelines.AlignSource) -> Double {
        guard case .bam(let url, _) = source, let stats = statsStore.stats[url.path], stats.totalReads > 0 else { return 0 }
        return Double(stats.unplacedUnmapped) / Double(stats.totalReads)
    }

    /// Reads in a BAM or CRAM source, from its statistics when they are read (nil for FASTQ: its lanes carry their own counts).
    func sourceReads(of source: Pipelines.AlignSource) -> Int? {
        guard case .bam(let url, _) = source, let reads = statsStore.stats[url.path]?.totalReads, reads > 0 else { return nil }
        return reads
    }

    /// @RG PL for a BAM or CRAM source: its own read group's PL (an Ultima or MGI one kept as written), else what its read
    /// names say, else Illumina.
    func sourcePlatform(of source: Pipelines.AlignSource, in workspace: SessionWorkspace) -> String {
        guard case .bam(let url, _) = source, let input = workspace.inputs.first(where: { $0.files.first == url }),
              let forensics = workspace.bamForensics(input) else { return "ILLUMINA" }
        if let pl = forensics.readGroups.lazy.compactMap(\.platform).first, !pl.isEmpty { return pl.uppercased() }
        return Pipelines.platformTag(forensics.reads?.instrument?.vendor)
    }

    /// Gigabases the reads hold: FASTQ by its read count, a BAM or CRAM by its statistics, else its size.
    func gigabases(_ source: Pipelines.AlignSource?) -> Double? {
        switch source {
        case .fastq(let lanes):
            let reads = lanes.compactMap(\.estimatedReads).reduce(0, +)
            return reads > 0 ? BuildTimeEstimator.gigabases(reads: reads, readLength: lanes.compactMap { $0.forensics?.reads.maxLength }.max() ?? 150) : nil
        case .bam(let url, let size):
            // Its reads when its statistics are read (the counts are exact). Its size says nothing: a CRAM holds 1.4 to 14
            // bases a byte on this Mac's own runs (an 8 h estimate for a 1 h build, 12 December 2026), so no time is shown yet.
            _ = size
            return statsStore.stats[url.path]?.totalGigabases
        case nil: return nil
        }
    }

    /// Temp a whole-genome build of these reads writes: in bins, else in parts (a BAM or CRAM), else with one unsorted BAM (`DiskRoom`).
    func wholeBuildWork(_ source: Pipelines.AlignSource?) -> Int64 {
        let inParts = source.map { unpackParts(of: $0) > 1 } == true
        let inBins = SortBins.locate() != nil && (!inParts || SortBins.streamsParts() || SortBins.binsForParts())
        let perGigabase = inBins ? DiskRoom.binnedBuildPerGigabase : inParts ? DiskRoom.partsBuildPerGigabase : DiskRoom.wholeBuildPerGigabase
        return gigabases(source).map { Int64($0 * perGigabase) } ?? 0
    }

    /// The CRAM a whole-genome build of these reads leaves in Results (`DiskRoom.builtCRAMPerGigabase`), or its BAM
    /// (`DiskRoom.builtBAMPerGigabase`).
    func wholeBuildOutput(_ source: Pipelines.AlignSource?, asBAM: Bool = false) -> Int64 {
        let perGigabase = Self.buildsCRAM && !asBAM ? DiskRoom.builtCRAMPerGigabase : DiskRoom.builtBAMPerGigabase
        return gigabases(source).map { Int64($0 * perGigabase) } ?? 0
    }


    /// "hg19", "GRCh37", "GRCh38" for file names.
    static func assemblyLabel(_ reference: ReferenceStatus) -> String {
        if reference.identity?.isHg19 == true { return "hg19" }
        return reference.assembly?.rawValue ?? "GRCh37"
    }

    func buildPlan(engine: AlignerEngine, reference: ReferenceStatus) -> ResourcePlan { alignmentPlan(engine: engine, reference: reference) }

    private func alignmentPlan(engine: AlignerEngine, reference: ReferenceStatus) -> ResourcePlan {
        // The aligner's index stays in memory the whole time: count it as fixed memory for the RAM guard.
        let fasta = UInt64(InputScanner.size(reference.fasta))
        let indexBytes: UInt64 = switch engine {
        // bwa-mem4 at its peak on T2T: 8.7 to 9.8 GB in all, its batch with it (24 December 2026).
        case .bwaMem: fasta * 5 / 2
        // The index file itself when it is here (its .mbw is what minibwa holds: 6.97 GB for GRCh38, 7.1 GB resident on the M1);
        // three times the FASTA only before it is built. Three times was 9.4 GB and left a 16 GB Mac one thread (1 December 2026).
        case .minibwa:
            UInt64(max(0, InputScanner.size(URL(fileURLWithPath: reference.fasta.path + ".mbw")))) > 0
                ? UInt64(InputScanner.size(URL(fileURLWithPath: reference.fasta.path + ".mbw"))) : fasta * 3
        }
        return ResourcePlanner.alignmentPlan(profile: hardware.profile, memory: hardware.memory, indexBytes: indexBytes)
    }

    /// FASTQ for an alignment: merged lanes when made, else every FASTQ input.
    /// The lab's own FASTQ pairs as lanes (a lane's read group stays in the BAM).
    func labFASTQLanes(_ workspace: SessionWorkspace) -> [FASTQLane] {
        workspace.fastqInputs.filter { $0.kind == .fastqPair }
            .map { FASTQLane(input: $0, forensics: workspace.fastqForensics($0), estimatedReads: workspace.readEstimates[$0.id]) }
    }

    /// A FASTQ's first records (64 kB of it, inflated): its sequencer, flow cell, and lane from the read names.
    nonisolated static func headForensics(_ fastq: URL) -> FASTQForensics? {
        guard let handle = try? FileHandle(forReadingFrom: fastq) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 64 << 10), !head.isEmpty else { return nil }
        let data = head.starts(with: [0x1F, 0x8B]) ? GzipPrefix.inflate(head, limit: 1 << 20) : head
        return FASTQParser.forensics(String(decoding: data, as: UTF8.self))
    }

    func fastqLanes(_ workspace: SessionWorkspace) -> [FASTQLane] {
        // Several lanes from the lab are built from as they are, whatever was joined from them (each keeps its read group).
        if labFASTQLanes(workspace).count > 1 { return workspace.fastqInputs.map { FASTQLane(input: $0, forensics: workspace.fastqForensics($0), estimatedReads: workspace.readEstimates[$0.id]) } }
        if let merged = workspace.latest(.fastq) {
            // A pair, or one file of single-end reads (MyHeritage's, from its CRAM).
            // Its own reads' names when Source holds no lab FASTQ (a FASTQ made from a CRAM): an MGI kit's builds said
            // PL:ILLUMINA with no flow cell (Dante's E200002988L1…, the M1, 26 November 2026).
            let own = workspace.fastqInputs.first.flatMap(workspace.fastqForensics) ?? Self.headForensics(merged.url)
            var lane = merged.fastqLane(name: merged.url.lastPathComponent, forensics: own)
            // The lab's FASTQ, when Source holds it, is counted better than the made file's size guess.
            let estimate = workspace.readEstimates.values.reduce(0, +)
            if estimate > 0 { lane.estimatedReads = estimate }
            return [lane]
        }
        return workspace.fastqInputs.map { FASTQLane(input: $0, forensics: workspace.fastqForensics($0), estimatedReads: workspace.readEstimates[$0.id]) }
    }

    /// BAM-Lab: check, sort if needed, index, and name the lab's BAM.
    func startPrepare(_ input: SequencingInput? = nil) {
        guard let (session, workspace, folders, tools) = runContext() else { return }
        guard let input = input ?? workspace.alignedInputs.first else {
            _ = blocked(workspace.findings(for: .prepare, session: session))
            return
        }
        guard let forensics = workspace.bamForensics(input) else {
            errorMessage = "GenACGT could not read the header of \(input.name)."
            return
        }
        if blocked(workspace.findings(for: .prepare, session: session, input: forensics)) { return }
        runs.start(Pipelines.prepare(input: input, forensics: forensics, reference: workspace.reference, kit: kit(for: session),
                                     folders: folders, plan: hardware.plan, tools: tools), session: session.id)
    }

    /// The reads the candidates are picked from: the lab's FASTQ (joined lanes when made), else the lab's BAM or CRAM
    /// (realigned, a CRAM read with its reference), else GenACGT's own whole genome, a BAM or a CRAM.
    func candidateReads(_ workspace: SessionWorkspace) -> (source: Pipelines.AlignSource, reference: URL?)? {
        let lanes = fastqLanes(workspace)
        if !lanes.isEmpty { return (.fastq(lanes), nil) }
        if let lab = workspace.labBAM {
            let file = lab.input.files[0]
            if !file.isCRAM { return (.bam(file, size: lab.input.size), nil) }
            if let fasta = workspace.reference(matching: lab.forensics)?.fasta { return (.bam(file, size: lab.input.size), fasta) }
        }
        guard let session = selectedSession, session.id == workspace.sessionID else { return nil }
        let whole = alignedSources(workspace, session: session).filter { !AssemblyPart.isPart($0.assembly) && !$0.waitsForReference }
        return (whole.first { !$0.isT2T } ?? whole.first).map { (.bam($0.url, size: InputScanner.size($0.url)), $0.url.isCRAM ? $0.reference : nil) }
    }

    /// The kit's whole-genome T2T build, a BAM or a CRAM, sorted and indexed (not a candidates' or a Y and MT cut's build).
    func wholeT2T(_ workspace: SessionWorkspace) -> URL? {
        (workspace.liveArtifacts(.bamT2T) + workspace.liveArtifacts(.cram)).lazy.filter { $0.assembly == "T2T" }.map(\.url)
            .first { FileManager.default.fileExists(atPath: $0.path) && FileManager.default.fileExists(atPath: $0.path + ($0.isCRAM ? ".crai" : ".bai")) }
    }

    /// FASTQ-hg: the pairs minibwa puts on T2T's Y, MT, and X-transposed region, for bwa-mem4's T2T build and YFull.
    func startExtract() {
        // From a T2T build only the candidates' collate parts are written (a few GB); else the whole alignment, unsorted.
        let work = workspace.flatMap { wholeT2T($0) }.map { _ in Int64(5) << 30 }
            ?? workspace.flatMap { candidateReads($0) }.flatMap { gigabases($0.source) }.map { Int64($0 * DiskRoom.pickPerGigabase) } ?? 0
        guard let (session, workspace, folders, tools) = runContext(work: work) else { return }
        guard tools.minibwa != nil else {
            errorMessage = "Picking the candidates needs minibwa, and it is not bundled with this copy of GenACGT."
            return
        }
        guard let t2t = workspace.reference(for: .t2t) else {
            errorMessage = "Put the T2T FASTA (chm13v2.0.fa) into the Reference Genome folder: the candidates are picked on it."
            return
        }
        // A whole-genome T2T build of the kit (sorted, indexed) already holds the pick's alignment: taken from it in minutes.
        if let bam = wholeT2T(workspace) {
            // A CRAM is read with the FASTA here, unless it carries its own (every build does).
            let genome = bam.isCRAM && workspace.cramEmbeds[bam.path] != true ? t2t.fasta : nil
            runs.start(Pipelines.extractCandidates(fromT2T: bam, reference: genome, kit: kit(for: session), coverage: kitCard(for: session).coverage,
                                                   folders: folders, plan: hardware.plan, tools: tools), session: session.id)
            return
        }
        if blocked(workspace.findings(for: .extract, session: session, engine: .minibwa)) { return }
        guard let reads = candidateReads(workspace) else {
            errorMessage = "The candidates need reads: FASTQ, or a BAM or CRAM from the lab."
            return
        }
        runs.start(Pipelines.extractCandidates(source: reads.source, t2t: t2t, kit: kit(for: session), coverage: kitCard(for: session).coverage,
                                               folders: folders, plan: alignmentPlan(engine: .minibwa, reference: t2t), tools: tools,
                                               sourceReference: reads.reference,
                                               expectedReads: { if case .bam(let url, _) = reads.source { statsStore.stats[url.path]?.totalReads } else { nil } }()), session: session.id)
    }

    enum T2TSource: String, CaseIterable, Identifiable {
        case candidates, fullGenome
        var id: String { rawValue }
    }

    /// BAM-T2T: from FASTQ-hg, or the whole genome from FASTQ or, without FASTQ, by realigning the lab's BAM. The T2T
    /// for YFull (the candidates, or `forYFull`) is bwa-mem4's (`AlignerChoice.yfullEngine`); a whole build otherwise
    /// runs the aligner chosen for T2T.
    func startAlignT2T(from source: T2TSource, forYFull: Bool = false) {
        let work: Int64 = switch source {
        case .fullGenome: workspace.map { wholeBuildWork(buildSource($0)) } ?? 0
        // The candidates: their FASTQ-hg, aligned and sorted in the pipe.
        case .candidates: (workspace?.latest(.fastqHG)).map { $0.fastqLane(name: "").input.size * 3 } ?? 0
        }
        let output: Int64 = source == .fullGenome ? workspace.map { wholeBuildOutput(buildSource($0)) } ?? 0 : 0
        let engine = source == .candidates || forYFull ? AlignerChoice.yfullEngine : engine(for: .t2t)
        // Its index first, when the mirror has it; one that does not come says why in Settings › Genomes.
        if engine == .bwaMem, let t2t = workspace?.reference(for: .t2t), !t2t.hasMem4Index,
           let entry = indexDownloads.entry(for: t2t, engine: engine), entry.isPublished, let session = selectedSession {
            indexDownloads.start(entry, for: t2t.fasta) { [weak self] outcome in
                guard outcome == .installed else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshWorkspace()
                    await self.goOn(in: session.id) { self.startAlignT2T(from: source, forYFull: forYFull) }
                }
            }
            return
        }
        // A whole genome cut off, it goes on from what it had aligned (`startBuild`).
        let words: CarryOn.Words? = source == .candidates ? nil : selectedSession.flatMap { session in
            workspace.flatMap { wholeInput($0, session: session) }.map { CarryOn.Words(session: session.id, target: BuildTarget.t2t.name, input: $0.id, engine: engine.rawValue, format: "cram") }
        }
        let cut = runs.isRunning ? nil : words.flatMap(takeUpCutOff)
        guard let (session, workspace, folders, tools) = runContext(work: work, output: output,
                                                                    what: source == .candidates ? "aligning the haplogroup candidates with bwa-mem4" : "the whole-genome T2T build",
                                                                    goingOn: cut) else { return }
        if blocked(workspace.findings(for: .alignT2T, session: session, engine: engine)) { return }
        guard let reference = workspace.reference(for: .t2t) else { return }
        let alignSource: Pipelines.AlignSource
        // A CRAM is read with the reference it was written on.
        var sourceReference: URL?
        switch source {
        case .candidates:
            guard let fastq = workspace.latest(.fastqHG) else {
                errorMessage = "Pick the haplogroup candidates first."
                return
            }
            alignSource = .fastq([fastq.fastqLane(name: "FASTQ-hg")])
        case .fullGenome:
            let lanes = fastqLanes(workspace)
            if !lanes.isEmpty {
                alignSource = .fastq(lanes)
            } else if let lab = workspace.labBAM {
                let file = lab.input.files[0]
                if file.isCRAM {
                    guard let fasta = workspace.reference(matching: lab.forensics)?.fasta else {
                        errorMessage = "\(file.lastPathComponent) is read with the reference it was written on: put that FASTA in the Reference Genome folder."
                        return
                    }
                    sourceReference = fasta
                }
                alignSource = .bam(file, size: lab.input.size)
            } else {
                errorMessage = "The whole-genome T2T build needs FASTQ or a BAM from the lab."
                return
            }
        }
        var request = Pipelines.AlignRequest(source: alignSource, reference: reference, engine: engine, markDuplicates: markDuplicates,
                                             stage: .bamT2T, assembly: source == .candidates ? "T2T" + AssemblyPart.candidates : "T2T", kit: kit(for: session),
                                             headerLines: kitCardLines(for: session), sourceReference: sourceReference)
        // The candidates are a small set of reads: they sort in the aligner's pipe (the person's rule; every other build aligns
        // into an unsorted BAM).
        request.sortsInAlignerPipe = source == .candidates
        request.sourceReads = sourceReads(of: alignSource)
        request.sourcePlatform = sourcePlatform(of: alignSource, in: workspace)
        applyLabProvenance(to: &request, session: session, workspace: workspace)
        request.unpackParts = unpackParts(of: alignSource)
        request.singleReads = hasSingleReads(alignSource)
        request.unplacedShare = unplacedShare(of: alignSource)
        request.sortBesideAligner = hardware.profile.sortsBesideAligner
        // A whole genome is a CRAM, as Build's is; the candidates' small file, which the cut is made from, stays a BAM.
        request.writesCRAM = source == .fullGenome
        (request.carries, request.carryOn) = (words, cut)
        runs.start(Pipelines.align(request, folders: folders, plan: alignmentPlan(engine: engine, reference: reference),
                                   sortPlan: hardware.plan, tools: tools), session: session.id)
    }

    /// Whether the T2T for YFull is built from every read with bwa-mem4 rather than from minibwa's candidates: when bwa-mem4
    /// reads the whole kit in about 20 minutes or less on this Mac, or the reads are single-end (no mate brings a read onto Y:
    /// on MyHeritage's 2x Ultima kit minibwa's pick lost 1.2% of the marker reads).
    /// Paired 30x kits take the candidates (docs/CANDIDATES.md).
    func yfullFromWholeGenome(_ workspace: SessionWorkspace) -> Bool {
        let lanes = fastqLanes(workspace)
        if lanes.contains(where: { $0.input.kind == .fastqSingle }) { return true }
        if lanes.isEmpty, let lab = workspace.labBAM,
           let paired = AlignmentStats.cached(for: lab.input.files[0])?.sample?.pairedShare, paired < 0.5 { return true }
        guard let time = buildTime(target: .t2t, source: buildSource(workspace), engine: AlignerChoice.yfullEngine) else { return false }
        return time.seconds <= quickWholeGenomeT2T
    }

    /// The runs that make the T2T for YFull, in order (`yfullFromWholeGenome`).
    func yfullT2TSteps(_ workspace: SessionWorkspace) -> [(title: String, start: (AppModel) -> Void)] {
        yfullFromWholeGenome(workspace)
            ? [("Build T2T from every read", { $0.startAlignT2T(from: .fullGenome, forYFull: true) })]
            : [("Haplogroup data, step 1 of 2: find the Y and MT reads", { $0.startExtract() }), ("Haplogroup data, step 2 of 2: align them to T2T", { $0.startAlignT2T(from: .candidates) })]
    }

    /// No BAM or CRAM yet, only FASTQ: the T2T for YFull (`yfullT2TSteps`), then the Y and MT cut from it. Each step
    /// starts when the one before it succeeds.
    func startYFullChain() {
        guard let workspace, !runs.isRunning else { return }
        runs.clearQueue()
        var steps = yfullT2TSteps(workspace)
        steps.append(("Cut Haplogroup Data (Y and MT)", { $0.startYFullFromMenu() }))
        let first = steps.removeFirst()
        // Watched (`chainStep`): a step that starts nothing says so and ends the chain, instead of holding the queue.
        for step in steps { chainStep(step.title, chain: "Haplogroups", step.start) }
        first.start(self)
        if !runs.isRunning { runs.clearQueue() }
    }

    /// Time a build would take on this Mac, before it starts.
    func buildTime(target: GenomeBuild?, source: Pipelines.AlignSource?, engine chosen: AlignerEngine? = nil) -> SpeedBook.Estimate? {
        guard let source, runs.speedBookVersion >= 0 else { return nil }
        guard let gbp = gigabases(source) else { return nil }
        let kind: String = switch source {
        case .fastq: "fastq"
        case .bam(let url, _): url.isCRAM ? "cram" : "bam"
        }
        let engine = chosen ?? engine(for: target)
        let reference = workspace?.reference(for: target ?? .grch38)
        let threads = reference.map { alignmentPlan(engine: engine, reference: $0).threads }
            ?? ResourcePlanner.alignmentPlan(profile: hardware.profile, memory: hardware.memory, indexBytes: 0).threads
        return SpeedBook.estimate(gigabases: gbp, engine: engine, target: SpeedBook.target(target), source: kind, threads: threads,
                                  profile: hardware.profile, local: SpeedBook.read(RunController.localSpeedBook),
                                  bundled: RunController.bundledSpeedBook.map(SpeedBook.read) ?? [],
                                  generation: toolSet.map { SpeedBook.generation(tools: $0) })
    }

    /// What a fast build or a whole-genome T2T build would read.
    func buildSource(_ workspace: SessionWorkspace) -> Pipelines.AlignSource? {
        let lanes = fastqLanes(workspace)
        if !lanes.isEmpty { return .fastq(lanes) }
        if let lab = workspace.labBAM { return .bam(lab.input.files[0], size: lab.input.size) }
        return nil
    }

    /// @CO lines that carry the session's kit card into every BAM GenACGT writes.
    func kitCardLines(for session: WGSSession) -> [String] {
        let card = cardForFiles(session)
        return (card.headerLine.map { [$0] } ?? []) + LabProvenance.factLines(card)
    }

    /// The kit card as it goes into files: the lab and kit ID the files are named by, each keeping where it came from
    /// (a lab typed by the person stays "typed"; the placeholder "Lab" never replaces a known one).
    func cardForFiles(_ session: WGSSession) -> KitCard {
        // No placeholder goes into a file (DRAGEN's PL0, LB0, PU0; the placeholder Lab): what a card is read as is what is written.
        var card = kitCard(for: session).withoutPlaceholders
        let kit = kit(for: session)
        if kit.lab != KitCard.placeholderLab, card[.lab] != kit.lab {
            card.facts.removeAll { $0.key == .lab }
            card.add(.lab, kit.lab, source: "session")
        }
        if card[.kitID] != kit.kitID {
            card.facts.removeAll { $0.key == .kitID }
            card.add(.kitID, kit.kitID, source: "session")
        }
        return card
    }

    /// What a build carries of the lab: @RG CN, PM, DT from the card, and the lab's own header (the lab's BAM or CRAM in
    /// Source, else the BAM or CRAM the build reads, whose carried lines a file GenACGT made keeps, else the lines the
    /// database kept from the lab's file: a build from GenACGT's own FASTQ once the lab's CRAM is gone).
    func applyLabProvenance(to request: inout Pipelines.AlignRequest, session: WGSSession, workspace: SessionWorkspace) {
        request.readGroupFields = LabProvenance.readGroupFields(cardForFiles(session))
        if let lab = labHeaderInput(workspace, session: session)?.input.files.first, FileManager.default.fileExists(atPath: lab.path) {
            request.labHeaderSource = lab
        } else if case .bam(let url, _) = request.source {
            request.labHeaderSource = url
        }
        request.labHeaderLines = keptLabHeader(session.id)
    }

    /// The lab's header lines kept for a kit (session override lab.header), when its lab file was here.
    static let labHeaderKey = "lab.header"

    func keptLabHeader(_ id: UUID) -> [String] {
        LabProvenance.keptLines(sessions.first { $0.id == id }?.overrides[Self.labHeaderKey])
    }

    /// The Source file whose header is the lab's: the biggest of the lab's own BAMs and CRAMs (Original), else the biggest of
    /// yours (a WGS Extract CRAM: its @RG and @PG are the chain back to the lab's files), never one of this app's builds
    /// for its own lines. `labBAM` is the biggest of all, which
    /// a realign of yours beside the lab's CRAM would be.
    func labHeaderInput(_ workspace: SessionWorkspace, session: WGSSession) -> (input: SequencingInput, forensics: BAMForensics)? {
        let aligned = workspace.alignedInputs.sorted { $0.size > $1.size }.compactMap { input in workspace.bamForensics(input).map { (input: input, forensics: $0) } }
        // Else the biggest of yours that this app did not make (WGS Extract's), or one of the app's builds that carries the
        // lab's lines (`labHeaderLines` gives only those): never an app build's own @RG and @PG.
        return aligned.first { !isPersonal($0.input, in: workspace, session: session) }
            ?? aligned.first { !$0.forensics.isAppBuild || !$0.forensics.labHeader.isEmpty }
    }

    /// A kit whose kept lab header came from one of this app's own builds (`LabProvenance.isAppBuild`: a build made under
    /// the app's old name was taken for the lab's file once that name left the code, 5 December 2026) loses it, and with it
    /// the facts read from that build as the lab's: its build, aligner, and reference. A lab file still here gives them again
    /// (`SessionWorkspace.labBAM`). One line in the kit's history. Runs before the card is stored, when the kit opens.
    func dropAppBuildLabHeader(_ id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              let raw = sessions[index].overrides[Self.labHeaderKey] else { return }
        let lines = raw.split(separator: "\n").map(String.init)
        guard LabProvenance.isAppBuild(lines) else { return }
        perform { try vault.setOverride(id, key: Self.labHeaderKey, value: nil) }
        sessions[index].overrides[Self.labHeaderKey] = nil
        var dropped: [KitCard.Fact] = []
        if var card = sessions[index].kitCard {
            let fromThatFile: Set<KitCard.Key> = [.sourceBuild, .labAligner, .reference]
            dropped = card.facts.filter { fromThatFile.contains($0.key) && $0.origin == .file }
            card.facts.removeAll { fromThatFile.contains($0.key) && $0.origin == .file }
            try? vault.setKitCard(id, card)
            sessions[index].kitCard = card
        }
        // The builds made from it carry the same facts in their embedded cards: they stay out (`kitCard(for:)`).
        if !dropped.isEmpty {
            let notLab = (Self.notLabFacts(sessions[index]).union(dropped.map { "\($0.key.rawValue)=\($0.value)" })).sorted().joined(separator: "\n")
            perform { try vault.setOverride(id, key: Self.notLabKey, value: notLab) }
            cacheOverride(id, key: Self.notLabKey, value: notLab)
        }
        note(.edit, "The lab’s header taken from GenACGT’s own earlier build was removed",
             "Its lines were GenACGT’s, not the lab’s" + (dropped.isEmpty ? "." : "; the facts read from that build go with them: "
                + dropped.map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", ") + "."),
             session: id)
    }

    /// When a kit opens with the lab's BAM or CRAM here, its @RG, @PG, @CO lines are kept with the kit (a few kilobytes),
    /// so every build carries them word for word later, also from GenACGT's own FASTQ once the lab's file is gone.
    func rememberLabHeader(_ id: UUID) {
        guard let workspace, workspace.sessionID == id, let session = sessions.first(where: { $0.id == id }),
              let lab = labHeaderInput(workspace, session: session), !lab.forensics.labHeader.isEmpty else { return }
        let value = lab.forensics.labHeader.joined(separator: "\n")
        guard sessions.first(where: { $0.id == id })?.overrides[Self.labHeaderKey] != value else { return }
        perform { try vault.setOverride(id, key: Self.labHeaderKey, value: value) }
        cacheOverride(id, key: Self.labHeaderKey, value: value)
    }

    /// Lanes -> one FASTQ pair, with the kit card saved next to it.
    func startMergeLanes() {
        guard let (session, workspace, folders, _) = runContext() else { return }
        let pairs = workspace.fastqInputs.filter { $0.kind == .fastqPair }
        guard pairs.count > 1 else {
            errorMessage = "There is only one FASTQ pair: nothing to join."
            return
        }
        let card = kitCard(for: session)
        runs.start(Pipelines.mergeLanes(pairs, card: card, kit: kit(for: session), coverage: card.coverage, folders: folders), session: session.id)
    }


    /// Run › Fix FASTQ Pair: a new R1/R2 with each read next to its mate; the build then reads it.
    func startRepairPair() {
        // collate writes every read once more into Temp.
        guard let (session, workspace, folders, tools) = runContext(work: (workspace?.pairToFix?.size ?? 0) * 2) else { return }
        guard let pair = workspace.pairToFix else {
            errorMessage = "The FASTQ pairs are in step: there is nothing to fix."
            return
        }
        if session.resultsFolder == nil {
            errorMessage = "Choose where GenACGT writes the outputs (Settings › Folders › Results)."
            return
        }
        let card = kitCard(for: session)
        runs.start(Pipelines.repairPair(pair, card: card, kit: kit(for: session), coverage: card.coverage, folders: folders,
                                        plan: hardware.plan, tools: tools), session: session.id)
    }

    /// The BAM a CRAM archives: the GRCh37 BAM GenACGT built, else the lab's GRCh37 BAM (or the session's only BAM).
    /// Nil when the session has no BAM at all.
    var cramBAM: (artifact: ArtifactRecord?, lab: URL?)? {
        guard let workspace else { return nil }
        if let built = workspace.latestBAM(.bam37) { return (built, nil) }
        let bams = workspace.alignedInputs.filter { $0.files[0].pathExtension.lowercased() == "bam" }
        if let lab = bams.first(where: { workspace.bamForensics($0)?.identity.build == .grch37 }) ?? bams.first {
            return (nil, lab.files[0])
        }
        return nil
    }

    /// Archive as CRAM: the GRCh37 BAM of the session, built or the lab's.
    func archiveCRAM() {
        guard let source = cramBAM else { errorMessage = "No BAM in this session to archive as CRAM."; return }
        if let artifact = source.artifact { startCRAM(artifact) } else if let lab = source.lab { startCRAM(lab: lab) }
    }

    /// Lab BAMs in Source paired with the CRAMs GenACGT made of them (the CRAM's assembly names the BAM's build).
    var cramChecks: [(bam: URL, cram: URL)] {
        guard let workspace else { return [] }
        let crams = workspace.artifacts.filter { $0.stage == .cram && !$0.isDeleted && FileManager.default.fileExists(atPath: $0.path) }
        var pairs: [(bam: URL, cram: URL)] = []
        for input in workspace.alignedInputs where input.files[0].pathExtension.lowercased() == "bam" {
            let build = workspace.bamForensics(input)?.identity.build ?? .grch37
            if let cram = crams.first(where: { $0.assembly.contains(build.title) || $0.assembly.hasPrefix(build.title) }) {
                pairs.append((input.files[0], cram.url))
            }
        }
        return pairs
    }

    /// Checks a CRAM against its BAM again, without writing the CRAM: the check's own run.
    func startCRAMCheck(bam: URL, cram: URL) {
        guard let (session, workspace, folders, tools) = runContext(),
              let input = workspace.alignedInputs.first(where: { $0.files.first == bam }) else {
            errorMessage = "Open the session of this BAM first, and wait for any run to finish."; return
        }
        let forensics = workspace.bamForensics(input)
        guard let reference = forensics.flatMap({ workspace.reference(matching: $0) }) ?? workspace.reference(for: forensics?.identity.build ?? .grch37) else {
            errorMessage = "The reference of this BAM is needed for the check: put it in the Reference Genome folder."; return
        }
        runs.start(Pipelines.checkCRAM(bam: bam, cram: cram, reference: reference, folders: folders,
                                       plan: hardware.plan, tools: tools, labOriginal: !isPersonal(input, in: workspace, session: session)),
                   session: session.id)
    }

    /// CRAM of a lab BAM in Source: the lab's file stays; its build comes from its header. The check runs with it.
    func startCRAM(lab bam: URL, replacing: Bool = false) {
        // Every refusal says why in the alert (a sheet that asked shows it at once: Optimize's refusal line).
        func refuse(_ why: String) { errorMessage = why }
        if runs.isRunning { refuse("A run is going: the CRAM starts after it."); return }
        guard let session = selectedSession, let workspace else { refuse("Open the session of this BAM first."); return }
        guard let input = workspace.alignedInputs.first(where: { $0.files.first == bam }) else {
            refuse("\(bam.lastPathComponent) is not in this session’s Source folder."); return
        }
        guard let folders = workspace.folders(for: session) else {
            refuse("No Results folder for this kit: choose where the results go.")
            askForResultsFolder(session)
            return
        }
        guard let tools = toolSet else { refuse("GenACGT’s tools aren’t found: reinstall, or see Developer › Bundled Tools."); return }
        let forensics = workspace.bamForensics(input)
        let build = forensics?.identity.build ?? .grch37
        // The reference whose chromosome names the BAM uses (1 or chr1), not just the build's.
        guard let reference = forensics.flatMap({ workspace.reference(matching: $0) }) ?? workspace.reference(for: build)
                ?? (workspace.references.count == 1 ? workspace.references.first : nil) else {
            refuse("The \(build.title) reference is needed to write the CRAM. Put it in the Reference Genome folder."); return
        }
        let findings = workspace.findings(for: .cram, session: session, input: forensics, reference: reference)
        if let block = findings.first(where: { $0.level == .blocking }) {
            refuse("\(block.title). \(block.detail)"); return
        }
        // The name's assembly as the builds write it (GRCh37, not "GRCh37 (hg19)"), and the coverage the kit card holds.
        runs.start(Pipelines.cram(bam: bam, size: InputScanner.size(bam), assembly: build.short, coverage: kitCard(for: session).coverage,
                                  reference: reference, kit: kit(for: session), folders: folders, plan: hardware.plan, tools: tools,
                                  headerLines: kitCardLines(for: session), labOriginal: !isPersonal(input, in: workspace, session: session)),
                   session: session.id, then: { [weak self] status in
                       guard status == .succeeded else { return }
                       if replacing { self?.replaceWithCRAM(bam: bam, session: session.id) } else { self?.carryResultsToCRAMs(session.id) }
                   })
        if !runs.isRunning { refuse("The run did not start (the run controller is busy or has no model).") }
    }

    /// CRAM: archive a BAM with its reference embedded.
    func startCRAM(_ artifact: ArtifactRecord, replacing: Bool = false) {
        guard !artifact.url.isCRAM else { errorMessage = "\(artifact.url.lastPathComponent) is a CRAM already."; return }
        guard let (session, workspace, folders, tools) = runContext() else { return }
        // The reference the BAM's own header matches (a fast build may be GRCh38), else the one its assembly names.
        let named = workspace.references.first { Self.assemblyLabel($0) == artifact.assembly || $0.assembly?.rawValue == artifact.assembly }
        let build: GenomeBuild = artifact.stage == .bamT2T ? .t2t : named?.assembly ?? .grch37
        guard let reference = workspace.outputForensics[artifact.path].flatMap({ workspace.reference(matching: $0) }) ?? named
                ?? workspace.reference(for: build) ?? (workspace.references.count == 1 ? workspace.references.first : nil) else {
            errorMessage = "The \(build.title) reference is needed to write the CRAM. Put it in the Reference Genome folder."
            return
        }
        if blocked(workspace.findings(for: .cram, session: session, input: workspace.outputForensics[artifact.path], reference: reference)) { return }
        runs.start(Pipelines.cram(bam: artifact.url, size: InputScanner.size(artifact.url), assembly: artifact.assembly, coverage: artifact.coverage,
                                  reference: reference, kit: kit(for: session), folders: folders, plan: hardware.plan, tools: tools,
                                  headerLines: kitCardLines(for: session)),
                   session: session.id, then: { [weak self] status in
                       guard status == .succeeded else { return }
                       if replacing { self?.replaceWithCRAM(bam: artifact.url, session: session.id) } else { self?.carryResultsToCRAMs(session.id) }
                   })
    }

    /// S-019: starts an export the sheet has checked. A panel VCF first gathers its Y and mitochondrial sites (YFull's
    /// markers, gzip and a chain, off the main thread).
    func startExport(_ request: Pipelines.ExportRequest) {
        guard let (session, _, folders, tools) = runContext() else { return }
        var request = request
        let plan = hardware.plan
        guard request.outputs.contains(.panelVCF) else {
            runs.start(Pipelines.export(request, folders: folders, plan: plan, tools: tools), session: session.id)
            return
        }
        let data = self.tools.haplogroupData
        let yfull = self.yfull.data
        let build = request.build
        let mtLength = request.contigs.first { BuildDetector.canonical($0.name) == "MT" }?.length
        Task {
            request.panelSites = await Task.detached { Self.panelSites(build: build, mitochondrionLength: mtLength, data: data, yfull: yfull) }.value
            guard !runs.isRunning else {
                errorMessage = "Another run started meanwhile. Export again when it ends."
                return
            }
            runs.start(Pipelines.export(request, folders: folders, plan: plan, tools: tools), session: session.id)
        }
    }

    /// YFull's Y markers (the downloaded list, else the one GenACGT comes with) and the mitochondrion: the panel VCF's sites beyond the chip's.
    nonisolated static func panelSites(build: GenomeBuild?, mitochondrionLength: Int?, data: URL?, yfull: YFullData?) -> [(chrom: String, position: Int)] {
        // Positions only: the markers' names and haplogroups (YFull's 415,000) are not needed here.
        let shipped = data.map { YFullData(folder: $0.appending(path: "yfull", directoryHint: .isDirectory)) }
        var yfullPositions: [Int] = []
        var chain: ChainFile?
        if let yfull = [yfull, shipped].compactMap(\.self).first(where: \.isReady), let positions = YFullMarkers.positions(yfull.markersURL) {
            yfullPositions = positions
            // YFull's positions are all on Y: chrY's chains alone.
            if build == .grch37 { chain = ChainFile.load(yfull.hg19ChainURL, only: ["Y"]) }
        }
        return VCFPanel.extraSites(build: build, mitochondrionLength: mitochondrionLength,
                                   yfullPositions: yfullPositions, chainHg38ToHg19: chain)
    }
}
