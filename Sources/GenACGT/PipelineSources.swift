import Foundation
import AppKit
import GenACGTKit

/// A BAM or CRAM a run can read: a file GenACGT made, or one in the Reads folder.
struct AlignedSource: Identifiable, Equatable {
    var id: String { url.path }
    var url: URL
    var size: Int64
    var forensics: BAMForensics?
    /// The FASTA a CRAM needs.
    var reference: URL?
    /// A CRAM whose reference is not in the Reference Genome folder: no run reads it. Not one whose reference is embedded.
    var waitsForReference: Bool { url.isCRAM && reference == nil && !embedsReference }
    var coverage: Double?
    /// "GRCh37", "hg19", "T2T-CHM13"
    var assembly: String
    /// Where it came from, for menus: "BAM-T2T", "Lab's CRAM", "Your CRAM".
    var origin: String
    /// The CRAM decodes with no FASTA of its own (its reference is embedded, `CRAMEmbedding`).
    var embedsReference: Bool = false

    var isT2T: Bool { assembly.hasPrefix("T2T") || forensics?.identity.build == .t2t }
    var title: String { "\(origin) · \(url.lastPathComponent)" }
}

extension AppModel {
    /// Override key for a file's origin: "personal" (your own earlier build) or "lab".
    static func originKey(_ input: SequencingInput) -> String { "origin:" + input.files[0].lastPathComponent }

    /// Your own earlier build (level 2) or the lab's delivery (level 1). A hand choice wins;
    /// otherwise the header decides (GenACGT kit card, or @PG commands that ran on a Mac).
    func isPersonal(_ input: SequencingInput, in workspace: SessionWorkspace, session: WGSSession) -> Bool {
        switch session.overrides[Self.originKey(input)] {
        case "personal": return true
        case "lab": return false
        // A CRAM checked against the lab's original BAM holds exactly the lab's reads: the lab's original too.
        case _ where Pipelines.isLabCopy(input.files[0]): return false
        // The lab's FASTQ pair packed as an unaligned CRAM and checked to unpack to the same text.
        case _ where Pipelines.packedFASTQ(input.files[0]) != nil: return false
        // A Y and MT cut of a genome is someone's own (WGS Extract's _chrYM.bam, GenACGT's YFull cut): labs send the genome.
        case _ where input.isAlignment && HaploRank.isYMTCut(input.files[0]): return true
        // A FASTQ written back out of a BAM (no sequencer comment in its read names) is someone's own, not the lab's.
        default: return input.isAlignment ? workspace.bamForensics(input)?.isPersonalBuild == true
                                          : workspace.fastqForensics(input)?.unpackedFromAlignment == true
        }
    }

    func setOrigin(_ input: SequencingInput, personal: Bool, for id: UUID) {
        setOrigin(of: input.files[0], personal: personal, for: id)
    }

    /// The same for any file in Source, an index (x.bam.bai) included.
    func setOrigin(of file: URL, personal: Bool, for id: UUID) {
        note(.edit, "\(file.lastPathComponent) marked \(personal ? "Yours" : "Original")", session: id)
        perform { try vault.setOverride(id, key: "origin:" + file.lastPathComponent, value: personal ? "personal" : "lab") }
        reload()
    }

    /// An index in Source: the lab's (it came with the BAM) unless its file is yours, or GenACGT built it (an Index run of its file that
    /// finished after the index was last written) or it was marked by hand.
    func indexIsLab(_ index: URL, of target: URL, in workspace: SessionWorkspace, session: WGSSession) -> Bool {
        switch session.overrides["origin:" + index.lastPathComponent] {
        case "personal": return false
        case "lab": return true
        default:
            // The index of your own build (a CRAM you made) is yours too: the lab never saw that file.
            if let input = workspace.inputs.first(where: { $0.files.contains(target) }), isPersonal(input, in: workspace, session: session) { return false }
            let written = (try? index.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return !workspace.runs.contains { run in
                run.kind == .index && run.status == .succeeded && run.title == "Index \(target.lastPathComponent)"
                    && run.startedAt <= written.addingTimeInterval(60)
            }
        }
    }

    /// Every BAM and CRAM of the session: GenACGT's builds first (T2T, 37, lab-converted), then the Reads folder.
    func alignedSources(_ workspace: SessionWorkspace, session: WGSSession) -> [AlignedSource] {
        var result: [AlignedSource] = []
        for stage in [ArtifactStage.bamT2T, .bam37, .bamLab, .cram] {
            for artifact in workspace.liveArtifacts(stage) {
                // One row per file that is there: a record whose file went (to the Trash, or replaced by its CRAM) or a second record
                // of the same path is no source (10 December 2026: Make FASTQ listed each BAM twice with only the CRAM in Source).
                guard !result.contains(where: { $0.url == artifact.url }), FileManager.default.fileExists(atPath: artifact.path) else { continue }
                // The reference its header names first (a record's assembly may be a label no FASTA carries: "GRCh37-hg19"), then its assembly's.
                let forensics = workspace.outputForensics[artifact.path]
                let reference = forensics.flatMap { workspace.reference(matching: $0) }?.fasta
                    ?? workspace.references.first { Self.assemblyLabel($0) == artifact.assembly || $0.assembly?.rawValue == artifact.assembly }?.fasta
                result.append(AlignedSource(url: artifact.url, size: artifact.size, forensics: forensics,
                                            reference: reference, coverage: artifact.coverage, assembly: artifact.assembly,
                                            origin: artifact.shortTitle, embedsReference: workspace.cramEmbeds[artifact.url.path] == true))
            }
        }
        for input in workspace.alignedInputs where !result.contains(where: { $0.url == input.files[0] }) {
            let f = workspace.bamForensics(input)
            let assembly = f.map { $0.identity.isHg19 ? "hg19" : $0.identity.build?.rawValue ?? "unknown" } ?? "unknown"
            let personal = isPersonal(input, in: workspace, session: session)
            result.append(AlignedSource(url: input.files[0], size: input.size, forensics: f,
                                        reference: f.flatMap { workspace.reference(matching: $0) }?.fasta, coverage: nil, assembly: assembly,
                                        origin: (personal ? "Your " : "Lab’s ") + (input.kind == .cram ? "CRAM" : "BAM"),
                                        embedsReference: workspace.cramEmbeds[input.files[0].path] == true))
        }
        return result
    }

    /// The BAMs and CRAMs of the open session a Y and MT cut can come from, T2T first.
    var yfullSources: [AlignedSource] {
        guard let session = selectedSession, let workspace else { return [] }
        return alignedSources(workspace, session: session).sorted { $0.isT2T && !$1.isT2T }
    }

    /// From the menu: the lab's file first for FASTQ (the original reads), T2T first for YFull.
    func startUnalignFromMenu() {
        guard let session = selectedSession, let workspace else { return }
        let sources = alignedSources(workspace, session: session)
        guard let source = sources.first(where: { $0.origin.hasPrefix("Lab") }) ?? sources.first else {
            errorMessage = "No BAM or CRAM in this session yet."
            return
        }
        startUnalign(source)
    }

    /// Run › YFull › Haplogroup Cut: the file YFull takes is cut from T2T only (26 November 2026, the person's rule: a cut
    /// of another build reads a shorter Y line). The candidates aligned with bwa-mem4 first (T2T-hg), else a whole T2T.
    var haplogroupCutSource: AlignedSource? {
        let t2t = yfullSources.filter(\.isT2T)
        return t2t.first { $0.assembly.hasSuffix("-hg") } ?? t2t.first { !AssemblyPart.isPart($0.assembly) } ?? t2t.first
    }

    func startHaplogroupCut() {
        guard let source = haplogroupCutSource else {
            errorMessage = "There is no T2T BAM to cut from yet. Pick Haplogroup from T2T, then Align Haplogroup with bwa-mem4 (Run › Haplogroups)."
            return
        }
        startYFull(source)
    }

    func startYFullFromMenu() {
        guard let session = selectedSession, let workspace else { return }
        guard let source = alignedSources(workspace, session: session).sorted(by: { $0.isT2T && !$1.isT2T }).first else {
            // Only FASTQ: build the way there (candidates → T2T) and cut at the end.
            if !fastqLanes(workspace).isEmpty { startYFullChain(); return }
            errorMessage = "No BAM, CRAM, or FASTQ in this session: nothing to cut Y and MT from."
            return
        }
        startYFull(source)
    }

    /// BAM or CRAM back to paired FASTQ.
    func startUnalign(_ source: AlignedSource) {
        // collate writes every read once more into Temp (a CRAM's reads take about three times its size). In parts the collate pieces
        // (1.5 times the BAM) shrink as the parts' FASTQ (0.9 times) grows, and the parts are joined after they are gone: measured peak
        // 1.8 times the BAM's size, within the 2 times a single pipe is given.
        let parts = unpackParts(of: .bam(source.url, size: source.size))
        guard let (session, _, folders0, tools) = runContextForSources() else { return }
        if source.waitsForReference {
            offerReference(for: source) { [weak self] in self?.startUnalign($0) }
            return
        }
        // The lab's file has no record to say its coverage: its statistics do, else the kit card (the FASTQ was named NAx).
        let card = kitCard(for: session)
        let kit = kit(for: session), coverage = coverage(of: source) ?? card.coverage
        // A FASTQ of this name from an earlier run is replaced, which the person confirms; its room counts as free when it is on the work's disk.
        let earlier = Pipelines.fastqOutputs(kit: kit, coverage: coverage, folders: folders0).filter { FileManager.default.fileExists(atPath: $0.path) }
        let earlierSize = earlier.map(InputScanner.size).reduce(0, +)
        if !earlier.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the FASTQ made before?"
            alert.informativeText = "\(earlier.map(\.lastPathComponent).joined(separator: ", ")) (\(earlierSize.formatted(.byteCount(style: .file)))) are in \(earlier[0].deletingLastPathComponent().path). "
                + "They are deleted when the run starts and written again from \(source.url.lastPathComponent), which frees their room for the run."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard answersFirstButton(alert) else { return }
        }
        let need = source.size * (source.url.isCRAM ? 3 : 2)
        let sameDisk = DiskRoom.sameDisk(folders0.scratch, earlier.first ?? folders0.results)
        guard let folders = roomForWork(sameDisk ? max(0, need - earlierSize) : need, in: folders0, session: session) else { return }
        runs.start(Pipelines.bamToFASTQ(source.url, size: source.size, reference: source.reference, card: card, kit: kit, coverage: coverage,
                                        folders: folders, plan: hardware.plan, tools: tools, parts: parts,
                                        unplacedShare: unplacedShare(of: .bam(source.url, size: source.size)), replacing: earlier), session: session.id) { [weak self] status in
            // The genome downloaded only to read the lab's CRAM is not needed once its reads are FASTQ.
            guard status == .succeeded, source.url.isCRAM, let reference = source.reference else { return }
            self?.releaseReadingReference(reference, after: source.url, session: session.id)
        }
    }

    /// Y and MT as a small BAM for YFull.
    func startYFull(_ source: AlignedSource) {
        guard let (session, _, folders, tools) = runContextForSources() else { return }
        // A file just made (the last step of a chain) may not have its header read yet: read it now, off the main thread.
        guard let contigs = source.forensics?.contigs else {
            Task {
                let header = await Task.detached {
                    ForensicsReader.output(tools.samtools, ["view", "-H"] + (source.reference.map { ["--reference", $0.path] } ?? []) + [source.url.path],
                                           environment: tools.environment, limit: 64 << 20).text
                }.value
                let contigs = SAMHeaderParser.contigs(header)
                guard !contigs.isEmpty else {
                    errorMessage = "\(source.url.lastPathComponent): its header could not be read, so Y and MT can't be found in it."
                    return
                }
                var known = source
                known.forensics = nil
                cutYMT(known, contigs: contigs, session: session, folders: folders, tools: tools)
            }
            return
        }
        cutYMT(source, contigs: contigs, session: session, folders: folders, tools: tools)
    }

    private func cutYMT(_ source: AlignedSource, contigs: [Contig], session: WGSSession, folders: RunFolders, tools: ToolSet) {
        guard !Pipelines.yfullRegions(contigs).isEmpty else {
            errorMessage = "\(source.url.lastPathComponent) has no Y or MT chromosome in its header."
            return
        }
        if source.waitsForReference {
            offerReference(for: source) { [weak self] in
                self?.cutYMT($0, contigs: contigs, session: session, folders: folders, tools: tools)
            }
            return
        }
        // A lab file has no record to say its coverage: its statistics do, else the kit card (the cut was named NAx).
        runs.start(Pipelines.yfullCut(source.url, contigs: contigs, assembly: source.assembly, reference: source.reference,
                                      kit: kit(for: session), coverage: coverage(of: source) ?? kitCard(for: session).coverage,
                                      folders: folders, plan: hardware.plan, tools: tools), session: session.id)
    }
}

/// Where a build reads its reads from. Any source can feed any target:
/// FASTQ straight to T2T with bwa-mem4, a CRAM realigned to GRCh37, candidates to T2T.
struct BuildInput: Identifiable {
    var id: String
    var title: String
    var source: Pipelines.AlignSource
    /// The FASTA a CRAM source needs.
    var reference: URL?
    /// The CRAM carries its reference (`AlignedSource.embedsReference`): it is read with no FASTA.
    var embedsReference = false
    /// A CRAM that can't be read yet: its FASTA is not here and it carries none.
    var needsReference: Bool { if case .bam(let url, _) = source { url.isCRAM && reference == nil && !embedsReference } else { false } }
    var isCandidates = false
    /// Why a person might choose it, or why not: shown under the choice.
    var note: String?
    var isRecommended = false
}

extension AppModel {
    /// A build that waits for its genome or its aligner's index, kept in defaults builds.waiting so a quit meanwhile does
    /// not lose it (25 November 2026: a restart while GRCh38 came left the person waiting on nothing). The kit's next
    /// opening starts it again (`resumeWaitingBuild`), which goes on waiting or starts it.
    static let waitingBuildKey = "builds.waiting"

    func noteWaitingBuild(_ target: BuildTarget, from input: BuildInput, engine: AlignerEngine?, asBAM: Bool, session: UUID) {
        guard !Store.isOverridden else { return }
        UserDefaults.standard.set(["session": session.uuidString, "target": target.name, "input": input.id, "engine": engine?.rawValue ?? "", "format": asBAM ? "bam" : "cram"], forKey: Self.waitingBuildKey)
    }

    /// That kit's build waits no more. Another kit's note stays: one place holds the last build that waited.
    func clearWaitingBuild(of session: UUID) {
        guard (UserDefaults.standard.dictionary(forKey: Self.waitingBuildKey) as? [String: String])?["session"] == session.uuidString else { return }
        UserDefaults.standard.removeObject(forKey: Self.waitingBuildKey)
    }

    /// The build that waited when GenACGT quit, started again once its kit is open: it waits for what is still coming, or
    /// runs. Once per launch; an input no longer in Source drops it.
    func resumeWaitingBuild(_ workspace: SessionWorkspace, session: WGSSession) {
        guard !Store.isOverridden, !resumedWaitingBuild,
              let saved = UserDefaults.standard.dictionary(forKey: Self.waitingBuildKey) as? [String: String],
              saved["session"] == session.id.uuidString, let name = saved["target"] else { return }
        // A run going (the kit's index, a statistics read) is waited out: asked again after the next analysis step.
        guard !runs.isBusy else { IndexDownloader.trace("waiting build \(name): a run is going, asked again later"); return }
        resumedWaitingBuild = true
        guard let target = BuildTarget(name: name), let id = saved["input"], let input = Self.sameInput(id, in: buildInputs(workspace, session: session)) else {
            IndexDownloader.trace("waiting build \(name): its source \(saved["input"] ?? "?") is not in Source, dropped")
            clearWaitingBuild(of: session.id)
            return
        }
        AppModel.log.notice("Starting again the build that waited: \(name, privacy: .public)")
        IndexDownloader.trace("waiting build \(name): started again")
        startBuild(target, from: input, engine: saved["engine"].flatMap { AlignerEngine(rawValue: $0) }, asBAM: saved["format"] == "bam")
    }

    /// A build input found again by its id, or, for a BAM or CRAM (whose id is its path), by its file name when the file
    /// moved meanwhile: the lab's CRAM put in the kit's folder while GRCh38 downloaded dropped the build waiting for it
    /// (13 December 2026, #10).
    static func sameInput(_ id: String, in inputs: [BuildInput]) -> BuildInput? {
        if let same = inputs.first(where: { $0.id == id }) { return same }
        guard id.hasPrefix("/") else { return nil }
        let name = (id as NSString).lastPathComponent
        let named = inputs.filter { if case .bam(let url, _) = $0.source { url.lastPathComponent == name } else { false } }
        return named.count == 1 ? named[0] : nil
    }

    /// The input a build chosen earlier names, as the kit's files are now (a download's callback starts it minutes later).
    func currentInput(_ input: BuildInput) -> BuildInput {
        guard let workspace, let session = selectedSession, workspace.sessionID == session.id else { return input }
        return Self.sameInput(input.id, in: buildInputs(workspace, session: session)) ?? input
    }

    enum BuildTarget: Hashable {
        case grch37, grch38, t2t
        /// "T2T", "GRCh38": the build as a run names it.
        var runName: String {
            switch self { case .grch37: "GRCh37"; case .grch38: "GRCh38"; case .t2t: "T2T"; case .own: "own reference" }
        }
        /// A FASTA the person put in the Reference folder themselves, by its path: Build CRAM offers it beside GRCh37, GRCh38,
        /// and T2T when none of those rows uses it (a second GRCh38, a build GenACGT doesn't know).
        case own(String)

        /// As a waiting build and a cut-off one keep it.
        var name: String {
            switch self { case .grch37: "grch37"; case .grch38: "grch38"; case .t2t: "t2t"; case .own(let path): "own:" + path }
        }
        init?(name: String) {
            switch name {
            case "grch37": self = .grch37
            case "grch38": self = .grch38
            case "t2t": self = .t2t
            default:
                guard name.hasPrefix("own:") else { return nil }
                self = .own(String(name.dropFirst(4)))
            }
        }
    }

    /// The aligner a whole build to this target runs: the one named, when this Mac can run it, else GenACGT's pick.
    private func aligner(for target: BuildTarget, named chosen: AlignerEngine?) -> AlignerEngine {
        let build: GenomeBuild? = switch target {
        case .grch37: .grch37
        case .grch38: .grch38
        case .t2t: .t2t
        case .own(let path): workspace?.references.first { $0.fasta.path == path }?.assembly
        }
        return chosen.flatMap { pick in alignerOptions(for: build).first { $0.engine == pick && $0.isAvailable }?.engine } ?? engine(for: build)
    }

    /// Every source of reads in the session: FASTQ (whole genome), FASTQ-hg (candidates), then each BAM and CRAM.
    func buildInputs(_ workspace: SessionWorkspace, session: WGSSession) -> [BuildInput] {
        var result: [BuildInput] = []
        let lanes = fastqLanes(workspace)
        let labLanes = labFASTQLanes(workspace)
        let hasBAM = !alignedSources(workspace, session: session).isEmpty
        if let joined = workspace.latest(.fastq), labLanes.count > 1 {
            // The lab sent several lanes and a joined pair was made: both are offered, the lanes first.
            let lanesSize = labLanes.map(\.input.size).reduce(0, +)
            result.append(BuildInput(id: "fastq", title: "Lab’s \(labLanes.count) lanes · \(lanesSize.formatted(.byteCount(style: .file))) · recommended", source: .fastq(labLanes),
                                     note: "Recommended: read as they are, and each lane keeps its own read group in the BAM.",
                                     isRecommended: true))
            let pair = joined.fastqLane(name: joined.url.lastPathComponent)
            result.append(BuildInput(id: "fastq-joined", title: "Joined pair · \(pair.input.size.formatted(.byteCount(style: .file)))", source: .fastq([pair]),
                                     note: "The same reads, with no read groups by lane in the BAM."))
        } else if !lanes.isEmpty {
            let size = lanes.map(\.input.size).reduce(0, +)
            let made = workspace.latest(.fastq) != nil
            result.append(BuildInput(id: "fastq", title: "\(made ? "FASTQ" : "Lab’s FASTQ") · whole genome · \(size.formatted(.byteCount(style: .file)))" + (hasBAM ? " · recommended" : ""),
                                     source: .fastq(lanes),
                                     note: hasBAM ? "Recommended: the sequencer’s own output, with nothing to unpack first." : nil,
                                     isRecommended: true))
        }
        if let fastq = workspace.latest(.fastqHG) {
            let lane = fastq.fastqLane(name: "FASTQ-hg")
            result.append(BuildInput(id: "candidates", title: "FASTQ-hg · candidates for haplogroup data", source: .fastq([lane]), isCandidates: true))
        }
        for aligned in alignedSources(workspace, session: session) {
            result.append(BuildInput(id: aligned.id, title: "\(aligned.title) · realign", source: .bam(aligned.url, size: aligned.size),
                                     reference: aligned.url.isCRAM ? aligned.reference : nil, embedsReference: aligned.embedsReference,
                                     note: lanes.isEmpty
                                         ? "The lab’s reads are unpacked first, then aligned again. For more than one build, choose Make FASTQ… first and build from that: the unpacking is paid for once."
                                         : "The lab’s reads are unpacked first, then aligned again: slower than from FASTQ."))
        }
        return result
    }

    /// What a whole genome is built from when no one chose: the kit's FASTQ, else the lab's whole-genome file.
    func wholeInput(_ workspace: SessionWorkspace, session: WGSSession) -> BuildInput? {
        let inputs = buildInputs(workspace, session: session).filter { !$0.isCandidates }
        return inputs.first { $0.id == "fastq" } ?? inputs.first
    }

    /// A whole genome built from the kit's FASTQ (else the lab's whole-genome file): what coverage, sex, and exports need.
    /// Coverage's "Needs BAM" menu and Run › Build GRCh37 / GRCh38 / T2T.
    func buildWholeGenome(_ target: BuildTarget, asBAM: Bool = false) {
        guard let workspace, let session = selectedSession, !runs.isRunning else { return }
        guard let input = wholeInput(workspace, session: session) else {
            errorMessage = "There are no FASTQ files or whole-genome BAM in Source to build from."
            return
        }
        startBuild(target, from: input, asBAM: asBAM)
    }

    /// "~30 min" for a whole-genome build to this target on this Mac (its own runs first, then shipped ones, else rough numbers).
    func wholeGenomeTime(_ target: BuildTarget) -> String? {
        guard let workspace else { return nil }
        let build: GenomeBuild? = switch target { case .t2t: .t2t; case .grch38: .grch38; case .grch37: .grch37; case .own: nil }
        guard let estimate = buildTime(target: build, source: buildSource(workspace)) else { return nil }
        let minutes = Int((estimate.seconds / 60).rounded())
        return minutes < 90 ? "~\(max(1, (minutes + 4) / 5 * 5)) min" : String(format: "~%.1f h", estimate.seconds / 3600).replacingOccurrences(of: ".0 h", with: " h")
    }

    /// Whether this copy writes a build as a CRAM straight away, with no BAM first (it has `genacgt-bins`).
    nonisolated static let buildsCRAM = SortBins.locate() != nil

    /// Builds the target from the chosen source with the aligner chosen for that build (`engine(for:)`: the Build sheet's
    /// choice, else GenACGT's pick: minibwa), or with `engine` when the sheet names one. The build is a CRAM, or a BAM with
    /// `asBAM` (⌥ held at the sheet's button; the person's choice, 23 December 2026).
    func startBuild(_ target: BuildTarget, from input: BuildInput, engine chosen: AlignerEngine? = nil, asBAM: Bool = false, buildIndexHere: Bool = false) {
        // The same build cut off before goes on from what it had aligned (`CarryOn`).
        let words = selectedSession.map { CarryOn.Words(session: $0.id, target: target.name, input: input.id, engine: aligner(for: target, named: chosen).rawValue, format: asBAM ? "bam" : "cram") }
        let cut = input.isCandidates || runs.isRunning ? nil : words.flatMap(takeUpCutOff)
        guard let (session, workspace, folders, tools) = runContextForSources(work: wholeBuildWork(input.source), output: wholeBuildOutput(input.source, asBAM: asBAM),
                                                                              what: "the whole-genome \(target.runName) build", goingOn: cut) else {
            IndexDownloader.trace("build: refused before it started (no room, or no kit open)")
            return
        }
        let reference: ReferenceStatus
        switch target {
        case .grch37, .grch38:
            let build: GenomeBuild = target == .grch37 ? .grch37 : .grch38
            guard let chosen = mainReference(for: build, engine: chosen ?? engine(for: build)) else {
                noteWaitingBuild(target, from: input, engine: chosen, asBAM: asBAM, session: session.id)
                offerReferenceDownload(build, why: "Building \(build.short)", startNow: true) { [weak self] in guard let self else { return }; self.startBuild(target, from: self.currentInput(input), engine: chosen, asBAM: asBAM) }
                return
            }
            reference = chosen
        case .t2t:
            guard let t2t = mainReference(for: .t2t, engine: chosen ?? engine(for: .t2t)) else {
                noteWaitingBuild(target, from: input, engine: chosen, asBAM: asBAM, session: session.id)
                offerReferenceDownload(.t2t, why: "Building T2T", startNow: true) { [weak self] in guard let self else { return }; self.startBuild(target, from: self.currentInput(input), engine: chosen, asBAM: asBAM) }
                return
            }
            reference = t2t
        case .own(let path):
            guard let own = workspace.references.first(where: { $0.fasta.path == path }) else {
                errorMessage = "\((path as NSString).lastPathComponent) is no longer in the Reference Genome folder."
                return
            }
            reference = own
        }
        if case .bam(let url, _) = input.source, input.needsReference {
            // The CRAM's own reference: its header's build, from the sources the page lists.
            guard let source = alignedSources(workspace, session: session).first(where: { $0.url == url }) else {
                IndexDownloader.trace("build \(target.runName): its source \(url.path) is not in Source")
                errorMessage = "\(url.lastPathComponent) is no longer where the build was asked for. Choose \(MakeSheet.bam.task)… again."
                clearWaitingBuild(of: session.id)
                return
            }
            offerReference(for: source) { [weak self] _ in guard let self else { return }; self.startBuild(target, from: self.currentInput(input), engine: chosen, asBAM: asBAM) }
            return
        }
        // The person's own FASTA builds as its build (T2T to BAM-T2T); one of a build GenACGT doesn't know is named Own.
        var ownFASTA: URL? = nil
        if case .own = target { ownFASTA = reference.fasta }
        let isT2T = target == .t2t || (ownFASTA != nil && reference.assembly == .t2t)
        // A named aligner still has to be one this Mac can run for this build.
        let engine = aligner(for: target, named: chosen)
        guard tools.has(engine) else {
            errorMessage = "\(engine.title) is not bundled with this copy of GenACGT."
            return
        }
        // The aligner's index not built yet, and GenACGT's list has it for this very FASTA: downloaded in minutes; the build then
        // starts. A minibwa index that did not come is built by the run.
        let hasIndex = engine == .minibwa ? reference.hasMinibwaIndex : reference.hasMem4Index
        if !buildIndexHere, !hasIndex, let entry = indexDownloads.entry(for: reference, engine: engine), entry.isPublished {
            // The build asked for it: it is downloaded at once (minutes, in place of half an hour or more of building here),
            // and the build starts when it is in place. A failed download says why in References; the run then builds it.
            indexDownloads.start(entry, for: reference.fasta) { [weak self] outcome in
                // Stopped by the person: the build waits for them too (going on would start the download again).
                guard outcome != .stopped else { return }
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshWorkspace()
                    await self.goOn(in: session.id) {
                        self.startBuild(target, from: self.currentInput(input), engine: chosen, asBAM: asBAM, buildIndexHere: outcome == .failed)
                    }
                }
            }
            // Its progress shows in Active (and on the reference's row in Settings › Genomes); the build waits, a quit too.
            noteWaitingBuild(target, from: input, engine: chosen, asBAM: asBAM, session: session.id)
            return
        }
        // Everything is here: the build starts, nothing waits any more.
        clearWaitingBuild(of: session.id)
        let kind: RunKind = isT2T ? .alignT2T : .align
        if blocked(workspace.findings(for: kind, session: session, engine: engine, reference: reference, hasSource: true)) { return }
        let assembly = isT2T ? (input.isCandidates ? "T2T" + AssemblyPart.candidates : "T2T")
            : ownFASTA != nil && reference.assembly == nil ? Self.ownAssembly : Self.assemblyLabel(reference)
        var request = Pipelines.AlignRequest(source: input.source, reference: reference, engine: engine, markDuplicates: markDuplicates,
                                             stage: isT2T ? .bamT2T : .bam37, assembly: assembly, kit: kit(for: session),
                                             headerLines: kitCardLines(for: session),
                                             sourceReference: input.reference)
        request.sourceReads = sourceReads(of: input.source)
        request.sourcePlatform = sourcePlatform(of: input.source, in: workspace)
        applyLabProvenance(to: &request, session: session, workspace: workspace)
        request.unpackParts = unpackParts(of: input.source)
        request.singleReads = hasSingleReads(input.source)
        request.unplacedShare = unplacedShare(of: input.source)
        request.sortBesideAligner = hardware.profile.sortsBesideAligner
        request.writesCRAM = !asBAM && !input.isCandidates
        if !input.isCandidates { (request.carries, request.carryOn) = (words, cut) }
        var plan = Pipelines.align(request, folders: folders, plan: buildPlan(engine: engine, reference: reference),
                                   sortPlan: hardware.plan, tools: tools)
        if let ownFASTA {
            let what = KnownReferences.identify(reference.contigs ?? [])?.title ?? (assembly == Self.ownAssembly ? "a build GenACGT doesn’t know" : assembly)
            plan.notes.append("Built on your own reference \(ownFASTA.lastPathComponent) (\(what)), put in the Reference Genome folder by you.")
        }
        if let cut {
            plan.notes.append("Goes on with the build begun \(cut.record.started.formatted(date: .abbreviated, time: .shortened)) and cut off: \(Self.progress(of: cut).lowercased()).")
        }
        runs.start(plan, session: session.id)
    }

    /// A BAM built on the person's own FASTA of a build GenACGT doesn't know: named so, read as no build.
    static let ownAssembly = "Own"
}

/// A file the session's kit card can be written into.
struct KitCardTarget: Identifiable, Hashable {
    enum Origin { case made, personal, lab }
    /// The record of a file GenACGT made, or the path of an input: stays the same when Lab or Kit ID rename the file.
    var id: String
    var url: URL
    var origin: Origin
    var size: Int64
}

extension AppModel {
    /// Files GenACGT made (BAM, CRAM, YFull, FASTQ: its card in the database), your own earlier builds, and the lab's BAM and CRAM.
    func kitCardTargets(_ workspace: SessionWorkspace, session: WGSSession) -> [KitCardTarget] {
        var result: [KitCardTarget] = []
        for artifact in workspace.artifacts where !artifact.isDeleted {
            switch artifact.stage {
            case .bam37, .bamT2T, .bamLab, .cram, .yfull:
                result.append(KitCardTarget(id: artifact.id.uuidString, url: artifact.url, origin: .made, size: artifact.size))
            case .fastq, .fastqHG:
                // The card is kept with the FASTQ in the database (`KitCard.keep(with:)`).
                result.append(KitCardTarget(id: artifact.id.uuidString + "-card", url: artifact.url, origin: .made, size: 0))
            default: break
            }
        }
        for input in workspace.alignedInputs where !result.contains(where: { $0.url == input.files[0] }) {
            result.append(KitCardTarget(id: input.files[0].path, url: input.files[0],
                                        origin: isPersonal(input, in: workspace, session: session) ? .personal : .lab, size: input.size))
        }
        return result.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Writes the session's current kit card into the chosen files, as a run (BAMs are rewritten).
    func writeKitCard(into targets: [KitCardTarget]) {
        guard !targets.isEmpty, let (session, _, folders, tools) = runContextForSources() else { return }
        let unwritable = targets.filter { !FileManager.default.isWritableFile(atPath: $0.url.path) }
        if !unwritable.isEmpty {
            errorMessage = "GenACGT can’t change \(unwritable.map(\.url.lastPathComponent).formatted(.list(type: .and))): the file or its disk is read-only."
            return
        }
        let workspace = self.workspace?.sessionID == session.id ? self.workspace : nil
        runs.start(Pipelines.writeKitCard(into: targets.map(\.url), card: cardForFiles(session), folders: folders, tools: tools,
                                          madeFiles: Set(targets.filter { $0.origin == .made }.map(\.url)),
                                          labHeaderSource: workspace.flatMap { labHeaderInput($0, session: session)?.input.files.first },
                                          labHeaderLines: keptLabHeader(session.id)),
                   session: session.id)
    }
}

extension AppModel {
    static let addressesKey = "automation.addresses"

    /// genacgt://build?session=<name>&target=grch37|grch38|t2t&from=<part of a file's name>&format=bam: starts a whole-genome build
    /// of that kit from that file, as the Build sheet does (a CRAM without format=bam; the queue, the RAM guard, the phone messages). Only when the person
    /// turned addresses on (defaults automation.addresses, off by default: a link on a page must not start work), only a
    /// build, only for a kit already here, and never while a run goes. Used from a terminal or Shortcuts when away. The run
    /// says so on itself (its history line and its log: `RunController.startsFromAddress`).
    func runAddress(_ url: URL) {
        guard UserDefaults.standard.bool(forKey: Self.addressesKey), url.host == "build" || url.host == "export" || url.host == "yfull" || url.host == "open" || url.host == "fastq",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if url.host == "export" { runExportAddress(value: value); return }
        if url.host == "yfull" { runYFullAddress(value: value); return }
        if url.host == "open" { runOpenAddress(value: value); return }
        if url.host == "fastq" { runFASTQAddress(value: value); return }
        guard let name = value("session"), let session = session(named: name),
              let target: BuildTarget = ["grch37": .grch37, "grch38": .grch38, "t2t": .t2t][value("target")?.lowercased() ?? ""],
              !runs.isBusy else { return }
        selection = .session(session.id)
        let from = value("from")
        Task {
            // The page reads the kit's files first.
            guard await kitPageRead(session), let workspace, let current = selectedSession else { return }
            let inputs = buildInputs(workspace, session: current).filter { !$0.isCandidates }
            // No from: the first source, the one Build CRAM recommends. A FASTQ source is named by its files too.
            let input = from.map { part in inputs.first { input in
                switch input.source {
                case .bam(let url, _): return url.lastPathComponent.contains(part) || input.title.contains(part) || input.id.contains(part)
                case .fastq(let lanes):
                    if lanes.contains(where: { $0.input.files.contains { $0.lastPathComponent.contains(part) } }) { return true }
                    return input.title.contains(part) || input.id.contains(part)
                }
            } } ?? inputs.first
            guard let input else {
                errorMessage = "No source named “\(from ?? "")” in \(session.name) to build from."
                return
            }
            runs.startsFromAddress("build \(target) from \(input.title)")
            startBuild(target, from: input, engine: value("engine").flatMap(AlignerEngine.init(rawValue:)), asBAM: value("format")?.lowercased() == "bam")
        }
    }
}

extension AppModel {
    /// The kit an address names, by its session's name in any case.
    fileprivate func session(named name: String) -> WGSSession? {
        sessions.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// After an address selected a kit: true once its page has read the kit's files (two minutes at most), false when
    /// another kit is open by then.
    fileprivate func kitPageRead(_ session: WGSSession) async -> Bool {
        for _ in 0..<600 {
            if workspace?.sessionID == session.id, workspace?.isLoading == false { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return workspace?.sessionID == session.id
    }

    /// genacgt://open?session=<name>&sheet=fastq|bam|export: opens that kit and, if asked, a Make sheet (to look at one
    /// from a terminal; it starts no run).
    fileprivate func runOpenAddress(value: (String) -> String?) {
        guard let name = value("session"), let session = session(named: name) else { return }
        selection = .session(session.id)
        guard let sheet = value("sheet").flatMap(MakeSheet.init(rawValue:)) else { return }
        Task {
            guard await kitPageRead(session) else { return }
            openMake(sheet)
        }
    }

    /// genacgt://fastq?session=<name>&from=<part of the BAM's or CRAM's name>: the BAM or CRAM back to FASTQ, as Make › Make FASTQ does.
    fileprivate func runFASTQAddress(value: (String) -> String?) {
        guard let name = value("session"), let session = session(named: name),
              !runs.isBusy else { return }
        selection = .session(session.id)
        let from = value("from")
        Task {
            guard await kitPageRead(session), let workspace, let current = selectedSession else { return }
            let sources = alignedSources(workspace, session: current)
            guard let source = sources.first(where: { from.map($0.url.lastPathComponent.contains) ?? true }) else {
                errorMessage = "No BAM or CRAM named “\(from ?? "")” in \(session.name)."
                return
            }
            runs.startsFromAddress("FASTQ from \(source.url.lastPathComponent)")
            startUnalign(source)
        }
    }

    /// genacgt://yfull?session=<name>: the Y and MT cut, as Make › Export's Haplogroup Data does.
    fileprivate func runYFullAddress(value: (String) -> String?) {
        guard let name = value("session"), let session = session(named: name),
              !runs.isBusy else { return }
        selection = .session(session.id)
        Task {
            guard await kitPageRead(session) else { return }
            runs.startsFromAddress("the haplogroup data cut")
            startYFullFromMenu()
        }
    }

    /// genacgt://export?session=<name>&build=grch37|grch38&outputs=23andme,gedmatch,panel,vcf,gvcf&from=<part of the BAM's name>
    /// (the export sheet's run without the sheet, on the 23andMe v5 panel). Same rules as a build address.
    fileprivate func runExportAddress(value: (String) -> String?) {
        let kinds: [String: Pipelines.ExportOutput] = ["23andme": .twentyThreeAndMeV5, "gedmatch": .gedmatch, "panel": .panelVCF,
                                                       "vcf": .genomeVCF, "gvcf": .genomeGVCF]
        let outputs = (value("outputs") ?? "").split(separator: ",").compactMap { kinds[String($0).lowercased()] }
        guard let name = value("session"), let session = session(named: name),
              let build: GenomeBuild = ["grch37": .grch37, "grch38": .grch38][value("build")?.lowercased() ?? ""],
              !outputs.isEmpty, !runs.isBusy else { return }
        selection = .session(session.id)
        let from = value("from")
        Task {
            guard await kitPageRead(session) else { return }
            runs.startsFromAddress("export \(outputs.map(\.rawValue).joined(separator: ", ")) on \(build.short)")
            exportFrom(build, outputs: outputs, file: from)
        }
    }
}
