import GenACGTKit
import SwiftUI

/// What GenACGT is doing now, for the title bar: a run first, then the first analysis of the open session, an MD5 check,
/// Full Statistics, a haplogroup search.
struct Activity {
    /// "Run", "Analysis", "MD5", "Stats", "Haplogroup".
    var kind: String
    /// "Build GRCh37 with minibwa · 34% · about 12 min left"
    var line: String
    var fraction: Double?
    var help: String
    /// The tool at work now: "samtools coverage".
    var tool: String?
    /// The kit a run is for (its kit ID, else its name) over the reference the build writes: the run may be for a kit
    /// that is not the open one.
    var kit: String? = nil
    var reference: ReferenceBuild? = nil
    /// The time left in a few letters ("12 min", "2 h 5 min") for a narrow title bar; nil when not known.
    var short: String? = nil
    /// Where along the genome a run's step is, when it goes chromosome by chromosome.
    var genome: GenomeProgress? = nil
    /// Stops the work when it can be stopped (an archive move): a button under the help.
    var cancel: (() -> Void)? = nil
}

extension AppModel {
    /// What goes on, with the tool at work now (the first of those running) in its help; Window › Activity shows them all.
    func activity(at date: Date = .now) -> Activity? {
        guard var activity = baseActivity(at: date) else { return nil }
        // The first of a run's chain is its main tool (the aligner, not the samtools behind it).
        if let now = ToolLog.shared.snapshot().running.first {
            activity.tool = now.title
            let what = ToolDescription.of(now)
            activity.help += "\nNow: \(now.title)" + (what.isEmpty ? "" : ", \(what)")
        }
        activity.help += "\nClick to see every tool at work (Option-Command-A)"
        return activity
    }

    /// The reference a run writes or reads (a build's, an export's plan says so: "GRCh38", "T2T-hg"); nil for the rest.
    static func reference(of plan: PipelinePlan) -> ReferenceBuild? {
        plan.reference.flatMap(ReferenceBuild.init(text:))
    }

    /// A reference genome on its way, in one line wherever it is shown (a Problem, Active, Build BAM): how far, how fast,
    /// from where. Nil when none of it is going on.
    func referenceProgress(_ entry: ReferenceDownload) -> (fraction: Double?, text: String)? {
        let name = entry.build.short
        if takingBack.contains(entry.id) { return (nil, "\(name): taken back from the Trash, checking it…") }
        switch referenceDownloads.state(entry) {
        case .downloading(let fraction)?:
            let detail = referenceDownloads.progress[entry.id]?.text ?? entry.downloadBytes.formatted(.byteCount(style: .file))
            if NetworkState.shared.waitsForUnmetered { return (fraction, "\(name): waiting for a network that is not metered (a phone’s hotspot or Low Data Mode); it goes on by itself.") }
            if NetworkState.shared.isCutOff { return (fraction, "\(name): waiting for the internet at \(Int((fraction * 100).rounded()))%; it goes on by itself when the Mac is online again.") }
            return (fraction, "Downloading \(name): \(Int((fraction * 100).rounded()))% · \(detail)" + (referenceDownloads.from[entry.id].map { " · from \($0)" } ?? ""))
        case .waiting?: return (nil, "\(name) waits for the download before it.")
        case .choosing?: return (nil, "\(name): finding the fastest source…")
        case .unpacking?: return (nil, "\(name) has come: unpacking it…")
        case .checking?: return (nil, "\(name): checking it is the genome expected (MD5)…")
        case .indexing?: return (nil, "\(name): making its .fai…")
        case .failed(let why)?: return (nil, "\(name) not downloaded: \(why)")
        case .done?, nil: return nil
        }
    }

    /// Whether a genome is on its way (a failed or finished download is not): a banner's button waits meanwhile.
    func referenceIsComing(_ entry: ReferenceDownload?) -> Bool {
        guard let entry else { return false }
        if takingBack.contains(entry.id) { return true }
        switch referenceDownloads.state(entry) {
        case .failed?, .done?, nil: return false
        default: return true
        }
    }

    /// An aligner's index on its way, in one line (Build BAM's row): nil when it is not coming.
    func indexProgress(_ fasta: URL, _ engine: AlignerEngine) -> (fraction: Double?, text: String, failed: Bool)? {
        switch indexDownloads.state(fasta, engine) {
        case .checking(let fraction)?:
            return (fraction, "\(engine.title)’s index: checking the genome by its MD5 first…", false)
        case .downloading(let progress)?:
            if NetworkState.shared.waitsForUnmetered {
                return (progress?.fraction, "\(engine.title)’s index: waiting for a network that is not metered (a phone’s hotspot or Low Data Mode); it goes on by itself.", false)
            }
            if NetworkState.shared.isCutOff {
                return (progress?.fraction, "\(engine.title)’s index: waiting for the internet; it goes on by itself when the Mac is online again.", false)
            }
            let rate = indexDownloads.rate(fasta, engine).map { " · \(Int64($0).formatted(.byteCount(style: .file)))/s" } ?? ""
            return (progress?.fraction, "Downloading \(engine.title)’s index" + (progress?.fraction.map { ": \(Int(($0 * 100).rounded()))%" } ?? "")
                    + (progress.map { " · \($0.text)" } ?? "") + rate, false)
        case .unpacking?:
            return (nil, "\(engine.title)’s index has come: unpacking and checking it…", false)
        case .failed(let why)?:
            return (nil, "\(engine.title)’s index not downloaded: \(why). Build then makes it here first (about half an hour).", true)
        case nil:
            return nil
        }
    }

    /// A reference genome coming, for Active: the one a build or a CRAM waits for first, else any. Says that what needs it
    /// starts by itself, so nobody wonders why nothing seems to happen.
    private func awaitedDownload() -> Activity? {
        // An aligner's index on its way (a build downloads it before it starts: 4 GB, minutes): said like a genome.
        for (key, state) in indexDownloads.states where state.isWorking {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let engine = AlignerEngine(rawValue: parts[1]) else { continue }
            let fasta = URL(fileURLWithPath: parts[0])
            let genome = ReferenceCatalog.downloadable.first { $0.fileName == fasta.lastPathComponent }?.build.short ?? fasta.lastPathComponent
            let what = "\(engine.title) index of \(genome)"
            switch state {
            case .checking(let fraction):
                return Activity(kind: "Download", line: "\(what) · checking the genome", fraction: fraction,
                                help: "The genome is checked by its MD5 before its \(engine.title) index is downloaded. A build waiting for it starts by itself once it is here.")
            case .downloading(let progress):
                let rate = indexDownloads.rate(fasta, engine).map { " · \(Int64($0).formatted(.byteCount(style: .file)))/s" } ?? ""
                return Activity(kind: "Download", line: (progress?.fraction.map { "\(Int(($0 * 100).rounded()))% · " } ?? "") + what, fraction: progress?.fraction,
                                help: "Downloading the \(what)" + (progress.map { ": \($0.text)" } ?? "") + rate + ". A build waiting for it starts by itself once it is here. Settings › References shows it.")
            case .unpacking:
                return Activity(kind: "Download", line: "\(what) · unpacking", fraction: nil,
                                help: "The \(what) has come: unpacking it on every core and checking each file. A build waiting for it starts by itself then.")
            case .failed:
                continue
            }
        }
        let waitedFor = Set(pendingReferenceActions.filter { $0.value.then != nil }.keys)
        let coming = ReferenceCatalog.downloadable.filter { referenceProgress($0) != nil }
        guard let entry = coming.first(where: { waitedFor.contains($0.id) }) ?? coming.first, let progress = referenceProgress(entry) else { return nil }
        let then = waitedFor.contains(entry.id) ? " The work that needs it starts by itself once it is here." : " The open kit reads its lab file with it."
        let short = progress.fraction.map { "\(Int(($0 * 100).rounded()))% · \(entry.build.short)" } ?? entry.build.short
        return Activity(kind: "Download", line: short + " reference", fraction: progress.fraction,
                        help: progress.text + "." + then + " Settings › References shows it.")
    }

    /// The kit ID of the kit a run is for, else the session's name.
    /// Asked every second (Active and the Dock): the kit card is read once per session, not parsed each time (15 December
    /// 2026: it was a tenth of the app's CPU during a build).
    private func runKitName(_ id: UUID) -> String? {
        guard let session = sessions.first(where: { $0.id == id }) else { return nil }
        if let kitID = session.kitID { return kitID }
        if let kept = runKitNames[id] { return kept }
        let name = kitCard(for: session)[.kitID] ?? session.name
        runKitNames[id] = name
        return name
    }

    func baseActivity(at date: Date) -> Activity? {
        if let active = runs.active {
            let estimate = active.estimate(at: date)
            // The run's share by its steps' weights, as the Run card says it (steps counted alike put a quick step's end at 60%).
            let fraction = estimate.fraction
            // Time left first: the title bar cuts the line at its end, and the time is what people look for.
            var parts: [String] = []
            // Only what is known: a step that tells no progress (a long samtools pass) shows its name and how long the run has
            // gone, not its step's share of the run as if it were a percentage.
            let knows = active.progress.fraction != nil || estimate.total != nil
            if active.paused { parts.append("paused") }
            else if knows {
                parts.append(remaining(estimate.total))
                parts.append("\(Int((fraction * 100).rounded()))%")
            } else {
                parts.append("step \(active.stepIndex + 1) of \(active.stepCount)")
            }
            parts.append(active.plan.title)
            let session = runs.runningSession.flatMap { id in sessions.first { $0.id == id } }
            let kit = runs.runningSession.flatMap(runKitName)
            // The help names the kit too: its kit ID, and the session's name when that says something else; open or closed.
            let whose = session.map { session in
                let named = kit.map { $0 == session.name ? $0 : "\($0) (\(session.name))" } ?? session.name
                let where_ = session.id == selectedSessionID ? "the open kit" : "in Previous Kits"
                return "Kit \(named), \(where_)\n"
            } ?? ""
            return Activity(kind: active.paused ? "Paused" : "Run", line: parts.joined(separator: " · "), fraction: fraction,
                            help: whose + "\(active.plan.title)\nStep \(active.stepIndex + 1) of \(active.stepCount): \(active.stepTitle)"
                                + (active.progress.detail.map { "\n\($0)" } ?? "") + "\nPause or Cancel in the Run window (Option-Command-P, Command-Period)",
                            kit: kit, reference: Self.reference(of: active.plan), short: active.paused ? nil : estimate.total.map(shortRemaining),
                            genome: active.progress.genome)
        }
        if let move = moving {
            let share = move.total > 0 ? min(1, Double(move.done) / Double(move.total)) : nil
            var parts = ["Moving to archive"]
            if let share { parts.append("\(Int((share * 100).rounded()))%") }
            if let rate = move.rate { parts.append("\(Int64(rate).formatted(.byteCount(style: .file)))/s") }
            if let left = move.remaining { parts.append(remaining(left)) }
            let size = move.total.formatted(.byteCount(style: .file))
            return Activity(kind: "Move", line: parts.joined(separator: " · "), fraction: share,
                            help: "\(move.names.joined(separator: ", ")) (\(size)) to \(move.destination)\n"
                                + "Done \(move.done.formatted(.byteCount(style: .file))) of \(size)"
                                + (move.rate.map { ", \(Int64($0).formatted(.byteCount(style: .file)))/s on average" } ?? "")
                                + "\nA copy onto another disk runs at that disk’s speed. The session’s journal says where and how fast when it is done.",
                            cancel: { [weak self] in self?.cancelMove() })
        }
        if let test = speedTestActivity() { return test }
        if let waiting = awaitedDownload() { return waiting }
        // What a health report reads with (ClinVar, PharmCAT and its Java, Cyrius, AlphaMissense): minutes of downloads that
        // Active did not count, so the title bar said nothing while the Health Report waited for them.
        if let part = health.workingPart {
            let waits = goal?.kind == .health ? " The Health Report goes on by itself once they are here." : ""
            return Activity(kind: "Download", line: (part.fraction.map { "\(Int(($0 * 100).rounded()))% · " } ?? "") + part.title,
                            fraction: part.fraction,
                            help: "\(part.title): \(part.detail).\(waits) The Health Report window lists each.")
        }
        if let analysis = analysisActivity(at: date) { return analysis }
        if let (path, fraction) = checksums.progress.first {
            let name = URL(fileURLWithPath: path).lastPathComponent
            return Activity(kind: "MD5", line: "\(name) · \(Int((fraction * 100).rounded()))%", fraction: fraction,
                            help: "Reading \(name) to check it against the lab’s MD5")
        }
        if let (id, since) = statsStore.measuringSince.first {
            let full = statsStore.measuring[id] == true
            let progress = statsProgress(id: id, since: since, date: date)
            return Activity(kind: "Stats", line: [full ? "Full Statistics" : "Statistics", progress.text].joined(separator: " · "),
                            fraction: progress.fraction,
                            help: "\(full ? "samtools coverage" : "samtools idxstats") on \(since.file.lastPathComponent), \(progress.elapsed) so far")
        }
        if isSplitting {
            return Activity(kind: "Split", line: "Taking the mixed sample apart by person", fraction: nil, help: "Each man’s Y into its own file, and the mitochondrion’s profiles")
        }
        if let retrace {
            return Activity(kind: "Haplogroup", line: "New YFull tree · kit \(retrace.done + 1) of \(retrace.of) · \(retrace.kit)",
                            fraction: Double(retrace.done) / Double(max(1, retrace.of)),
                            help: "Checking the kits read on an older YFull tree again: mtDNA from its kept variants, the Y from its file (minutes each). New shows beside what changed.")
        }
        if !haploStore.running.isEmpty {
            let what = haploStore.running.map { $0.hasPrefix("y|") ? "Y" : "mtDNA" }.sorted().joined(separator: " and ")
            return Activity(kind: "Haplogroup", line: "Finding \(what)", fraction: nil, help: "Reading the \(what) markers")
        }
        return nil
    }

    /// A statistics measurement's progress: the whole file is read in pieces side by side (`AlignmentStats.coverageSideBySide`),
    /// so how far it is comes from the mapped reads in the pieces that ended; the mixed-sample windows and the read sample
    /// come after and before it.
    func statsProgress(id: String, since: (date: Date, file: URL), date: Date) -> (fraction: Double?, text: String, elapsed: String, left: TimeInterval?, what: String) {
        let full = statsStore.measuring[id] == true
        let elapsed = Duration.seconds(date.timeIntervalSince(since.date).rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
        let step = statsStore.phase[id]
        // The read sample is the first 2%, the whole file the next 95%, the mixture windows the last 3%.
        let (start, span) = full ? (0.02, 0.95) : (0.0, 0.0)
        var fraction: Double?
        var left: TimeInterval?
        var what = "reading a sample"
        switch step?.phase {
        case .coverage(let doneReads, let ofReads)?:
            what = "reading the whole file"
            let size = InputScanner.size(since.file)
            if size > 0, doneReads > 0, ofReads > 0 {
                let done = min(1, Double(doneReads) / Double(ofReads))
                fraction = start + span * done
                let seconds = date.timeIntervalSince(step?.since ?? since.date)
                // Its own rate once a piece has ended, else this Mac's last one.
                left = seconds * (1 - done) / done
            } else if size > 0 {
                fraction = start
                if StatsStore.coverageBytesPerSecond > 0 {
                    left = Double(size) / StatsStore.coverageBytesPerSecond - date.timeIntervalSince(step?.since ?? since.date)
                }
            } else if StatsStore.coverageBytesPerSecond > 0 {
                left = Double(size) / StatsStore.coverageBytesPerSecond - date.timeIntervalSince(step?.since ?? since.date)
            }
        case .mixture(let done, let of)?:
            what = "checking for a mixed sample"
            fraction = start + span + (1 - start - span) * Double(done) / Double(max(1, of))
            if done > 0 { left = date.timeIntervalSince(step?.since ?? since.date) * Double(of - done) / Double(done) }
        default:
            fraction = full ? 0 : nil
            if full, StatsStore.coverageBytesPerSecond > 0 { left = Double(InputScanner.size(since.file)) / StatsStore.coverageBytesPerSecond }
        }
        let text = (fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? elapsed) + (full || left != nil ? " · " + remaining(left.map { max(0, $0) }) : "")
        return (fraction, text, elapsed, left, what)
    }
}
