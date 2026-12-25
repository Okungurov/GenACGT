import AppKit
import GenACGTKit
import SwiftUI

// MARK: S-010 Files in Reads

/// What one input is, in words: kind, size, build or sequencer, read length.
struct InputFacts {
    let input: SequencingInput
    let forensics: InputForensics?
    /// The pair GenACGT wrote in its place (Fix Pair, joined lanes): the builds read that one, so this pair's problems are settled.
    var fixedBy: String? = nil

    var problem: Bool {
        switch forensics {
        case .unreadable: true
        case .fastq(let f): !f.problems.isEmpty && fixedBy == nil
        default: false
        }
    }

    /// "FASTQ pair · 12.2 MB · Illumina NovaSeq 6000 · 100 bp"
    var summary: String {
        var parts = [kindText, input.size.formatted(.byteCount(style: .file))]
        switch forensics {
        case .bam(let f):
            parts.append(f.identity.isHg19 ? "hg19" : f.identity.build?.rawValue ?? "unknown build")
            if let sample = f.samples.first { parts.append(sample) }
            if !f.isCoordinateSorted { parts.append("not sorted") }
        case .fastq(let f):
            if let model = f.reads.instrument?.title { parts.append(model) }
            parts.append(f.reads.lengthText)
            if !f.problems.isEmpty {
                let settled = fixedBy.map { "\n\nFixed: the builds use \($0) instead." } ?? ""
                return parts.joined(separator: " · ") + "\n\n" + f.problems.joined(separator: "\n") + settled
            }
        case .unreadable(let message):
            return message
        case nil:
            break
        }
        return parts.joined(separator: " · ")
    }

    /// For the tile: kind, size, and the build of a BAM or CRAM.
    var short: String {
        var parts = [kindText, input.size.formatted(.byteCount(style: .file))]
        switch forensics {
        case .bam(let f): parts.append(f.identity.isHg19 ? "hg19" : f.identity.build?.rawValue ?? "unknown build")
        case .unreadable: return "can’t read"
        case .fastq(let f) where !f.problems.isEmpty && fixedBy != nil: parts.append("fixed")
        case .fastq(let f) where !f.problems.isEmpty: parts.append(f.problems.first?.contains("copy") == true || f.problems.first?.contains("same file") == true ? "R2 is not R1’s mate" : "check the pair")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    var kindText: String {
        switch input.kind {
        case .fastqPair: "FASTQ pair"
        case .fastqSingle: "FASTQ"
        case .bam: "BAM"
        case .cram: "CRAM"
        case .ora: "ORA"
        }
    }
}

// MARK: S-011 S-012 Forensics sheet

struct ForensicsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let input: SequencingInput
    let forensics: InputForensics?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch forensics {
                case .bam(let f): BAMFacts(f: f)
                case .fastq(let f): FASTQFacts(f: f, input: input)
                case .unreadable(let message): Section { Label(message, systemImage: "exclamationmark.triangle").warning(.body) }
                case nil: Section { ProgressView() }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(Space.lg)
        }
        .frame(width: 620, height: 640)
        .noInitialFocus()
    }
}

private struct BAMFacts: View {
    let f: BAMForensics

    var body: some View {
        Section(own: "Reference") {
            LabeledContent("Build", value: f.identity.isHg19 ? "hg19 (UCSC GRCh37)" : f.identity.build?.title ?? "Not recognized")
            LabeledContent("Contig names", value: f.identity.naming.example)
            LabeledContent("Contigs", value: "\(f.identity.totalContigs) (\(f.identity.primaryContigs) chromosomes)")
            if !f.identity.extras.isEmpty { LabeledContent("Extra sequences", value: f.identity.extras.joined(separator: ", ")) }
            if let mt = f.identity.mitochondrionLength { LabeledContent("Mitochondrion", value: "\(mt.formatted()) bp \(mt == 16_569 ? "(rCRS)" : mt == 16_571 ? "(Yoruba)" : "")") }
            if let path = f.referencePath { LabeledContent("Aligned against") { Text(verbatim: path).textSelection(.enabled).lineLimit(2).truncationMode(.middle) } }
            LabeledContent("MD5 checksums", value: f.hasMD5 ? "Present" : "None")
        }
        Section(own: "Processing") {
            LabeledContent("Sort order", value: f.sortOrder)
            LabeledContent("Aligner", value: f.aligner?.label ?? "Not recorded")
            LabeledContent("Duplicates", value: f.duplicatesMarked ? "Marked (\(f.programs.first { $0.role == .duplicateMarking }?.label ?? ""))" : "Not marked")
            if f.programs.contains(where: { $0.role == .recalibration }) { LabeledContent("Base recalibration", value: "GATK BQSR") }
            ForEach(Array(f.programs.enumerated()), id: \.offset) { index, program in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(index + 1). \(said(program.label))")
                    if let command = program.commandLine {
                        Text(command).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
                    }
                }
            }
        }
        Section(own: "Samples") {
            ForEach(Array(f.readGroups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(group.sample ?? "No sample name") · \(group.id)")
                    Text([group.platform, group.platformModel, group.library.map { "library \($0)" }, group.center.map { "center \($0)" }, group.date]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.own(.caption)).foregroundStyle(.secondary)
                }
            }
            if f.readGroups.isEmpty { Text("No read groups").foregroundStyle(.secondary) }
        }
        if let reads = f.reads {
            ReadFacts(reads: reads)
        }
        if !f.comments.isEmpty {
            Section(own: "Comments") { ForEach(f.comments, id: \.self) { Text($0).font(.own(.callout)) } }
        }
    }
}

private struct FASTQFacts: View {
    let f: FASTQForensics
    let input: SequencingInput

    var body: some View {
        Section(own: "Files") {
            ForEach(input.files, id: \.self) { Text($0.lastPathComponent).lineLimit(1).truncationMode(.middle) }
            LabeledContent("Size", value: input.size.formatted(.byteCount(style: .file)))
        }
        ReadFacts(reads: f.reads)
        Section(own: "Library") {
            LabeledContent("Quality encoding", value: f.quality.rawValue)
            if let index = f.indexSequence { LabeledContent("Index", value: index) }
            if !f.lanes.isEmpty { LabeledContent("Lanes", value: f.lanes.joined(separator: ", ")) }
            if let mate = f.mate { LabeledContent("Read", value: "\(mate)") }
            ForEach(f.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").warning(.body) }
        }
    }
}

private struct ReadFacts: View {
    let reads: ReadSample

    var body: some View {
        Section(own: "Reads (first \(reads.count))") {
            LabeledContent("Length", value: reads.lengthText)
            if let i = reads.instrument {
                LabeledContent("Sequencer", value: i.title)
                if let id = i.instrumentID { LabeledContent("Instrument", value: id) }
                if let run = i.runNumber { LabeledContent("Run", value: run) }
                if let flowcell = i.flowcell { LabeledContent("Flow cell", value: flowcell) }
            } else {
                LabeledContent("Sequencer", value: "Not recognized from read names")
            }
            if let name = reads.firstName { LabeledContent("First read") { Text(verbatim: name).textSelection(.enabled).lineLimit(1) } }
        }
    }
}

// MARK: S-013 S-014 Reference Guardian

struct GuardianSection: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let session: WGSSession

    var body: some View {
        Section {
            if workspace.references.isEmpty {
                FindingRow(finding: GuardianFinding(level: .blocking, title: "No reference genome",
                    detail: session.folders[.reference] == nil ? "Choose a folder that holds your references, or download them: GRCh38 and T2T-CHM13 can sit side by side."
                                                              : "The folder has no FASTA file. Download the references into it, or choose another folder."))
                HStack {
                    Button(session.folders[.reference] == nil ? "Choose Folder…" : "Choose Another Folder…") { model.chooseFolder(.reference) }
                        .help("Choose the Reference Genome folder (Option-Command-2)")
                    Button("Download References…") { model.showSettings(.genomes) }
                        .buttonStyle(OwnButton(prominent: true))
                        .help("Download GRCh38 and T2T-CHM13 (Option-Command-D)")
                }
            }
            ForEach(workspace.references, id: \.fasta) { reference in
                VStack(alignment: .leading, spacing: Space.xs) {
                    LabeledContent(reference.fasta.lastPathComponent) {
                        Text(reference.assembly?.title ?? "Build not recognized").foregroundStyle(.secondary)
                    }
                    HStack(spacing: Space.lg) {
                        IndexBadge(title: ".fai", present: reference.hasFAI)
                        IndexBadge(title: "minibwa", present: reference.hasMinibwaIndex)
                        IndexBadge(title: "bwa-mem4", present: reference.hasMem4Index)
                    }
                    // A file GenACGT cannot use is a note here, not an error: the folder may hold other copies.
                    ForEach(ReferenceGuardian.check(reference: reference, for: .export).filter { $0.level == .blocking }) { finding in
                        FindingRow(finding: GuardianFinding(level: .note, title: "Not used: \(finding.title.lowercased())", detail: finding.detail))
                    }
                }
            }
            if workspace.reference(for: .t2t) == nil, !workspace.references.isEmpty {
                FindingRow(finding: GuardianFinding(level: .note, title: "No T2T-CHM13 reference",
                    detail: "A build on T2T needs chm13v2.0.fa in the Reference Genome folder (or a subfolder)."))
                Button("Download T2T-CHM13…") { model.showSettings(.genomes) }
                    .help("Download chm13v2.0.fa from the T2T Consortium (Option-Command-D)")
            }
            ForEach(workspace.alignedInputs) { input in
                if let f = workspace.bamForensics(input) {
                    let findings = ReferenceGuardian.compare(input: f, reference: workspace.exportReference(f),
                                                             for: .export).filter { $0.level >= .note }
                    ForEach(findings) { FindingRow(finding: $0, prefix: input.name) }
                }
            }
        } header: {
            Heading("Reference Guardian")
        } note: {
            Text("Missing indexes are built before the first run that needs them.")
        }
    }
}

private struct IndexBadge: View {
    let title: String
    let present: Bool
    var body: some View {
        Label(title, systemImage: present ? "checkmark.circle.fill" : "clock")
            .font(.own(.caption))
            .foregroundStyle(present ? .green : .secondary)
            .help(present ? "\(title) index is ready" : "\(title) index is built before the first run that needs it")
    }
}

struct FindingRow: View {
    let finding: GuardianFinding
    var prefix: String?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(prefix.map { "\($0): \(finding.title)" } ?? finding.title)
                Text(finding.detail).font(.own(.callout)).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }

    private var symbol: String {
        switch finding.level {
        case .ok: "checkmark.circle.fill"
        case .note: "info.circle.fill"
        case .fixable: "wrench.and.screwdriver.fill"
        case .blocking: "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch finding.level {
        case .ok: .green
        case .note: .secondary
        case .fixable: Palette.warning
        case .blocking: .red
        }
    }
}

// MARK: S-015 S-016 S-017 S-018 Runs

struct RunSection: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession

    var body: some View {
        if let active = model.runs.active, active.record.sessionID == session.id {
            PageCard(title: "Run") {
                VStack(alignment: .leading, spacing: Space.sm) {
                    ActiveRunView(active: active)
                    if !model.runs.queue.isEmpty {
                        Divider()
                        HStack {
                            Label("Next: \(model.runs.queue.map { said($0.title) }.joined(separator: " → "))", systemImage: "list.number")
                                .font(.own(.callout)).foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear Queue") { model.runs.clearQueue() }
                                .help("Run only the current step")
                        }
                    }
                }
                .padding(Space.md)
            }
        } else if model.runs.lastOutcomeSession == session.id, let (status, message) = model.runs.lastOutcome, status != .succeeded, !message.isEmpty {
            PageCard(title: "Run") {
                VStack(alignment: .leading, spacing: Space.sm) {
                    if status == .interrupted || status == .cancelled {
                        // Stopped, by the person or from outside: nothing failed, so no red and no error report.
                        Label(message, systemImage: "stop.circle").warning(.body).textSelection(.enabled)
                    } else if let explanation = RunFailure.explain(message) {
                        Label(explanation.what, systemImage: "xmark.octagon").failure(.body, strong: true).textSelection(.enabled)
                        Text(explanation.fix).foregroundStyle(.secondary).textSelection(.enabled)
                        DisclosureGroup("Details") { Text(message).font(.own(.callout)).foregroundStyle(.secondary).textSelection(.enabled) }
                    } else {
                        Label(message, systemImage: "xmark.octagon").failure(.body).textSelection(.enabled)
                    }
                    if status == .failed {
                        Button("Copy Error Report…") { model.copyErrorReport() }
                            .help("Copy what failed, with no names or numbers, to send to the developer (⌃⌥⌘E)")
                        Button("Make Error Report…") { model.makeErrorReport() }
                            .help("Save what failed as a report to read or send: a .md for people and a .json for a program (⇧⌃⌘E)")
                    }
                }
                .padding(Space.md)
            }
        }
    }
}

struct ActiveRunView: View {
    @Environment(AppModel.self) private var model
    let active: RunController.Active
    @State private var showsLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack {
                Text(Palette.bases(in: active.plan.title)).font(.strong(.body))
                Spacer()
                // The answer people look for first, top right: how long the whole run has left (the person's choice,
                // 19 November 2026; the time it has gone stands below).
                TimelineView(.periodic(from: active.record.startedAt, by: 1)) { context in
                    // The time in the colour of the build it writes or reads (T2T red, GRCh38 orange, GRCh37 blue), as the
                    // Live Activity's: the bar is DNA, the time says the build (16 December 2026, the person's choice).
                    Text(remaining(active.estimate(at: context.date).total))
                        .monospacedDigit().foregroundStyle(timeColour)
                        .help("The whole run's time left, from the speed so far; it settles after the first steps")
                }
            }
            // The whole run's share by its steps' weights, as the title bar and the Live Activity say it (steps counted alike
            // put a run of seven steps at 43% the moment its fourth, the longest, began).
            TimelineView(.periodic(from: active.record.startedAt, by: 1)) { context in
                let share = active.estimate(at: context.date).fraction
                if active.progress.genome != nil {
                    // Where the genome strip shows the DNA, the run's share above it is a plain bar in its build's colour
                    // (16 December 2026, the person's choice); everywhere else a stretch of DNA.
                    ProgressView(value: min(max(share, 0), 1)).tint(timeColour)
                } else {
                    DNAProgressBar(share)
                }
            }
            if let genome = active.progress.genome { GenomeStrip(genome: genome) }
            HStack {
                Text("Step \(active.stepIndex + 1) of \(active.stepCount): \(said(active.stepTitle))")
                if let detail = active.progress.detail { Text("· \(said(detail))").foregroundStyle(.secondary) }
            }
            .font(.own(.callout))
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let estimate = active.estimate(at: context.date)
                // How long it has gone, then this step's own progress and time left, then the whole run's share by weight.
                let gone = Duration.seconds(context.date.timeIntervalSince(active.record.startedAt)).formatted(.time(pattern: .hourMinuteSecond))
                // The whole run's share only when it says something the step's does not (one long step is most of a run).
                let step = active.progress.fraction
                let differs = step.map { abs($0 - estimate.fraction) >= 0.02 } ?? true
                // The step's own time left only when it is not the run's (top right) over again: steps after it take a minute or more.
                let stepLeft: String = {
                    guard let left = estimate.step, let total = estimate.total, total - left < max(60, total * 0.1) else { return " · " + remaining(estimate.step) }
                    return ""
                }()
                // Only what is known: a step that tells no progress has no share and no time of its own.
                Text("Running \(gone)" + (step.map { " — this step \(percentText($0))" + stepLeft } ?? "")
                     + (differs ? " — whole run \(percentText(estimate.fraction))" : ""))
                    .font(.own(.callout)).monospacedDigit().foregroundStyle(.secondary)
                    .help("Estimated from the speed so far; it settles after the first steps")
            }
            if active.paused {
                Label(active.pausedByGuard ? "Paused by the RAM guard: memory is almost full. The run resumes when memory frees up."
                                            : "Paused. The tools keep their memory but use no CPU.",
                      systemImage: "pause.circle")
                    .warning()
            }
            HStack(spacing: Space.sm) {
                Button(active.paused ? "Resume" : "Pause") { model.runs.togglePause() }
                    .help("Pause or resume every tool of this run (Option-Command-P)")
                Button("Cancel Run", role: .destructive) { model.runs.cancel() }
                    .help("Stop the run (Command-Period)")
                Spacer()
                Toggle(isOn: $showsLog) { Text("Show Log").ownLabel() }.toggleStyle(.button)
            }
            if showsLog {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(active.log.suffix(200).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id("log")
                    }
                    .frame(height: 180)
                    .onChange(of: active.log.count) { proxy.scrollTo("log", anchor: .bottom) }
                }
            }
        }
        .padding(.vertical, Space.xs)
    }

    /// The build the run writes or reads, by its colour; secondary when it names none.
    private var timeColour: Color {
        (AppModel.reference(of: active.plan) ?? active.progress.genome?.assembly.flatMap(ReferenceBuild.init(text:)))?.color ?? .secondary
    }
}

/// "78%", or "—" while the step reports no progress.
func percentText(_ fraction: Double?) -> String {
    guard let fraction, fraction.isFinite else { return "—" }
    return "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
}

/// The time left in a few letters, for a narrow title bar: "<1 min", "12 min", "2 h 5 min".
func shortRemaining(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite else { return "…" }
    if seconds < 60 { return "<1 min" }
    return Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
}

/// "about 12 min left", "estimating…"
func remaining(_ seconds: TimeInterval?) -> String {
    guard let seconds, seconds.isFinite else { return "estimating…" }
    if seconds < 60 { return "under a minute left" }
    let text = Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
    return "about \(text) left"
}

struct ReferenceSummary {
    var line: String
    var level: GuardianFinding.Level

    @MainActor
    init(workspace: SessionWorkspace) {
        guard !workspace.references.isEmpty else {
            line = "No FASTA found: download the references"
            level = .blocking
            return
        }
        // The lab's files need the reference they were made with.
        let labFindings = workspace.alignedInputs.compactMap(workspace.bamForensics).flatMap { f in
            ReferenceGuardian.compare(input: f, reference: workspace.exportReference(f), for: .export)
        }
        if let worst = labFindings.filter({ $0.level >= .fixable }).max(by: { $0.level < $1.level }) {
            line = worst.title
            level = worst.level
            return
        }
        line = ""
        level = .ok
    }
}

