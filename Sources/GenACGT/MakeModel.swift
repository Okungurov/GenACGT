import Foundation
import GenACGTKit

/// The three sheets of the kit page's Make section, in the order the files flow: reads, a genome, files to send.
enum MakeSheet: String, Identifiable, CaseIterable {
    case fastq, bam, export
    var id: String { rawValue }

    /// The menu item and the sheet's own title: its task.
    var task: String {
        switch self {
        case .fastq: "Make FASTQ"
        case .bam: AppModel.buildsCRAM ? "Build CRAM" : "Build BAM"
        case .export: "Export"
        }
    }

    /// Under the tile's sign: what comes out. The section's title says Make already (the person's, 23 December 2026).
    var product: String {
        switch self {
        case .fastq: "FASTQ"
        case .bam: AppModel.buildsCRAM ? "CRAM" : "BAM"
        case .export: "Export"
        }
    }

    var sign: SignView.Sign {
        switch self {
        case .fastq: .file(.fastq)
        case .bam: .file(AppModel.buildsCRAM ? .cram : .bam)
        case .export: .mark(.export)
        }
    }

    /// Command-1, -2, -3: the tiles' order.
    var shortcut: Character {
        switch self {
        case .fastq: "1"
        case .bam: "2"
        case .export: "3"
        }
    }
}

extension AppModel {
    /// Run › Export: the Export sheet with one file ticked.
    func openExport(only item: String) {
        exportOnly = item
        openMake(.export)
    }

    /// Opens a Make sheet for the open kit. A chip test has no reads to make anything from.
    func openMake(_ sheet: MakeSheet) {
        guard selectedSession != nil, let workspace else { return }
        if workspace.isChipSession {
            errorMessage = "A chip test has no reads: there is no genome to build, cut, or export. Upload its raw data to GEDmatch, MyHeritage, or FTDNA as it is."
            return
        }
        makeSheet = sheet
    }

    // MARK: Aligner

    private var minibwaBundled: Bool {
        BinaryCatalog.tool(named: "minibwa", in: tools.tools) != nil
    }

    /// Every aligner on this Mac, GenACGT's pick first; those that can't run say why (`AlignerChoice`).
    func alignerOptions(for build: GenomeBuild?) -> [AlignerChoice.Option] { AlignerChoice.options(for: build, minibwaBundled: minibwaBundled) }

    /// The aligner a build runs with: GenACGT's pick. The menus, the chains, Needs BAM, and the sheet ask here; another one is
    /// taken in Build CRAM with ⌥ held, for that build alone, and is not remembered (25 December 2026).
    func engine(for target: GenomeBuild?) -> AlignerEngine { AlignerChoice.pick(for: target, minibwaBundled: minibwaBundled) }

    // MARK: Builds

    /// One whole-genome build Build CRAM starts: where to, and with which aligner.
    struct BuildPick: Identifiable, Equatable {
        var target: BuildTarget
        var engine: AlignerEngine
        /// An own FASTA's build, when GenACGT knows it (its speed and aligner follow that build's; else GRCh38's).
        var ownBuild: GenomeBuild? = nil
        var id: BuildTarget { target }

        var build: GenomeBuild {
            switch target {
            case .t2t: .t2t
            case .grch38: .grch38
            case .grch37: .grch37
            case .own: ownBuild ?? .grch38
            }
        }
        var title: String {
            if case .own(let path) = target { return "Build on your \((path as NSString).lastPathComponent) with \(engine.title)" }
            return "Build \(build.short) with \(engine.title)"
        }
    }

    /// What a build would take on this Mac: the alignment itself (the speed book), and the aligner's index when it is
    /// not built yet (once per reference).
    struct BuildEstimate: Equatable {
        var seconds: Double
        var basis: SpeedBook.Basis
        /// The index's own time, on top; 0 when it is there.
        var indexSeconds: Double
        var threads: Int
        var total: Double { seconds + indexSeconds }
    }

    func buildEstimate(_ pick: BuildPick, from source: Pipelines.AlignSource, in workspace: SessionWorkspace) -> BuildEstimate? {
        let own: ReferenceStatus? = if case .own(let path) = pick.target { workspace.references.first { $0.fasta.path == path } } else { nil }
        guard let reference = own ?? workspace.reference(for: pick.build, engine: pick.engine), let gbp = gigabases(source) else { return nil }
        let kind: String = switch source {
        case .fastq: "fastq"
        case .bam(let url, _): url.isCRAM ? "cram" : "bam"
        }
        let threads = buildPlan(engine: pick.engine, reference: reference).threads
        let estimate = SpeedBook.estimate(gigabases: gbp, engine: pick.engine, target: SpeedBook.target(pick.build), source: kind, threads: threads,
                                          profile: hardware.profile, local: SpeedBook.read(RunController.localSpeedBook),
                                          bundled: RunController.bundledSpeedBook.map(SpeedBook.read) ?? [],
                                          generation: toolSet.map { SpeedBook.generation(tools: $0) })
        // The index not here: downloaded when the mirror has it (minutes), else built here once.
        let hasIndex = pick.engine == .minibwa ? reference.hasMinibwaIndex : reference.hasMem4Index
        let mirror = hasIndex ? nil : indexDownloads.entry(for: reference, engine: pick.engine).flatMap { $0.isPublished ? $0 : nil }
        let index = mirror.map { DownloadSpeed.seconds($0.bytes) } ?? Self.indexSeconds(pick.engine, reference: reference)
        return BuildEstimate(seconds: estimate.seconds, basis: estimate.basis, indexSeconds: index, threads: threads)
    }

    /// Seconds to build what the aligner still needs beside the FASTA: its own index, and the .fai.
    static func indexSeconds(_ engine: AlignerEngine, reference: ReferenceStatus) -> Double {
        let share = Double(InputScanner.size(reference.fasta)) / 3.1e9
        let memory = ProcessInfo.processInfo.physicalMemory
        let has: Bool = switch engine {
        case .minibwa: reference.hasMinibwaIndex
        case .bwaMem: reference.hasMem4Index
        }
        let blocks = engine == .minibwa && IndexTime.minibwaInBlocks(memory: memory, port: IndexTime.bundledPort)
        return (has ? 0 : IndexTime.seconds(engine, memory: memory, inBlocks: blocks) * share)
            + (reference.hasFAI ? 0 : IndexTime.seconds(nil, memory: memory, inBlocks: false) * share)
    }

    /// "about 45 min", "about 1 h 35 min": to five minutes, as an estimate is.
    static func timeText(_ seconds: Double) -> String {
        let minutes = max(5, Int((seconds / 300).rounded()) * 5)
        if minutes < 60 { return "about \(minutes) min" }
        return minutes % 60 == 0 ? "about \(minutes / 60) h" : "about \(minutes / 60) h \(minutes % 60) min"
    }

    /// The Build sheet: one build starts at once; several go into the queue, each started when the one before succeeded.
    func startBuilds(_ picks: [BuildPick], from input: BuildInput, asBAM: Bool = false) {
        guard let first = picks.first, !runs.isBusy else { return }
        errorMessage = nil
        guard picks.count > 1 else { return startBuild(first.target, from: input, engine: first.engine, asBAM: asBAM) }
        for pick in picks {
            chainStep(pick.title, chain: asBAM ? "Build BAM" : MakeSheet.bam.task) { $0.startBuild(pick.target, from: input, engine: pick.engine, asBAM: asBAM) }
        }
        runs.startQueue()
    }

    // MARK: FASTQ

    /// What Make FASTQ can do with what Source holds. (Packing the lab's pair is not here: it moves the lab's files to
    /// the Trash and no build reads the packed file, so it stays in Run › FASTQ.)
    enum FASTQAction: String, Identifiable, CaseIterable {
        /// The lab's lanes joined into one pair.
        case join
        /// The lab's pair, mates out of step, written again in step.
        case fix
        /// A BAM or CRAM turned back into reads.
        case unalign
        var id: String { rawValue }

        var title: String {
            switch self {
            case .join: "Join the lanes into one pair"
            case .fix: "Put the pair in step"
            case .unalign: "Make FASTQ from a BAM or CRAM"
            }
        }

        /// The sheet's button for it.
        var button: String {
            switch self {
            case .join: "Join Lanes"
            case .fix: "Fix Pair"
            case .unalign: "Make FASTQ"
            }
        }
    }

    /// The FASTQ side of a kit: what the lab sent, what GenACGT made, and what can be done now, the likeliest first.
    struct FASTQState {
        /// The lab's pairs (lanes).
        var lanes: [SequencingInput] = []
        var pairToFix: SequencingInput?
        /// The FASTQ GenACGT made (joined, fixed, or unpacked), the newest.
        var made: ArtifactRecord?
        /// Whole BAM and CRAM files reads can come back out of, the lab's first.
        var sources: [AlignedSource] = []
        var actions: [FASTQAction] = []
    }

    func fastqState(_ workspace: SessionWorkspace, session: WGSSession) -> FASTQState {
        var state = FASTQState()
        state.lanes = workspace.fastqInputs.filter { $0.kind == .fastqPair }
        state.pairToFix = workspace.pairToFix
        state.made = workspace.latest(.fastq)
        // A build of part of the reads (candidates, a Y and MT cut) is not the kit's reads.
        let whole = alignedSources(workspace, session: session).filter { !AssemblyPart.isPart($0.assembly) }
        state.sources = whole.filter { $0.origin.hasPrefix("Lab") } + whole.filter { !$0.origin.hasPrefix("Lab") }
        if state.pairToFix != nil { state.actions.append(.fix) }
        if state.lanes.count > 1, state.made == nil { state.actions.append(.join) }
        // Reads back out of a BAM matter most when the lab sent no FASTQ.
        let hasFASTQ = !workspace.fastqInputs.isEmpty || state.made != nil
        if !state.sources.isEmpty, !hasFASTQ { state.actions.append(.unalign) }
        if state.lanes.count > 1, state.made != nil { state.actions.append(.join) }
        if !state.sources.isEmpty, hasFASTQ { state.actions.append(.unalign) }
        return state
    }

    /// Whether a BAM's or CRAM's reads have no mates (Ultima's, MyHeritage's low-pass genomes): its FASTQ is then one
    /// file. From its counted reads; else its platform; nil when neither says.
    func isSingleEnd(_ source: AlignedSource) -> Bool? {
        if let paired = (statsStore.stats[source.url.path] ?? AlignmentStats.cached(for: source.url))?.sample?.pairedShare { return paired < 0.5 }
        if source.forensics?.readGroups.contains(where: { $0.platform?.uppercased() == "ULTIMA" }) == true { return true }
        return nil
    }

    // MARK: Coverage for names

    /// A BAM's or CRAM's coverage for the names of what is made from it: its record's, else what its statistics measured
    /// (`known`: read from the database by `cachedCoverage`), else the open page's.
    func coverage(of source: AlignedSource, known: [String: Double] = [:]) -> Double? {
        if let coverage = source.coverage ?? known[source.url.path] { return coverage }
        guard let stats = statsStore.stats[source.url.path], stats.coversGenome else { return nil }
        return stats.meanDepth
    }

    /// The kept coverage of files that cover the genome, by path: read off the main thread when a sheet opens, so a
    /// file made from the lab's BAM is not named NAx.
    nonisolated static func cachedCoverage(of files: [URL]) async -> [String: Double] {
        await Task.detached {
            var found: [String: Double] = [:]
            for file in files {
                if let stats = AlignmentStats.cached(for: file), stats.coversGenome, let depth = stats.meanDepth { found[file.path] = depth }
            }
            return found
        }.value
    }

    // MARK: Export

    /// One run of an export: its title for the queue, and how to start it.
    struct ExportJob {
        var title: String
        var start: (AppModel) -> Void
    }

    /// Export: one run starts at once; several go into the queue, each started when the one before succeeded.
    func startExportJobs(_ jobs: [ExportJob]) {
        guard let first = jobs.first, !runs.isBusy else { return }
        errorMessage = nil
        guard jobs.count > 1 else { return first.start(self) }
        for job in jobs { chainStep(job.title, chain: "Export", job.start) }
        runs.startQueue()
    }
}
