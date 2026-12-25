import GenACGTKit
import SwiftUI

/// Build CRAM (the BAM tile, Run › Build CRAM… Command-2): the reads aligned to a reference genome. The person ticks the
/// builds to make (GRCh37, GRCh38, T2T: each says what it is for), sees what each takes on this Mac (the speed book's
/// time, the index when it is still to build, the room in Temp), and can change the aligner GenACGT picked: minibwa or
/// bwa-mem4 for GRCh37 and GRCh38, with what tells them apart, for T2T too. Several builds run one after another. The aligner chosen for a build
/// is remembered, and every other way to build it (the menus, Needs BAM, the chains) then uses it too.
struct BuildSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workspace: SessionWorkspace
    let session: WGSSession

    @State private var inputs: [BuildInput] = []
    @State private var inputID: String?
    @State private var ticked: Set<AppModel.BuildTarget> = []
    @State private var engines: [AppModel.BuildTarget: AlignerEngine] = [:]
    @State private var estimates: [AppModel.BuildTarget: AppModel.BuildEstimate] = [:]
    @State private var blocks: [AppModel.BuildTarget: String] = [:]
    /// A build whose genome is not here yet but comes from the catalog: ticking it starts the download (the Trash first,
    /// else the mirror), and Build then waits for it, shown in Active (25 November 2026: people should not have to know).
    @State private var coming: [AppModel.BuildTarget: ReferenceDownload] = [:]
    @State private var genomes: [AlignedSource] = []
    @State private var freeTemp: Int64?
    /// Other apps holding enough of a small Mac's memory to slow the build (`MemoryAdvice`), read again every few seconds
    /// so the line goes once they are quit.
    @State private var memoryAdvice: String?
    /// ⌥ is down: the button builds a BAM in place of the CRAM (the person's choice, 23 December 2026), and each build's aligner
    /// can be changed (the same, 25 December 2026: GRCh38 by minibwa, T2T by bwa-mem4, the other one an option).
    @State private var optionDown = false
    @State private var loaded = false
    /// The BAM and CRAM to realign are left out when the kit has its whole-genome FASTQ (26 November 2026, the person's
    /// rule: the same reads, without unpacking them again); ⌥ held while Build CRAM… opens shows them.
    @State private var hidesRealign = false
    /// With T2T on minibwa: bwa-mem4's T2T index comes alongside, for the YFull file (candidates aligned with bwa-mem4), so
    /// it is here when the build ends (26 November 2026: the network is idle while a build aligns).
    @State private var alsoYFullIndex = true

    /// GRCh38 and T2T, the two GenACGT builds on (25 November 2026: GRCh37 left Make; hs37d5 in the Reference folder still
    /// builds, as a row of its own).
    static let targets: [AppModel.BuildTarget] = [.grch38, .t2t]

    /// GRCh37, GRCh38, T2T, then each FASTA in the Reference folder none of those uses: the person's own (a second GRCh38,
    /// hs38DH, a build GenACGT doesn't know), marked so.
    private var allTargets: [AppModel.BuildTarget] {
        let used = Set(Self.targets.compactMap { workspace.reference(for: build($0), engine: engine($0))?.fasta.path })
        // Only a FASTA the person brought: a genome GenACGT downloaded to read a lab's file (hs37d5 for a GRCh37 BAM) is
        // not something to build on (25 November 2026: GRCh37 left Make).
        return Self.targets + workspace.references
            .filter { !used.contains($0.fasta.path) && Self.origin($0.fasta) == "yours" && !workspace.kitReferences.contains($0.fasta.path) }
            .map { .own($0.fasta.path) }
    }

    private var input: BuildInput? { inputs.first { $0.id == inputID } ?? inputs.first }

    private func own(_ target: AppModel.BuildTarget) -> ReferenceStatus? {
        guard case .own(let path) = target else { return nil }
        return workspace.references.first { $0.fasta.path == path }
    }
    private func pick(_ target: AppModel.BuildTarget, engine: AlignerEngine) -> AppModel.BuildPick {
        AppModel.BuildPick(target: target, engine: engine, ownBuild: own(target)?.assembly)
    }
    private func build(_ target: AppModel.BuildTarget) -> GenomeBuild { pick(target, engine: .minibwa).build }
    /// The one chosen here, else its build's; a genome of the person's own starts on minibwa, which takes any without ALT contigs.
    private func engine(_ target: AppModel.BuildTarget) -> AlignerEngine {
        engines[target] ?? (own(target) == nil ? model.engine(for: build(target)) : .minibwa)
    }
    private func color(_ target: AppModel.BuildTarget) -> ReferenceBuild? {
        switch target {
        case .t2t: .t2t
        case .grch38: .grch38
        case .grch37: .grch37
        case .own: own(target).flatMap { ref in ref.identity?.isHg19 == true ? .hg19 : ref.assembly.flatMap { ReferenceBuild(text: $0.rawValue) } }
        }
    }
    /// The FASTA a row builds on.
    private func reference(_ target: AppModel.BuildTarget) -> ReferenceStatus? { own(target) ?? workspace.reference(for: build(target), engine: engine(target)) }

    /// Who put a FASTA in the folder: GenACGT, when it downloaded it (`Housekeeping.recordDownload`), else the person.
    static func origin(_ fasta: URL) -> String {
        Housekeeping.downloadedReferences(in: fasta.deletingLastPathComponent()).contains { $0.standardizedFileURL.path == fasta.standardizedFileURL.path } ? "downloaded by GenACGT" : "yours"
    }

    /// The builds ticked that can start, in the order they run.
    private var picks: [AppModel.BuildPick] {
        allTargets.filter { ticked.contains($0) && blocks[$0] == nil }.map { pick($0, engine: engine($0)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            MakeSheetHeader(sheet: .bam, detail: "The reads aligned to a reference genome. Coverage, haplogroups, exports, and Health Reports are all read from it.")
            Form {
                Section(own: "Reads") {
                    if inputs.count > 1 {
                        Picker("From", selection: Binding(get: { input?.id ?? "" }, set: { inputID = $0; refresh() })) {
                            ForEach(inputs) { Text($0.title).ownLabel().tag($0.id) }
                        }
                    } else {
                        LabeledContent("From") {
                            NoteText(input?.title ?? (loaded ? "No FASTQ or whole-genome BAM in Source" : " "), warns: input == nil && loaded, .body).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    if let note = input?.note {
                        Text(note).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if hidesRealign {
                        Text.withKeys("To realign the BAM or CRAM instead, hold ⌥ while choosing \(MakeSheet.bam.task). It holds the same reads and is slower: they are unpacked first.", .callout)
                            .font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    // A Big Y can be realigned (to T2T too), but what it holds does not change: said before the build.
                    if model.kitCard(for: session)[.testType]?.hasPrefix("Big Y") == true {
                        Label("A Big Y is not better than a whole genome. On the same person it reads about a fifth less of the Y, finds 7–10% fewer of the SNPs the tree uses (Big Y-500: about half), and leaves about a thousand sites unread where a genome leaves almost none. It reads deeper where it reads, which does not make up for that. On T2T it reads no more than before: what lands in T2T’s new parts of the Y comes from repeats and is less certain. docs/BIGY.md", systemImage: "exclamationmark.triangle")
                            .warning().fixedSize(horizontal: false, vertical: true)
                    }
                    if let input {
                        // Work and result together when Results is on Temp's disk: the CRAM or BAM is written while the work is there.
                        let work = model.wholeBuildWork(input.source)
                        let result = model.wholeBuildOutput(input.source, asBAM: optionDown)
                        let oneDisk = DiskRoom.sameDisk(session.tempFolder, session.kitResultsFolder ?? session.tempFolder)
                        let need = oneDisk ? DiskRoom.atPeak(work: work, output: result) : work
                        let short = freeTemp.map { $0 < need } == true
                        LabeledContent("Disk") {
                            NoteText(need > 0 ? "about \(bytes(need)) for each build" + (freeTemp.map { " · \(bytes($0)) free" } ?? "") : "not known yet", warns: short, .body)
                        }
                        .help("At its peak a build holds its work in Temp (Settings › Folders: the aligned reads in bins, removed as each is sorted) "
                              + "and the \(format) it writes: about \(bytes(work)) of work and \(bytes(result)) of result. The work is removed when the build ends.")
                        if short, let free = freeTemp {
                            Text("Not enough room on Temp’s disk: \(bytes(need - free)) more is needed. Free that much, or set Temp to another disk in Settings › Folders. Otherwise the work goes beside Results or the Reference folder if their disk has room.")
                                .font(.own(.callout)).tracking(0.2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let memoryAdvice {
                        Label(memoryAdvice, systemImage: "exclamationmark.triangle")
                            .warning().fixedSize(horizontal: false, vertical: true)
                            .help("GenACGT never quits another app: save your work in it and quit it yourself (⌘Q). Measured on an M1 Pro with 16 GB, docs/PERFORMANCE.md section 16.")
                    }
                }
                Section {
                    ForEach(allTargets, id: \.self) { row($0) }
                } header: {
                    Heading("Reference")
                } note: {
                    Text.withKeys("Tick several to build them one after another."
                                  + (AppModel.buildsCRAM ? " A build is written as a CRAM: the same reads as a BAM in about half the space. For a BAM, hold ⌥ while clicking Build." : "")
                                  + " To change a build’s aligner, hold ⌥ and click its name." , .callout)
                }
                Section {
                    ForEach([AlignerEngine.minibwa, .bwaMem], id: \.self) { aligner($0) }
                } header: {
                    Heading("Aligners")
                } note: {
                    MoreText("GenACGT builds GRCh38 with minibwa and T2T with bwa-mem4. They serve alike, for health too; bwa-mem4 takes about a tenth longer.",
                     more: "bwa-mem4 gives bwa mem’s own records, byte for byte. Measured on GIAB’s HG002 at 30x, the whole genome against its truth set (docs/VALIDATION.md): SNVs 99.45% precise and 99.13% found with minibwa, 99.36% and 99.25% with bwa mem; indels 94.8% and 92.8%, against 95.0% and 93.0%. In the hard medical genes both find about 93% of SNVs. On T2T both read YFull’s 400,000 Y markers alike (61 apart).")
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 600)
            Divider()
            MakeSheetBar(summary: summary, blocked: blocked, button: picks.count > 1 ? "Build \(picks.count) \(format)s" : "Build \(format)",
                         help: "Start the build; its progress shows under Make."
                             + (AppModel.buildsCRAM ? (optionDown ? " Release Option (⌥) for a CRAM, the smaller file." : " Hold Option (⌥) to write a BAM instead of a CRAM.") : "")) { start() }
        }
        .frame(width: 640)
        .noInitialFocus()
        .onModifierKeysChanged(mask: .option) { _, keys in optionDown = keys.contains(.option) }
        // ⌥ let go while the aligner's menu is open goes to the menu, not here: asked again once it closes, else the button would stay on BAM.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in optionDown = NSEvent.modifierFlags.contains(.option) }
        .task { load() }
        .task {
            while !Task.isCancelled {
                memoryAdvice = OtherAppsMemory.advice()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        // A genome that came while the sheet is open (a tick started it): its build is ready to start.
        .onChange(of: workspace.references.map(\.fasta.path)) { refresh() }
    }

    /// What the button would write now.
    private var format: String { AppModel.buildsCRAM && !optionDown ? "CRAM" : "BAM" }

    // MARK: A build

    private func row(_ target: AppModel.BuildTarget) -> some View {
        let build = build(target), blocked = blocks[target], here = existing(target)
        return HStack(alignment: .top, spacing: Space.md) {
            Toggle("Build \(build.short)", isOn: Binding(get: { ticked.contains(target) && blocked == nil },
                                                        set: { tick in
                if tick {
                    ticked.insert(target)
                    // Everything this build needs starts coming now: the source's genome, its own, then its index.
                    if let input { model.prepareBuild(target, from: input, engine: engine(target)) }
                } else {
                    ticked.remove(target)
                    model.stopPreparing(target)
                }
            }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(blocked != nil)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    if let tag = color(target) { BuildTag(build: tag) }
                    if let own = own(target) {
                        Text(own.fasta.lastPathComponent).font(.own(.body)).lineLimit(1).truncationMode(.middle)
                        Label("Your reference", systemImage: "person.crop.circle").labelStyle(.titleAndIcon).font(.own(.caption)).foregroundStyle(.secondary)
                    } else {
                        Text(build.title).font(.own(.body))
                    }
                }
                Text(own(target).map(ownPurpose) ?? Self.purpose(target, bigY: bigY)).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if own(target) == nil, let reference = reference(target) {
                    Text("On \(reference.fasta.lastPathComponent) · \(said(Self.origin(reference.fasta)))")
                        .font(.own(.caption)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        .help(reference.fasta.path)
                }
                if target == .t2t, ticked.contains(target), let entry = yfullIndexToFetch {
                    Toggle("Also download bwa-mem4’s T2T index, for haplogroup data (\(Int64(entry.bytes).formatted(.byteCount(style: .file))))", isOn: $alsoYFullIndex)
                        .toggleStyle(.checkbox).font(.own(.caption))
                        .help("Haplogroup data (the file for YFull and sites like it) is made from the Y and MT reads aligned with bwa-mem4 on T2T. Its index comes while this build aligns, so it is here when the build ends.")
                }
                if ticked.contains(target), let input, let line = needLine(target, input) {
                    line
                } else if let entry = coming[target] {
                    comingLine(entry)
                } else if let blocked {
                    NoteText(blocked, warns: true).fixedSize(horizontal: false, vertical: true)
                    if own(target) == nil, workspace.reference(for: build) == nil {
                        Button("Download \(build.short)…") {
                            dismiss()
                            // One sheet at a time: the downloads open once this one has gone.
                            Task {
                                try? await Task.sleep(for: .milliseconds(450))
                                model.offerReferenceDownload(build, why: "Building \(build.short)") {
                                    // Another kit open by then: its page is left alone.
                                    if !model.worksOnClosedKit { model.openMake(.bam) }
                                }
                            }
                        }
                        .smallControls()
                        .help("Download \(build.short) from its official source: one prompt, then the download starts")
                    }
                } else if let here {
                    Text("Here already: \(here.url.lastPathComponent)" + (here.forensics?.aligner.map { " · \($0.label)" } ?? ""))
                        .font(.own(.caption)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        .help("\(said(here.origin)): \(here.url.path). A new build of the same coverage takes its name and its place.")
                }
                if blocked == nil, !ticked.contains(target), let index = estimates[target]?.indexSeconds, index > 0 {
                    if let reference = reference(target), let entry = model.indexDownloads.entry(for: reference, engine: engine(target)) {
                        Text("\(engine(target).title)’s index of this reference is downloaded first: \(Int64(entry.bytes).formatted(.byteCount(style: .file))) from GenACGT’s mirror, \(said(AppModel.timeText(index))) at this Mac’s last download speed")
                            .font(.own(.caption)).foregroundStyle(.tertiary)
                    } else {
                        Text("\(engine(target).title)’s index of this reference is built first, once: \(said(AppModel.timeText(index)))")
                            .font(.own(.caption)).foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: Space.sm)
            VStack(alignment: .trailing, spacing: Space.xs) {
                alignerPicker(target)
                if blocked == nil, let estimate = estimates[target] {
                    Text(AppModel.timeText(estimate.seconds)).font(.own(.callout)).monospacedDigit().foregroundStyle(.secondary)
                        .help(Self.basis(estimate))
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    /// What a ticked build still lacks and how far it has come, as the model fetches it (`buildNeeds`): the source's genome,
    /// the build's genome, its aligner's index. Yellow where GenACGT can't fetch it, with what to do.
    private func needLine(_ target: AppModel.BuildTarget, _ input: BuildInput) -> AnyView? {
        let engine = engine(target)
        let say = { (text: String, fraction: Double?, warning: Bool) -> AnyView in
            AnyView(VStack(alignment: .leading, spacing: 2) {
                if let fraction { DNAProgressBar(fraction) }
                NoteText(text, warns: warning).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            })
        }
        switch model.buildNeeds(target, from: input, engine: engine, workspace: workspace, session: session) {
        case .sourceGenome(let entry?):
            let p = model.referenceProgress(entry)
            return say("To read the CRAM: " + (p?.text ?? "\(entry.title) comes first."), p?.fraction, p?.text.contains("not downloaded") == true)
        case .sourceGenome(nil):
            return say("The CRAM was made on a genome GenACGT can’t download: put that FASTA in the Reference Genome folder (Settings › Genomes).", nil, true)
        case .genome(let entry?):
            let p = model.referenceProgress(entry)
            return say(p?.text ?? "\(entry.title) comes first (\(entry.downloadBytes.formatted(.byteCount(style: .file)))).", p?.fraction, p?.text.contains("not downloaded") == true)
        case .genome(nil):
            return say("No \(build(target).short) genome GenACGT can download: put one in the Reference Genome folder.", nil, true)
        case .index(let reference, let entry):
            if let p = model.indexProgress(reference.fasta, engine) { return say(p.text, p.fraction, p.failed) }
            if let entry { return say("\(engine.title)’s index comes next (\(Int64(entry.bytes).formatted(.byteCount(style: .file))) from GenACGT’s mirror).", nil, false) }
            return say("\(engine.title)’s index is not on GenACGT’s mirror for this genome: Build makes it here first (about half an hour).", nil, false)
        case .ready:
            return nil
        }
    }

    /// The genome a build waits for: what comes first, then how far it has come once the tick started it.
    @ViewBuilder
    private func comingLine(_ entry: ReferenceDownload) -> some View {
        let size = entry.downloadBytes.formatted(.byteCount(style: .file))
        let line: String = switch model.referenceDownloads.state(entry) {
        case .downloading(let fraction)?: "Downloading \(entry.build.short) first: \(Int((fraction * 100).rounded()))% of \(size). The build starts by itself once it is here."
        case .waiting?, .choosing?: "\(entry.build.short) is next in the downloads (\(size)); the build starts by itself once it is here."
        case .unpacking?, .checking?, .indexing?: "\(entry.build.short) has come: unpacking and checking it."
        case .failed(let why)?: "\(entry.build.short) could not be downloaded: \(why). Tick again to try once more."
        case .done?, nil: "Ticking it downloads \(entry.build.short) first (\(size) from GenACGT’s mirror, or back from the Trash); the build starts by itself once it is here."
        }
        let failed: Bool = if case .failed? = model.referenceDownloads.state(entry) { true } else { false }
        NoteText(line, warns: failed).fixedSize(horizontal: false, vertical: true)
    }

    /// The aligner for one build, said plainly; with ⌥ held a menu of those that can run it here, GenACGT's pick marked.
    @ViewBuilder
    private func alignerPicker(_ target: AppModel.BuildTarget) -> some View {
        let options = model.alignerOptions(for: build(target))
        let available = options.filter(\.isAvailable)
        if optionDown, available.count > 1 {
            Picker("Aligner for \(build(target).short)", selection: Binding(get: { engine(target) }, set: { engines[target] = $0; refresh() })) {
                ForEach(available) { Text($0.engine.title + ($0.isDefault ? " · GenACGT’s pick" : "")).ownLabel().tag($0.engine) }
            }
            .labelsHidden()
            .fixedSize()
            .help("The aligner that builds \(build(target).short), this time")
        } else {
            Text(engine(target).title).foregroundStyle(.secondary)
                .help(available.count > 1 ? "Hold Option (⌥) to choose another aligner" : options.first { !$0.isAvailable }?.unavailable ?? "The one aligner that can build it here")
        }
    }

    /// One aligner: what it is, and why it can't run here when it can't.
    private func aligner(_ engine: AlignerEngine) -> some View {
        let why = model.alignerOptions(for: nil).first { $0.engine == engine }?.unavailable
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Space.sm) {
                Text(engine.title).font(.own(.body)).foregroundStyle(why == nil ? .primary : .secondary)
                if why != nil { Text("Not on this Mac").font(.own(.caption)).foregroundStyle(.tertiary) }
            }
            Text(engine.about).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let why { Text(why).font(.own(.caption)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// A Big Y holds the Y alone, tested in part: T2T is not "the best Y" for it (docs/BIGY.md).
    private var bigY: Bool { model.kitCard(for: session)[.testType]?.hasPrefix("Big Y") == true }

    static func purpose(_ target: AppModel.BuildTarget, bigY: Bool = false) -> String {
        if bigY, target == .t2t { return "T2T’s reference. For a Big Y it adds no new data you can trust (see the note above)." }
        return switch target {
        case .grch37: "Only for a service that asks for a GRCh37 (hg19) BAM. Microarray files are made from GRCh38."
        case .grch38: "The main build: Health Reports, whole-genome VCFs, and the microarray files (23andMe, GEDmatch, MyHeritage) on GRCh37 positions."
        case .t2t: "The complete genome, without gaps: the best Y for haplogroups."
        case .own: "A reference you put in the Reference Genome folder."
        }
    }

    /// What an own FASTA is, as far as its contigs tell, and what a BAM on it serves.
    private func ownPurpose(_ reference: ReferenceStatus) -> String {
        let who = Self.origin(reference.fasta) == "yours" ? "You put it in the Reference Genome folder" : "GenACGT downloaded it"
        if let known = KnownReferences.identify(reference.contigs ?? []) {
            return "\(known.title). \(who). A BAM on it is a \(known.genomeBuild?.short ?? "") BAM like any other."
        }
        if let build = reference.assembly {
            return "\(build.short), \(reference.identity?.extras.isEmpty == false ? "with " + reference.identity!.extras.formatted(.list(type: .and)) : "a version GenACGT doesn’t list"). \(who). A BAM on it is a \(build.short) BAM."
        }
        return "A build GenACGT doesn’t recognise (\((reference.contigs?.count ?? 0).formatted()) contigs). \(who). The BAM is made and kept, named Own; haplogroups, exports, and Health Reports need GRCh37, GRCh38, or T2T."
    }

    static func basis(_ estimate: AppModel.BuildEstimate) -> String {
        let threads = "\(estimate.threads) threads. "
        switch estimate.basis {
        case .thisMac(let runs): return threads + "From \(runs) \(runs == 1 ? "build" : "builds") on this Mac."
        case .sameChip(let chip, let runs): return threads + "From \(runs) verified \(runs == 1 ? "build" : "builds") on a Mac with the same chip (\(chip)); this Mac’s own builds will correct it."
        case .otherMacs(let runs, let calibrated):
            return threads + "Carried from \(runs) \(runs == 1 ? "build" : "builds") on other Macs or of other kinds, by each chip’s speed"
                + (calibrated > 0 ? ", corrected by how this Mac ran its own \(calibrated) \(calibrated == 1 ? "build" : "builds")." : "; this Mac’s first build will correct it.")
        case .rough: return threads + "A rough figure from the aligner’s measured speed elsewhere; this Mac’s first build will correct it."
        }
    }

    /// The whole genome the kit has on this build already: yours first, then the lab's.
    private func existing(_ target: AppModel.BuildTarget) -> AlignedSource? {
        let matching = genomes.filter { genome in
            guard let build = ReferenceBuild(text: genome.assembly) else { return false }
            if case .own = target { return false }
            return build == color(target) || (target == .grch37 && build == .hg19)
        }
        return matching.first { !$0.origin.hasPrefix("Lab") } ?? matching.first
    }

    // MARK: State

    private func load() {
        // The candidates are a build of their own (Run › Align Candidates to T2T), not a whole genome.
        let all = model.buildInputs(workspace, session: session).filter { !$0.isCandidates }
        let realigns = { (input: BuildInput) -> Bool in if case .bam = input.source { true } else { false } }
        hidesRealign = all.contains { !realigns($0) } && all.contains(where: realigns) && !NSEvent.modifierFlags.contains(.option)
        inputs = hidesRealign ? all.filter { !realigns($0) } : all
        genomes = model.alignedSources(workspace, session: session).filter { !AssemblyPart.isPart($0.assembly) }
        freeTemp = DiskRoom.free(at: session.tempFolder)
        refresh()
        // The first build the kit lacks comes ticked, GRCh38 then T2T, when its genome is here (a tick downloads one that is not).
        if let first = Self.targets.first(where: { existing($0) == nil && blocks[$0] == nil && coming[$0] == nil }) {
            // Only the tick: nothing is fetched until the person ticks a build themselves (25 November 2026: T2T's index
            // started downloading when the sheet merely opened with T2T ticked).
            ticked = [first]
        }
        loaded = true
    }

    /// Why each build can't start, and what each would take, for the reads and aligners chosen now.
    private func refresh() {
        var blocks: [AppModel.BuildTarget: String] = [:]
        var estimates: [AppModel.BuildTarget: AppModel.BuildEstimate] = [:]
        var coming: [AppModel.BuildTarget: ReferenceDownload] = [:]
        for target in allTargets {
            let build = build(target), engine = engine(target)
            guard let reference = reference(target) else {
                if own(target) == nil, let entry = model.referenceDownload(for: build) { coming[target] = entry }
                else { blocks[target] = "No \(build.short) reference in the Reference Genome folder." }
                continue
            }
            guard let input else { continue }
            if case .bam(let url, _) = input.source, input.needsReference {
                // One GenACGT can download comes with the tick (`prepareBuild`); only an unknown one blocks.
                if case .sourceGenome(nil) = model.buildNeeds(target, from: input, engine: engine, workspace: workspace, session: session) {
                    blocks[target] = "\(url.lastPathComponent) needs the reference it was made with in the Reference Genome folder."
                }
                continue
            }
            let findings = workspace.findings(for: build == .t2t ? .alignT2T : .align, session: session, engine: engine,
                                              indexComes: model.indexDownloads.entry(for: reference, engine: engine)?.isPublished == true,
                                              reference: reference, hasSource: true)
            if let block = findings.first(where: { $0.level == .blocking }) {
                blocks[target] = "\(block.title). \(block.detail)"
                continue
            }
            estimates[target] = model.buildEstimate(pick(target, engine: engine), from: input.source, in: workspace)
        }
        self.blocks = blocks
        self.estimates = estimates
        self.coming = coming
    }

    private func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }

    // MARK: Start

    private var summary: String {
        let picks = picks
        guard !picks.isEmpty else { return "" }
        let seconds = picks.compactMap { estimates[$0.target]?.total }.reduce(0, +)
        return (picks.count == 1 ? picks[0].title : "\(picks.count) builds, one after another")
            + (seconds > 0 ? " · \(AppModel.timeText(seconds))" + (picks.count > 1 || estimates[picks[0].target]?.indexSeconds ?? 0 > 0 ? " in all" : "") : "")
    }

    private var blocked: String? {
        guard loaded else { return "" }
        if input == nil { return "No FASTQ or whole-genome BAM in Source to build from." }
        if model.runs.isBusy { return "One run at a time: wait for the run that is going." }
        if picks.isEmpty {
            if let target = allTargets.first(where: { ticked.contains($0) }), let why = blocks[target] { return why }
            return "Tick the build to make."
        }
        return nil
    }

    /// bwa-mem4's T2T index, when a T2T build on minibwa is ticked and that index is on the mirror but not here.
    private var yfullIndexToFetch: IndexCatalog.Entry? {
        guard engine(.t2t) == .minibwa, let reference = workspace.reference(for: .t2t), !reference.hasMem4Index,
              model.indexDownloads.state(reference.fasta, .bwaMem) == nil,
              let entry = model.indexDownloads.entry(for: reference, engine: .bwaMem), entry.isPublished else { return nil }
        return entry
    }

    private func start() {
        guard let input else { return }
        let picks = picks
        guard !picks.isEmpty else { return }
        if alsoYFullIndex, picks.contains(where: { $0.target == .t2t }), let entry = yfullIndexToFetch, let reference = workspace.reference(for: .t2t) {
            model.indexDownloads.start(entry, for: reference.fasta)
        }
        dismiss()
        model.startBuilds(picks, from: input, asBAM: format == "BAM")
    }
}
