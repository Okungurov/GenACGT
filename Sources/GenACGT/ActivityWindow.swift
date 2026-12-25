import GenACGTKit
import OSLog
import SwiftUI

/// Window › Activity (Option-Command-A, or a click on Active): the tools at work now, each with what it does, why,
/// for how long, how far through its file, and its whole command; then what ended this launch, failures with their
/// last lines. The first analysis's scale leads it.
struct ActivityWindow: View {
    static let id = "activity"
    @Environment(AppModel.self) private var model

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let log = ToolLog.shared.snapshot()
            VStack(spacing: 0) {
                if let activity = model.activity(at: context.date) {
                    ActivitySummary(activity: activity)
                    Divider()
                }
                if log.running.isEmpty && log.done.isEmpty {
                    NothingHere("Nothing Has Run Yet", systemImage: "gearshape.2",
                                           description: Text("The tools GenACGT starts (samtools, bcftools, the aligners, PharmCAT) show here while they work."))
                } else {
                    List {
                        Section(own: log.running.isEmpty ? "Nothing running now" : "Running now") {
                            ForEach(log.running) { ToolRow(entry: $0, date: context.date) }
                        }
                        if !log.done.isEmpty {
                            Section(own: "Finished") {
                                ForEach(log.done) { ToolRow(entry: $0, date: context.date) }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .toolbar {
            Button("Clear Finished", systemImage: "trash") { ToolLog.shared.clearFinished() }
                .help("Forget the tools that ended (each kit’s history keeps its runs, and the database their results)")
        }
        .navigationTitle("Activity")
        // What opens and closes this window, in the system log (Console: subsystem com.genacgt.app, category activity-window): the
        // event that was being handled and who asked, for a window that comes back after a close (10 December 2026).
        .onAppear { Self.watchWindow(); Self.log.notice("appeared; event \(String(describing: NSApp.currentEvent?.type.rawValue), privacy: .public) \(NSApp.currentEvent?.window?.title ?? "-", privacy: .public); \(Thread.callStackSymbols.prefix(14).joined(separator: " | "), privacy: .public)") }
        .onDisappear { Self.log.notice("disappeared; event \(String(describing: NSApp.currentEvent?.type.rawValue), privacy: .public)") }
    }

    private static let log = Logger(subsystem: "com.genacgt.app", category: "activity-window")

    /// The calls that bring the window to the front or key (their stacks name who shows it again after a close).
    @MainActor static func watchWindow() {
        guard !watching else { return }
        watching = true
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didExposeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { incoming in
                nonisolated(unsafe) let note = incoming
                MainActor.assumeIsolated {
                guard let window = note.object as? NSWindow, window.title == "Activity" else { return }
                // The log keeps about 1,000 characters: the frames past the notification's own, by symbol only.
                let frames = Thread.callStackSymbols.dropFirst(10).prefix(30).map { frame -> String in
                    let parts = frame.split(separator: " ", omittingEmptySubsequences: true)
                    return parts.count > 3 ? String(parts[3].prefix(38)) : String(frame.prefix(38))
                }
                log.notice("\(note.name.rawValue.replacingOccurrences(of: "NSWindow", with: ""), privacy: .public) \(frames.joined(separator: " < "), privacy: .public)")
                }
            }
        }
    }
    @MainActor private static var watching = false
}

/// The first analysis's (or a run's) one scale, and each of its steps.
private struct ActivitySummary: View {
    let activity: Activity

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Text(Palette.bases(in: activity.kind)).font(.strong(.body))
                Text(activity.line).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            // GenACGT's rule for progress: a stretch of DNA (`DNAProgressBar`); where the genome strip shows the DNA, the bar
            // above it is the whole run's share in its build's colour (16 December 2026, the person's choice).
            if activity.genome != nil, let fraction = activity.fraction {
                let tint = (activity.reference ?? activity.genome?.assembly.flatMap(ReferenceBuild.init(text:)))?.color ?? .red
                ProgressView(value: min(max(fraction, 0), 1)).tint(tint)
            } else {
                DNAProgressBar(activity.fraction)
            }
            if let genome = activity.genome { GenomeStrip(genome: genome) }
            Text(activity.help).font(.own(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
            if let cancel = activity.cancel {
                Button("Cancel Move", role: .destructive, action: cancel)
                    .help("Stops the copy after the piece in progress. The part copied is removed; the original stays where it was. Files already moved stay moved.")
            }
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ToolRow: View {
    let entry: ToolLog.Entry
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(entry.title).font(.own(.body))
                Text(ToolDescription.of(entry)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: Space.sm)
                Text(duration).monospacedDigit().foregroundStyle(.secondary)
            }
            if let purpose = entry.purpose {
                Text(purpose).font(.own(.caption)).foregroundStyle(.secondary)
            }
            if entry.isRunning, let read = readShare {
                HStack(spacing: Space.sm) {
                    DNAProgressBar(read)
                    Text("\(Int((read * 100).rounded()))% of \(entry.file?.lastPathComponent ?? "the file") read")
                        .font(.own(.caption)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }
            Text(verbatim: entry.command)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(entry.isRunning ? 4 : 2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if let message = entry.message {
                Text(message).font(.caption.monospaced()).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(.vertical, Space.xs)
        .ownLabel()
        .contextMenu {
            Button("Copy Command") { HeaderCopy.copy(entry.command) }
            if let file = entry.file { Button("Show \(file.lastPathComponent) in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
        }
        .help(entry.command)
    }

    /// How far through its file the tool reads (samtools coverage reads it front to back), from its open file.
    private var readShare: Double? {
        guard let file = entry.file else { return nil }
        let size = InputScanner.size(file)
        guard size > 0, let position = OpenFiles.readPosition(of: file.path, in: [entry.pid]) else { return nil }
        return min(1, Double(position) / Double(size))
    }

    private var duration: String {
        let seconds = entry.duration(at: date)
        if seconds < 1, !entry.isRunning { return "under 1 s" }
        return Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }

    private var symbol: String {
        if entry.isRunning { return "gearshape.fill" }
        return entry.status == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill"
    }

    private var color: Color {
        if entry.isRunning { return .red }
        return entry.status == 0 ? .green : Palette.warning
    }
}

/// What each tool does, in a few words, for the Activity window and Active's help.
enum ToolDescription {
    static func of(_ entry: ToolLog.Entry) -> String {
        let args = entry.arguments
        switch entry.title {
        case "samtools idxstats": return "counts the reads on each chromosome, from the index"
        case "samtools view":
            if args.contains("-H") { return "reads the file’s header" }
            if args.contains("-C") { return "writes the reads as CRAM" }
            if args.contains("-b") || args.contains("-o") { return "writes the reads as BAM" }
            if args.contains("-e") { return "takes one part of the reads (by the position of their pair)" }
            return "reads a sample of the reads"
        case "samtools coverage": return "reads the whole file: depth on every chromosome"
        case "samtools mpileup":
            return args.contains("-l") ? "reads the Y markers (YFull’s tree)" : "reads allele balance in one window (mixed-sample check)"
        case "samtools index": return "builds the file’s index"
        case "samtools faidx": return "takes a sequence from the reference"
        case "samtools sort": return "sorts the reads by position"
        case "samtools markdup": return "marks duplicate reads"
        case "samtools fixmate": return "fills in mate information"
        case "samtools collate": return "puts read pairs together"
        case "samtools fastq": return "writes the reads as FASTQ"
        case "samtools import": return "reads FASTQ into a BAM"
        case "samtools flagstat": return "sums up the alignment"
        case "bcftools mpileup": return args.contains(where: { $0 == "chrM" || $0 == "MT" }) ? "reads the mitochondrion’s bases" : "reads the bases at each site"
        case "bcftools call": return "calls the variants"
        case "bcftools mpileup-call": return "piles the reads up and calls every base (samtools-rs)"
        case "bcftools consensus": return "writes the mtDNA sequence with its variants"
        case "bcftools index": return "indexes the variants"
        case "minibwa", "minibwa map", "bwa-mem4", "bwa-mem4 mem": return "aligns the reads to the reference"
        case "bwa-mem4 index", "minibwa index": return "indexes the reference for the aligner"
        case "genacgt-bins split": return "lays the aligned reads out in bins by position"
        case "genacgt-bins parts": return "lays the source’s reads out in parts, a pair in one part"
        case "genacgt-bins pairs": return "puts read pairs together for the aligner"
        case "genacgt-bins cat": return "joins the bins in order"
        case "genacgt-bins drain": return "hands a sorted bin on in its turn"
        case "java_home": return "finds Java for PharmCAT"
        default: return ""
        }
    }
}
