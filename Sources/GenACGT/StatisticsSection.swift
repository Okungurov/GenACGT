import GenACGTKit
import SwiftUI

/// A BAM or CRAM of the open session that statistics can be read from.
struct StatsSource: Identifiable {
    var id: String { url.path }
    var url: URL
    /// The FASTA a CRAM was written against.
    var reference: URL?
    var artifact: ArtifactRecord?
    /// The build the file is aligned to: picks the Y marker list.
    var build: GenomeBuild?
    /// The assembly a file with no record names ("T2T-YMT"); a record's own otherwise.
    var assembly: String?
    /// A CRAM whose reference is not here yet: never read (samtools would fetch the reference), tried again when it turns up.
    var waitsForReference: Bool { url.isCRAM && reference == nil }
    /// The lab's whole-genome VCF: haplogroups only, a preliminary call that any BAM or CRAM of the kit replaces.
    var isGenomeVCF = false

    /// The lab's own files first, then what GenACGT made, newest first.
    /// Kept on the workspace until its files change (`SessionWorkspace.statsSources`).
    static func all(_ workspace: SessionWorkspace) -> [StatsSource] { workspace.statsSources }

    static func collect(_ workspace: SessionWorkspace) -> [StatsSource] {
        // The lab's whole-genome file first (the biggest), so coverage and sex come from it, not from a Y and MT cut.
        var result: [StatsSource] = workspace.alignedInputs.sorted { $0.size > $1.size }.map { input in
            let reference = workspace.bamForensics(input).flatMap { workspace.reference(matching: $0) }?.fasta
            return StatsSource(url: input.files[0], reference: reference, build: workspace.bamForensics(input)?.identity.build)
        }
        let stages: Set<ArtifactStage> = [.bamLab, .bam37, .bamT2T, .cram, .yfull]
        for artifact in workspace.artifacts where !artifact.isDeleted && stages.contains(artifact.stage) {
            guard !result.contains(where: { $0.url.path == artifact.path }) else { continue }
            // By the file's own header (its contigs), as for the lab's files; else by the assembly in its name, where
            // "T2T-hg" (built from the haplogroup candidates) and "GRCh37-YMT" are T2T and GRCh37: compared whole, a
            // T2T-hg BAM found no reference and its mtDNA was never called.
            let named = { (label: String) in artifact.assembly == label || artifact.assembly.hasPrefix(label + "-") }
            let reference = (workspace.outputForensics[artifact.path].flatMap { workspace.reference(matching: $0) }
                ?? workspace.references.first { named(AppModel.assemblyLabel($0)) || $0.assembly.map { named($0.rawValue) } == true })?.fasta
            let assembly = artifact.assembly.uppercased()
            let build: GenomeBuild? = assembly.contains("T2T") ? .t2t : assembly.contains("38") ? .grch38
                : assembly.contains("37") || assembly.contains("HG19") ? .grch37 : nil
            result.append(StatsSource(url: artifact.url, reference: reference, artifact: artifact, build: build))
        }
        // A BAM or CRAM in Results with no record (a Y and MT cut made by hand): its header gives the build.
        for file in workspace.unrecordedAlignments where !result.contains(where: { $0.url.path == file.path }) {
            let forensics = workspace.outputForensics[file.path]
            result.append(StatsSource(url: file, reference: forensics.flatMap { workspace.reference(matching: $0) }?.fasta,
                                      build: forensics?.identity.build, assembly: AssemblyPart.assembly(inFileName: file.lastPathComponent)))
        }
        return result
    }
}

extension StatsSource {
    /// A build of part of the reads: T2T-hg from the haplogroup candidates, a Y and MT cut (GRCh37-YMT). On T2T the
    /// candidates' decoy and unplaced reads land on the autosomes, so its reads look like a genome's (PersonC's T2T-hg
    /// read 2.8x with Y at 6 times the autosomes): its coverage and sex say nothing about the kit.
    var isPartBuild: Bool {
        guard let assembly = artifact?.assembly ?? assembly else { return false }
        return AssemblyPart.isPart(assembly)
    }

    /// The file haplogroups are read from: the best one here, a T2T file before any other build, then the higher coverage
    /// (a second test's deeper T2T wins), whoever made it; a candidate-based T2T (assembly "T2T-hg") never counts. Only
    /// files that are here: a gone file's calls stay in the database (`AppModel.haploSourceKey`).
    static func forHaplogroups(_ workspace: SessionWorkspace) -> StatsSource? {
        let here = StatsSource.all(workspace).filter {
            FileManager.default.fileExists(atPath: $0.url.path) && ($0.artifact?.assembly ?? $0.assembly).map(AssemblyPart.isCandidates) != true
        }
        // FTDNA's Big Y VCF alone (no BAM bought): its Y is read from the VCF, on GRCh38.
        if here.isEmpty, workspace.isBigYVCFSession, let vcf = workspace.bigYVCF {
            return StatsSource(url: vcf, build: .grch38)
        }
        return here.max { HaploRank(of: $0) < HaploRank(of: $1) } ?? genomeVCF(workspace)
    }

    /// The lab's genome VCF in Source, read for haplogroups until the kit has a BAM or CRAM (22 December 2026).
    static func genomeVCF(_ workspace: SessionWorkspace) -> StatsSource? {
        guard let vcf = workspace.labGenomeVCF, !workspace.isChipSession, FileManager.default.fileExists(atPath: vcf.url.path) else { return nil }
        return StatsSource(url: vcf.url, reference: workspace.reference(for: vcf.build)?.fasta, build: vcf.build, isGenomeVCF: true)
    }

    /// The file the mtDNA is read from (9 December 2026, the person's rule, as the Y's): the Y's own file (`forHaplogroups`,
    /// T2T first), so both haplogroups name one build; GRCh38, then GRCh37 (their chrM is rCRS), only when that file holds
    /// no mitochondrion (its counts say so, or the lab cut MT out). On a 35x kit T2T and GRCh38 read the same 36 variants.
    static func forMT(_ workspace: SessionWorkspace) -> StatsSource? {
        let main = forHaplogroups(workspace)
        if let main, HaploRank.holdsMitochondrion(main.url) != false {
            return main
        }
        let here = StatsSource.all(workspace).filter {
            FileManager.default.fileExists(atPath: $0.url.path) && ($0.artifact?.assembly ?? $0.assembly).map(AssemblyPart.isCandidates) != true
        }
        let onRCRS = here.filter { $0.build == .grch38 || $0.build == .grch37 }
        guard !onRCRS.isEmpty else { return main }
        return onRCRS.max { a, b in
            let ra = HaploRank(of: a), rb = HaploRank(of: b)
            return (a.build == .grch38 ? 1 : 0, ra.part == true ? 0 : 1, ra.coverage) < (b.build == .grch38 ? 1 : 0, rb.part == true ? 0 : 1, rb.coverage)
        }
    }

}

/// A haplogroup source's standing: T2T first (a Y and MT cut of a T2T build too), then a whole file before a cut of it,
/// then coverage. Kept with the session (overrides haplo.source), so calls from a better file are never overwritten by a
/// worse one, even when that file is gone.
struct HaploRank: Codable, Comparable {
    var t2t: Bool
    var coverage: Double
    var file: String
    /// A Y and MT cut (nil in ranks kept before cuts counted: a whole file).
    var part: Bool?

    init(t2t: Bool, coverage: Double, file: String, part: Bool = false) {
        self.t2t = t2t; self.coverage = coverage; self.file = file; self.part = part
    }

    @MainActor
    init(of source: StatsSource) {
        // Below every BAM and CRAM, a cut never measured (coverage 0) too.
        if source.isGenomeVCF { self.init(t2t: false, coverage: -1, file: source.url.lastPathComponent, part: true); return }
        self.init(t2t: source.build == .t2t, coverage: source.artifact?.coverage ?? Self.measuredCoverage(source.url) ?? 0,
                  file: source.url.lastPathComponent, part: source.isPartBuild)
    }

    /// A lab file's coverage from its kept statistics, read once per file and size (views ask often).
    @MainActor private static var coverages: [String: Double?] = [:]
    @MainActor static func measuredCoverage(_ file: URL) -> Double? {
        let key = file.path + "|\(InputScanner.size(file))"
        if let known = coverages[key] { return known }
        let value = AlignmentStats.cached(for: file)?.meanDepth
        coverages[key] = value
        return value
    }

    /// Whether a file's kept statistics read reads on its mitochondrion (nil before they are measured), once per file and size.
    @MainActor private static var mitochondria: [String: Bool?] = [:]
    @MainActor static func holdsMitochondrion(_ file: URL) -> Bool? {
        let key = file.path + "|\(InputScanner.size(file))"
        if let known = mitochondria[key] { return known }
        let value = AlignmentStats.cached(for: file)?.hasMitochondrion
        if value != nil { mitochondria[key] = value }
        return value
    }

    /// A Y and MT cut of a genome (its kept counts: nearly every read on Y or MT, and the mitochondrion read deep), or one
    /// named as WGS Extract names them (x_chrYM.bam), when no counts are kept: never a lab's file (a lab sends the genome;
    /// FTDNA's Big Y is a Y capture, with no mitochondrion). Once per file and size.
    @MainActor private static var cuts: [String: Bool] = [:]
    @MainActor static func isYMTCut(_ file: URL) -> Bool {
        let key = file.path + "|\(InputScanner.size(file))"
        if let known = cuts[key] { return known }
        let name = file.deletingPathExtension().lastPathComponent.lowercased()
        let named = name.hasSuffix("_chrym") || name.hasSuffix("-chrym") || name.hasSuffix("_ymt") || name.hasSuffix("-ymt")
        let stats = AlignmentStats.cached(for: file)
        let value = stats.map { $0.isYMTCut && $0.hasMitochondrion } ?? named
        cuts[key] = value
        return value
    }

    static func < (a: HaploRank, b: HaploRank) -> Bool {
        (a.t2t ? 1 : 0, a.part == true ? 0 : 1, a.coverage) < (b.t2t ? 1 : 0, b.part == true ? 0 : 1, b.coverage)
    }
}

/// Statistics of the open session's files, kept while the app runs; full ones also on disk.
@Observable
final class StatsStore {
    private(set) var stats: [String: AlignmentStats] = [:]
    private(set) var measuring: [String: Bool] = [:]
    /// When each measurement started, and its file: for the title bar's progress.
    private(set) var measuringSince: [String: (date: Date, file: URL)] = [:]
    /// Where each measurement is, and since when (the whole file's read rate comes from its own start).
    private(set) var phase: [String: (phase: AlignmentStats.Phase, since: Date)] = [:]
    private(set) var errors: [String: String] = [:]
    /// samtools coverage's last read rate on this Mac, for a time left before the current one shows its own.
    static var coverageBytesPerSecond: Double {
        get { UserDefaults.standard.double(forKey: "stats.coverageBytesPerSecond") }
        set { UserDefaults.standard.set(newValue, forKey: "stats.coverageBytesPerSecond") }
    }
    @ObservationIgnored private var remeasuredForMixture: Set<String> = []
    /// The file the Statistics section shows.
    var selection: String?
    var showsTable = false

    /// The file the statistics show: the chosen one, else the lab's file, else the newest build.
    func current(_ workspace: SessionWorkspace) -> StatsSource? {
        let sources = StatsSource.all(workspace)
        return sources.first { $0.id == selection } ?? sources.first
    }

    func isMeasuring(_ source: StatsSource) -> Bool { measuring[source.id] != nil }

    /// A problem fixed (a reference that reads the file, say): the failed reads may run again.
    func clearErrors() { errors.removeAll() }

    /// Source Health › Measure Again: the same measurement once more (full when the last one was full).
    func remeasure(_ source: StatsSource, model: AppModel) {
        guard measuring[source.id] == nil else { return }
        let full = stats[source.id]?.isFull ?? false
        stats[source.id] = nil
        measure(source, full: full, model: model)
    }

    /// After a failed measurement (no index yet), try again.
    func retry(_ source: StatsSource, model: AppModel) {
        guard stats[source.id] == nil, measuring[source.id] == nil else { return }
        errors[source.id] = nil
        load(source, model: model)
    }
    func isMeasuringFull(_ source: StatsSource) -> Bool { measuring[source.id] == true }

    /// Full statistics from the cache, else measured now (the first open of a file).
    func load(_ source: StatsSource, model: AppModel) {
        // A failed read waits for Measure Again or a run that ends (retry), not for every step of the analysis.
        guard measuring[source.id] == nil, errors[source.id] == nil else { return }
        // A CRAM is decoded with its reference: without one samtools would fetch it, so wait for the reference.
        if source.waitsForReference { return }
        // Measured before the session's references were read: the mixture check needs the FASTA, so once more with it
        // (once per file: a file whose pileup gives nothing is not measured over and over).
        if let known = stats[source.id], known.mixture == nil, source.reference != nil, !known.isFull, !remeasuredForMixture.contains(source.id) {
            remeasuredForMixture.insert(source.id)
            measure(source, full: false, model: model)
            return
        }
        guard stats[source.id] == nil else { return }
        if let cached = AlignmentStats.cached(for: source.url) {
            stats[source.id] = cached
            return
        }
        // The first open reads the whole file (quality, mixed-sample check) at once, shown as the analysis's progress.
        measure(source, full: true, model: model)
    }

    /// Counts kept in the database for these files, nothing measured: read without the reference, since no base is decoded.
    func loadKept(_ sources: [StatsSource]) {
        for source in sources where stats[source.id] == nil && measuring[source.id] == nil {
            if let cached = AlignmentStats.cached(for: source.url) { stats[source.id] = cached }
        }
    }

    func measure(_ source: StatsSource, full: Bool, model: AppModel) {
        guard measuring[source.id] == nil else { return }
        // A CRAM without its genome is not read (htslib then goes to the path in its header, or the network); the kit
        // fetches the genome by itself (`fetchNeededReferences`) and the page measures once it is here.
        guard !source.waitsForReference else { return }
        guard let samtools = model.tools.samtools else {
            errors[source.id] = "samtools is not bundled."
            return
        }
        measuring[source.id] = full
        measuringSince[source.id] = (.now, source.url)
        errors[source.id] = nil
        let environment = model.tools.environment
        let threads = model.hardware.plan.threads
        let id = source.id, size = InputScanner.size(source.url)
        Task {
            defer { measuring[id] = nil; measuringSince[id] = nil; phase[id] = nil }
            do {
                let purpose = (full ? "Full statistics of " : "Statistics of ") + source.url.lastPathComponent
                let result = try await ToolLog.$purpose.withValue(purpose) { try await AlignmentStats.measure(source.url, samtools: samtools, environment: environment,
                                                              reference: source.reference, full: full, threads: threads) { step in
                    Task { @MainActor in
                        guard self.measuring[id] != nil else { return }
                        // The whole file read to its end: remember how fast, for the next one's first estimate.
                        if case .mixture = step, case .coverage? = self.phase[id]?.phase, let since = self.phase[id]?.since {
                            let seconds = Date.now.timeIntervalSince(since)
                            if seconds > 30, size > 0 { Self.coverageBytesPerSecond = Double(size) / seconds }
                        }
                        if self.phase[id]?.phase != step {
                            // The coverage pieces end on several threads: a count that arrives late never steps back.
                            if case .coverage(let done, _) = step, case .coverage(let shown, _)? = self.phase[id]?.phase, done < shown { return }
                            let keepsStart = {
                                switch (step, self.phase[id]?.phase) {
                                case (.mixture, .mixture?), (.coverage, .coverage?): return true
                                default: return false
                                }
                            }()
                            self.phase[id] = (step, keepsStart ? self.phase[id]!.since : .now)
                        }
                    }
                } quick: { counts in
                    // Sex and coverage in seconds: the header shows them, and the Y search can start (or not, for a woman).
                    Task { @MainActor in
                        guard self.measuring[id] != nil, self.stats[id]?.isFull != true else { return }
                        self.stats[id] = counts
                        model.analysisStepDone()
                    }
                } }
                stats[source.id] = result
                // Kept in the database (file_results), so it stays when the file is deleted or moved to cold storage.
                if full { result.save(for: source.url) }
                model.analysisStepDone()
            } catch {
                // Not silent: Problems shows it with Measure Again while it stands, and Activity the tool's words.
                errors[source.id] = error.localizedDescription
            }
        }
    }
}

/// Reads the statistics of the open session's file while the page shows, whether or not the
/// Statistics popover is open, so coverage, Y coverage, and sex reach the header; and holds the
/// per-chromosome table sheet.
struct StatsLoader: ViewModifier {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace

    func body(content: Content) -> some View {
        let store = model.statsStore
        let source = store.current(workspace)
        let haplo = StatsSource.forHaplogroups(workspace)
        // Several people's kits loose in Source: nothing is measured or searched until they are split (`KitSplit`).
        let several = !workspace.looseKits.isEmpty
        content
            // Again when its reference turns up (the references are read after the files).
            .task(id: (source?.id ?? "") + (source?.reference?.path ?? "")) {
                if let source, !several { store.load(source, model: model) }
                // The first analysis waits for the reference too (a CRAM's): it starts once the page has it.
                model.startFirstAnalysis(workspace.sessionID)
            }
            // Haplogroups: their own file (T2T first). Kept results load; a call on an older YFull tree is found again.
            // A file without results is searched by the first analysis (above).
            .task(id: haplo?.id) {
                await model.loadKeptHaplogroups(workspace.sessionID)
                guard !several else { return }
                guard let haplo else {
                    // Its files may not be read yet: with one here this task ends, and the file's own begins.
                    while workspace.isLoading {
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    }
                    model.placeKeptIfOlder(workspace.sessionID)
                    return
                }
                model.haploStore.load(haplo)
                if model.haploStore.isStale(haplo, treeVersion: model.yfull.data.version) { model.findHaplogroup(.y) }
            }
            // A run that ended (an index built, say) may have made the file readable: measure again if nothing is known yet.
            .onChange(of: model.runs.historyVersion) {
                if let source, !several { store.retry(source, model: model) }
            }
            .onChange(of: model.yfull.revision) {
                if let haplo, !several, model.haploStore.isStale(haplo, treeVersion: model.yfull.data.version) { model.findHaplogroup(.y) }
                if haplo == nil, !several, !workspace.isLoading { model.placeKeptIfOlder(workspace.sessionID) }
            }
            .onChange(of: haplo.flatMap { model.haploStore.results[$0.id] }) {
                if let session = model.selectedSession { model.storeKitCard(for: session) }
            }
            .task(id: workspace.sessionID) {
                // Once the header knows them: haplogroups found before the journal go into it.
                try? await Task.sleep(for: .seconds(2))
                model.noteKnownHaplogroups(workspace.sessionID)
            }
            // Coverage and sex go up into the session's kit card (and from there into its BAMs); a mixed sample is marked.
            .onChange(of: source.flatMap { store.stats[$0.id] }) {
                if let session = model.selectedSession { model.storeKitCard(for: session) }
                model.checkLabFiles(workspace)
                // A measurement that started before the reference was known: once more with it, for the mixture check.
                if let source { store.load(source, model: model) }
            }
            // The lab's files checked once their headers are read: a FASTQ pair that does not fit is marked.
            .task(id: workspace.inputs.map(\.id).joined() + String(workspace.forensics.count)) {
                model.checkLabFiles(workspace)
            }
            .sheet(isPresented: Binding(get: { store.showsTable }, set: { store.showsTable = $0 })) {
                if let source, let stats = store.stats[source.id] {
                    ChromosomeTable(title: source.url.lastPathComponent, stats: stats).themed()
                } else {
                    VStack(spacing: Space.md) {
                        Text(source.map { "The statistics of \($0.url.lastPathComponent) are not measured yet." } ?? "This kit has no BAM or CRAM to measure.")
                            .font(.own(.callout))
                        Button("Done") { store.showsTable = false }.keyboardShortcut(.defaultAction)
                    }
                    .padding(Space.lg).themed()
                }
            }
    }
}

/// One row per chromosome, like WGS Extract's Stats table.
struct ChromosomeTable: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let stats: AlignmentStats
    @State private var showsOther = false

    var body: some View {
        let rows = showsOther ? stats.primary + stats.other : stats.primary
        VStack(spacing: 0) {
            Table(rows) {
                TableColumn("Chromosome") { Text($0.name) }
                    .width(min: 80, ideal: 100)
                TableColumn("Length") { Text($0.length >= 1_000_000 ? String(format: "%.1f Mbp", Double($0.length) / 1e6) : String(format: "%.1f kbp", Double($0.length) / 1e3)).monospacedDigit() }
                    .width(min: 72, ideal: 88)
                TableColumn("Mapped reads") { Text($0.mapped.formatted()).monospacedDigit() }
                    .width(min: 96, ideal: 112)
                TableColumn("Share") { contig in
                    Text(stats.mappedReads == 0 ? "—" : (Double(contig.mapped) / Double(stats.mappedReads)).formatted(.percent.precision(.fractionLength(2))))
                        .monospacedDigit()
                }
                .width(min: 56, ideal: 64)
                TableColumn(stats.isFull ? "Depth" : "Depth (est.)") { contig in
                    Text(stats.depth(contig).map { String(format: "%.1fx", $0) } ?? "—").monospacedDigit()
                }
                .width(min: 64, ideal: 80)
                TableColumn("Breadth") { contig in
                    Text(contig.breadth.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—").monospacedDigit()
                }
                .width(min: 56, ideal: 64)
                TableColumn("MAPQ") { contig in
                    Text(contig.meanMappingQuality.map { String(format: "%.1f", $0) } ?? "—").monospacedDigit()
                }
                .width(min: 44, ideal: 52)
            }
            Divider()
            HStack {
                Toggle("Show alt, decoy, and unplaced contigs (\(stats.other.count))", isOn: $showsOther)
                    .disabled(stats.other.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Space.lg)
        }
        .frame(width: 720, height: 560)
        .navigationTitle(title)
        .noInitialFocus()
    }
}
