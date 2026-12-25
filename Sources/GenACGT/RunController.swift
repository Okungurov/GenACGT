import Foundation
import GenACGTKit
import IOKit.pwr_mgt

/// The one pipeline run going on, and how to start, pause, and stop it.
/// The RAM guard pauses the run's processes when memory pressure turns
/// critical, and resumes them when it eases, or after two minutes when it does not (Kit `MemoryGuard`: a paused run
/// keeps its memory, so waiting longer only stalls it). The Mac stays awake meanwhile.
@Observable
final class RunController {
    struct Active {
        var record: RunRecord
        var plan: PipelinePlan
        var stepIndex = 0
        var stepCount = 0
        var stepTitle = "Starting"
        var progress = RunProgress() { didSet { noteFirstMove() } }
        /// The step's seconds and its progress when that progress first showed: the pace is taken from there.
        private var moved: (at: TimeInterval, from: Double)?
        var log: [String] = []
        var paused = false
        var pausedByGuard = false
        /// When the guard paused the run; how often it has paused this step; whether it gave the step up (`MemoryGuard`).
        var guardPausedAt: Date?
        var guardPauses = 0
        var guardStandsDown = false
        /// The run's and the step's working time, without its pauses.
        var clock = StepClock()
        /// Seconds the finished steps took, without their pauses.
        var completedSeconds: TimeInterval = 0
        /// Each finished step's own time, kept with the build in the speed book.
        var stepTimes: [SpeedRun.StepTime] = []
        /// Seconds per weight unit per step, learned on this Mac before the run started (nil: not timed yet).
        var learned: [Double?] = []
        /// A build's time as Build CRAM's sheet gave it before the person pressed Build (`SpeedBook.estimate`), nil for other runs.
        /// A first run on a Mac must not frighten anyone off (19 December 2026, the person's point: "24 hours" for a two-hour
        /// build, and someone with one kit cancels and deletes the app): while the step going has no measured rate and the run is
        /// in its first 15%, this is the time shown; later the run's own estimate never goes above twice it.
        var prior: TimeInterval?

        var estimator: ProgressEstimator { ProgressEstimator(weights: plan.steps.map(\.weight), learned: learned, ownRate: plan.steps.map(\.ownRate)) }

        /// Written out: before Swift 6.4 a private property makes the ready-made one private too.
        init(record: RunRecord, plan: PipelinePlan, stepCount: Int) {
            self.record = record; self.plan = plan; self.stepCount = stepCount
        }

        /// A step starts with an empty progress, which forgets the step before.
        private mutating func noteFirstMove() {
            guard let fraction = progress.fraction else { moved = nil; return }
            if moved == nil, fraction > 0 { moved = (clock.step(), fraction) }
        }

        /// The estimate by the steps' measures and the pace alone, before `prior` and the margin.
        func measured(at date: Date) -> ProgressEstimator.Estimate {
            estimator.estimate(index: stepIndex, stepElapsed: clock.step(at: date), stepFraction: progress.fraction,
                               completedSeconds: completedSeconds, movedAt: moved?.at ?? 0, movedFrom: moved?.from ?? 0)
        }

        /// The run's time left as shown: a margin at first, then only counting down (`CautiousTimeLeft`).
        let timeLeft = CautiousTimeLeft()

        func estimate(at date: Date = .now) -> ProgressEstimator.Estimate {
            var estimate = measured(at: date)
            if let prior {
                let priorLeft = max(60, prior - clock.run(at: date))
                let stepKnown = stepIndex < learned.count && learned[stepIndex] != nil
                if estimate.total == nil || (!stepKnown && estimate.fraction < 0.15) { estimate.total = priorLeft }
                else if let total = estimate.total, estimate.fraction < 0.5 { estimate.total = min(total, priorLeft * 2) }
            }
            estimate.total = timeLeft.shown(estimate.total, fraction: estimate.fraction, at: date)
            if let step = estimate.step, let total = estimate.total { estimate.step = min(step, total) }
            return estimate
        }
    }

    /// Changes at every log line and progress tick: only views that show the run's progress read it.
    private(set) var active: Active?
    /// The session of the run going, set only when a run starts and ends. "Is a run going" asks this, not `active`: a view
    /// that only disables a button while a run goes is drawn again twice a run, not at every log line and piece (the kit's
    /// page, its header and Source Quality with it, took every cycle of the main thread on the M1 while ClinVar's pieces
    /// were read, 27 November 2026).
    private(set) var runningSession: UUID?
    /// The kind of the run going (a health reading is cancelled when its consent is withdrawn).
    private(set) var runningKind: RunKind?
    /// The last run that ended, until the next starts.
    private(set) var lastOutcome: (RunRecord.Status, String)?
    /// The kit that run was for: only its page shows the outcome (another kit's failure sat on PersonB's page, 13 December 2026).
    private(set) var lastOutcomeSession: UUID?
    /// The failed run's title and the tool's own words, for Copy Error Report (`RunFailure`).
    private(set) var lastFailure: (title: String, raw: String)?
    /// The failed run's record as it ended (its log is in the database by now), for Make Error Report (`ErrorReportActions`).
    private(set) var lastFailedRecord: RunRecord?
    /// Bumped when a run ends, so views reload the history.
    private(set) var historyVersion = 0

    /// A run as the README's picture shows it (`Snapshot.atWork`): its numbers are set, nothing is started or recorded.
    func pose(_ stand: Active?) {
        guard Store.isOverridden else { return }
        active = stand
        runningSession = stand?.record.sessionID
        runningKind = stand?.plan.kind
    }

    /// Runs waiting for the current one: each starts when the one before succeeds.
    struct Queued: Identifiable {
        let id = UUID()
        var title: String
        /// The kit it is for: it starts there whichever kit is open by then (`AppModel.onKit`). Nil: `start` names its kit itself.
        var session: UUID?
        var start: () -> Void
    }
    private(set) var queue: [Queued] = []
    /// What the run that just ended made, for its `then` (20 December 2026: the log's list of files is removed before `then`
    /// runs, so the CRAM written in a build's pass was never checked).
    private(set) var lastMade: [ProducedArtifact] = []
    /// Between a finished run and the next queued one (the session is being read again).
    private(set) var isAdvancing = false

    /// A run is going, waiting in the queue, or about to start.
    var isBusy: Bool { runningSession != nil || isAdvancing || !queue.isEmpty }

    func enqueue(_ title: String, session: UUID? = nil, _ start: @escaping () -> Void) {
        queue.append(Queued(title: title, session: session, start: start))
    }

    func clearQueue() { queue.removeAll() }

    /// Starts the first queued run when nothing is running: a chain queued whole, its first step included, so every
    /// step is started (and watched) the same way.
    func startQueue() {
        guard active == nil, !isAdvancing, !queue.isEmpty else { return }
        queue.removeFirst().start()
    }

    /// Builds measured on this Mac (Application Support/GenACGT/speedbook.json).
    static var localSpeedBook: URL { Store.supportFolder.appending(path: "speedbook.json") }
    static var localStepSpeeds: URL { Store.supportFolder.appending(path: "stepspeeds.json") }
    /// Verified builds shipped with the app (BundledResources/speedbook/speedbook.json).
    /// What each step takes per unit of its weight: this Mac's own measures first, else the ones shipped with the app for the same chip
    /// (BundledResources/speedbook/stepspeeds.json: a first run on a chip we measured shows its time from the start, not after 2%).
    static func stepRates(titles: [String], chip: String, cores: Int) -> [Double?] {
        let local = StepSpeedBook.read(localStepSpeeds)
        let own = StepSpeedBook.learned(titles: titles, chip: chip, entries: local)
        let shipped = Bundle.main.resourceURL.map { StepSpeedBook.read($0.appending(path: "BundledResources/speedbook/stepspeeds.json")) } ?? []
        // The same chip's shipped rate, else another chip's carried by cores and chip speed, corrected by how this Mac ran the
        // steps it timed (its own entries go in with the shipped ones for that: alone, the correction never saw this Mac).
        let fallback = StepSpeedBook.learned(titles: titles, chip: chip, cores: cores, entries: local + shipped)
        return zip(own, fallback).map { $0 ?? $1 }
    }

    static var bundledSpeedBook: URL? {
        Bundle.main.resourceURL?.appending(path: "BundledResources/speedbook/speedbook.json")
    }
    /// Bumped when a build is added to the book, so estimates refresh.
    private(set) var speedBookVersion = 0

    /// The estimates' basis changed without a build (this Mac's speed test): views that show them draw again.
    func estimatesChanged() { speedBookVersion += 1 }

    @ObservationIgnored private var runner: PipelineRunner?
    /// The run's folders (its work folder, its outputs' folders) seen there while it went; one that then goes stops it.
    @ObservationIgnored private var seenFolders: Set<String> = []
    @ObservationIgnored private var stoppingForFolder = false
    @ObservationIgnored private var guardTimer: Timer?
    /// When a message goes to the person's phone about this run (`PhoneUpdates`); nil when it is off.
    @ObservationIgnored private var phone: PhoneUpdates?
    @ObservationIgnored private var sleepAssertion: IOPMAssertionID = 0
    @ObservationIgnored weak var model: AppModel?

    var isRunning: Bool { runningSession != nil }

    func isRunning(session id: UUID) -> Bool { runningSession == id }

    /// What to do when the run ends (a health report reads its calls), with whether it succeeded.
    @ObservationIgnored private var then: ((RunRecord.Status) -> Void)?

    /// What the next run to start carries: lines for the top of its log, and who started it. Taken by the first run that
    /// starts within a minute (an export gathers its panel first), so a start that was refused leaves nothing for a later one.
    @ObservationIgnored private var next: (notes: [String], origin: String, at: Date)?

    /// A line for the top of the next run's log: how it comes to run as it does (its work beside Results, Temp being short).
    func noteNextRun(_ line: String) {
        let kept = next.flatMap { Date.now.timeIntervalSince($0.at) < 60 ? $0 : nil }
        // The room is checked more than once before a build starts (its sheet, then the start): one line says it.
        let notes = kept?.notes ?? []
        next = (notes.contains(line) ? notes : notes + [line], kept?.origin ?? "", .now)
    }

    /// The next run is started from a genacgt:// address: marked on the run (its history line says so) and in its log.
    func startsFromAddress(_ address: String) {
        let kept = next.flatMap { Date.now.timeIntervalSince($0.at) < 60 ? $0 : nil }
        next = ((kept?.notes ?? []) + ["Started from an address: \(address)"], RunRecord.fromAddress, .now)
    }

    /// Saves a run record and starts the plan; `then` runs when it ends.
    func start(_ plan: PipelinePlan, session: UUID, then: ((RunRecord.Status) -> Void)? = nil) {
        guard active == nil, let model else { return }
        // A genome this run reads that was moved to the Trash from Settings › Genomes comes back first.
        let takenBack = ReferenceTrash.takeBack(for: plan)
        if !takenBack.isEmpty { model.referencesTakenBack += 1; model.refreshWorkspace() }
        // The indexes this run reads were used now: the offer to free their room waits a day from here (`IndexSpace`).
        IndexSpace.noteUses(in: plan)
        // A build's speed facts from what the session knows: the lab, the counted reads, the coverage.
        var plan = plan
        if plan.engine != nil { model.fillSpeedFacts(&plan, session: session) }
        // Every core at a lower priority, so the Mac stays responsive while the person works.
        plan.lowPriority = true
        let carried = next.flatMap { Date.now.timeIntervalSince($0.at) < 60 ? $0 : nil }
        next = nil
        plan.notes += carried?.notes ?? []
        plan.notes += takenBack
        // A whole-genome build on a small Mac with other apps holding its memory: said at the top of the log, as the sheet said it.
        if [.align, .alignT2T].contains(plan.kind), let advice = OtherAppsMemory.advice() { plan.notes.append("At the start: " + advice) }
        self.then = then
        var record = RunRecord(sessionID: session, kind: plan.kind, title: plan.title,
                               outputs: plan.outputs.map(\.path), logPath: plan.logURL.path, origin: carried?.origin ?? "")
        record.startedAt = .now
        do { try model.vault.addRun(record) } catch {
            model.errorMessage = error.localizedDescription
            return
        }
        let runner = PipelineRunner(plan: plan)
        self.runner = runner
        var started = Active(record: record, plan: plan, stepCount: plan.steps.count)
        if let target = plan.buildTarget, let source = plan.buildSource {
            // The build's own kept times first; a step it never timed takes the step book's (a realign from a CRAM learns from one from a BAM).
            let kept = SpeedBook.read(Self.localSpeedBook), titles = plan.steps.map(\.title)
            let own = StepSpeedBook.filled(titles: titles) { SpeedBook.learnedRates(kept, titles: $0, target: target, source: source) }
            // The step book by the source's kind too (`StepSpeedBook.buildTitle`): a step never timed from this kind of
            // source says "estimating…" until the run's own pace tells, not another kind's time.
            let chip = model.hardware.profile.chip, cores = model.hardware.profile.totalCores
            func rates(external: Bool) -> [Double?] {
                StepSpeedBook.filled(titles: titles) { names in
                    Self.stepRates(titles: names.map { StepSpeedBook.buildTitle($0, source: source, externalWork: external) }, chip: chip, cores: cores)
                }
            }
            let internalSteps = rates(external: false)
            // Work on an external disk: that disk's own measure of a step first (`StepSpeedBook.externalSuffix`).
            var steps = internalSteps
            if plan.worksOnExternalDisk { steps = zip(rates(external: true), internalSteps).map { $0 ?? $1 } }
            // The build's own times know nothing of the disk: on an external one the step book's measure goes first.
            let (first, second) = plan.worksOnExternalDisk ? (steps, own) : (own, steps)
            started.learned = zip(first, second).map { $0 ?? $1 }
        } else {
            // Not a build (an export, a cut, a health read): the steps this Mac has timed before.
            started.learned = Self.stepRates(titles: plan.steps.map(\.title), chip: model.hardware.profile.chip, cores: model.hardware.profile.totalCores)
        }
        // A build that goes on has the rest to do: a whole build's time says nothing about it.
        if !plan.carriedOn, let target = plan.buildTarget, let source = plan.buildSource, let engine = plan.engine, let gigabases = plan.gigabases, gigabases > 0 {
            started.prior = SpeedBook.estimate(gigabases: gigabases, engine: engine, target: target, source: source, threads: plan.threads,
                                               profile: model.hardware.profile, local: SpeedBook.read(Self.localSpeedBook),
                                               bundled: Self.bundledSpeedBook.map(SpeedBook.read) ?? [],
                                               generation: plan.speedFacts?.generation).seconds
        }
        active = started
        runningSession = session
        runningKind = plan.kind
        // The speed test gives the run its cores at once.
        model.stopSpeedTestForRun()
        seenFolders = []
        estimateLogged = nil
        stoppingForFolder = false
        lastOutcome = nil
        MenuState.shared.update(running: true, paused: false)
        keepAwake(true)
        startGuard()
        if PhoneNotifier.recipient != nil {
            // The start is said with its time, by the first tick that knows it (`PhoneUpdates.tick`).
            phone = PhoneUpdates()
        }

        Task {
            for await event in runner.events { apply(event) }
        }
        Task {
            let outcome = await runner.run()
            finish(outcome)
            // A run's logs and progress were held while it went: their pages go back to macOS.
            MemoryRelief.now()
        }
    }

    func cancel() {
        guard let runner else { return }
        Task { await runner.cancel() }
    }

    /// GenACGT's own stop (a quit), not the person's cancel: a build keeps what it has aligned, to go on from it.
    func stop(because why: String) {
        guard let runner else { return }
        Task { await runner.stop(because: why) }
    }

    /// Whether the run going now could go on later from what it has done.
    var canGoOnLater: Bool { active?.plan.canGoOnLater == true }

    func togglePause() {
        guard let active else { return }
        active.paused ? resume() : pause(byGuard: false)
    }

    private func pause(byGuard: Bool, why: String? = nil) {
        guard let runner else { return }
        // Paused from here, not from the runner's `.paused` event: a guard tick in between saw a running run and took the
        // person's pause for its own, then resumed it when memory eased.
        active?.paused = true
        active?.clock.pause()
        active?.pausedByGuard = byGuard
        active?.guardPausedAt = byGuard ? .now : nil
        if byGuard { active?.guardPauses += 1 }
        Task { await runner.pause(why: why) }
    }

    private func resume(why: String? = nil) {
        guard let runner else { return }
        active?.paused = false
        active?.clock.resume()
        active?.pausedByGuard = false
        active?.guardPausedAt = nil
        Task { await runner.resume(why: why) }
    }

    private func apply(_ event: RunEvent) {
        guard active != nil else { return }
        switch event {
        case .step(let index, let total, let title):
            if let active, index > active.stepIndex || index == 0 {
                self.active?.completedSeconds = index == 0 ? 0 : active.completedSeconds + active.clock.step()
                if index > 0 { recordStepTime(active) }
            }
            // The guard's count and its giving up belong to one step: the next one starts clean.
            if index != active?.stepIndex {
                active?.guardPauses = 0
                active?.guardStandsDown = false
            }
            active?.clock.nextStep()
            active?.stepIndex = index
            active?.stepCount = total
            active?.stepTitle = title
            active?.progress = RunProgress()
        case .log(let line):
            active?.log.append(line)
            if let count = active?.log.count, count > 400 { active?.log.removeFirst(count - 400) }
        case .progress(let progress):
            active?.progress = progress
        case .paused(let paused):
            // `active.paused` is set where pause and resume are asked for: an event still on its way would show an
            // earlier state, and a guard tick then would take the person's pause for its own.
            MenuState.shared.update(running: true, paused: paused)
        case .finished:
            break
        }
    }

    /// The step that just ended, timed and kept (steps with no weight say nothing about speed).
    private func recordStepTime(_ run: Active) {
        guard run.stepIndex < run.plan.steps.count else { return }
        let step = run.plan.steps[run.stepIndex]
        guard step.weight > 0 else { return }
        active?.stepTimes.append(SpeedRun.StepTime(title: step.title, weight: step.weight,
                                                    seconds: run.clock.step()))
    }

    private func finish(_ outcome: RunOutcome) {
        guard let current = active else { return }
        if case .succeeded = outcome { recordStepTime(current) }
        let (status, message): (RunRecord.Status, String) = switch outcome {
        case .succeeded: (.succeeded, "")
        case .cancelled: (.cancelled, "Cancelled.")
        case .failed(let text): (.failed, text)
        // Stopped from outside: the journal's yellow Interrupted with why, not a red failure.
        case .stopped(let text): (.interrupted, text)
        }
        try? model?.vault.finishRun(current.record.id, status: status, message: message)
        // Files the run made are recorded whatever the outcome: a CRAM written before a cancel or failure is a real file.
        if let model {
            let made = ProducedArtifact.read(log: current.plan.logURL)
            lastMade = made
            for item in made {
                let size = ([item.path] + item.companions).map { InputScanner.size(URL(fileURLWithPath: $0)) }.reduce(0, +)
                try? model.vault.addArtifact(ArtifactRecord(sessionID: current.record.sessionID, runID: current.record.id, stage: item.stage,
                                                            assembly: item.assembly, path: item.path, companions: item.companions,
                                                            coverage: item.coverage, size: size))
            }
            if !made.isEmpty { try? model.vault.setRunOutputs(current.record.id, made.map(\.path)) }
            if let q30 = made.compactMap(\.q30).last { model.keepCountedQ30(q30, for: current.record.sessionID) }
        }
        // Half a build's time is no build's time.
        if status == .succeeded, !current.plan.carriedOn, let model {
            if let engine = current.plan.engine, let gbp = current.plan.gigabases,
               let target = current.plan.buildTarget, let source = current.plan.buildSource {
                let profile = model.hardware.profile
                // Where, on what and when: the app's version and build, this Mac, and whether a test copy ran it.
                var facts = current.plan.speedFacts ?? SpeedRun.Facts()
                let info = Bundle.main.infoDictionary
                facts.appVersion = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
                facts.mac = Host.current().localizedName
                facts.testCopy = ProcessInfo.processInfo.environment["GENACGT_DATABASE"].map { !$0.isEmpty } ?? false
                SpeedBook.record(SpeedRun(chip: profile.chip, totalCores: profile.totalCores, memoryGB: Int(profile.physicalMemory >> 30),
                                          engine: engine, target: target, source: source, threads: current.plan.threads, gigabases: gbp,
                                          seconds: current.clock.run(),
                                          steps: current.stepTimes, facts: facts), in: Self.localSpeedBook)
                speedBookVersion += 1
            }
        }
        // Every finished step is kept in the knowledge base by its own title, whatever the outcome and whether the run was
        // a build or not: the person sees one time for the whole cycle, the book knows each step's.
        if !current.plan.carriedOn, let model {
            var times = current.stepTimes
            if let source = current.plan.buildSource {
                for i in times.indices {
                    times[i].title = StepSpeedBook.buildTitle(times[i].title, source: source, externalWork: current.plan.worksOnExternalDisk)
                }
            }
            StepSpeedBook.record(times, chip: model.hardware.profile.chip, cores: model.hardware.profile.totalCores, in: Self.localStepSpeeds)
        }
        // A CRAM's steps teach this Mac its speed: each finished step's seconds per GB of BAM, whatever the outcome.
        if current.plan.kind == .cram, let gb = current.plan.gigabases {
            for step in current.stepTimes { CRAMSpeed.record(step.title, seconds: step.seconds, gigabytes: gb) }
        }
        // The log goes into the run's row in the database; the file in Temp (and its list of files made) goes.
        // Read as bytes, so a tool's byte that is not UTF-8 never loses the whole log; the steps' times follow it either way.
        if let model {
            let file = (try? Data(contentsOf: current.plan.logURL)).map { String(decoding: $0, as: UTF8.self) }
            let text = (file ?? "# The run's log file was not there at its end: its steps' times follow.\n") + SpeedRun.summary(current.stepTimes)
            do {
                try model.vault.setRunLog(current.record.id, text)
                if file != nil {
                    try? FileManager.default.removeItem(at: current.plan.logURL)
                    try? FileManager.default.removeItem(at: ProducedArtifact.url(forLog: current.plan.logURL))
                }
            } catch {
                // The file stays where the run wrote it; nothing said so until 23 December 2026.
                AppModel.log.error("run log not kept: \(String(describing: error), privacy: .private)")
                let kept = file == nil ? "" : " It stays in \(current.plan.logURL.path)."
                model.errorMessage = "The log of “\(current.plan.title)” could not be kept in the database: \(error.localizedDescription)\(kept)"
            }
        }
        if phone != nil {
            let why = status == .failed ? (RunFailure.explain(message).map { $0.what + " " + $0.fix } ?? String(message.suffix(200))) : nil
            let kit = model?.sessions.first { $0.id == current.record.sessionID }?.name
            PhoneNotifier.tell(PhoneUpdates.finished(PhoneUpdates.label(kind: current.plan.kind, kit: kit, title: current.plan.title, build: AppModel.reference(of: current.plan)?.badge), status: status, elapsed: Date.now.timeIntervalSince(current.record.startedAt), failure: why))
            phone = nil
        }
        lastOutcome = (status, message)
        lastOutcomeSession = current.record.sessionID
        lastFailure = status == .failed ? (current.plan.title, message) : nil
        lastFailedRecord = nil
        if status == .failed {
            var failed = current.record
            failed.status = .failed
            failed.finishedAt = .now
            failed.message = message
            lastFailedRecord = failed
        }
        active = nil
        runningSession = nil
        runningKind = nil
        runner = nil
        guardTimer?.invalidate()
        guardTimer = nil
        keepAwake(false)
        historyVersion += 1
        MenuState.shared.update(running: false, paused: false)
        if current.plan.buildTarget != nil { model?.findCutOffBuilds() }
        // After this run's own things are put away: `then` may start the next run (the AI predictions after the medicines),
        // which would otherwise lose its RAM guard, its hold on sleep, and the menu's state. Before the queue: it may add to it.
        let then = self.then
        self.then = nil
        then?(status)
        // A run `then` started: the queue goes on when that one ends.
        guard active == nil else { return }
        if status == .succeeded, !queue.isEmpty, let model {
            startNext(model)
        } else if status != .succeeded, !queue.isEmpty {
            lastOutcome = (status, message + " The queued runs (\(queue.map(\.title).joined(separator: ", "))) were not started.")
            queue.removeAll()
        }
        // Make › One Click: the goal looks at the kit again, with the files this run made, and starts what is missing next.
        if queue.isEmpty, let model, model.goal?.session == current.record.sessionID {
            let session = current.record.sessionID
            Task {
                model.refreshWorkspace()
                await model.workspaceLoaded()
                if !(await model.onKit(session, { model.goalRunEnded(status, session: session) })) { model.stopGoal() }
            }
        }
    }

    /// The next queued run, in its own kit. It needs the files the run before made: the kit is read again first.
    private func startNext(_ model: AppModel) {
        guard !queue.isEmpty else { return }
        let next = queue.removeFirst()
        isAdvancing = true
        Task {
            model.refreshWorkspace()
            await model.workspaceLoaded()
            guard let kit = next.session else {
                isAdvancing = false
                next.start()
                return
            }
            let here = await model.onKit(kit) {
                isAdvancing = false
                next.start()
            }
            // Its kit was deleted meanwhile: the one after it.
            guard !here else { return }
            isAdvancing = false
            startNext(model)
        }
    }

    // MARK: RAM guard during runs

    private func startGuard() {
        guardTimer?.invalidate()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMemory() }
        }
    }

    /// The run's work folder and its outputs' folders, every 2 s: one seen there that is now gone (its disk disconnected, the
    /// kit's folder deleted) stops the run at once, said as what happened. On the M1 a T2T build went on 2.4 h in a deleted
    /// folder (its open files kept writing) and failed at the next tool with "Reinstall GenACGT" (27 November 2026).
    /// A clean-up step, which removes the work folder itself, is left alone.
    private func checkFolders() {
        guard let active, let runner, !stoppingForFolder, active.stepIndex < active.plan.steps.count,
              !active.plan.steps[active.stepIndex].alwaysRuns else { return }
        let folders = Set([active.plan.workingDirectory.path] + active.plan.outputs.map { $0.deletingLastPathComponent().path })
        for path in folders.sorted() {
            if FileManager.default.fileExists(atPath: path) {
                seenFolders.insert(path)
            } else if seenFolders.contains(path) {
                stoppingForFolder = true
                Task { await runner.stop(because: PipelineError.folderGoneText(path)) }
                return
            }
        }
    }

    /// When the time left was last written into the run's log, and for which step (`EstimateLogLine`).
    @ObservationIgnored private var estimateLogged: (date: Date, step: Int)?

    /// Every 5 minutes, and 30 s into each step: the time left as shown, the estimate before its margin, and the step's own
    /// progress, written into the run's log, so a wrong time can be traced to its step afterwards.
    private func logEstimate() {
        guard let active, let runner, !active.paused else { return }
        let now = Date.now
        let stepElapsed = active.clock.step(at: now)
        let due: Bool = if let last = estimateLogged {
            now.timeIntervalSince(last.date) >= EstimateLogLine.interval
                || (last.step != active.stepIndex && stepElapsed >= EstimateLogLine.afterStepStart)
        } else {
            stepElapsed >= EstimateLogLine.afterStepStart
        }
        guard due else { return }
        estimateLogged = (now, active.stepIndex)
        let raw = active.measured(at: now)
        let shown = active.estimate(at: now)
        let line = EstimateLogLine.line(at: now, fraction: shown.fraction, shown: shown.total, raw: raw.total, stepLeft: raw.step,
                                        stepIndex: active.stepIndex, stepCount: active.stepCount, stepElapsed: stepElapsed,
                                        stepFraction: active.progress.fraction, detail: active.progress.detail)
        Task { await runner.note(line) }
    }

    private func checkMemory() {
        checkFolders()
        logEstimate()
        if let active, !active.paused, phone != nil {
            let estimate = active.estimate()
            let kit = model?.sessions.first { $0.id == active.record.sessionID }?.name
            let title = PhoneUpdates.label(kind: active.plan.kind, kit: kit, title: active.plan.title, build: AppModel.reference(of: active.plan)?.badge)
            if let text = phone?.tick(title: title, fraction: estimate.fraction, remaining: estimate.total) { PhoneNotifier.tell(text) }
        }
        guard let active, let pressure = model?.hardware.memory?.pressure else { return }
        let pausedFor = active.guardPausedAt.map { Date.now.timeIntervalSince($0) } ?? 0
        let action = MemoryGuard.action(pressure: pressure, paused: active.paused, byGuard: active.pausedByGuard, pausedFor: pausedFor,
                                        pauses: active.guardPauses, standsDown: active.guardStandsDown,
                                        // Steps allowed to swap (one-time index builds) are never paused.
                                        stepAllowsSwap: active.stepIndex < active.plan.steps.count && active.plan.steps[active.stepIndex].allowsSwap)
        let why = MemoryGuard.note(action, pausedFor: pausedFor)
        switch action {
        case .none: break
        case .pause: pause(byGuard: true, why: why)
        case .resume: resume(why: why)
        case .resumeAndStandDown:
            self.active?.guardStandsDown = true
            resume(why: why)
        }
    }

    /// For the self-test: what the guard does at a given pressure, as if it had paused the run `pausedFor` seconds ago.
    func simulateGuard(pausedFor: TimeInterval? = nil) {
        if let pausedFor, active?.pausedByGuard == true { active?.guardPausedAt = Date.now.addingTimeInterval(-pausedFor) }
        checkMemory()
    }

    // MARK: Sleep

    private func keepAwake(_ on: Bool) {
        if on, sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "GenACGT pipeline run" as CFString, &sleepAssertion)
        } else if !on, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }
}
