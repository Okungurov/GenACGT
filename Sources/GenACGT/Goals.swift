import Foundation
import GenACGTKit

/// Make's one-click goals (27 November 2026, the person's call: a newcomer cannot tell which runs the haplogroup data or a
/// health report needs). A goal is not a fixed queue: after every run of its kit it looks at what the kit has now and
/// starts the next thing missing, so what was made before is never made again, and the genomes, indexes, and health
/// data it needs are fetched on the way with no question (`advanceGoal`).
///
/// For haplogroup data (the file YFull and sites like it take): T2T with minibwa (the kit's whole genome) → the Y and MT reads picked from it → those aligned with bwa-mem4
/// → Y and MT cut. Single-end reads (no mate brings a read onto Y) take T2T from every read with bwa-mem4, then the cut.
/// For health: the person's consent (the Health Report window asks it), ClinVar, PharmCAT and its Java, Cyrius, and
/// AlphaMissense fetched while a GRCh38 build runs when the kit has none, then Analyze Health and its window.
enum KitGoal: String, Sendable {
    case yfull, health

    var title: String { self == .yfull ? "Haplogroup Data" : "Health Report" }
    var sign: SignView.Sign { self == .yfull ? .mark(.haplogroup) : .file(.report) }
}

struct GoalState: Equatable {
    var kind: KitGoal
    var session: UUID
    /// What goes on now, said under the buttons.
    var step: String
    /// The step started last (`goalStep`): started again after a run succeeded, it made nothing new, and the goal stops.
    var last: String?
    /// Downloads started for this goal, so a failed one is not started again at every look.
    var fetched: Set<String> = []
}

extension AppModel {
    /// Make › One Click: starts the goal for the open kit.
    func startGoal(_ kind: KitGoal) {
        guard let session = selectedSession, workspace != nil, !runs.isBusy else { return }
        errorMessage = nil
        goalDone = nil
        goal = GoalState(kind: kind, session: session.id, step: "Looking at what this kit has")
        if kind == .health {
            // Choosing a health report is choosing the module, once the person has read that it is at their own risk.
            guard HealthModule.turnOn() else { goal = nil; return }
            if healthConsent(session) == nil {
                goal?.step = "Waiting for consent in the Health Report window"
                openHealthReport()
                return
            }
        }
        advanceGoal()
    }

    func stopGoal(_ why: String? = nil) {
        goal = nil
        if let why { errorMessage = why }
    }

    /// A run of the goal's kit ended (`RunController`): the next step, or the goal stops on a failure.
    func goalRunEnded(_ status: RunRecord.Status, session: UUID) {
        guard let goal, goal.session == session else { return }
        guard status == .succeeded else {
            return stopGoal("\(goal.kind.title) stopped: “\(goal.step)” did not finish. The runs that went are kept; press \(goal.kind.title) again to go on from there.")
        }
        advanceGoal()
    }

    /// The consent was given while a health goal waited for it.
    func goalConsentGiven(_ session: UUID) {
        guard goal?.kind == .health, goal?.session == session else { return }
        // Given in the report's own window: another kit may be open.
        Task { await onKit(session) { advanceGoal() } }
    }

    /// Looks at the kit and starts what is missing next.
    func advanceGoal() {
        guard let goal, let workspace, let session = selectedSession, session.id == goal.session else { return }
        // A run going (the goal's own, or the kit's index) is waited out: its end asks again.
        guard !runs.isBusy else { return }
        switch goal.kind {
        case .yfull: advanceYFull(workspace)
        case .health: advanceHealth(workspace, session: session)
        }
    }

    // MARK: YFull

    private func advanceYFull(_ workspace: SessionWorkspace) {
        fetchYFullIndex(workspace)
        let singleEnd = readsAreSingleEnd(workspace)
        if let cut = haplogroupCutSource, cut.assembly.hasSuffix(AssemblyPart.candidates) || (singleEnd && !AssemblyPart.isPart(cut.assembly)) {
            if goal?.last == "cut" { return finishGoal("Haplogroup data is ready, in the kit’s GenACGT-YFull folder.") }
            return goalStep("cut", "Cutting Y and MT from T2T") { $0.startHaplogroupCut() }
        }
        if workspace.latest(.fastqHG) != nil {
            if let t2t = workspace.reference(for: .t2t), !t2t.hasMem4Index, indexDownloads.state(t2t.fasta, .bwaMem)?.isWorking == true {
                return waitForDownloads("Downloading bwa-mem4’s T2T index") { [weak self] in
                    self?.indexDownloads.state(t2t.fasta, .bwaMem)?.isWorking != true
                }
            }
            return goalStep("align", "Aligning the Y and MT reads to T2T with bwa-mem4") { $0.startAlignT2T(from: .candidates) }
        }
        if wholeT2T(workspace) != nil, !singleEnd {
            return goalStep("pick", "Picking the Y and MT reads from the T2T build") { $0.startExtract() }
        }
        if singleEnd {
            // bwa-mem4 on every read: its genome first, which startAlignT2T does not fetch.
            guard workspace.reference(for: .t2t) != nil else {
                goal?.step = "Downloading the T2T genome"
                offerReferenceDownload(.t2t, why: "Haplogroup data", startNow: true) { [weak self] in self?.advanceGoal() }
                return
            }
            return goalStep("whole-bwa", "Building T2T from every read with bwa-mem4") { $0.startAlignT2T(from: .fullGenome, forYFull: true) }
        }
        // startBuild fetches the genome and minibwa's index itself, and starts when they are in place.
        goalStep("t2t", "Building T2T with \(engine(for: .t2t).title)" + (wholeGenomeTime(.t2t).map { " · \($0)" } ?? "")) { $0.buildWholeGenome(.t2t) }
    }

    /// bwa-mem4's T2T index, for the last align, comes while the T2T build runs (as Build CRAM's tick does).
    private func fetchYFullIndex(_ workspace: SessionWorkspace) {
        guard let t2t = workspace.reference(for: .t2t), !t2t.hasMem4Index, indexDownloads.state(t2t.fasta, .bwaMem) == nil,
              goal?.fetched.contains("bwa") == false,
              let entry = indexDownloads.entry(for: t2t, engine: .bwaMem), entry.isPublished else { return }
        goal?.fetched.insert("bwa")
        indexDownloads.start(entry, for: t2t.fasta)
    }

    /// No pair flags or mates: a pick from T2T loses reads with no mate to bring them onto Y (`yfullFromWholeGenome`).
    private func readsAreSingleEnd(_ workspace: SessionWorkspace) -> Bool {
        let lanes = fastqLanes(workspace)
        if lanes.contains(where: { $0.input.kind == .fastqSingle }) { return true }
        if lanes.isEmpty, let lab = workspace.labBAM,
           let paired = AlignmentStats.cached(for: lab.input.files[0])?.sample?.pairedShare, paired < 0.5 { return true }
        return false
    }

    // MARK: Health

    private func advanceHealth(_ workspace: SessionWorkspace, session: WGSSession) {
        guard healthConsent(session) != nil else {
            goal?.step = "Waiting for consent in the Health Report window"
            return
        }
        fetchHealthData()
        let source = healthSource(workspace)
        let onClinVarBuild = source.map { $0.isChip || $0.build == .grch37 || $0.build == .grch38 } ?? false
        if !onClinVarBuild {
            if goal?.last == "grch38" { return stopGoal("Health Report stopped: the GRCh38 build gave no genome ClinVar can read.") }
            guard buildInputs(workspace, session: session).contains(where: { !$0.isCandidates }) else {
                return stopGoal("Health Report: this kit has no reads to build a GRCh38 genome from.")
            }
            return goalStep("grch38", "Building GRCh38 with \(engine(for: .grch38).title)" + (wholeGenomeTime(.grch38).map { " · \($0)" } ?? "")) { $0.buildWholeGenome(.grch38) }
        }
        if goal?.last == "analyze" { return finishGoal(nil) }
        // ClinVar must be here; medicines and predictions join when theirs are (Analyze Health skips what is not).
        let waiting = health.isWorking || isHealthModuleWorking
        if waiting || !health.isReady {
            if case .failed(let why) = health.state, !health.isWorking { return stopGoal("Health Report stopped: \(why)") }
            return waitForDownloads("Downloading what health reports read with (ClinVar, PharmCAT, AlphaMissense)") { [weak self] in
                guard let self else { return true }
                return !self.health.isWorking && !self.isHealthModuleWorking
            }
        }
        goal?.last = "analyze"
        goal?.step = "Analyzing health"
        findKnownDiseaseVariants()
        openHealthReport()
        // ClinVar's reading is a run for a genome (its end ends the goal); a chip's is read in seconds with no run.
        if !runs.isBusy { finishGoal(nil) }
    }

    private var isHealthModuleWorking: Bool {
        func working(_ state: HealthStore.State) -> Bool { switch state { case .downloading, .preparing: true; default: false } }
        return working(health.pharmcatState) || working(health.alphaMissenseState) || working(health.cyriusState)
    }

    /// Everything a health report reads with, each once per goal; a failed one leaves its part out of the report.
    private func fetchHealthData() {
        func once(_ key: String, _ needed: Bool, _ start: () -> Void) {
            guard needed, goal?.fetched.contains(key) == false else { return }
            goal?.fetched.insert(key)
            start()
        }
        once("clinvar", !health.isReady && !health.isWorking) { health.download() }
        once("pharmcat", !health.isPharmCATReady) { health.downloadPharmCAT() }
        once("alphamissense", !health.isAlphaMissenseReady) { health.downloadAlphaMissense() }
        once("cyrius", health.cyrius == nil) { health.installCyrius() }
    }

    // MARK: Steps

    /// Starts a step; the same step again after its run succeeded made nothing the next step can use: the goal stops.
    private func goalStep(_ id: String, _ what: String, _ start: (AppModel) -> Void) {
        if goal?.last == id, !referenceDownloads.isWorking, !indexDownloads.isWorking {
            return stopGoal("\(goal?.kind.title ?? "Make") stopped: “\(what)” ran but left nothing for the next step. See the run’s log.")
        }
        goal?.last = id
        goal?.step = what
        start(self)
    }

    /// Asks again every few seconds until `done` (a download GenACGT cannot be called back from).
    private func waitForDownloads(_ what: String, until done: @escaping @MainActor () -> Bool) {
        goal?.step = what
        let id = goal?.session
        Task { @MainActor [weak self] in
            while let self, self.goal?.session == id, self.goal != nil, !done() { try? await Task.sleep(for: .seconds(5)) }
            // The goal's kit, whichever is open by now: it stood still for good with another one open.
            guard let self, let id, self.goal?.session == id else { return }
            self.refreshWorkspace()
            await self.onKit(id) { self.advanceGoal() }
        }
    }

    private func finishGoal(_ message: String?) {
        // The runs are the kit's history; the goal itself is not (a decision of GenACGT's).
        goal = nil
        goalDone = message
    }
}
