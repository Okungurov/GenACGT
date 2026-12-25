import GenACGTKit
import SwiftUI

/// The top of a Make sheet: its task as the title, and in one line what the task gives. The three sheets share it,
/// so each opens the same way.
struct MakeSheetHeader: View {
    let sheet: MakeSheet
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: Space.md) {
            SignView(sign: sheet.sign, side: 24).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(Palette.bases(in: sheet.task)).font(.strong(.body))
                Text(detail).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.lg)
        .padding(.bottom, Space.md)
        .accessibilityElement(children: .combine)
    }
}

/// The bottom of a Make sheet: what will happen (or, in yellow, why it can't), Cancel, and the button named by the action.
struct MakeSheetBar: View {
    @Environment(\.dismiss) private var dismiss
    /// What the button would start: "2 builds · about 5 h".
    var summary: String
    /// Why the button can't start anything now; shown in place of the summary.
    var blocked: String?
    var button: String
    var help: String
    var start: () -> Void

    var body: some View {
        HStack(spacing: Space.sm) {
            NoteText(blocked ?? summary, warns: blocked != nil, .callout)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.sm)
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(button, action: start)
                .keyboardShortcut(.defaultAction)
                .disabled(blocked != nil)
                .help(blocked ?? help)
        }
        .padding(Space.lg)
    }
}

/// Make FASTQ (the FASTQ tile, Make › Make FASTQ… Command-1): the reads as files. What it does follows what Source
/// holds: the lab's lanes are joined into one pair; a pair whose mates are out of step is written again in step; with
/// no FASTQ, a BAM or CRAM is turned back into reads (one file when the reads have no mates: MyHeritage's low-pass
/// Ultima genomes). One of them per run.
struct FASTQSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workspace: SessionWorkspace
    let session: WGSSession

    @State private var state = AppModel.FASTQState()
    @State private var chosen: AppModel.FASTQAction?
    @State private var sourcePath: String?
    @State private var coverage: [String: Double] = [:]
    @State private var freeTemp: Int64?
    @State private var loaded = false

    private var action: AppModel.FASTQAction? { chosen.flatMap { state.actions.contains($0) ? $0 : nil } ?? state.actions.first }
    private var source: AlignedSource? { state.sources.first { $0.id == sourcePath } ?? state.sources.first }
    private var kit: KitIdentity { model.kit(for: session) }

    var body: some View {
        VStack(spacing: 0) {
            MakeSheetHeader(sheet: .fastq, detail: "The reads as files: for a build, for a service that asks for FASTQ, or to keep.")
            Form {
                Section(own: "This Kit’s Reads") { holdings }
                if state.actions.count > 1 {
                    Section(own: "Make") {
                        Picker("Make", selection: Binding(get: { action ?? .join }, set: { chosen = $0 })) {
                            ForEach(state.actions) { Text($0.title).ownLabel().tag($0) }
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    }
                }
                if let action {
                    Section(own: state.actions.count > 1 ? "What Happens" : action.title) { details(action) }
                } else if loaded {
                    Section {
                        Label(workspace.inputs.isEmpty ? "Source holds no FASTQ, BAM, or CRAM: choose the lab’s folder as Source first."
                                                       : "The lab’s FASTQ is ready as it is: there is nothing to make.",
                              systemImage: workspace.inputs.isEmpty ? "exclamationmark.triangle" : "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 520)
            Divider()
            MakeSheetBar(summary: summary, blocked: blocked, button: action?.button ?? "Make FASTQ",
                         help: "Start the run; its progress shows under Make") { start() }
        }
        .frame(width: 560)
        .noInitialFocus()
        .task {
            state = model.fastqState(workspace, session: session)
            freeTemp = DiskRoom.free(at: session.tempFolder)
            loaded = true
            coverage = await AppModel.cachedCoverage(of: state.sources.filter { $0.coverage == nil }.map(\.url))
        }
    }

    // MARK: What the kit has

    @ViewBuilder
    private var holdings: some View {
        let lab = workspace.fastqInputs
        LabeledContent("From the lab") {
            if lab.isEmpty {
                Text("No FASTQ").foregroundStyle(.secondary)
            } else {
                Text("\(state.lanes.count > 1 ? "\(state.lanes.count) lanes" : state.lanes.count == 1 ? "One pair" : "Single-end reads") · \(bytes(lab.map(\.size).reduce(0, +)))")
                    .foregroundStyle(.secondary)
            }
        }
        if let made = state.made {
            LabeledContent("Made here") {
                Text(made.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        if !state.sources.isEmpty {
            LabeledContent("BAM and CRAM") {
                Text(state.sources.count == 1 ? state.sources[0].url.lastPathComponent : "\(state.sources.count) whole genomes")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    // MARK: One action

    @ViewBuilder
    private func details(_ action: AppModel.FASTQAction) -> some View {
        switch action {
        case .join:
            let total = state.lanes.map(\.size).reduce(0, +)
            MoreText("One R1 and one R2 from the lab’s \(state.lanes.count) lanes. The reads don’t change, and the lab’s files stay.",
                     more: "The lab sent the reads in \(state.lanes.count) lanes. Joining writes one R1 and one R2, the lanes end to end in order; nothing is decoded, so no read changes. The lab’s files stay.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledContent("Makes") { names([base() + "R1.fastq.gz", base() + "R2.fastq.gz"]) }
            LabeledContent("Size", value: "about \(bytes(total)), in Results")
            Label("The same size as the lanes: nothing is recompressed. A build does not need this pair: it reads the lanes as they are and keeps each lane’s read group. Join only to hand one pair on.", systemImage: "info.circle")
                .font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .fix:
            MoreText("R1 and R2 are out of step. GenACGT writes a new pair in order; the lab’s files stay.",
                     more: "R1 and R2 do not hold the reads in the same order, so no aligner can pair them. GenACGT writes a new pair with each read next to its mate; the builds then read that one. The lab’s files stay.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let pair = state.pairToFix {
                LabeledContent("Pair") { names(pair.files.map(\.lastPathComponent)) }
                LabeledContent("Makes") { names([base() + "R1.fastq.gz", base() + "R2.fastq.gz"]) }
                room(pair.size * 2)
            }
        case .unalign:
            if state.sources.count > 1 {
                Picker("From", selection: Binding(get: { source?.id ?? "" }, set: { sourcePath = $0 })) {
                    ForEach(state.sources) { Text(sourceTitle($0)).ownLabel().tag($0.id) }
                }
            } else if let source {
                LabeledContent("From") { Text(sourceTitle(source)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            if let source {
                let single = model.isSingleEnd(source)
                LabeledContent("Reads") {
                    Text(single == true ? "Single-end, no mates: one file" : single == false ? "Paired: R1 and R2" : "Not counted yet: a pair, or one file when the reads have no mates")
                        .foregroundStyle(.secondary)
                }
                if single == true {
                    Text(lowPass(source) ? "A low-pass genome read on one end (MyHeritage’s Ultima kits): its FASTQ is one file, and every build reads it as it is."
                                         : "These reads have no mates: their FASTQ is one file, and every build reads it as it is.")
                        .font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Makes") {
                    names(single == true ? [base(source) + "fastq.gz"] : [base(source) + "R1.fastq.gz", base(source) + "R2.fastq.gz"])
                }
                room(source.size * (source.url.isCRAM ? 3 : 2))
            }
        }
    }

    private func names(_ names: [String]) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            ForEach(names, id: \.self) { Text($0).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
        }
    }

    /// Temp the run's work takes, against what is free there.
    private func room(_ need: Int64) -> some View {
        LabeledContent("Work in Temp") {
            NoteText("about \(bytes(need))" + (freeTemp.map { " · \(bytes($0)) free" } ?? ""), warns: freeTemp.map { $0 < need } == true, .body)
        }
        .help("While it runs, the reads are written once more into Temp (Settings › Folders); the folder goes when the run ends")
    }

    private func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }

    private func sourceTitle(_ source: AlignedSource) -> String {
        var text = "\(source.url.lastPathComponent) · \(source.assembly)"
        if let depth = model.coverage(of: source, known: coverage) { text += " · \(ArtifactNaming.coverageText(depth))" }
        return text
    }

    private func lowPass(_ source: AlignedSource) -> Bool {
        (model.coverage(of: source, known: coverage) ?? model.kitCard(for: session).coverage).map { $0 < KitCard.lowPassCoverage } ?? false
    }

    /// "Nebula_NG12_FASTQ_35.2x.": what the run names its files, before R1.fastq.gz.
    private func base(_ source: AlignedSource? = nil) -> String {
        let card = model.kitCard(for: session).coverage
        let depth = source.map { model.coverage(of: $0, known: coverage) ?? card } ?? card
        return ArtifactNaming.fileName(kit: kit, assembly: "FASTQ", coverage: depth, ext: "")
    }

    // MARK: Start

    private var summary: String {
        guard let action else { return "" }
        // A CRAM without its reference: Make FASTQ says which one it needs and offers it (`offerReference`), then goes on.
        if action == .unalign, let source, source.waitsForReference {
            return "\(source.url.lastPathComponent) is read with its reference, which isn’t here yet: Make FASTQ says which one and gets it"
        }
        return "Into \((session.resultsLayout?.folder(for: .fastq).path as NSString?)?.abbreviatingWithTildeInPath ?? "Results")"
    }

    private var blocked: String? {
        guard action != nil else { return loaded ? "Nothing to make" : "" }
        if model.runs.isBusy { return "One run at a time: wait for the run that is going." }
        return nil
    }

    private func start() {
        guard let action else { return }
        let source = source
        dismiss()
        switch action {
        case .join: model.startMergeLanes()
        case .fix: model.startRepairPair()
        case .unalign: if let source { model.startUnalign(source) }
        }
    }
}
