import AppKit
import GenACGTKit
import SwiftUI
import UniformTypeIdentifiers

/// Export (the Export tile, Run › Export… Command-3): every file GenACGT makes from a BAM to send or keep, ticked
/// together and made one run after another:
///   - YFull: the Y and MT cut (T2T first; from FASTQ alone, the T2T for YFull is built first).
///   - Microarray files: 23andMe v5, GEDmatch (+ zip), the panel VCF, read at the chip's positions (a GRCh37 panel on a
///     GRCh38 BAM is lifted with UCSC hg19ToHg38; the files keep GRCh37 positions).
///   - Whole genome: the VCF health services read, and the gVCF for the archive.
///   - Archive: a BAM as CRAM, checked against it.
/// Each kind reads the BAM that suits it (its From, changed when the kit has several). The microarray files and VCFs
/// of one BAM are one run (`Pipelines.export`); the cut and the CRAM are runs of their own. What each file is for and
/// who takes it: docs/EXPORTS.md. GenACGT uploads nothing: the files go to Results.
struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workspace: SessionWorkspace
    let session: WGSSession

    /// What can be exported, in the sheet's order. The microarray files and VCFs carry `Pipelines.ExportOutput`'s names.
    enum Item: String, CaseIterable, Identifiable {
        case genomeGVCF, genomeVCF, twentyThreeAndMeV5, gedmatch, panelVCF, yfull, cram
        var id: String { rawValue }

        var kind: Kind {
            switch self {
            case .yfull: .yfull
            case .twentyThreeAndMeV5, .gedmatch, .panelVCF: .microarray
            case .genomeVCF, .genomeGVCF: .genome
            case .cram: .archive
            }
        }

        var output: Pipelines.ExportOutput? { Pipelines.ExportOutput(rawValue: rawValue) }

        var title: String {
            switch self {
            case .yfull: "Y and MT cut"
            case .cram: "CRAM archive"
            default: output?.title ?? rawValue
            }
        }

        var detail: String {
            switch self {
            case .yfull: "The small BAM for YFull and sites like it: chrY and chrM of the genome"
            case .twentyThreeAndMeV5: "Raw data as 23andMe writes it; MyHeritage and FTDNA take it"
            case .gedmatch: "The same table and a .zip, as GEDmatch takes uploads"
            case .panelVCF: "The chip’s SNPs, every Y marker of YFull’s tree, and the whole mitochondrion, as Genotek writes it"
            case .genomeVCF: "Every variant of the genome, for health services (GenVue, Gene2Rx): .vcf.gz with its index"
            case .genomeGVCF: "The base: every base read, so “not read” differs from “as the reference”. The microarray files and the VCF are taken from it, and the genome is read once"
            case .cram: "The BAM in about half the space, checked against it read by read; the BAM stays"
            }
        }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case genome, microarray, yfull, archive
        var id: String { rawValue }
        var title: String {
            switch self {
            case .yfull: "Haplogroup Data"
            case .microarray: "Microarray Files"
            case .genome: "Whole Genome"
            case .archive: "Archive"
            }
        }
        var items: [Item] { Item.allCases.filter { $0.kind == self } }
    }

    enum SexChoice: String, CaseIterable, Identifiable {
        case automatic, male, female
        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: "Estimate from chrY"
            case .male: ChromosomalSex.male.title
            case .female: ChromosomalSex.female.title
            }
        }
        var value: ChromosomalSex? {
            switch self {
            case .automatic: nil
            case .male: .male
            case .female: .female
            }
        }
    }

    /// The items ticked in this sheet ("yfull,twentyThreeAndMeV5,gedmatch"). Nothing is ticked when the sheet opens: a kept
    /// choice from an earlier export (a Y cut for YFull, say) would tick the same boxes again.
    @State private var chosenItems = ""
    /// Replace the BAM with its CRAM once the CRAM is checked: the BAM to the Trash, the CRAM into Source, the results with it.
    /// Off when the sheet opens: it moves the BAM to the Trash, so it is never ticked by an earlier export.
    @State private var replacesBAM = false
    @State private var sources: [AlignedSource] = []
    /// The BAM each kind reads, when the person changed it.
    @State private var sourceIDs: [Kind: String] = [:]
    @State private var coverage: [String: Double] = [:]
    @State private var hasFASTQ = false
    /// A gVCF made before from a BAM (by the BAM's id), with the chip's blocks: the microarray files are read from it.
    @State private var baseGVCF: [String: URL] = [:]
    @State private var loaded = false
    /// The kit's export files already here, by name, and when each was made (`findMade`).
    @State private var made: [String: Date] = [:]
    /// Files here already that the person asked to make again (Make Again).
    @State private var remake: Set<Item> = []

    @State private var panelChoice: String?
    @State private var panels: [PanelLibrary.Entry] = []
    @State private var bedURL: URL?
    @State private var manifest: MicroarrayManifest?
    @State private var manifestName = ""
    @State private var unlifted = 0
    @State private var lifted = false
    @State private var panelProblem: String?
    @State private var isPreparing = false
    /// The panel asked for last: one read before it, done later, is not put in its place.
    @State private var panelPass = 0
    @State private var sex: SexChoice = .automatic
    static let bedChoice = "bed-file"
    /// YFull's From when the T2T is still to build: the reads themselves.
    static let fastqChain = "fastq-chain"

    var body: some View {
        VStack(spacing: 0) {
            MakeSheetHeader(sheet: .export, detail: "Files to send or keep, made from a CRAM or BAM. GenACGT uploads nothing: they go to Results, and you send them where you choose.")
            Form {
                // The archive is a BAM's: without one there is nothing to say (GenACGT's builds are CRAMs already).
                ForEach(Kind.allCases.filter { $0 != .archive || !candidates(.archive).isEmpty }) { group in
                    Section {
                        from(group)
                        ForEach(group.items) { item in
                            toggle(item)
                            if item == .cram, chosen.contains(.cram), whyNot(.cram) == nil {
                                Toggle(isOn: $replacesBAM) {
                                    Text("Replace the BAM with the CRAM")
                                    Text("When the CRAM is checked, the BAM goes to the Trash (Finder can put it back) and the CRAM moves into Source, with the BAM’s results. A lab’s BAM too.")
                                }
                                .padding(.leading, Space.xl)
                                .help("After the read-by-read check: the BAM and its index to the Trash, the CRAM into Source, statistics, haplogroups, and health results carried over")
                            }
                        }
                        if group == .yfull, model.isMixedSample { splitRow }
                        if group == .microarray, !ticked(.microarray).isEmpty { panelRow }
                    } header: {
                        Heading(group.title)
                    }
                }
                if !arrayOutputs.isEmpty || !genomeOutputs.isEmpty {
                    Section {
                        Picker("Chromosomal sex", selection: $sex) {
                            ForEach(SexChoice.allCases) { Text($0.title).ownLabel().tag($0) }
                        }
                        .help("A man’s X, Y, and mitochondrion are called as one copy; a woman has no Y")
                    }
                }
                if !files.isEmpty {
                    Section(own: files.count == 1 ? "File" : "Files") {
                        ForEach(files) { file in
                            LabeledContent(file.item.title) {
                                Text(verbatim: file.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }
                let shown = findings.filter { $0.level >= .note }
                if !shown.isEmpty {
                    Section(own: "Checks") { ForEach(shown) { FindingRow(finding: $0) } }
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 620)
            Divider()
            MakeSheetBar(summary: summary, blocked: blocked, button: files.count > 1 ? "Export \(files.count) Files" : "Export",
                         help: "Start the export; its progress shows under Make") { start() }
        }
        .frame(width: 640)
        .noInitialFocus()
        .task { await load() }
        .onChange(of: source(.microarray)?.id) { rebuildManifest() }
        .onChange(of: Item.allCases.map { fileName($0) ?? "" }) { findMade() }
    }

    // MARK: Sources

    private var wholes: [AlignedSource] { sources.filter { !AssemblyPart.isPart($0.assembly) } }

    /// The build a file is on: what its header says once it is read (nothing, for contigs GenACGT doesn't know), and
    /// until then what its record names.
    private func build(_ source: AlignedSource) -> GenomeBuild? {
        if let forensics = source.forensics { return forensics.identity.build }
        switch ReferenceBuild(text: source.assembly) {
        case .t2t: return .t2t
        case .grch38: return .grch38
        case .grch37, .hg19: return .grch37
        case .ncbi36: return .ncbi36
        case nil: return nil
        }
    }

    /// The BAM and CRAM files a kind can read, the one that suits it first.
    private func candidates(_ group: Kind) -> [AlignedSource] {
        // Of one build, a BAM before a CRAM: reading by region decodes a whole CRAM slice at every jump, and the panel's
        // million positions are a jump each (PersonC on the M1, 8 December 2026: the panel step 11 minutes from the CRAM,
        // 2:45 from the BAM, the whole export 43 against 33). The person can still pick the CRAM under From.
        func on(_ wanted: GenomeBuild?...) -> [AlignedSource] {
            wanted.flatMap { build in
                let same = wholes.filter { self.build($0) == build }
                return same.filter { !$0.url.isCRAM } + same.filter { $0.url.isCRAM }
            }
        }
        switch group {
        // Any file with a Y: T2T reads it best, and the candidates' build is made for this.
        // Any file with a Y: T2T reads it best, the candidates' build (bwa-mem4, made for this) before a whole T2T.
        case .yfull:
            let t2t = sources.filter(\.isT2T)
            return t2t.filter { AssemblyPart.isCandidates($0.assembly) } + t2t.filter { !AssemblyPart.isCandidates($0.assembly) } + sources.filter { !$0.isT2T }
        // GRCh38 first, the kit's main build (its BAM or its CRAM): the chip's GRCh37 positions are read through the
        // liftover (99.937% against HG002's truth, the same as from a GRCh37 build); any other build takes a BED panel of
        // its own (the panel then says whether it fits).
        case .microarray: return on(.grch38, .grch37, nil, .t2t, .ncbi36)
        case .genome: return on(.grch38, .grch37, .t2t, nil, .ncbi36)
        case .archive: return sources.filter { $0.url.pathExtension.lowercased() == "bam" }
        }
    }

    private func source(_ group: Kind) -> AlignedSource? {
        let candidates = candidates(group)
        return candidates.first { $0.id == sourceIDs[group] } ?? candidates.first
    }

    /// YFull's cut from the reads alone: the T2T for YFull is built first, then cut. Offered too beside a whole T2T made with minibwa:
    /// the candidates read a few more Y markers (`wholeMinibwaNote`).
    private var offersChain: Bool { hasFASTQ && !candidates(.yfull).contains { $0.isT2T && !isWholeMinibwaT2T($0) } }

    /// A whole-genome T2T aligned by minibwa (not the candidates' bwa-mem4 build, not a cut).
    private func isWholeMinibwaT2T(_ source: AlignedSource) -> Bool {
        source.isT2T && !AssemblyPart.isPart(source.assembly) && source.forensics?.aligner?.label.lowercased().contains("minibwa") == true
    }

    /// Measured on three kits (docs/CANDIDATES.md): YFull markers under 4 reads at MAPQ 20+, a whole minibwa T2T against the candidates.
    static let wholeMinibwaNote = "Cut from the whole T2T made with minibwa: seconds. The candidates (minibwa picks, bwa-mem4 aligns) read a few more Y markers: on PersonC (Sequencing.com, MGI) 4 under 4 reads against 28, on Illumina's HG002 5 against 71, on a YSEQ kit 130 against 134, out of about 400,000; PersonC's branch is the same either way. They take about an hour."
    private var usesChain: Bool { offersChain && (sourceIDs[.yfull] == Self.fastqChain || candidates(.yfull).isEmpty) }

    private func sourceTitle(_ source: AlignedSource) -> String {
        var text = "\(source.url.lastPathComponent) · \(source.assembly)"
        if let depth = model.coverage(of: source, known: coverage) { text += " · \(ArtifactNaming.coverageText(depth))" }
        return text
    }

    /// Why a kind can't be exported at all, or nil.
    private func whyNot(_ group: Kind) -> String? {
        switch group {
        case .yfull:
            return candidates(.yfull).isEmpty && !offersChain ? "No BAM, CRAM, or FASTQ in this kit to cut Y and MT from" : nil
        case .microarray:
            if model.isMixedSample { return "Unusable: this sample holds more than one person’s DNA" }
            return candidates(.microarray).isEmpty ? "Needs a whole genome: build GRCh38 first (Make › CRAM)" : nil
        case .genome:
            if model.isMixedSample { return "Unusable: this sample holds more than one person’s DNA" }
            return candidates(.genome).isEmpty ? "Needs a whole genome: build GRCh38 first (Make › CRAM)" : nil
        case .archive:
            return candidates(.archive).isEmpty ? "No BAM in this kit to archive" : nil
        }
    }

    /// The row that says which file a kind reads; a choice when the kit has several.
    @ViewBuilder
    private func from(_ group: Kind) -> some View {
        let candidates = candidates(group)
        if let why = whyNot(group) {
            Label(why, systemImage: "exclamationmark.triangle").warning()
        } else if candidates.count + (group == .yfull && offersChain ? 1 : 0) > 1 {
            Picker("From", selection: Binding(get: { group == .yfull && usesChain ? Self.fastqChain : source(group)?.id ?? "" },
                                              set: { sourceIDs[group] = $0 })) {
                ForEach(candidates) { Text(sourceTitle($0)).ownLabel().tag($0.id) }
                if group == .yfull, offersChain { Text(chainTitle).ownLabel().tag(Self.fastqChain) }
            }
            if group == .yfull, !usesChain, offersChain, let chosen = source(.yfull), isWholeMinibwaT2T(chosen) {
                Text(Self.wholeMinibwaNote).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            LabeledContent("From") {
                Text(group == .yfull && usesChain ? chainTitle : candidates.first.map(sourceTitle) ?? "")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private var chainTitle: String {
        model.yfullFromWholeGenome(workspace) ? "The FASTQ: T2T of every read (bwa-mem4), then the cut"
                                              : "The FASTQ: candidates (minibwa) → T2T (bwa-mem4), then the cut"
    }

    // MARK: Items

    private var chosen: Set<Item> { Set(chosenItems.split(separator: ",").compactMap { Item(rawValue: String($0)) }) }

    /// The items of a kind that are ticked and can be made.
    private func ticked(_ group: Kind) -> [Item] {
        whyNot(group) == nil ? group.items.filter { chosen.contains($0) && whyNot($0) == nil } : []
    }

    private var arrayOutputs: [Pipelines.ExportOutput] { ticked(.microarray).compactMap(\.output) }
    private var genomeOutputs: [Pipelines.ExportOutput] { ticked(.genome).compactMap(\.output) }

    private func choose(_ item: Item, _ on: Bool) {
        var set = chosen
        if on { set.insert(item) } else { set.remove(item) }
        chosenItems = Item.allCases.filter(set.contains).map(\.rawValue).joined(separator: ",")
    }

    /// Why this file can't be made from the BAM its kind reads, or nil.
    private func whyNot(_ item: Item) -> String? {
        guard let source = source(item.kind) else { return nil }
        if let date = madeAlready(item) {
            return "Here already: made \(date.formatted(date: .abbreviated, time: .shortened)) from this kit’s \(build(source)?.short ?? "") file"
        }
        let build = build(source)
        switch item {
        case .panelVCF:
            return build == .grch37 || build == .grch38 ? nil : "Needs a GRCh37 or GRCh38 file: the Y markers are placed on those"
        case .genomeVCF, .genomeGVCF:
            return build == nil || build == .ncbi36 ? "Needs a file on GRCh37, GRCh38, or T2T" : nil
        case .cram:
            return source.reference == nil && workspace.reference(for: build ?? .grch37) == nil
                ? "Needs the \(build?.short ?? "BAM’s") reference in the Reference Genome folder" : nil
        case .yfull, .twentyThreeAndMeV5, .gedmatch:
            return nil
        }
    }

    private func toggle(_ item: Item) -> some View {
        let unavailable = whyNot(item.kind) != nil ? "" : whyNot(item)
        let here = whyNot(item.kind) == nil && madeAlready(item) != nil
        return HStack(spacing: Space.sm) {
            Toggle(isOn: Binding(get: { chosen.contains(item) && unavailable == nil }, set: { choose(item, $0) })) {
                if here {
                    // As References marks a genome that is in the folder: the green check.
                    Label { Text(item.title) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                } else {
                    Text(item.title)
                }
                Text(unavailable.flatMap { $0.isEmpty ? nil : $0 } ?? item.detail)
            }
            .disabled(unavailable != nil)
            .help(here ? "This file is in the kit’s folder already; Make Again makes it once more and replaces it" : item.detail)
            if here {
                Button("Make Again") {
                    remake.insert(item)
                    choose(item, true)
                }
                .smallControls()
                .help("Make \(said(item.title)) once more from this file; the one here is replaced")
            }
        }
    }

    /// A mixed sample: its men's Y apart, not one cut of them all.
    private var splitRow: some View {
        HStack(spacing: Space.sm) {
            Label("This sample holds more than one person’s DNA: a cut of it mixes their Y.", systemImage: "exclamationmark.triangle")
                .warning().fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.sm)
            Button("Split Y by Man") {
                dismiss()
                model.splitByPerson()
            }
            .disabled(model.runs.isBusy)
            .help("Each man’s Y as a BAM of its own, named by his YFull branch (Control-Option-Command-M)")
        }
    }

    /// The SNP panel the microarray files are read at: built in, imported from a raw data file, or a BED file.
    private var panelRow: some View {
        LabeledContent("SNP panel") {
            HStack(spacing: Space.sm) {
                if isPreparing { ProgressView().controlSize(.small) }
                Menu {
                    ForEach(panels) { entry in
                        Toggle(entry.isBuiltIn ? "\(entry.title) (built in)" : "\(entry.title) (imported)",
                               isOn: Binding(get: { panelChoice == entry.id }, set: { if $0 { choosePanel(entry.id) } }))
                    }
                    Divider()
                    Button(bedURL.map { "BED File: \($0.lastPathComponent)…" } ?? "BED File…") { chooseBED() }
                    Button("Import from Raw Data File…") { importRawData() }
                } label: {
                    Text(panelTitle).ownLabel()
                }
                .fixedSize()
                .help("The positions the microarray files are read at. Import makes a panel from your own 23andMe, AncestryDNA, MyHeritage, or FTDNA raw data file; its genotypes are not kept.")
            }
        }
    }

    private var panelTitle: String {
        if panelChoice == Self.bedChoice { return bedURL.map { "BED: \($0.lastPathComponent)" } ?? "BED file" }
        let title = panels.first { $0.id == panelChoice }?.title ?? "None"
        return manifest.map { "\(title) · \($0.sites.count.formatted()) SNPs" } ?? title
    }

    // MARK: Files

    struct File: Identifiable {
        var item: Item
        var name: String
        var id: String { item.rawValue }
    }

    /// What the export writes: each ticked item and its file's name.
    private var files: [File] {
        Item.allCases.filter { ticked($0.kind).contains($0) }.compactMap { item in
            guard let name = fileName(item) else { return nil }
            let companion = item.output.map { $0.readsGenome ? " + .tbi" : "" } ?? ""
            return File(item: item, name: name + companion)
        }
    }

    /// The name of the file an item writes from the file its kind reads, ticked or not; nil when it can't be named yet.
    private func fileName(_ item: Item) -> String? {
        let kit = model.kit(for: session)
        guard let source = source(item.kind) else { return nil }
        let depth = model.coverage(of: source, known: coverage)
        switch item {
        case .yfull:
            if usesChain { return item == .yfull && ticked(.yfull).contains(.yfull) ? "Named when its T2T is built" : nil }
            return ArtifactNaming.fileName(kit: kit, assembly: source.assembly + AssemblyPart.yAndMT,
                                           coverage: depth ?? model.kitCard(for: session).coverage, ext: "bam")
        case .cram:
            return ArtifactNaming.fileName(kit: kit, assembly: source.assembly, coverage: depth, ext: "cram")
        default:
            guard let output = item.output else { return nil }
            // Same rule as Pipelines.ExportRequest.assembly(for:), so the sheet shows the real name.
            let assembly = output.microarray != nil
                ? manifest.map { ($0.outputBuild ?? $0.build)?.rawValue ?? "unknown" } ?? "GRCh37"
                : build(source)?.rawValue ?? "unknown"
            return ArtifactNaming.fileName(kit: kit, assembly: assembly, coverage: depth, ext: output.fileExtension)
        }
    }

    /// The kit's files of these names already here (recorded, not deleted, on the disk), with when they were made: the
    /// Export sheet shows them as made and does not make them again unless asked (6 December 2026: an export ticked by
    /// habit made a 30x kit's every file again, twelve minutes, when they lay in its Microarray folder).
    private func findMade() {
        var found: [String: Date] = [:]
        for item in Item.allCases {
            guard let name = fileName(item), name != "Named when its T2T is built" else { continue }
            let records = workspace.artifacts.filter { !$0.isDeleted && URL(fileURLWithPath: $0.path).lastPathComponent == name }
            if let record = records.max(by: { $0.createdAt < $1.createdAt }), FileManager.default.fileExists(atPath: record.path) {
                found[name] = record.createdAt
            }
        }
        made = found
    }

    /// When this item's file was made, if it is here already and not asked for again.
    private func madeAlready(_ item: Item) -> Date? {
        guard !remake.contains(item), let name = fileName(item) else { return nil }
        return made[name]
    }

    // MARK: Checks

    private var findings: [GuardianFinding] {
        var findings: [GuardianFinding] = []
        let arraySource = arrayOutputs.isEmpty ? nil : source(.microarray)
        let genomeSource = genomeOutputs.isEmpty ? nil : source(.genome)
        var checked = Set<String>()
        for source in [arraySource, genomeSource].compactMap({ $0 }) where checked.insert(source.id).inserted {
            guard let forensics = source.forensics else {
                findings.append(GuardianFinding(level: .blocking, title: "BAM header not read yet", detail: "GenACGT is reading the header of \(source.url.lastPathComponent)."))
                continue
            }
            let reference = workspace.exportReference(forensics)
            // No reference here yet, but its build can be fetched: the export is not blocked; it fetches the genome first.
            let fetchable = reference == nil && [GenomeBuild.grch37, .grch38, .t2t].contains(forensics.identity.build ?? .ncbi36)
            // With another build's genome in the folder the file was compared with that one ("Different genome builds"): the
            // export was blocked, and its own genome never fetched.
            if !fetchable {
                findings += workspace.findings(for: .export, session: session, input: forensics, reference: reference)
            } else {
                if session.resultsFolder == nil { findings.append(SessionWorkspace.noResultsFolder) }
                findings.append(GuardianFinding(level: .note, title: "Downloads the reference first",
                    detail: "The \(forensics.identity.build?.short ?? "") reference is not in the Reference Genome folder: GenACGT fetches it (shown in Active), then starts the export by itself."))
            }
            if let depth = model.coverage(of: source, known: coverage), depth < 10 {
                findings.append(GuardianFinding(level: .note, title: "Low coverage: \(ArtifactNaming.coverageText(depth))",
                    detail: "Below 10x many SNPs have fewer than \(MicroarrayExport.minDepth) reads and become --. Low-pass kits (MyHeritage CRAMs are about 2x) need imputation for a complete file; GEDmatch still matches on the SNPs that are called."))
            }
        }
        if let arraySource {
            if let panelProblem {
                findings.append(GuardianFinding(level: .blocking, title: "Panel cannot be used", detail: panelProblem))
            }
            if let manifest {
                if manifest.sites.isEmpty {
                    findings.append(GuardianFinding(level: .blocking, title: "The panel has no SNPs", detail: "BED lines must be single-base intervals: chrom, start, start + 1, rsID."))
                }
                if let identity = arraySource.forensics?.identity {
                    findings += ReferenceGuardian.compare(manifestBuild: manifest.build, input: identity)
                }
                if lifted {
                    findings.append(GuardianFinding(level: .note, title: "Liftover GRCh37 → \(manifest.build?.rawValue ?? "")",
                        detail: "Positions are looked up in the BAM’s build with UCSC hg19ToHg38; the file keeps GRCh37 positions. \(unlifted.formatted()) SNPs do not lift and are written as --."))
                }
                if manifest.outputBuild != .grch37 {
                    findings.append(GuardianFinding(level: .note, title: "Positions are not GRCh37",
                        detail: "23andMe v5 files and GEDmatch use build 37 positions. This file will have \(manifest.outputBuild?.title ?? "unknown build") positions."))
                }
            } else if panelProblem == nil {
                findings.append(GuardianFinding(level: .blocking, title: isPreparing ? "Preparing the SNP panel…" : "No SNP panel",
                    detail: isPreparing ? "Reading and lifting positions." : "Choose a built-in panel, import your raw data file, or choose a BED file."))
            }
        }
        if genomeOutputs.contains(.genomeVCF) {
            findings.append(GuardianFinding(level: .note, title: "The whole genome is read for its VCF",
                detail: "Every variant on chromosomes 1–22, X, Y, and MT, called as GenACGT was validated against GIAB’s HG002 (SNVs 99.4% precise). About 10–20 minutes for a 30x genome."))
        }
        if genomeOutputs.contains(.genomeGVCF) {
            findings.append(GuardianFinding(level: .note, title: "The gVCF is the base, for keeping, not for uploading",
                detail: "Every base read: variants, and the reference’s bases between them in blocks (read by 1–3, 4–9, or 10 or more reads); a stretch with no line was not read. The microarray files and the VCF ticked with it are taken from it, and later ones too, without reading the BAM again. About 300 MB for a 30x genome."))
        } else if !arrayOutputs.isEmpty, let source = source(.microarray), let gvcf = baseGVCF[source.id] {
            findings.append(GuardianFinding(level: .note, title: "Read from the gVCF made before",
                detail: "\(gvcf.lastPathComponent): the microarray files take seconds, and the BAM is not read again."))
        }
        // The same finding of two BAMs on one reference is said once.
        var seen = Set<String>()
        return findings.filter { seen.insert($0.id).inserted }
    }

    // MARK: Start

    private var summary: String {
        let runs = jobs.count
        guard runs > 0 else { return "" }
        return runs == 1 ? "One run" : "\(runs) runs, one after another"
    }

    private var blocked: String? {
        guard loaded else { return "" }
        if model.runs.isBusy { return "One run at a time: wait for the run that is going." }
        if files.isEmpty { return "Tick what to export." }
        if let block = findings.first(where: { $0.level == .blocking }) { return "\(block.title). \(block.detail)" }
        return nil
    }

    /// The runs the ticked items make, in the order they go: the cut (seconds), the microarray files and VCFs of each
    /// BAM, the CRAM; a cut that first builds its T2T goes last (it queues its own steps).
    private var jobs: [AppModel.ExportJob] {
        var jobs: [AppModel.ExportJob] = []
        let cutsFromChain = ticked(.yfull).contains(.yfull) && usesChain
        if ticked(.yfull).contains(.yfull), !usesChain, let source = source(.yfull) {
            jobs.append(.init(title: "Cut Haplogroup Data (Y and MT)") { $0.startYFull(source) })
        }
        var requests: [(source: AlignedSource, outputs: [Pipelines.ExportOutput])] = []
        if !arrayOutputs.isEmpty, let source = source(.microarray) { requests.append((source, arrayOutputs)) }
        if !genomeOutputs.isEmpty, let source = source(.genome) {
            if let same = requests.firstIndex(where: { $0.source.id == source.id }) { requests[same].outputs += genomeOutputs }
            else { requests.append((source, genomeOutputs)) }
        }
        for (source, outputs) in requests {
            // No reference in the Reference Genome folder yet: the export starts by fetching it, shown in Active (it was
            // silently dropped before, so the button did nothing). Export again once it is here.
            guard let request = request(source, outputs: outputs) else {
                // No reference yet: fetch it, then the export starts by itself (not a second click).
                if let build = build(source), workspace.reference(for: build) == nil, let forensics = source.forensics {
                    jobs.append(.init(title: "Download the \(build.short) reference, then export") { model in
                        // The one with the file's own names of the chromosomes (chr1… is hg19's, not hs37d5's).
                        model.offerReferenceDownload(build, chrNames: forensics.identity.naming == .ucsc, why: "Export", startNow: true) { [self] in
                            guard let workspace = model.workspace,
                                  let reference = workspace.reference(matching: forensics) ?? workspace.reference(for: build),
                                  let request = request(source, outputs: outputs, reference: reference) else { return }
                            model.startExport(request)
                        }
                    })
                }
                continue
            }
            let title = "Export " + outputs.map(\.runTitle).joined(separator: ", ")
            jobs.append(.init(title: title) { $0.startExport(request) })
        }
        if ticked(.archive).contains(.cram), let source = source(.archive) {
            let artifact = workspace.artifacts.first { $0.path == source.url.path && !$0.isDeleted }
            jobs.append(.init(title: "Archive \(source.url.lastPathComponent) as CRAM") { model in
                if let artifact { model.startCRAM(artifact, replacing: replacesBAM) } else { model.startCRAM(lab: source.url, replacing: replacesBAM) }
            })
        }
        if cutsFromChain { jobs.append(.init(title: "Build T2T and cut haplogroup data") { $0.startYFullChain() }) }
        return jobs
    }

    private func request(_ source: AlignedSource, outputs: [Pipelines.ExportOutput], reference given: ReferenceStatus? = nil) -> Pipelines.ExportRequest? {
        guard let forensics = source.forensics, let reference = given ?? workspace.exportReference(forensics) else { return nil }
        // The whole-genome VCFs read no panel: a run of them alone carries an empty one.
        let needsPanel = outputs.contains(where: \.readsPanelSites)
        guard let panel = needsPanel ? manifest : manifest ?? MicroarrayManifest.parse("") else { return nil }
        var request = Pipelines.ExportRequest(bam: source.url, contigs: forensics.contigs, build: forensics.identity.build, reference: reference,
                                              manifest: panel, manifestName: manifestName, outputs: outputs, sex: sex.value,
                                              kit: model.kit(for: session), coverage: model.coverage(of: source, known: coverage))
        if !outputs.contains(.genomeGVCF) { request.gvcf = baseGVCF[source.id] }
        return request
    }

    private func start() {
        let jobs = jobs
        guard !jobs.isEmpty else { return }
        dismiss()
        model.startExportJobs(jobs)
    }

    // MARK: Loading and panels

    private func load() async {
        sources = model.alignedSources(workspace, session: session)
        hasFASTQ = !model.fastqLanes(workspace).isEmpty
        panels = model.panelEntries()
        if let url = model.suggestedManifest {
            bedURL = url
            panelChoice = Self.bedChoice
        } else {
            panelChoice = panels.first?.id
        }
        baseGVCF = await findBaseGVCFs()
        findMade()
        // Run › Export › one file: that one alone. Else the gVCF is the base everything else is read from: ticked when the
        // sheet opens, unless its BAM has one already.
        if let only = model.exportOnly {
            model.exportOnly = nil
            chosenItems = only
        } else if let genome = source(.genome), baseGVCF[genome.id] == nil, whyNot(.genome) == nil, whyNot(.genomeGVCF) == nil {
            choose(.genomeGVCF, true)
        }
        loaded = true
        rebuildManifest()
        coverage = await AppModel.cachedCoverage(of: sources.filter { $0.coverage == nil }.map(\.url))
    }

    /// Each BAM's own gVCF: made from that BAM (its name and size kept with the gVCF, `gvcfSource`), with the chip's blocks
    /// (`gvcfServesChip`). A gVCF of another BAM of the kit on the same build is not taken for it.
    private func findBaseGVCFs() async -> [String: URL] {
        guard let bcftools = model.tools.bcftools else { return [:] }
        let environment = model.tools.environment
        let made = workspace.artifacts.filter { $0.stage == .export && !$0.isDeleted && $0.path.hasSuffix(".genome.g.vcf.gz") }
        var found: [String: URL] = [:]
        for source in wholes {
            guard let build = build(source), build == .grch37 || build == .grch38 else { continue }
            let bamDate = (try? source.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            for record in made.sorted(by: { $0.createdAt > $1.createdAt }) where ReferenceBuild(text: record.assembly).map({ $0 == (build == .grch38 ? .grch38 : .grch37) }) == true {
                let url = URL(fileURLWithPath: record.path)
                let wanted = MicroarrayExport.gvcfSource(source.url)
                guard FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: url.path + ".tbi"),
                      record.createdAt >= bamDate,
                      await Task.detached(operation: { FileResults.read("gvcf.source", for: url).map { String(decoding: $0, as: UTF8.self) } }).value == wanted
                else { continue }
                let header = await Task.detached {
                    ForensicsReader.output(bcftools, ["view", "-h", url.path], environment: environment, limit: 4 << 20).text
                }.value
                if MicroarrayExport.gvcfServesChip(header: header) { found[source.id] = url; break }
            }
        }
        return found
    }

    private func choosePanel(_ id: String) {
        panelChoice = id
        rebuildManifest()
    }

    private func rebuildManifest() {
        manifest = nil
        panelProblem = nil
        lifted = false
        unlifted = 0
        isPreparing = false
        panelPass += 1
        let pass = panelPass
        if panelChoice == Self.bedChoice {
            guard let bedURL, let text = try? String(contentsOf: bedURL, encoding: .utf8) else { return }
            manifest = MicroarrayManifest.parse(text, fileName: bedURL.lastPathComponent)
            manifestName = bedURL.lastPathComponent
            return
        }
        guard let entry = panels.first(where: { $0.id == panelChoice }), let source = source(.microarray) else { return }
        let build = build(source)
        isPreparing = true
        Task {
            defer { if pass == panelPass { isPreparing = false } }
            let loaded = await Task.detached(operation: { PanelLibrary.load(entry) }).value
            guard pass == panelPass else { return }
            guard let panel = loaded else {
                panelProblem = "\(entry.title) could not be read."
                return
            }
            let chain = build == .grch38 && panel.build == .grch37 ? await model.liftoverChain() : nil
            guard pass == panelPass else { return }
            guard let result = panel.manifest(for: build, chain: chain) else {
                panelProblem = "The panel is \(panel.build.title) and the BAM is \(build?.title ?? "another build"). GenACGT lifts GRCh37 panels onto GRCh38 BAMs only; use a BAM on GRCh37."
                return
            }
            manifest = result.manifest
            unlifted = result.unlifted
            lifted = chain != nil
            manifestName = entry.title
        }
    }

    private func chooseBED() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "bed") ?? .plainText, .plainText, .tabSeparatedText]
        panel.title = said("Choose a BED Manifest")
        panel.message = said("Chromosome, start (0-based), end, rsID, and optionally output chromosome and position.")
        panel.prompt = said("Choose")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                bedURL = url
                panelChoice = Self.bedChoice
                rebuildManifest()
            }
        }
    }

    private func importRawData() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .zip, .commaSeparatedText, .tabSeparatedText, .data]
        panel.title = said("Import a Raw Data File")
        panel.message = said("A raw data file from 23andMe, AncestryDNA, MyHeritage, or FamilyTreeDNA. GenACGT keeps rsIDs and positions, not genotypes.")
        panel.prompt = said("Import")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                isPreparing = true
                Task {
                    defer { isPreparing = false }
                    do {
                        let entry = try await model.importPanel(from: url)
                        panels = model.panelEntries()
                        panelChoice = entry.id
                        rebuildManifest()
                    } catch {
                        model.errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }
}
