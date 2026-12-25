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
    /// For the menu bar's Live Activity: what it is without the numbers ("Build GRCh38 with minibwa"), the step
    /// ("Step 3 of 7: Sort and mark duplicates"), and the seconds left.
    var title: String? = nil
    var step: String? = nil
    var left: TimeInterval? = nil
    /// For the Live Activity's own looks: a run's steps in short words and the one it is at; a move's From and To and rate.
    var stops: [String]? = nil
    var stopIndex: Int? = nil
    /// Where each stop stands on the run's line, and how far the line is lit (`RunTrack`).
    var stopShares: [Double]? = nil
    var trackFraction: Double? = nil
    var from: String? = nil
    var to: String? = nil
    var rate: String? = nil
    /// The Live Activity's own words, where they are not the title bar's.
    var live = Live()
    /// Where to act on it: for the tooltip alone (the Activity window shows `help` as text, beside the tools themselves).
    var hint: String? = nil
    var tooltip: String { ([help, hint].compactMap { $0 } + [Self.windowHint]).joined(separator: "\n") }
    static let windowHint = "Click to see every tool at work (Option-Command-A)"

    struct Live {
        /// The group whose rules it follows (`LiveGroup`), when its kind does not say it.
        var group: LiveGroup?
        var run: RunKind?
        /// The card's name ("Y haplogroup") and the pill's one word ("Y").
        var name: String?
        var word: String?
        /// Whose it is, and the build that colours it, where the title bar leaves them out (it is the open kit's).
        var kit: String?
        var build: ReferenceBuild?
        /// Bytes that wait for the network: the strand rests.
        var waits = false
        /// The haplogroups it looks for, each in its place on the card.
        var places: [Place] = []
    }

    /// A haplogroup's place: what the search in `file` finds (`HaploStore`), else what is known of the kit already.
    struct Place {
        var kind: HaploStore.Kind
        var file: String? = nil
        var known: String? = nil
        var name: String { kind == .y ? "Y" : "mtDNA" }
    }

    var group: LiveGroup { live.group ?? LiveGroup(kind: kind, run: live.run) }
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
        return activity
    }

    /// The reference a run writes or reads (a build's, an export's plan says so: "GRCh38", "T2T-hg"); nil for the rest.
    static func reference(of plan: PipelinePlan) -> ReferenceBuild? {
        plan.reference.flatMap(ReferenceBuild.init(text:))
    }

    /// A reference genome on its way, in one line wherever it is shown (a Problem, Active, Build CRAM): how far, how fast,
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

    /// An aligner's index on its way, in one line (Build CRAM's row): nil when it is not coming.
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
        let waits = NetworkState.shared.waitsForUnmetered || NetworkState.shared.isCutOff
        // An aligner's index on its way (a build downloads it before it starts: 4 GB, minutes): said like a genome.
        for (key, state) in indexDownloads.states where state.isWorking {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let engine = AlignerEngine(rawValue: parts[1]) else { continue }
            let fasta = URL(fileURLWithPath: parts[0])
            let genome = ReferenceCatalog.downloadable.first { $0.fileName == fasta.lastPathComponent }?.build.short ?? fasta.lastPathComponent
            let what = "\(engine.title) index of \(genome)"
            let live = Activity.Live(name: "\(engine.title) index", word: "Index", build: ReferenceBuild(text: genome), waits: waits)
            switch state {
            case .checking(let fraction):
                return Activity(kind: "Download", line: "\(what) · checking the genome", fraction: fraction,
                                help: "The genome is checked by its MD5 before its \(engine.title) index is downloaded. A build waiting for it starts by itself once it is here.",
                                step: "checking the genome", live: live)
            case .downloading(let progress):
                let rate = indexDownloads.rate(fasta, engine).map { " · \(Int64($0).formatted(.byteCount(style: .file)))/s" } ?? ""
                return Activity(kind: "Download", line: (progress?.fraction.map { "\(Int(($0 * 100).rounded()))% · " } ?? "") + what, fraction: progress?.fraction,
                                help: "Downloading the \(what)" + (progress.map { ": \($0.text)" } ?? "") + rate + ". A build waiting for it starts by itself once it is here. Settings › Genomes shows it.",
                                step: waits ? "waiting for the network" : "downloading", rate: progress.map { $0.text + rate }, live: live)
            case .unpacking:
                return Activity(kind: "Download", line: "\(what) · unpacking", fraction: nil,
                                help: "The \(what) has come: unpacking it on every core and checking each file. A build waiting for it starts by itself then.",
                                step: "unpacking", live: live)
            case .failed:
                continue
            }
        }
        let waitedFor = Set(pendingReferenceActions.keys)
        let coming = ReferenceCatalog.downloadable.filter { referenceProgress($0) != nil }
        guard let entry = coming.first(where: { waitedFor.contains($0.id) }) ?? coming.first, let progress = referenceProgress(entry) else { return nil }
        let then = waitedFor.contains(entry.id) ? " The work that needs it starts by itself once it is here." : " The open kit reads its lab file with it."
        let short = progress.fraction.map { "\(Int(($0 * 100).rounded()))% · \(entry.build.short)" } ?? entry.build.short
        return Activity(kind: "Download", line: short + " reference", fraction: progress.fraction,
                        help: progress.text + (progress.text.hasSuffix("…") || progress.text.hasSuffix(".") ? "" : ".") + then + " Settings › Genomes shows it.",
                        step: referenceStep(entry, waits: waits), rate: progress.fraction == nil ? nil : referenceDownloads.progress[entry.id]?.text,
                        live: .init(name: "\(entry.build.short) genome", word: ReferenceBuild(text: entry.build.short)?.badge ?? "Genome",
                                    build: ReferenceBuild(text: entry.build.short), waits: waits))
    }

    /// What a genome's download is at, in a few words for the Live Activity.
    private func referenceStep(_ entry: ReferenceDownload, waits: Bool) -> String {
        if takingBack.contains(entry.id) { return "checking it" }
        return switch referenceDownloads.state(entry) {
        case .downloading?: waits ? "waiting for the network" : referenceDownloads.from[entry.id].map { "from \($0)" } ?? "downloading"
        case .choosing?: "finding the fastest source"
        case .unpacking?: "unpacking"
        case .checking?: "checking it (MD5)"
        case .indexing?: "making its .fai"
        default: "waiting"
        }
    }

    /// The kit ID of the kit a run is for, else the session's name.
    /// Asked every second (Active and the Dock): the kit card is read once per session, not parsed each time (15 December
    /// 2026: it was a tenth of the app's CPU during a build).
    func runKitName(_ id: UUID) -> String? {
        guard let session = sessions.first(where: { $0.id == id }) else { return nil }
        if let kitID = session.kitID { return kitID }
        if let kept = runKitNames[id] { return kept }
        let name = kitCard(for: session)[.kitID] ?? session.name
        runKitNames[id] = name
        return name
    }

    /// Whose the open kit's readings are, for the Live Activity.
    var openKitName: String? { selectedSessionID.flatMap(runKitName) }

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
            // A pause is the kind's own word ("Paused") before this line.
            if active.paused {}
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
            let steps = active.plan.steps.enumerated().map { i, step in
                RunTrack.Step(title: step.title, weight: step.weight, learned: i < active.learned.count ? active.learned[i] : nil)
            }
            let track = RunTrack(steps, at: active.stepIndex, stepFraction: active.progress.fraction,
                                 stepElapsed: active.clock.step(at: date))
            return Activity(kind: active.paused ? "Paused" : "Run", line: parts.joined(separator: " · "), fraction: fraction,
                            help: whose + "\(active.plan.title)\nStep \(active.stepIndex + 1) of \(active.stepCount): \(active.stepTitle)"
                                + (active.progress.detail.map { "\n\($0)" } ?? ""),
                            kit: kit, reference: Self.reference(of: active.plan), short: active.paused ? nil : estimate.total.map(shortRemaining),
                            genome: active.progress.genome, title: active.plan.title,
                            step: "Step \(active.stepIndex + 1) of \(active.stepCount): \(active.stepTitle)",
                            left: active.paused ? nil : estimate.total,
                            // The steps that take time, each where it starts in the run's time.
                            stops: track.stops, stopIndex: track.index, stopShares: track.shares, trackFraction: track.fraction,
                            live: .init(run: active.plan.kind),
                            hint: "Pause or Cancel in the Run window (Option-Command-P, Command-Period)")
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
                            cancel: { [weak self] in self?.cancelMove() },
                            left: move.remaining,
                            from: move.names.count == 1 ? move.names[0] : "\(move.names.count) files",
                            to: URL(fileURLWithPath: move.destination).lastPathComponent,
                            rate: move.rate.map { "\(Int64($0).formatted(.byteCount(style: .file)))/s" },
                            live: .init(name: "Move to archive", word: "Archive"))
        }
        if let test = speedTestActivity() { return test }
        if let waiting = awaitedDownload() { return waiting }
        // What a health report reads with (ClinVar, PharmCAT and its Java, Cyrius, AlphaMissense): minutes of downloads that
        // Active did not count, so the title bar said nothing while the Health Report waited for them.
        if let part = health.workingPart {
            let waits = goal?.kind == .health ? " The Health Report goes on by itself once they are here." : ""
            return Activity(kind: "Download", line: (part.fraction.map { "\(Int(($0 * 100).rounded()))% · " } ?? "") + part.title,
                            fraction: part.fraction,
                            help: "\(part.title): \(part.detail).\(waits) The Health Report window lists each.",
                            step: part.detail, live: .init(name: part.title, word: "Health"))
        }
        // YFull's tree and YBrowse's positions (about 55 MB): nothing said they were coming but Settings (22 December 2026).
        switch yfull.state {
        case .downloading(let step, let of, let name):
            return Activity(kind: "Download", line: "YFull tree · \(step) of \(of)", fraction: Double(max(0, step - 1)) / Double(max(1, of)),
                            help: "Downloading \(name), \(step) of \(of), for the Y haplogroups. Settings › Genomes shows it.",
                            step: name, live: .init(name: "YFull tree", word: "YFull"))
        case .preparing:
            return Activity(kind: "Download", line: "YFull tree · joining it with its positions", fraction: nil,
                            help: "YFull’s tree has come: joining it with YBrowse’s SNP positions. Settings › Genomes shows it.",
                            step: "joining it with its positions", live: .init(name: "YFull tree", word: "YFull"))
        case .idle, .failed: break
        }
        if let analysis = analysisActivity(at: date) { return analysis }
        if let (path, fraction) = checksums.progress.first {
            let name = URL(fileURLWithPath: path).lastPathComponent
            return Activity(kind: "MD5", line: "\(name) · \(Int((fraction * 100).rounded()))%", fraction: fraction,
                            help: "Reading \(name) to check it against the lab’s MD5",
                            step: name, live: .init(name: "MD5 check", word: "MD5", kit: openKitName))
        }
        if let (id, since) = statsStore.measuringSince.first {
            let full = statsStore.measuring[id] == true
            let progress = statsProgress(id: id, since: since, date: date)
            return Activity(kind: "Stats", line: [full ? "Full Statistics" : "Statistics", progress.text].joined(separator: " · "),
                            fraction: progress.fraction,
                            help: "\(full ? "samtools coverage" : "samtools idxstats") on \(since.file.lastPathComponent), \(progress.elapsed) so far",
                            step: progress.what, left: progress.left, live: .init(name: "Statistics", word: "Stats", kit: openKitName))
        }
        if isSplitting {
            return Activity(kind: "Split", line: "Taking the mixed sample apart by person", fraction: nil, help: "Each man’s Y into its own file, and the mitochondrion’s profiles",
                            step: "taking it apart by person", live: .init(name: "Mixed sample", word: "Split", kit: openKitName))
        }
        if let retrace {
            return Activity(kind: "Haplogroup", line: "New YFull tree · kit \(retrace.done + 1) of \(retrace.of) · \(retrace.kit)",
                            fraction: Double(retrace.done) / Double(max(1, retrace.of)),
                            help: "Checking the kits read on an older YFull tree again: mtDNA from its kept variants, the Y from its file (minutes each). New shows beside what changed.",
                            step: "kit \(retrace.done + 1) of \(retrace.of)", live: .init(group: .service, name: "New YFull tree", word: "YFull", kit: retrace.kit))
        }
        if let reading = people.reading {
            let name = reading.file.lastPathComponent
            return Activity(kind: "DNA", line: "Reading whose kit it is · \(Int((reading.fraction * 100).rounded()))%", fraction: reading.fraction,
                            help: "Reading \(name) at some 2,400 common SNPs, once, to compare it with your other kits: the same person’s tests are offered to stand together. Nothing leaves this Mac.",
                            step: name, live: .init(name: "Whose kit it is", word: "DNA", kit: runKitName(reading.session)))
        }
        if !haploStore.running.isEmpty {
            let what = haploStore.running.map { $0.hasPrefix("y|") ? "Y" : "mtDNA" }.sorted().joined(separator: " and ")
            return Activity(kind: "Haplogroup", line: "Finding \(what)", fraction: nil, help: "Reading the \(what) markers",
                            step: "reading the markers", live: .init(name: "Haplogroups", word: what == "Y" || what == "mtDNA" ? what : "Y mt", kit: openKitName,
                                                                     places: haploPlaces()))
        }
        return nil
    }

    /// Both haplogroups' places: the ones searched now, and the other line when the open kit has it already.
    private func haploPlaces() -> [Activity.Place] {
        [HaploStore.Kind.y, .mt].compactMap { kind in
            if let key = haploStore.running.filter({ $0.hasPrefix(kind.rawValue + "|") }).min() {
                return Activity.Place(kind: kind, file: String(key.dropFirst(kind.rawValue.count + 1)))
            }
            guard let workspace, haploStore.runningKits.values.allSatisfy({ $0 == workspace.sessionID }),
                  let known = (kind == .y ? haploStore.shown(workspace) : haploStore.shownMT(workspace))?.results.name(kind) else { return nil }
            return Activity.Place(kind: kind, known: known)
        }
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
