import Foundation
import GenACGTKit

/// What GenACGT knows about the selected session's files: inputs and their
/// forensics, the reference genomes, the files it made, and run history.
@Observable
final class SessionWorkspace {
    let sessionID: UUID
    private(set) var inputs: [SequencingInput] = [] { didSet { forgetDerived() } }
    /// Folders inside Source holding another kit's files (by the kit ID their BAM or CRAM names): left out of `inputs`.
    private(set) var foreignFolders: [URL: String] = [:]
    /// Several people's kits lying loose at Source's top (twenty CRAMs of a project): empty unless two or more kit IDs are
    /// named there. While it holds kits the folder is no kit: nothing is analysed, tucked, or stored on the card (`KitSplit`).
    private(set) var looseKits: [KitSplit.Kit] = []
    /// The reads at Source's top no kit could be told for, beside `looseKits`.
    private(set) var looseUnknown: [URL] = []
    /// ZIPs in Source that hold the lab's reads or alignments (FTDNA's 0026.bam.zip, Dante's GFX…_fastqs.zip), with what they
    /// hold: GenACGT reads none of it until it is unpacked, which Problems offers.
    private(set) var packedReads: [URL: LabArchive] = [:]
    private(set) var forensics: [String: InputForensics] = [:] { didSet { forgetDerived() } }
    /// The size each input had when its forensics were read: a file that changed is read again.
    private var forensicsSizes: [String: Int64] = [:]
    /// Every FASTA in the Reference folder (GRCh37, T2T, …), largest first.
    private(set) var references: [ReferenceStatus] = [] { didSet { forgetDerived() } }
    private(set) var runs: [RunRecord] = []
    private(set) var artifacts: [ArtifactRecord] = [] { didSet { forgetDerived() } }
    private(set) var isLoading = false
    /// Forensics of BAMs GenACGT made, by path.
    private(set) var outputForensics: [String: BAMForensics] = [:] { didSet { forgetDerived() } }
    /// The size and date each made file had when its header was read: a BAM built again under the same name (another
    /// aligner, the same coverage) is read again, or the page went on naming the aligner of the file it replaced.
    private var outputStamps: [String: String] = [:]

    private static func stamp(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? 0)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }
    /// BAM and CRAM files in the kit's Results with no record (a Y and MT cut for YFull made by hand): read for
    /// statistics and haplogroups like GenACGT's own, by their headers.
    private(set) var unrecordedAlignments: [URL] = [] { didSet { forgetDerived() } }
    /// The lab's own BAM or CRAM lying in one of the kit's GenACGT folders (moved there by hand, or by an older GenACGT):
    /// whose a file is comes from what it holds, not from the folder it lies in (16 December 2026, the person's rule: the
    /// lab's header, no GenACGT naming, no build of anyone's own, no Y and MT cut), so it is one of the kit's inputs, read
    /// where it is, the lab's original.
    private(set) var labFilesInResults: [URL] = [] { didSet { forgetDerived() } }
    /// R1 + R2 read estimates per FASTQ input, for alignment progress.
    private(set) var readEstimates: [String: Int] = [:] { didSet { forgetDerived() } }
    /// What the sequencing centre's own files say about each FASTQ lane, by input (`SequencingDelivery`).
    private(set) var lanes: [String: LaneRecord] = [:] { didSet { forgetDerived() } }
    /// The lab's own text report for this kit when one lies in Source or beside it (`LabReport`).
    private(set) var labReport: LabReport? { didSet { forgetDerived() } }
    /// Chip raw data in Source (23andMe, AncestryDNA, MyHeritage, FTDNA, Genotek), and what each says.
    private(set) var chips: [ChipTest.File] = []
    /// The lab's VCF of the whole genome in Source (on GRCh37 or GRCh38): what health reads before any build of yours.
    private(set) var labGenomeVCF: LabGenomeVCF?
    private(set) var chipSummaries: [String: ChipTest.Summary] = [:]

    /// A session of a chip test only: no reads, so no coverage, builds, or BAM statistics.
    var isChipSession: Bool { inputs.isEmpty && !chips.isEmpty }

    /// FTDNA's Big Y VCF in Source (its free download, variants.vcf) and the bases its regions.bed passed.
    private(set) var bigYVCF: URL?
    private(set) var bigYRegionBases: Int?
    /// FTDNA's Big Y VCF with no BAM (the BAM is sold apart): the Y is read from the VCF; no reads, so nothing to build.
    var isBigYVCFSession: Bool { inputs.isEmpty && chips.isEmpty && bigYVCF != nil }

    /// The chip file the session reads from: the one called best (a VCF of the lab's own before a converted copy).
    var chip: (file: ChipTest.File, summary: ChipTest.Summary)? {
        chips.compactMap { file in chipSummaries[file.path].map { (file, $0) } }
            .max { ($0.1.mt?.quality ?? 0, $0.1.callRate) < ($1.1.mt?.quality ?? 0, $1.1.callRate) }
    }

    /// FTDNA's Big Y VCF in Source or a folder in it, with the bases its regions.bed beside it passed.
    nonisolated private static func findBigYVCF(in folder: URL) -> (URL, Int?)? {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        while let url = files.nextObject() as? URL {
            if files.level > 3 || InputScanner.isResultsFolderName(url.lastPathComponent) { files.skipDescendants(); continue }
            guard BigYVCF.isBigY(url) else { continue }
            let bed = url.deletingLastPathComponent().appending(path: "regions.bed")
            return (url, (try? String(contentsOf: bed, encoding: .utf8)).map(BigYVCF.regionBases))
        }
        return nil
    }

    init(sessionID: UUID) {
        self.sessionID = sessionID
    }

    var fastqInputs: [SequencingInput] { inputs.filter(\.isFASTQ) }
    /// BAMs and CRAMs with an alignment: an unaligned one (the lab's FASTQ packed) is reads, not a genome to measure or index.
    var alignedInputs: [SequencingInput] { inputs.filter { $0.isAlignment && bamForensics($0)?.isUnaligned != true } }

    /// Sorted and indexed: a lab file's (from its header) or a BAM/CRAM GenACGT made (its header when read). Reads no
    /// index: an older one's fit was read when the session loaded (`indexFits`).
    func fileStatus(_ url: URL) -> AlignmentFileStatus? {
        guard ["bam", "cram"].contains(url.pathExtension.lowercased()) else { return nil }
        let sortOrder = inputs.first { $0.files.first == url }.flatMap(bamForensics)?.sortOrder ?? outputForensics[url.path]?.sortOrder
        return sortOrder.map { AlignmentFileStatus.of(url, sortOrder: $0, fits: indexFits[url.path]) }
    }

    /// Whether an index older than its file describes it, by the file's path (read off the main thread at load).
    private(set) var indexFits: [String: Bool] = [:]
    /// Whether a CRAM decodes with no FASTA of its own (its reference is embedded): read when the session loads (`CRAMEmbedding`).
    private(set) var cramEmbeds: [String: Bool] = [:]

    /// The kit's 23andMe and GEDmatch files an export run made by an older rule (`ExportSummary.isOlderRule`: a SNP where an
    /// indel starts read "--"; the chip converter's, made with no run, never had it), from their summaries in the database;
    /// read when the records are, so a view asks no database.
    private(set) var olderChipExports: [URL] = []

    private func readExportRules() {
        let suffixes = Pipelines.ExportOutput.allCases.filter { $0.microarray != nil }.map(\.fileExtension)
        olderChipExports = artifacts.filter { record in
            !record.isDeleted && record.stage == .export && record.runID != nil && suffixes.contains { record.path.hasSuffix($0) }
                && FileManager.default.fileExists(atPath: record.path)
        }.map(\.url).filter { file in
            FileResults.read("export", for: file).flatMap { try? JSONDecoder().decode(ExportSummary.self, from: $0) }?.isOlderRule ?? false
        }
    }

    func bamForensics(_ input: SequencingInput) -> BAMForensics? {
        if case .bam(let f) = forensics[input.id] { f } else { nil }
    }

    func fastqForensics(_ input: SequencingInput) -> FASTQForensics? {
        if case .fastq(let f) = forensics[input.id] { f } else { nil }
    }

    /// Facts about the kit from every source, best first: a GenACGT card in a BAM header,
    /// the lab's BAM/CRAM header, then the FASTQ lanes; the stored card fills gaps.
    func kitCard(stored: KitCard?) -> KitCard {
        if stored == nil, let filesCard { return filesCard }
        let card = makeKitCard(stored: stored)
        if stored == nil { filesCard = card }
        return card
    }

    /// What the files alone say (`kitCard(stored: nil)`), kept until the inputs, their headers, the records, or the lab's
    /// files change: the kit's page asks for it at every redraw, and each time it parsed every made file's embedded card
    /// and read the FASTQ cards from the database.
    @ObservationIgnored private var filesCard: KitCard?

    /// The files statistics, haplogroups, and health read (`StatsSource.all`), and the FASTA each header names: asked for
    /// at every redraw of the kit's page, each time sorting the files and comparing every header's contigs with every
    /// FASTA's (3,366 of hs38DH's). Kept until what they come from changes.
    @ObservationIgnored private var sourcesCache: [StatsSource]?
    @ObservationIgnored private var matchCache: [Int: ReferenceStatus?] = [:]

    private func forgetDerived() {
        filesCard = nil
        sourcesCache = nil
        matchCache.removeAll()
    }

    var statsSources: [StatsSource] {
        if let sourcesCache { return sourcesCache }
        let sources = StatsSource.collect(self)
        sourcesCache = sources
        return sources
    }

    private func makeKitCard(stored: KitCard?) -> KitCard {
        var card = KitCard()
        // The lab's own report first: a capture is a capture, and its exact read pairs beat the estimates.
        if let labReport { card.take(report: labReport) }
        for artifact in artifacts where !artifact.isDeleted {
            if let f = outputForensics[artifact.path], let embedded = KitCard.fromHeader(comments: f.comments) { card.merge(embedded.carried) }
            if [.fastq, .fastqHG].contains(artifact.stage), let kept = KitCard.kept(with: artifact.url) { card.merge(kept.carried) }
        }
        if let lab = labBAM {
            card.merge(KitCard.fromBAM(lab.forensics, input: lab.input))
        } else if let made = alignedInputs.sorted(by: { $0.size > $1.size }).lazy.compactMap({ self.bamForensics($0) }).first(where: \.isAppBuild) {
            // Only GenACGT's own build in Source (a kit copied or moved without the lab's file; 22 December 2026, the Wegen test
            // kit named its build Lab_… with no lab): the card the build carries is the kit's, and its carried lines say who
            // touched the reads before (`takeEarlierHands`).
            if let embedded = KitCard.fromHeader(comments: made.comments) { card.merge(embedded.carried) }
            KitCard.takeEarlierHands(made.labHeader, into: &card)
        }
        card.merge(KitCard.fromFASTQ(fastqInputs.map { ($0, fastqForensics($0), readEstimates[$0.id]) }, deliveries: fastqInputs.compactMap { lanes[$0.id] }))
        // The lab's own counts and dates win over what an earlier card (kept with a FASTQ GenACGT made) estimated from file sizes.
        card.take(deliveries: fastqInputs.compactMap { lanes[$0.id] }, of: fastqInputs.count)
        if let stored { card.merge(stored.withoutPlaceholders) }
        // The lab's report names the sequencer when the reads do not (an MGI kit's names say nothing; where they do, they win:
        // brg2's report says NextSeq and its read names NovaSeq X). A FASTQ's file date is when it was downloaded, no sequencing day.
        if let labReport {
            card.add(.instrument, labReport.sequencer, source: "the lab’s report (\(labReport.file))")
            card.facts.removeAll { $0.key == .testDate && $0.source.hasPrefix("file date") }
        }
        return card
    }

    /// A lab FASTQ pair whose mates are out of step, while GenACGT has not written a pair in step yet.
    var pairToFix: SequencingInput? {
        guard latest(.fastq) == nil else { return nil }
        // APP_SNAPSHOT_FIXPAIR=1: snapshots show the Fix Pair button on the sample pair.
        if ProcessInfo.processInfo.environment["APP_SNAPSHOT_FIXPAIR"] != nil, Store.isOverridden { return fastqInputs.first }
        return fastqInputs.first { input in
            input.kind == .fastqPair && (fastqForensics(input)?.problems ?? []).contains { $0.contains(FASTQPairCheck.outOfStep) }
        }
    }

    /// Lanes as the lab sent them: more than one FASTQ pair to join.
    var hasSeveralLanes: Bool { fastqInputs.filter { $0.kind == .fastqPair }.count > 1 }

    /// The lab's own BAM or CRAM, if it sent one.
    /// The lab's whole-genome BAM or CRAM: the biggest one (Dante sends the genome BAM with a small Y and MT cut beside it).
    /// The biggest BAM or CRAM in Source that this app did not make (`BAMForensics.isAppBuild`): its header's build and
    /// aligner are the lab's facts. A build of the app's, under any name it has had, never stands for the lab's file.
    var labBAM: (input: SequencingInput, forensics: BAMForensics)? {
        for input in alignedInputs.sorted(by: { $0.size > $1.size }) {
            if let f = bamForensics(input), !f.isAppBuild { return (input, f) }
        }
        return nil
    }

    /// GRCh37 for BAM-37 and export, T2T for BAM-T2T.
    /// Several FASTAs of one build: the one the aligner can use (no ALT for minibwa, its index ready).
    func reference(for build: GenomeBuild, engine: AlignerEngine? = nil) -> ReferenceStatus? {
        ReferenceGuardian.reference(for: build, among: references, engine: engine)
    }

    /// The FASTA a BAM/CRAM was made with (its @SQ UR, else the same contigs, else the same build).
    func reference(matching forensics: BAMForensics) -> ReferenceStatus? {
        var key = Hasher()
        key.combine(forensics.referencePath)
        key.combine(forensics.isCRAM)
        key.combine(forensics.identity.build)
        for contig in forensics.contigs { key.combine(contig.name); key.combine(contig.length) }
        for (name, md5) in forensics.contigMD5.sorted(by: { $0.key < $1.key }) { key.combine(name); key.combine(md5) }
        let id = key.finalize()
        if let known = matchCache[id] { return known }
        let found = ReferenceGuardian.reference(matching: forensics, among: references)
        // Only a found reference is kept: "none" would stay after the genome arrives (30 November 2026: a CRAM kept "no reference"
        // from before its FASTA's index was read, so its statistics said "no index" for good).
        if found != nil { matchCache[id] = found }
        return found
    }

    /// The FASTA a file is exported with: its own, and for a build GenACGT doesn't know the one the folder shows first. None for
    /// a known build whose genome isn't here: it is downloaded first, whatever other genomes the folder holds.
    func exportReference(_ forensics: BAMForensics) -> ReferenceStatus? {
        reference(matching: forensics) ?? (forensics.identity.build == nil ? reference : nil)
    }

    /// The reference the Guardian shows first: GRCh37, else the largest.
    var reference: ReferenceStatus? { reference(for: .grch37) ?? references.first }

    /// The newest file of a stage that is still on disk.
    func latest(_ stage: ArtifactStage) -> ArtifactRecord? {
        artifacts.first { $0.stage == stage && !$0.isDeleted && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The same, a BAM: a build may be a CRAM already, which nothing archives.
    func latestBAM(_ stage: ArtifactStage) -> ArtifactRecord? {
        artifacts.first { $0.stage == stage && !$0.isDeleted && !$0.url.isCRAM && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The BAMs and CRAMs GenACGT recorded for the kit that are still here.
    var liveArtifactURLs: [URL] {
        artifacts.filter { !$0.isDeleted && ["bam", "cram"].contains($0.url.pathExtension.lowercased()) }.map(\.url)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func liveArtifacts(_ stage: ArtifactStage) -> [ArtifactRecord] {
        artifacts.filter { $0.stage == stage && !$0.isDeleted }
    }

    /// Reads folders and headers. Header reading runs off the main thread.
    func load(session: WGSSession, tools: ToolCatalogModel, vault: SessionVault) async {
        isLoading = true
        defer { isLoading = false }
        reloadRecords(vault: vault)
        adoptFASTQPairs(of: session, vault: vault)
        // Source is walked off the main thread: a kit on an external disk that sleeps, or on a network volume, would
        // hold the window until it answers.
        if let source = session.folders[.input]?.url {
            inputs = await Task.detached { InputScanner.scan(source) }.value
        } else {
            inputs = []
        }
        let samtools = tools.samtools
        let env = tools.environment
        await readUnrecordedAlignments(session: session, samtools: samtools, environment: env)
        loadReferences(session)
        if let folder = session.folders[.input]?.url {
            packedReads = await Task.detached { LabArchive.packedReads(in: folder) }.value
            let bigY = await Task.detached { Self.findBigYVCF(in: folder) }.value
            bigYVCF = bigY?.0
            bigYRegionBases = bigY?.1
            // The lab's text report (brg3.txt for the reads brg3_L00_R1.fq.gz), found by the kit's sample names, in Source or beside it.
            let names = Set(inputs.flatMap(\.files).flatMap { $0.lastPathComponent.split(whereSeparator: { "_.-".contains($0) }).map(String.init) })
            labReport = await Task.detached { LabReport.find(sampleNames: Array(names), in: [folder, folder.deletingLastPathComponent()]) }.value
        } else {
            packedReads = [:]
            bigYVCF = nil
            bigYRegionBases = nil
            labReport = nil
        }
        // Chip raw data, read once per file (kept in the database with the file).
        if let folder = session.folders[.input]?.url {
            // One listing of Source for both: the chips' raw data, and the lab's genome VCF (the biggest that reads as one).
            let (found, genomeVCF) = await Task.detached { () -> ([ChipTest.File], LabGenomeVCF?) in
                let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
                let bySize = items.map { ($0, InputScanner.size($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
                return (items.compactMap(ChipTest.detect), bySize.lazy.compactMap(LabGenomeVCF.read).first)
            }.value
            chips = found
            labGenomeVCF = genomeVCF
            let data = tools.haplogroupData
            // 23andMe v5's GRCh37 panel: the build by position, and which chip it is (read once, only when a chip is read).
            let manifest = tools.chipManifest
            let yfull = YFullData(folder: YFullDownloader.folder)
            let yTree = yfull.isReady ? yfull.version : nil
            var unread: [ChipTest.File] = []
            for file in found where chipSummaries[file.path]?.isCurrent(yTree: yTree) != true {
                if let kept = FileResults.read("chip", for: file.url), let summary = try? JSONDecoder().decode(ChipTest.Summary.self, from: kept), summary.isCurrent(yTree: yTree) {
                    chipSummaries[file.path] = summary
                } else {
                    unread.append(file)
                }
            }
            if let data, !unread.isEmpty {
                // The panel (5 MB packed, 600,000 lines) is unpacked and parsed once for every chip file read here.
                let summaries = await Task.detached { () -> [ChipTest.Summary?] in
                    let panel = manifest.flatMap(Gzip.text(of:)).map { SNPPanel.parse($0, name: "23andMe v5") }
                    let placeY = HaplogroupFinder.chipY(data: data, yfull: yfull)
                    return unread.map { ChipTest.read($0, data: data, panel: panel, placeY: placeY) }
                }.value
                for (file, summary) in zip(unread, summaries) {
                    chipSummaries[file.path] = summary
                    if let summary, let encoded = try? JSONEncoder().encode(summary) { FileResults.write("chip", encoded, for: file.url) }
                }
            }
        }

        let pending = inputs.filter { forensics[$0.id] == nil || forensicsSizes[$0.id] != $0.size }
        for input in pending {
            forensicsSizes[input.id] = input.size
            readEstimates[input.id] = nil
        }
        let reads = pending.map { input in (input.id, Task { await ForensicsReader.read(input, samtools: samtools, environment: env) }) }
        for (id, task) in reads { forensics[id] = await task.value }
        // A CRAM read without its genome gave no reads: read again with the genome when the folder holds it.
        if let samtools {
            for input in pending where input.files[0].isCRAM {
                guard case .bam(var f) = forensics[input.id], (f.reads?.count ?? 0) == 0,
                      let fasta = reference(matching: f)?.fasta,
                      let sample = await ForensicsReader.firstReads(of: input.files[0], reference: fasta, samtools: samtools, environment: env),
                      sample.count > 0 else { continue }
                f.reads = sample
                forensics[input.id] = .bam(f)
            }
        }
        leaveOutOtherKits(root: session.folders[.input]?.url, typedKit: session.kitID)

        for input in fastqInputs where readEstimates[input.id] == nil {
            let files = input.files
            readEstimates[input.id] = await Task.detached { files.compactMap(FASTQSizer.estimateRecords).reduce(0, +) }.value
        }

        // The sequencing centre's own files beside each lane (MGI's report, statistics, and lane lines): read when they are
        // there, kept in the database when not, so the kit's counts and dates outlive the files. Exact counts also
        // replace the estimate that sets a run's progress.
        for input in fastqInputs where lanes[input.id] == nil {
            guard let r1 = input.files.first else { continue }
            let fresh = await Task.detached { SequencingDelivery.lane(for: r1) }.value
            if let fresh {
                lanes[input.id] = fresh
                if let data = try? JSONEncoder().encode(fresh) { FileResults.write("lane", data, for: r1) }
            } else if let kept = FileResults.read("lane", for: r1), let record = try? JSONDecoder().decode(LaneRecord.self, from: kept) {
                lanes[input.id] = record
            }
            if let reads = lanes[input.id]?.reads { readEstimates[input.id] = reads * input.files.count }
        }

        // An index older than its file: whether it is that file's (gzip for a .crai, so not on the main thread).
        // Only files that are here: a recorded file on a disk not connected (a kit on the 4TB) was read again at every refresh,
        // a red samtools line in Activity each time (28 November 2026).
        let alignments = (alignedInputs.map { $0.files[0] } + artifacts.filter { !$0.isDeleted }.map(\.url).filter { ["bam", "cram"].contains($0.pathExtension.lowercased()) })
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        for file in alignments where indexFits[file.path] == nil {
            guard let index = AlignmentFileStatus.olderIndex(of: file) else { continue }
            if let fits = await Task.detached(operation: { AlignmentFileStatus.fits(index, file: file) }).value { indexFits[file.path] = fits }
        }

        // A CRAM that decodes with its reference embedded needs no FASTA (`CRAMEmbedding`): read once per file, off the main thread.
        if let tool = tools.samtools {
            for file in alignments where file.isCRAM && cramEmbeds[file.path] == nil {
                let env = tools.environment
                let decodes = await Task.detached(operation: { CRAMEmbedding.decodesWithoutFASTA(file, samtools: tool, environment: env) }).value
                cramEmbeds[file.path] = decodes
            }
        }

        for artifact in artifacts where !artifact.isDeleted && [.bam37, .bamT2T, .bamLab, .yfull, .cram].contains(artifact.stage)
            && FileManager.default.fileExists(atPath: artifact.path) {
            let stamp = Self.stamp(artifact.url)
            guard outputForensics[artifact.path] == nil || outputStamps[artifact.path] != stamp else { continue }
            let input = SequencingInput(kind: .bam, files: [artifact.url], name: "", size: 0)
            if case .bam(let f) = await ForensicsReader.read(input, samtools: samtools, environment: env) {
                outputForensics[artifact.path] = f
                outputStamps[artifact.path] = stamp
            }
        }
    }

    /// BAM and CRAM files in the kit's Results with no record, read by their headers: the lab's own join the inputs
    /// (`labFilesInResults`), the rest are builds of yours from before the records (`unrecordedAlignments`).
    private func readUnrecordedAlignments(session: WGSSession, samtools: URL?, environment env: [String: String]) async {
        guard let results = session.kitResultsFolder else { unrecordedAlignments = []; labFilesInResults = []; return }
        let known = Set(artifacts.map(\.path) + inputs.flatMap(\.files).map(\.path))
        let found = await Task.detached { () -> [URL] in
            let folders = ((try? FileManager.default.contentsOfDirectory(at: results, includingPropertiesForKeys: [.isDirectoryKey],
                                                                          options: [.skipsHiddenFiles])) ?? [])
            let items = [results] + folders.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !InputScanner.isWorkFolderName($0.lastPathComponent) }
            return items.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [] }
                .filter { ["bam", "cram"].contains($0.pathExtension.lowercased()) && !known.contains($0.path) && !$0.lastPathComponent.contains("_partial") }
                .sorted { $0.path < $1.path }
        }.value
        var lab: [URL] = []
        for file in found {
            let input = InputScanner.classify([file])[0]
            if outputForensics[file.path] == nil, forensics[input.id] == nil || forensicsSizes[input.id] != input.size {
                if case .bam(let f) = await ForensicsReader.read(input, samtools: samtools, environment: env) { outputForensics[file.path] = f }
            }
            guard let f = outputForensics[file.path] else { continue }
            if MadeFile.classify(file.lastPathComponent) == nil, !f.isPersonalBuild, !HaploRank.isYMTCut(file) {
                lab.append(file)
                if forensics[input.id] == nil || forensicsSizes[input.id] != input.size {
                    forensics[input.id] = .bam(f)
                    forensicsSizes[input.id] = input.size
                }
                inputs.append(input)
            }
        }
        labFilesInResults = lab
        unrecordedAlignments = found.filter { outputForensics[$0.path] != nil && !lab.contains($0) }
    }

    /// A folder inside Source whose BAM or CRAM names another kit than the files at Source's top (or the kit ID typed):
    /// another kit downloaded into the wrong place (PersonJ's CRAM in PersonE's folder gave PersonE its kit ID, its
    /// sequencer, and 2.0x). Its files leave this kit; Problems says so.
    private func leaveOutOtherKits(root: URL?, typedKit: String?) {
        guard let root else { foreignFolders = [:]; looseKits = []; looseUnknown = []; return }
        let base = root.standardizedFileURL.path
        func topFolder(_ input: SequencingInput) -> URL? {
            let path = input.files[0].standardizedFileURL.path
            guard path.hasPrefix(base + "/") else { return nil }
            let parts = path.dropFirst(base.count + 1).split(separator: "/")
            return parts.count > 1 ? root.appending(path: String(parts[0]), directoryHint: .isDirectory) : nil
        }
        func kit(_ input: SequencingInput) -> String? {
            bamForensics(input).flatMap { KitCard.fromBAM($0, input: input)[.kitID] }
        }
        let top = inputs.filter { topFolder($0) == nil }
        // Several kits at the top itself: the folder is a project's or a batch's, each person's reads to go into their own.
        let grouped = KitSplit.group(top.map { input in
            (kit: input.isAlignment ? bamForensics(input).flatMap { card in
                let facts = KitCard.fromBAM(card, input: input)
                return facts[.kitID] ?? facts[.sample]
            } : Self.fastqKit(input), files: input.files)
        })
        looseKits = KitSplit.isSeveral(grouped.kits) ? grouped.kits : []
        looseUnknown = looseKits.isEmpty ? [] : grouped.left
        let own = Set(top.compactMap(kit) + [typedKit].compactMap { $0 })
        guard !own.isEmpty else { foreignFolders = [:]; return }
        var foreign: [URL: String] = [:]
        for input in inputs where input.isAlignment {
            if let folder = topFolder(input), let other = kit(input), !own.contains(other) { foreign[folder] = other }
        }
        foreignFolders = foreign
        guard !foreign.isEmpty else { return }
        inputs.removeAll { input in topFolder(input).map { foreign[$0] != nil } ?? false }
    }

    /// A FASTQ's kit by its file name, only when the name's first part is a known lab's kit ID (DN000001_L001_R1_001.fastq.gz):
    /// a sample name (brg3_L00_R1.fq.gz) tells no kit, and a guess would split one person's lanes.
    private static func fastqKit(_ input: SequencingInput) -> String? {
        guard input.isFASTQ, let file = input.files.first else { return nil }
        let stem = URL(fileURLWithPath: InputScanner.mateKey(file).0).lastPathComponent
        guard let kit = stem.components(separatedBy: CharacterSet(charactersIn: "_.-")).first, KitCard.lab(forKitID: kit) != nil else { return nil }
        return kit
    }

    /// The Reference Genome folder's FASTAs, then any the lab or the person put beside the kit's files in Source (hg002's
    /// hs37d5.fa next to its BAM: read with it rather than a second copy downloaded, 25 November 2026). Those in Source
    /// read the kit's files only: Build CRAM does not offer them (`kitReferences`).
    func loadReferences(_ session: WGSSession) {
        let shared: [URL] = session.folders[.reference].map { ReferenceGuardian.fastaFiles(in: $0.url) } ?? []
        let known = Set(shared.map { $0.standardizedFileURL.path })
        let inSource: [URL] = session.folders[.input].map { ReferenceGuardian.fastaFiles(in: $0.url) } ?? []
        let beside = inSource.filter { file in
            !known.contains(file.standardizedFileURL.path) && !file.pathComponents.contains(where: InputScanner.isResultsFolderName)
        }
        kitReferences = Set(beside.map { $0.path })
        references = (shared + beside).map(ReferenceGuardian.inspect)
        // The genomes changed: what was matched against the old list is matched again.
        forgetDerived()
    }

    /// Whether the file can be read by region: sorted by position, with an index that fits (beside it or in the cache).
    /// Not known yet (its header unread): taken as yes, so nothing waits on a guess.
    func readsByRegion(_ url: URL) -> Bool {
        guard let status = fileStatus(url) else { return true }
        guard status.sort == .coordinate || status.sort == .unknown else { return false }
        if case .stale = status.index { return false }
        return true
    }

    /// FASTAs found in Source, not in the Reference Genome folder: they read the kit's files and build nothing.
    private(set) var kitReferences: Set<String> = []

    /// A FASTQ pair GenACGT made (joined lanes, a pair put in step) that sits in the kit's results folder with no record: the
    /// run's record was lost, or the files were moved from another disk with the folder. It joins the kit's files as the
    /// run would have recorded it (stage FASTQ, the pair, the coverage in its name), so Results and the builds know it.
    private func adoptFASTQPairs(of session: WGSSession, vault: SessionVault) {
        // Only for a kit with no FASTQ record at all: one with records is being renamed or moved by the app itself.
        guard let results = session.kitResultsFolder, !artifacts.contains(where: { $0.stage == .fastq && !$0.isDeleted }) else { return }
        let fm = FileManager.default
        let known = Set(artifacts.flatMap(\.allPaths))
        let folders = ((try? fm.contentsOfDirectory(at: results, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { ["GenACGT-FASTQ", "FASTQ"].contains($0.lastPathComponent) }
        var added = false
        for folder in folders {
            for r1 in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? [] {
                let name = r1.lastPathComponent
                guard name.hasSuffix(".R1.fastq.gz"), name.contains("_FASTQ_"), !known.contains(r1.path) else { continue }
                let r2 = folder.appending(path: name.replacingOccurrences(of: ".R1.fastq.gz", with: ".R2.fastq.gz"))
                guard fm.fileExists(atPath: r2.path) else { continue }
                let coverage = name.firstMatch(of: /_FASTQ_(\d+(?:\.\d+)?)x\./).flatMap { Double($0.1) }
                let date = (try? r1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
                let record = ArtifactRecord(sessionID: session.id, stage: .fastq, assembly: "FASTQ", path: r1.path, companions: [r2.path], coverage: coverage,
                                            size: InputScanner.size(r1) + InputScanner.size(r2), createdAt: date)
                if (try? vault.addArtifact(record)) != nil { added = true }
            }
        }
        if added { reloadRecords(vault: vault) }
    }

    func reloadRecords(vault: SessionVault) {
        runs = (try? vault.runs(for: sessionID)) ?? []
        artifacts = (try? vault.artifacts(for: sessionID)) ?? []
        readExportRules()
    }

    // MARK: Guardian per run kind

    static let noResultsFolder = GuardianFinding(level: .blocking, title: "No Results folder", detail: "Choose where GenACGT writes the outputs.")

    func findings(for kind: RunKind, session: WGSSession, input: BAMForensics? = nil, engine: AlignerEngine = .minibwa,
                  indexComes: Bool = false, reference explicit: ReferenceStatus? = nil, hasSource: Bool = false) -> [GuardianFinding] {
        var findings: [GuardianFinding] = []
        if session.resultsFolder == nil { findings.append(Self.noResultsFolder) }
        let reference = explicit ?? (kind == .alignT2T || kind == .extract ? self.reference(for: .t2t) : self.reference(for: .grch37) ?? (references.count == 1 ? references[0] : nil))
        switch kind {
        case .align:
            // `hasSource`: Build CRAM's From names reads already (a build of yours in Results is one), whatever Source holds.
            if !hasSource && fastqInputs.isEmpty && labBAM == nil {
                findings.append(GuardianFinding(level: .blocking, title: "No reads",
                    detail: "The Source folder has no FASTQ (paired by _R1/_R2) and no BAM or CRAM."))
            }
            // A pair made by GenACGT (fixed or joined) is used instead of the lab's files: their problems no longer matter.
            for input in fastqInputs where latest(.fastq) == nil {
                for problem in fastqForensics(input)?.problems ?? [] {
                    findings.append(GuardianFinding(level: .blocking, title: "FASTQ pair \(input.name) is wrong", detail: problem))
                }
            }
            if fastqInputs.contains(where: { fastqForensics($0)?.quality == .phred64 }) {
                findings.append(GuardianFinding(level: .blocking, title: "Phred+64 qualities",
                    detail: "The aligners expect Phred+33. Convert the files first (seqtk seq -Q64 -V)."))
            }
        case .prepare:
            if alignedInputs.isEmpty {
                findings.append(GuardianFinding(level: .blocking, title: "No BAM or CRAM files", detail: "The Source folder has no BAM or CRAM files."))
            }
        case .extract:
            if fastqInputs.isEmpty && alignedInputs.isEmpty && latest(.bam37) == nil && latest(.bamLab) == nil && latest(.cram) == nil {
                findings.append(GuardianFinding(level: .blocking, title: "No reads",
                    detail: "The candidates are picked from the reads: FASTQ, or a BAM or CRAM from the lab."))
            }
        case .alignT2T:
            if !hasSource && latest(.fastqHG) == nil && fastqInputs.isEmpty && labBAM == nil {
                findings.append(GuardianFinding(level: .blocking, title: "Nothing to align",
                    detail: "Extract the haplogroup candidates first, or add FASTQ files or the lab's BAM."))
            }
        case .merge:
            if !hasSeveralLanes {
                findings.append(GuardianFinding(level: .blocking, title: "One FASTQ pair", detail: "There is nothing to join."))
            }
        case .cram:
            // A BAM GenACGT made, or the lab's own BAM in Source (archived as CRAM, the lab's file stays).
            let labBAM = alignedInputs.contains { $0.files[0].pathExtension.lowercased() == "bam" }
            if latestBAM(.bam37) == nil && latestBAM(.bamT2T) == nil && !labBAM {
                findings.append(GuardianFinding(level: .blocking, title: "No BAM to archive", detail: "This kit has no BAM. A build is written as a CRAM already."))
            }
        case .unalign:
            if alignedInputs.isEmpty && latest(.bam37) == nil && latest(.bamT2T) == nil {
                findings.append(GuardianFinding(level: .blocking, title: "No BAM or CRAM", detail: "The Source folder has no BAM or CRAM to turn back into FASTQ."))
            }
        case .yfull:
            if alignedInputs.isEmpty && latest(.bam37) == nil && latest(.bamT2T) == nil {
                findings.append(GuardianFinding(level: .blocking, title: "No BAM or CRAM", detail: "Build T2T (best for haplogroups) or GRCh38 first."))
            }
        case .export, .reheader, .repair, .index, .health, .pack:
            break
        }
        findings += ReferenceGuardian.check(reference: reference, for: kind, engine: engine, indexComes: indexComes)
        if kind.needsReferenceIndex, let reference, !referenceFolderWritable(reference),
           !reference.hasFAI {
            findings.append(GuardianFinding(level: .blocking, title: "Reference folder is read-only",
                detail: "GenACGT must write index files next to \(reference.fasta.lastPathComponent). Copy the reference to a folder you can write to."))
        }
        if let input {
            findings += ReferenceGuardian.compare(input: input, reference: reference, for: kind)
        }
        return findings
    }

    private func referenceFolderWritable(_ reference: ReferenceStatus) -> Bool {
        FileManager.default.isWritableFile(atPath: reference.fasta.deletingLastPathComponent().path)
    }

    func folders(for session: WGSSession) -> RunFolders? {
        // The kit's own folder (beside Source, chosen for it, or in Results), when GenACGT can write there.
        guard let layout = session.resultsLayout, session.canWriteResults else { return nil }
        return RunFolders(results: layout.root, scratch: session.tempFolder, plainNames: layout.plainNames, kit: layout.kit)
    }
}

extension RunKind {
    var needsReferenceIndex: Bool { self == .align || self == .alignT2T || self == .extract || self == .export || self == .cram }
}
