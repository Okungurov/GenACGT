import GenACGTKit
import SwiftUI

/// Source Health, Health part (a): how good the kit's whole-genome file is and what it is good enough for (Kit `KitQuality`), under
/// Source since it judges the lab's files. From the statistics already measured; Full Statistics adds breadth and base
/// quality. Not a diagnosis.
extension AppModel {
    /// View › Show Source Quality (⇧⌘I): the open kit's Source Quality in a window of its own (9 December 2026, the person's
    /// wish: the page keeps one line, so Make sits right under Source).
    func revealSourceHealth() {
        guard let id = selectedSessionID else { return }
        openWindowAction?(id: SourceQualityWindow.id, value: id)
    }
}

struct HealthSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let workspace: SessionWorkspace
    let session: WGSSession
    /// In its own window (`SourceQualityWindow`) it shows everything; on the kit's page it is one line that opens that window.
    var inWindow = false
    /// In Source's title row (9 December 2026, the person's wish): the seal and the summary, a click opens the window.
    var inline = false

    /// The file it judges: the one picked in its header, else the lab's whole-genome file (a Y and MT cut is skipped).
    private var selected: StatsSource? {
        let all = StatsSource.all(workspace)
        if let id = model.statsStore.selection, let picked = all.first(where: { $0.id == id }) { return picked }
        return all.first { !$0.isPartBuild && model.statsStore.stats[$0.id]?.coversGenome == true } ?? all.first
    }

    private var measured: (source: StatsSource, stats: AlignmentStats)? {
        guard let source = selected, let stats = model.statsStore.stats[source.id], stats.coversGenome else { return nil }
        return (source, stats)
    }

    var body: some View {
        if workspace.isChipSession { ChipHealth(workspace: workspace, inWindow: inWindow, inline: inline) }
        else if inline { genomeInline } else { genomeHealth }
    }

    /// A mixed sample: the check's finding in this file's stats, or the mark it left on the file (the stats may have been
    /// measured again without the mixture, the mark stays until a check clears it).
    private func isUnusable(_ report: KitQuality.Report, _ file: URL?) -> Bool {
        report.isUnusable || (file.map { model.issues($0).contains { $0.kind == .mixed } } ?? false)
    }

    /// Source Quality as it sits in Source's title row.
    private var genomeInline: some View {
        let measured = measured
        let md5 = workspace.labBAM.flatMap { model.checksums.result($0.input.files[0], in: session)?.matches }
        let report = measured.map { KitQuality.report($0.stats, md5Matches: md5, build: $0.source.build, file: workspace.fileStatus($0.source.url)) }
        return SourceQualityInline {
            if let report {
                if isUnusable(report, measured?.source.url) {
                    Label("Unusable", systemImage: "xmark.octagon").failure(.caption, strong: true)
                }
                summary(report)
            }
        }
    }

    @ViewBuilder
    private var genomeHealth: some View {
        let measured = measured
        let md5 = workspace.labBAM.flatMap { model.checksums.result($0.input.files[0], in: session)?.matches }
        let report = measured.map { KitQuality.report($0.stats, md5Matches: md5, build: $0.source.build, file: workspace.fileStatus($0.source.url)) }
        let open = inWindow
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if !inWindow { model.revealSourceHealth() }
            } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: "checkmark.seal").foregroundStyle(.tint)
                    Text(Palette.bases(in: "Source Quality")).font(.strong(.subheadline))
                    Text("how good the lab’s files are").font(.own(.caption)).foregroundStyle(.tertiary)
                    if let report {
                        if isUnusable(report, measured?.source.url) {
                            Label("Unusable", systemImage: "xmark.octagon")
                                .failure(.caption, strong: true)
                                .warningPlaque(isError: true)
                                .help("The sample holds DNA of more than one person")
                        }
                        summary(report)
                    }
                    Spacer(minLength: 0)
                    if let source = selected {
                        if let build = source.build.flatMap({ ReferenceBuild(text: $0.rawValue) }) { BuildTag(build: build) }
                    }
                    if !inWindow { SourceQualityWindow.openButton(model) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!inWindow)
            .padding(Space.sm)
            .accessibilityLabel(inWindow ? "Source Quality" : "Open Source Quality")
            if open {
                Divider()
                filePicker
                    .padding([.horizontal, .top], Space.sm)
                if let report, let measured {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        // A mixed sample: said first and plainly, before any number.
                        if isUnusable(report, measured.source.url) {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("This test is unusable: it holds DNA of more than one person.").font(.strong(.callout))
                                    Text("The lab mixed samples or the sample was contaminated. Its coverage and quality look fine, but every genotype is a blend: don’t upload its microarray file (it would match the wrong relatives), and ask the lab for a new test from a new sample. Each man’s Y haplogroup can still be read apart.")
                                        .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                            } icon: {
                                Image(systemName: "xmark.octagon.fill").modifier(WarningSign(isError: true))
                            }
                            .padding(Space.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.red.opacity(0.1)))
                            PeopleInSample(file: measured.source.url)
                        }
                        // What the kit is good for, at a glance.
                        HStack(spacing: Space.sm) {
                            ForEach(report.uses.filter { HealthModule.isOn || $0.title != "Health reports" }) { use in
                                Label(use.title, systemImage: Self.symbol(use.verdict))
                                    .font(.own(.caption))
                                    .labelStyle(VerdictLabelStyle(verdict: use.verdict))
                                    .padding(.horizontal, Space.sm)
                                    .padding(.vertical, Space.xs)
                                    .background(Capsule().fill(Self.color(use.verdict).opacity(0.12)))
                                    .help(use.note)
                            }
                            Spacer(minLength: 0)
                            Button("Per Chromosome…") { model.statsStore.showsTable = true }
                                .smallControls()
                                .help("Reads, depth, how much is read, and quality for every chromosome (Option-Command-S)")
                            if !report.isFull {
                                Button("Measure Full Statistics") { model.measureFullStatistics() }
                                    .smallControls()
                                    .disabled(model.statsStore.isMeasuring(measured.source) || model.runs.isBusy)
                                    .help("samtools coverage over every chromosome: how much of the genome is read, base and mapping quality (a few minutes; Option-Shift-Command-S)")
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: Space.sm, alignment: .top)], alignment: .leading, spacing: Space.sm) {
                            ForEach(report.checks) { check in
                                row(check).help(check.id == "coverage" ? totals(measured.stats) : check.note)
                            }
                        }
                        Text("What the numbers say about the data, not about health.")
                            .font(.own(.caption)).foregroundStyle(.tertiary)
                    }
                    .padding(Space.sm)
                } else {
                    Text(StatsSource.all(workspace).isEmpty
                         ? "Kit quality is read from a whole-genome BAM or CRAM: build one from the FASTQ in Make › CRAM."
                         : selected.flatMap { model.statsStore.stats[$0.id] }.map { $0.coversGenome ? "" : "\(selected?.url.lastPathComponent ?? "This file") holds only part of the genome (a Y and MT cut): pick a whole-genome file above." }
                            ?? "Measuring the file’s statistics…")
                        .font(.own(.callout)).foregroundStyle(.secondary)
                        .padding(Space.sm)
                }
            }
        }
        .modifier(QualityCardFrame(onPage: !inWindow))
    }

    /// Which file is judged: the lab's (Original) or one of your builds; Per Chromosome and Full Statistics follow it.
    @ViewBuilder
    private var filePicker: some View {
        let all = StatsSource.all(workspace)
        if !all.isEmpty { HStack(spacing: Space.sm) {
            Picker("File", selection: Binding(get: { selected?.id ?? "" }, set: { model.statsStore.selection = $0 })) {
                ForEach(all) { source in
                    Text(source.artifact == nil ? "\(source.url.lastPathComponent) · the lab’s" : "\(source.url.lastPathComponent) · your build").ownLabel().tag(source.id)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .disabled(all.count < 2)
            .help("The file the numbers come from: the lab’s first, or a build GenACGT made from it")
            if let source = selected, model.statsStore.isMeasuring(source) {
                // The same progress as Active in the title bar: how far, and the time left.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let activity = model.activity(at: context.date).flatMap { ["Stats", "Analysis"].contains($0.kind) ? $0 : nil }
                    Button { openWindow(id: ActivityWindow.id) } label: {
                    HStack(spacing: Space.sm) {
                        if let fraction = activity?.fraction {
                            ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text((activity?.line ?? (model.statsStore.isMeasuringFull(source) ? "Reading the whole file…" : "Reading the index…"))
                             + (activity?.tool.map { " · \($0)" } ?? ""))
                            .font(.own(.caption)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(activity?.tooltip ?? Activity.windowHint)
                }
            } else if let source = selected {
                Button("Measure Again", systemImage: "arrow.clockwise") { model.statsStore.remeasure(source, model: model) }
                    .smallControls()
                    .disabled(model.runs.isBusy)
                    .help(model.runs.isBusy ? "Off while a run goes" : "Read this file’s statistics again (after its index was built, say); full ones take a few minutes")
            }
            Spacer(minLength: 0)
        } }
    }

    /// Reads and bases behind the coverage (what the Stats popover used to show).
    private func totals(_ stats: AlignmentStats) -> String {
        var lines = ["\(stats.totalReads.formatted()) reads, \(stats.mappedReads.formatted()) mapped (\(stats.mappedShare.formatted(.percent.precision(.fractionLength(1)))))"]
        if let gbp = stats.mappedGigabases { lines.append(String(format: "%.1f Gbp mapped", gbp)) }
        if let sample = stats.sample { lines.append("Paired reads: \(sample.pairedShare.formatted(.percent.precision(.fractionLength(0))))") }
        lines.append(stats.isFull ? "Measured over every base (samtools coverage)" : "Estimated from the index and a read sample; Full Statistics measures it")
        return lines.joined(separator: "\n")
    }

    /// "✓ 8 · ⚠ 2 · ? 1" in the header.
    private func summary(_ report: KitQuality.Report) -> some View {
        HStack(spacing: Space.sm) {
            ForEach([KitQuality.Verdict.good, .fair, .poor, .unknown], id: \.self) { verdict in
                let count = report.count(verdict)
                if count > 0 {
                    Label("\(count)", systemImage: Self.symbol(verdict))
                        .font(.own(.caption)).monospacedDigit()
                        .labelStyle(VerdictLabelStyle(verdict: verdict))
                }
            }
        }
        .help("Good, worth a look, poor, and not measured yet")
    }

    private func row(_ check: KitQuality.Check) -> some View {
        // An optional check not done (no MD5 from the lab) is grey, not a question to answer.
        let quiet = check.optional && check.verdict == .unknown
        return HStack(alignment: .top, spacing: Space.sm) {
            VerdictSign(verdict: check.verdict)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text(check.title).font(.own(.callout))
                    Spacer(minLength: Space.xs)
                    Text(check.value).font(.own(.callout)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
                Text(check.note).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(quiet ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
        .opacity(quiet ? 0.7 : 1)
        .padding(Space.sm)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
    }

    static func symbol(_ verdict: KitQuality.Verdict) -> String {
        switch verdict {
        case .good: "checkmark.circle.fill"
        case .fair: "exclamationmark.triangle.fill"
        case .poor: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    static func color(_ verdict: KitQuality.Verdict) -> Color {
        switch verdict {
        case .good: .green
        case .fair: Palette.warning
        case .poor: .red
        case .unknown: .secondary
        }
    }
}

/// Source Health for a chip test: not a genome, so its own checks (how many SNPs were called, sex, the mtDNA call) and
/// what it is good for.
private struct ChipHealth: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    var inWindow = false
    var inline = false
    private var open: Bool { inWindow }

    var body: some View {
        if inline {
            SourceQualityInline {
                if let chip = workspace.chip {
                    let report = ChipQuality.report(chip.summary, lab: chip.file.lab, isVCF: chip.file.isVCF)
                    ForEach([KitQuality.Verdict.good, .fair, .poor], id: \.self) { verdict in
                        let count = report.count(verdict)
                        if count > 0 {
                            Label("\(count)", systemImage: HealthSection.symbol(verdict))
                                .font(.own(.caption)).monospacedDigit()
                                .labelStyle(VerdictLabelStyle(verdict: verdict))
                        }
                    }
                }
            }
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { if !inWindow { model.revealSourceHealth() } } label: {
                HStack(spacing: Space.sm) {
                    Image(systemName: "checkmark.seal").foregroundStyle(.tint)
                    Text(Palette.bases(in: "Source Quality")).font(.strong(.subheadline))
                    Text("a chip test, not a genome").font(.own(.caption)).foregroundStyle(.tertiary)
                    if let chip = workspace.chip {
                        let report = ChipQuality.report(chip.summary, lab: chip.file.lab, isVCF: chip.file.isVCF)
                        HStack(spacing: Space.sm) {
                            ForEach([KitQuality.Verdict.good, .fair, .poor], id: \.self) { verdict in
                                let count = report.count(verdict)
                                if count > 0 {
                                    Label("\(count)", systemImage: HealthSection.symbol(verdict))
                                        .font(.own(.caption)).monospacedDigit()
                                        .labelStyle(VerdictLabelStyle(verdict: verdict))
                                }
                            }
                        }
                        .help("Good, worth a look, and poor")
                    }
                    Spacer(minLength: 0)
                    if let chip = workspace.chip, let build = chip.file.build.flatMap(ReferenceBuild.init(text:)) {
                        BuildTag(build: build, context: "\(chip.file.url.lastPathComponent) gives its positions on it.")
                    }
                    if !inWindow { SourceQualityWindow.openButton(model) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!inWindow)
            .padding(Space.sm)
            if open, let chip = workspace.chip {
                Divider()
                VStack(alignment: .leading, spacing: Space.sm) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Microarray test: \(chip.summary.snps.formatted()) chosen SNPs, not a whole genome.").font(.own(.callout))
                            MoreText("No reads, so no coverage and no builds. Its raw data goes to GEDmatch, MyHeritage, or FTDNA as it is.",
                     more: "A chip reads about 0.02% of the genome, chosen for genealogy. There are no reads: coverage, BAM builds, and new Y or mtDNA SNPs don’t apply. Its raw data goes to GEDmatch, MyHeritage, or FTDNA as it is.")
                                .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: { Image(systemName: "square.grid.3x3").foregroundStyle(.tint) }
                    .padding(Space.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.08)))
                    // The same checks and uses as a genome's, read from the chip's raw data (Kit ChipQuality).
                    let report = ChipQuality.report(chip.summary, lab: chip.file.lab, isVCF: chip.file.isVCF)
                    HStack(spacing: Space.sm) {
                        ForEach(report.uses.filter { HealthModule.isOn || $0.title != "Health reports" }) { use($0.title, $0.verdict, $0.note) }
                        Spacer(minLength: 0)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: Space.sm, alignment: .top)], alignment: .leading, spacing: Space.sm) {
                        ForEach(report.checks) { check in row(check.title, check.value, check.verdict, check.note) }
                        row("Files", workspace.chips.map { "\($0.lab)\($0.isVCF ? " VCF" : "")" }.joined(separator: ", "), .good,
                            workspace.chips.map(\.url.lastPathComponent).joined(separator: ", ") + (workspace.chips.count > 1 ? ": one test in more than one format; the best called is read." : ""))
                    }
                }
                .padding(Space.sm)
            }
        }
        .modifier(QualityCardFrame(onPage: !inWindow))
    }

    private func use(_ title: String, _ verdict: KitQuality.Verdict, _ note: String) -> some View {
        Label(title, systemImage: HealthSection.symbol(verdict))
            .font(.own(.caption))
            .labelStyle(VerdictLabelStyle(verdict: verdict))
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .background(Capsule().fill(HealthSection.color(verdict).opacity(0.12)))
            .help(note)
    }

    private func row(_ title: String, _ value: String, _ verdict: KitQuality.Verdict, _ note: String) -> some View {
        HStack(alignment: .top, spacing: Space.sm) {
            VerdictSign(verdict: verdict)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.own(.callout))
                    Spacer(minLength: Space.xs)
                    Text(value).font(.own(.callout)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                }
                Text(note).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.sm)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
    }
}

/// Source Quality in Source's title row: its seal, its name, and the checks' summary; a click opens its window.
private struct SourceQualityInline<Summary: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder var summary: Summary

    var body: some View {
        Button { model.revealSourceHealth() } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: "checkmark.seal").foregroundStyle(.tint)
                Text(Palette.bases(in: "Source Quality")).font(.own(.caption))
                summary
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Source Quality: how good the lab’s files are. Click for every check in a window of its own (Shift-Command-I)")
        .accessibilityLabel("Open Source Quality")
    }
}

/// Source Quality's frame on the kit's page: a card set in by one step, like Health Report's row. In its window, none.
private struct QualityCardFrame: ViewModifier {
    let onPage: Bool
    func body(content: Content) -> some View {
        if onPage {
            content
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .gridProbe("health", area: "session", edge: "lead")  // one left edge with Source (21 December 2026, the person: the set-in step read as crooked)
        } else {
            content
        }
    }
}

/// One kit's Source Quality in a window of its own (View › Show Source Quality ⇧⌘I, or its line on the kit's page): how good
/// the lab's files are, every check, Per Chromosome and Full Statistics. It reads the open kit's files, as Health Report does.
struct SourceQualityWindow: View {
    static let id = "source-quality"
    @Environment(AppModel.self) private var model
    let sessionID: UUID

    /// The page's button that opens it.
    @MainActor static func openButton(_ model: AppModel) -> some View {
        Button("Open Source Quality…") { model.revealSourceHealth() }
            .smallControls()
            .help("Every check of the lab’s files in a window of its own (Shift-Command-I)")
    }

    var body: some View {
        Group {
            if let session = model.sessions.first(where: { $0.id == sessionID }) {
                content(session)
                    .navigationTitle("Source Quality — \(session.name)")
            } else {
                NothingHere("Kit Not Found", systemImage: "questionmark.folder", description: Text("This kit’s session is gone."))
            }
        }
        .frame(minWidth: 560, idealWidth: 760, minHeight: 360, idealHeight: 640)
        .noInitialFocus()
    }

    @ViewBuilder
    private func content(_ session: WGSSession) -> some View {
        if model.selectedSessionID != sessionID {
            ContentUnavailableView {
                NothingHereTitle("Open the Kit First", systemImage: "folder")
            } description: {
                Text("Source Quality reads the open kit’s files.").ownLabel()
            } actions: {
                Button("Open \(session.name)") { model.selection = .session(sessionID) }
            }
        } else if let workspace = model.workspace, workspace.sessionID == sessionID {
            ScrollView(.vertical) {
                HealthSection(workspace: workspace, session: session, inWindow: true)
                    .padding(Space.margin)
            }
        } else {
            ProgressView("Reading the kit…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A verdict's sign: a green check, the warning's yellow triangle, the error's red octagon, a grey question.
private struct VerdictSign: View {
    let verdict: KitQuality.Verdict

    var body: some View {
        let sign = Image(systemName: HealthSection.symbol(verdict))
        switch verdict {
        case .good, .unknown: sign.foregroundStyle(HealthSection.color(verdict))
        case .fair: sign.modifier(WarningSign())
        case .poor: sign.modifier(WarningSign(isError: true))
        }
    }
}

/// A verdict in a few words or as a count: the colour in its sign alone (`WarningLabelStyle` says why).
private struct VerdictLabelStyle: LabelStyle {
    let verdict: KitQuality.Verdict

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            VerdictSign(verdict: verdict)
            configuration.title.foregroundStyle(verdict == .unknown ? .secondary : .primary)
        }
    }
}
