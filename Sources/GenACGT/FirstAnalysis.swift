import GenACGTKit
import SwiftUI

/// The first analysis of a session: once its Source is read, GenACGT learns all it can from the files, without asking,
/// and keeps it in the session's kit card (SQLite), so it stays when the files are optimized away or deleted.
///
/// 1. Files: what each one is (WGS BAM/CRAM/FASTQ, chip raw data, a Big Y or a Y and MT cut), lab, kit ID, build.
///    A chip's reading ends here: its SNPs give sex, health (call rate), and mtDNA (and Y for a man).
/// 2. Counts: idxstats and a read sample, in seconds: sex, coverage, Y depth, whether the file holds mtDNA.
/// 3. Haplogroups: mtDNA when the file holds it (not a Big Y), Y when it is not a woman's kit.
/// 4. Health: the whole file read (quality, the mixed-sample check), while the haplogroups are searched.
/// After each step the card goes into the database (`analysisStepDone`), and the next step starts.
struct FirstAnalysisPlan {
    /// The lab's file the statistics read in full.
    var source: StatsSource
    /// The file the Y is read from (a T2T build first).
    var haplo: StatsSource?
    /// The file the mtDNA is read from (the Y's, GRCh38 when that holds no mitochondrion: `StatsSource.forMT`).
    var mt: StatsSource?
    /// Indexed, or small enough to be indexed on the fly (the Y's file, the mtDNA's).
    var canSearch: Bool
    var canSearchMT: Bool
    /// Nil until the counts tell: false for a woman, for a genome the lab cut Y out of, and when the counts sit between a
    /// man's and a woman's.
    var searchesY: Bool?
    /// Nil until the counts tell: false for a file without mtDNA (FTDNA's Big Y).
    var searchesMT: Bool?
    /// The X and Y counts tell neither sex (`SexEstimate.isUnclear`).
    var sexUnclear = false
}

extension AppModel {
    func firstAnalysisPlan(_ workspace: SessionWorkspace) -> FirstAnalysisPlan? {
        guard !workspace.isChipSession, let source = statsStore.current(workspace),
              let session = sessions.first(where: { $0.id == workspace.sessionID }) else { return nil }
        let haplo = StatsSource.forHaplogroups(workspace)
        let mt = StatsSource.forMT(workspace) ?? haplo
        let sex = kitCard(for: session)[.sex]
        // The counts themselves too: the card follows them a moment later, and a Y search must not start in between.
        let female = sex == ChromosomalSex.female.title
            || (sex == nil && statsStore.stats[source.id].map { $0.coversGenome && $0.sex?.sex == .female } == true)
        // Sex is known once the counts are read (or typed, or kept in the card from an earlier open).
        let sexKnown = sex != nil || statsStore.stats[source.id] != nil
        var searchesMT: Bool?
        let yCutOut = statsStore.stats[source.id]?.cutOut.contains("Y") == true
        // Counts between a man's and a woman's, and no sex typed: a Y read from mismapped reads would be placed as a man's.
        let sexUnclear = sex == nil && statsStore.stats[source.id]?.sexIsUnclear == true
        if let mt {
            if let counts = statsStore.stats[mt.id] { searchesMT = counts.hasMitochondrion }
            else if mt.id != source.id { searchesMT = true }   // a build of GenACGT's own: made from a whole genome
        }
        func searchable(_ file: StatsSource?) -> Bool {
            file.map { HaplogroupFinder.hasIndex($0.url) || InputScanner.size($0.url) < 2_000_000_000 } ?? false
        }
        return FirstAnalysisPlan(
            source: source, haplo: haplo, mt: mt,
            canSearch: searchable(haplo), canSearchMT: searchable(mt),
            searchesY: female || yCutOut || sexUnclear ? false : sexKnown ? true : nil,
            searchesMT: searchesMT, sexUnclear: sexUnclear)
    }

    /// The first time a session opens, and after each step: starts what is still to do. Its decisions are not the kit's
    /// history: what they leave shows where it stands (Female, Cut out, Needs BAM, a Problem when the sex is unclear).
    func startFirstAnalysis(_ id: UUID) {
        guard let workspace, workspace.sessionID == id, workspace.looseKits.isEmpty else { return }
        settleLaneFiles(workspace)
        // The genomes its lab files are read with come by themselves (the Trash, else the mirror).
        if let session = sessions.first(where: { $0.id == id }) {
            fetchNeededReferences(workspace, session: session)
            // A build that waited for its genome or index when GenACGT quit goes on.
            resumeWaitingBuild(workspace, session: session)
        }
        // FTDNA's Big Y VCF alone: its Y from the VCF (seconds); no mitochondrion in a Big Y, no reads to count.
        if workspace.isBigYVCFSession, let haplo = StatsSource.forHaplogroups(workspace) {
            haploStore.load(haplo)
            let found = haploStore.results[haplo.id]
            if found?.y == nil, found?.yfull == nil, !haploStore.isRunning(.y, haplo), haploStore.error(.y, haplo) == nil {
                findHaplogroup(.y)
            }
            return
        }
        // FASTQ only: nothing to count or search until it is aligned (the header says Needs BAM).
        guard let plan = firstAnalysisPlan(workspace) else { return }
        // The other files' kept counts (no tool runs): the kit card reads a genome of GenACGT's own (a CRAM that replaced
        // the lab's BAM) when the lab's file left here is only a Y and MT cut.
        statsStore.loadKept(StatsSource.all(workspace))
        // A CRAM needs its reference to decode (samtools would fetch it from the network): wait until it is found,
        // which the page does again (StatsLoader, keyed on the reference).
        if plan.source.waitsForReference { return }
        statsStore.load(plan.source, model: self)
        guard let haplo = plan.haplo else { return }
        haploStore.load(haplo)
        let mt = plan.mt ?? haplo
        if mt.id != haplo.id { haploStore.load(mt) }
        // A kept mtDNA call goes onto YFull's MTree from its variants; the tree comes (or updates) first.
        if haploStore.placeOnMTree(mt, model: self), let session = sessions.first(where: { $0.id == id }) { storeKitCard(for: session) }
        else if haploStore.results[mt.id]?.mt != nil, haploStore.results[mt.id]?.mtYFull == nil, !firstAnalysisNoted.contains("mtree") {
            firstAnalysisNoted.insert("mtree")
            yfull.refreshMTreeIfNewer { [weak self] in self?.analysisStepDone() }
        }
        haploStore.nameOnChip(mt, model: self)
        let found = haploStore.results[haplo.id]
        let foundMT = haploStore.results[mt.id]
        // No index yet: a lab file gets one as a run when its session opens (`indexLabFiles`).
        // No Y for a woman's kit (Female in the title bar), a file the lab cut Y out of (Cut out), or counts between a man's
        // and a woman's (a Problem, with Find Y Anyway): `firstAnalysisPlan` says which.
        if plan.canSearch, plan.searchesY == true, found?.y == nil, found?.yfull == nil, !haploStore.isRunning(.y, haplo), haploStore.error(.y, haplo) == nil {
            findHaplogroup(.y)
        }
        // Not found yet (a call made by older rules waits for a new MTree or Find Again). None in a file without
        // mitochondrial reads (a Y-only test, or cut out by the lab).
        if plan.canSearchMT, plan.searchesMT == true, foundMT?.mt == nil, !haploStore.isRunning(.mt, mt),
           haploStore.error(.mt, mt) == nil {
            findHaplogroup(.mt)
        }
    }

    /// A step ended (the counts, the whole file, a haplogroup): the card goes into the database, and the next step starts.
    func analysisStepDone() {
        guard let id = workspace?.sessionID, let session = sessions.first(where: { $0.id == id }) else { return }
        storeKitCard(for: session)
        startFirstAnalysis(id)
    }

    /// The one scale for the open session's first analysis: the lab's file read in full (quality, mixed sample), its Y,
    /// and its mtDNA, each a share. Nil while none of them runs (all found, or they cannot be: no index, a woman's Y,
    /// a Big Y's mtDNA, a failed search).
    func analysisActivity(at date: Date) -> Activity? {
        // Checked first, as Active asks every second.
        guard !statsStore.measuring.isEmpty || !haploStore.running.isEmpty,
              let workspace, let plan = firstAnalysisPlan(workspace) else { return nil }
        let source = plan.source
        let statsRunning = statsStore.measuring[source.id] != nil
        // Only while one of its steps runs: a step that can't start (a CRAM still without its reference, a failed read)
        // leaves Active quiet, not red and waiting.
        guard statsRunning || plan.haplo.map({ haploStore.isRunning(.y, $0) }) == true
                || plan.mt.map({ haploStore.isRunning(.mt, $0) }) == true else { return nil }

        var steps: [(name: String, share: Double?)] = []   // share: 1 done, a fraction running, nil waiting
        var statsText = ""
        var statsFraction: Double?
        if statsRunning, let since = statsStore.measuringSince[source.id] {
            let p = statsProgress(id: source.id, since: since, date: date)
            statsFraction = p.fraction
            statsText = "statistics, \(p.what) · \(p.text)"
        }
        steps.append(("Statistics", statsStore.stats[source.id]?.isFull == true ? 1 : statsRunning ? (statsFraction ?? 0) : nil))

        func step(_ name: String, _ kind: HaploStore.Kind, _ file: StatsSource, done: Bool, wanted: Bool?) {
            guard wanted != false else { return }
            if done { steps.append((name, 1)) }
            else if haploStore.isRunning(kind, file) { steps.append((name, 0.5)) }
            else if haploStore.error(kind, file) != nil { return }
            else { steps.append((name, nil)) }
        }
        if let haplo = plan.haplo, plan.canSearch {
            let found = haploStore.results[haplo.id]
            step("Y haplogroup", .y, haplo, done: found?.y != nil || found?.yfull != nil, wanted: plan.searchesY)
        }
        if let mt = plan.mt, plan.canSearchMT {
            let found = haploStore.results[mt.id]
            step("mtDNA", .mt, mt, done: found?.mt != nil, wanted: plan.searchesMT)
        }
        let pending = steps.filter { $0.share != 1 }
        guard !pending.isEmpty else { return nil }
        let fraction = steps.map { $0.share ?? 0 }.reduce(0, +) / Double(steps.count)
        let now = steps.first { $0.share != nil && $0.share != 1 }
        let current: String
        if now?.name == "Statistics" { current = statsText }
        else if let now { current = "\(now.name) being read" }
        else { current = "waiting for \(pending[0].name)" }
        let help = steps.map { step in
            let state = step.share == 1 ? "found" : step.share.map { $0 > 0 ? "running" : "waiting" } ?? "waiting"
            return "\(step.name): \(state)"
        }.joined(separator: "\n")
        return Activity(kind: "Analysis", line: "Analysis · \(Int((fraction * 100).rounded()))% · \(current)", fraction: fraction,
                        help: "First analysis of \(source.url.lastPathComponent)\n" + help)
    }
}
