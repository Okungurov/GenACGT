import GenACGTKit
import SwiftUI

/// YFull's trees kept current, and every kit's haplogroups found again on a new one.
///
/// At launch and every 6 hours GenACGT asks GitHub for the YTree's and the MTree's versions (a few bytes each) and
/// downloads a newer tree, once YFull's data was chosen in Settings › References. A new tree (downloaded here or by
/// Update) starts a recheck of the kits whose cards were read on an older one: the open session through its page
/// (StatsLoader), the others one at a time in the background. mtDNA is placed again from its kept variants (no file
/// read); the Y is read again from the file (minutes), when the file is here. A haplogroup that changed gets a New
/// badge (in Previous Kits and the title bar) until its session has been open, and a line in the kit's history with the
/// old one. A kit whose files are on a disk not connected waits (`retraceWaiting`, the bottom bar's YFull trees help).
extension AppModel {
    /// Once, from the main window.
    func startTreeUpdates() {
        guard !Store.isOverridden, treeUpdates == nil else { return }
        // A disk connected: the kits on it that waited are checked.
        NotificationCenter.default.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retraceHaplogroups(afterMount: true) }
        }
        treeUpdates = Task { [weak self] in
            // After the launch's own work (logs, results, the open session's first analysis).
            try? await Task.sleep(for: .seconds(20))
            while !Task.isCancelled {
                guard let self else { return }
                await yfull.checkForUpdates()
                // Closed kits that don't say yet whether their haplogroups came from the lab's file or yours.
                await fillHaploFrom()
                // Closed kits whose mtDNA call kept a chip's name the card doesn't show yet.
                await fillMTChip()
                // Closed kits whose files moved (to another disk): where they are, in their histories.
                findMovedKits()
                // Kits read on an older tree than the one here (a recheck cut off by quitting, say).
                retraceHaplogroups()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// Session override: the trees and rules a recheck that read the kit's files last ran on (`recheckSignature`).
    static let recheckedKey = "haplo.rechecked"

    /// The trees a call is made on: a kit is checked again in the background only when one of them is newer (9 December
    /// 2026, the person's rule: haplogroups are found again on a new YFull tree or by Find Again, never for GenACGT's own
    /// rules; those are applied when one of the two happens).
    var recheckSignature: String {
        [yfull.data.version ?? "-", yfull.mtreeVersion ?? "-"].joined(separator: "|")
    }

    /// The kits to check again: closed sessions whose card names a YFull tree older than the one downloaded. A kit checked
    /// already on these trees, with its files here, is left out. A disk connected (`afterMount`) may bring its better
    /// file: then it is asked again.
    func sessionsOnOlderTrees(afterMount: Bool = false) -> [WGSSession] {
        let y = yfull.data.version, mt = yfull.mtreeVersion
        let signature = recheckSignature
        return sessions.filter { session in
            guard session.id != workspace?.sessionID, let card = session.kitCard else { return false }
            if !afterMount, session.overrides[Self.recheckedKey] == signature { return false }
            let yFact = card.fact(.yHaplogroup), mtFact = card.fact(.mtHaplogroup)
            // A mixed sample's Y is its man 1, split by hand: not read again here. A chip's calls are its own.
            let yOld = y != nil && yFact?.origin == .haplogroup && yFact?.tree != nil && yFact?.tree != y
            // An mtDNA call of a genome on no MTree yet (haplogrep's alone), or on an older one.
            let mtOld = mt != nil && mtFact?.origin == .haplogroup && mtFact?.tree != mt
            return yOld || mtOld
        }
    }

    /// Checks the kits read on an older tree again, one at a time, in the background (Active shows it).
    func retraceHaplogroups(afterMount: Bool = false) {
        guard retraceTask == nil else { Self.log.info("recheck: one is running"); return }
        let targets = sessionsOnOlderTrees(afterMount: afterMount)
        Self.log.info("recheck: \(targets.map(\.name).joined(separator: ", "), privacy: .public)")
        guard !targets.isEmpty else { return }
        retraceTask = Task { [weak self] in
            guard let self else { return }
            for (index, session) in targets.enumerated() {
                retrace = (index, targets.count, session.name)
                // A build gets the Mac to itself; the recheck waits.
                while runs.isBusy { try? await Task.sleep(for: .seconds(30)) }
                await retrace(session)
            }
            retrace = nil
            retraceTask = nil
        }
    }

    private func retrace(_ session: WGSSession) async {
        guard session.id != workspace?.sessionID else { return }
        // Its files as the session page would read them (headers, references), without opening it.
        let workspace = SessionWorkspace(sessionID: session.id)
        await workspace.load(session: session, tools: tools, vault: vault)
        guard let source = StatsSource.forHaplogroups(workspace) else {
            // No file: the Y is placed on the new tree from what the database kept, no file read; the kit waits for its
            // disk (checked again when one is connected).
            replayKept(session)
            retraceWaiting.insert(session.id)
            return
        }
        // Its files are here again (a disk connected): it waits no more.
        retraceWaiting.remove(session.id)
        // A file here that is worse than the one the kit's calls came from (a GRCh37 BAM after its T2T is gone) never
        // replaces them: they are placed on the new trees from the database instead.
        if let stored = storedHaploRank(session), HaploRank(of: source) < stored,
           stored.file != source.url.lastPathComponent {
            replayKept(session)
            markRechecked(session.id)
            return
        }
        // A best file never searched (a build made since): its page's first analysis searches it when the kit opens.
        guard var results = HaplogroupResults.cached(for: source.url) else { markRechecked(session.id); return }
        let before = results
        let name = source.url.lastPathComponent
        let card = session.kitCard ?? KitCard()
        let female = card.isFemale
        // Y: a man's kit, not a mixed sample taken apart (its men's Y; the whole file reads both men at once). From the
        // kept reads when only the rules changed, from the file when a newer tree's SNPs need it.
        let mixedY = card.yIsFromSplit || personSplit(for: source.url) != nil
        var yHow = female || mixedY ? nil : yReading(results, fileReadable: FileManager.default.isReadableFile(atPath: source.url.path))
        // A T2T Y filled in from the kit's GRCh38 file (T2T the main): that file's Y is read once when it is here, then the
        // T2T call is made again from both kept readings.
        var fill: YFill?
        if !female, !mixedY, source.build == .t2t, results.y != nil || results.yfull != nil {
            if let grch38 = grch38ToReadForY(workspace), FileManager.default.isReadableFile(atPath: grch38.url.path) {
                var g38 = HaplogroupResults.cached(for: grch38.url) ?? HaplogroupResults()
                do {
                    try await readY(grch38, into: &g38, how: .file, chip: await haploStore.chipPanel(tools.chipManifest),
                                    purpose: "Y haplogroup of \(grch38.url.lastPathComponent) to fill the T2T call (recheck)")
                    g38.save(for: grch38.url)
                } catch {
                    Self.log.error("recheck \(session.name, privacy: .public): Y of \(grch38.url.lastPathComponent, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
                }
            }
            fill = yFill(for: source, results: results, in: workspace)
            if yHow == nil, let fill, results.yFillRef != fill.ref, results.hasPileup { yHow = .kept }
        }
        // The chip's Y and MT positions only when a call is made again (most rechecks only place kept calls on the MTree).
        let chip = results.mtIsStale || yHow != nil ? await haploStore.chipPanel(tools.chipManifest) : nil
        // mtDNA: called again only when it was called before every read counted (seconds), then placed on the MTree.
        // A failure is said in the system log, and the tool's words in Activity: a failed try is no history of the kit.
        var failed = false
        if results.mtIsStale {
            do { try await readMT(source, into: &results, chip: chip, purpose: "mtDNA haplogroup of \(name) (recheck)") } catch {
                failed = true
                Self.log.error("recheck \(session.name, privacy: .public): mtDNA of \(name, privacy: .public) not read again: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let placed = HaploStore.onMTree(results.mt, model: self) { results.mtYFull = placed }
        // The mtDNA's own file (`StatsSource.forMT`) when it is another: its kept call placed on the MTree, called again only when
        // older than every read counted.
        var mtFrom: (results: HaplogroupResults, file: String)?
        if let mtSource = StatsSource.forMT(workspace), mtSource.id != source.id, var mtResults = HaplogroupResults.cached(for: mtSource.url) {
            let mtBefore = mtResults
            let mtName = mtSource.url.lastPathComponent
            if mtResults.mtIsStale {
                let mtChip = await haploStore.chipPanel(tools.chipManifest)
                do { try await readMT(mtSource, into: &mtResults, chip: mtChip, purpose: "mtDNA haplogroup of \(mtName) (recheck)") } catch {
                    failed = true
                    Self.log.error("recheck \(session.name, privacy: .public): mtDNA of \(mtName, privacy: .public) not read again: \(error.localizedDescription, privacy: .public)")
                }
            }
            if let placed = HaploStore.onMTree(mtResults.mt, model: self) { mtResults.mtYFull = placed }
            if mtResults != mtBefore { mtResults.save(for: mtSource.url) }
            if mtResults.mt != nil { mtFrom = (mtResults, mtName) }
        }
        if let how = yHow {
            do {
                try await readY(source, into: &results, how: how, chip: chip,
                                purpose: "Y haplogroup of \(name) on YTree v\(yfull.data.version ?? "") (recheck)", fill: fill)
            } catch {
                failed = true
                Self.log.error("recheck \(session.name, privacy: .public): Y of \(name, privacy: .public) not read on the new YTree: \(error.localizedDescription, privacy: .public)")
            }
        }
        Self.log.info("recheck \(session.name, privacy: .public): mt \(before.mtYFull?.branch ?? "-", privacy: .public) → \(results.mtYFull?.branch ?? "-", privacy: .public)")
        if results != before { results.save(for: source.url) }
        // A read that failed (a disk asleep, a tool) is tried again at the next launch.
        if !failed { markRechecked(session.id) }
        // The card follows even when the calls stayed (a split kit's card that lost man 1's Y).
        keepHaplogroups(results, file: name, in: session.id, mt: mtFrom)
    }

    /// Checked on these trees and rules: not again until one of them changes or a disk is connected.
    private func markRechecked(_ id: UUID) {
        let signature = recheckSignature
        try? vault.setOverride(id, key: Self.recheckedKey, value: signature)
        cacheOverride(id, key: Self.recheckedKey, value: signature)
    }

    /// A kit whose best file is gone or moved: its calls are placed on the new trees from what the database kept (the Y's
    /// marker counts per YFull branch, the mitochondrion's variants), with no file read; the card takes the result.
    func replayKept(_ session: WGSSession) {
        guard let card = session.kitCard else { return }
        guard let file = storedHaploRank(session)?.file ?? card.fact(.yHaplogroup)?.file ?? card.fact(.mtHaplogroup)?.file,
              let data = try? vault.fileResult("haplogroups", named: file), var results = HaplogroupResults.usable(data) else { return }
        let female = card.isFemale
        let mixedY = card.yIsFromSplit
        let version = yfull.data.version
        // The mtDNA's own file, when the card's call came from another than the Y's (GRCh38 first): placed from its kept variants.
        var mtFrom: (results: HaplogroupResults, file: String)?
        if let mtFile = card.fact(.mtHaplogroup)?.file, mtFile != file, !card.mtIsFromSplit,
           let mtData = try? vault.fileResult("haplogroups", named: mtFile), var mtResults = HaplogroupResults.usable(mtData) {
            if let placed = HaploStore.onMTree(mtResults.mt, model: self) { mtResults.mtYFull = placed }
            mtFrom = (mtResults, mtFile)
        }
        if results.hasPileup, !female, !mixedY, yReading(results, fileReadable: false) == .kept {
            // Every marker's reads are kept: the Y is called again as from the file, on the new tree and rules.
            Task {
                let chip = await haploStore.chipPanel(tools.chipManifest)
                let fill = yFill(for: nil, results: results, in: nil)
                do { try await readY(nil, into: &results, how: .kept, chip: chip, purpose: "Y haplogroup of \(file)", fill: fill) } catch {
                    Self.log.error("recheck \(session.name, privacy: .public): Y of \(file, privacy: .public) not placed again: \(error.localizedDescription, privacy: .public)")
                }
                if let placed = HaploStore.onMTree(results.mt, model: self) { results.mtYFull = placed }
                results.save(named: file)
                keepHaplogroups(results, file: file, in: session.id, mt: mtFrom)
            }
            return
        }
        if let version, results.yfull?.treeVersion != version, let states = results.yStates,
           let tree = try? YFullTree.load(yfull.data.treeURL),
           let placed = YFullPredictor.replay(tree: tree, states: states, anchor: results.yAnchor, version: version) {
            results.yfull = placed
        }
        if let placed = HaploStore.onMTree(results.mt, model: self) { results.mtYFull = placed }
        keepHaplogroups(results, file: file, in: session.id, mt: mtFrom)
    }

    /// A closed session's card takes the new calls; what changed gets its New badge and a line in the kit's history.
    /// kinds: what `results` stands for on the card (a search of one kind leaves the other's facts alone); mt: the mtDNA's
    /// own file and calls when they come from another file than the Y's (GRCh38 first, `StatsSource.forMT`).
    func keepHaplogroups(_ results: HaplogroupResults, file: String, in id: UUID, kinds: Set<HaploStore.Kind> = [.y, .mt],
                         mt: (results: HaplogroupResults, file: String)? = nil) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        var card = sessions[index].kitCard ?? KitCard()
        let old = (y: card[.yHaplogroup], mt: card[.mtHaplogroup])
        let split = (try? vault.fileResult("split", named: file)).flatMap(PersonSplit.Result.decode)
        // A woman's card holds no Y; a chip kit's calls are its own (not rechecked here).
        let build = results.genomeBuild?.short ?? card[.haploBuild]
        if kinds == [.mt] {
            if !card.mtIsFromSplit { card.takeMT(results, file: file, build: build) }
        } else {
            let mtFacts = card.facts.filter { [.mtHaplogroup, .mtChip, .mtBuild].contains($0.key) }
            card.takeHaplogroups(results, file: file, build: build, split: split)
            if let mt, mt.file != file, split == nil, mt.results.mt != nil {
                card.takeMT(mt.results, file: mt.file, build: mt.results.genomeBuild?.short)
            } else if !kinds.contains(.mt) {
                // A Y search: the mtDNA on the card stays as it was.
                card.facts.removeAll { [.mtHaplogroup, .mtChip, .mtBuild].contains($0.key) }
                card.facts += mtFacts
            }
        }
        try? vault.setKitCard(id, card)
        sessions[index].kitCard = card
        for (key, was, now) in [(KitCard.Key.yHaplogroup, old.y, card[.yHaplogroup]), (.mtHaplogroup, old.mt, card[.mtHaplogroup])] {
            // Back to what it was before the last change (a call corrected): no longer new.
            if let now, sessions[index].wasBefore(key) == now { clearNew(id, key) ; continue }
            guard let was, let now, was != now else { continue }
            let tree = key == .yHaplogroup ? "YTree v\(results.yfull?.treeVersion ?? "")" : "MTree v\(results.mtYFull?.treeVersion ?? "")"
            markNew(id, key, was: was)
            note(.haplogroup, "\(key == .yHaplogroup ? "Y" : "mtDNA") \(now) · new \(key == .yHaplogroup ? "YTree" : "MTree")",
                 "Was \(was). Found again on YFull’s \(tree) from \(file).", session: id)
        }
    }

    // MARK: Read from (Original or Yours)

    /// Closed sessions whose card has haplogroups but not where they were read from: their files' headers are read as
    /// the page would (no session opens), and the card takes Original or Yours. Files on a disk not connected wait.
    func fillHaploFrom() async {
        // A chip's haplogroups come from its own raw data: the lab's, unless marked yours (no file is read).
        for session in sessions where session.id != workspace?.sessionID && session.kitCard?[.haploFrom] == nil
            && (session.kitCard?[.testType]?.hasPrefix("Microarray") ?? false)
            && (session.kitCard?[.yHaplogroup] != nil || session.kitCard?[.mtHaplogroup] != nil) {
            guard let index = sessions.firstIndex(where: { $0.id == session.id }), var card = sessions[index].kitCard else { continue }
            let file = card.fact(.mtHaplogroup)?.file ?? card.fact(.yHaplogroup)?.file ?? "the chip's raw data"
            card.replace(.haploFrom, session.overrides["origin:" + file] == "personal" ? "Yours" : "Original", source: file)
            try? vault.setKitCard(session.id, card)
            sessions[index].kitCard = card
        }
        let targets = sessions.filter { session in
            session.id != workspace?.sessionID && session.kitCard?[.haploFrom] == nil
                && session.kitCard?.fact(.haploBuild)?.origin == .haplogroup && session.kitCard?.fact(.haploBuild)?.file != nil
        }
        for session in targets {
            guard let fact = session.kitCard?.fact(.haploBuild), let file = fact.file else { continue }
            let source = fact.source
            let workspace = SessionWorkspace(sessionID: session.id)
            await workspace.load(session: session, tools: tools, vault: vault)
            let yours: Bool
            if let input = workspace.inputs.first(where: { $0.files.first?.lastPathComponent == file }) {
                yours = isPersonal(input, in: workspace, session: session)
            } else if workspace.artifacts.contains(where: { $0.url.lastPathComponent == file }) {
                yours = true   // a build GenACGT made
            } else if (try? vault.artifacts(for: session.id))?.contains(where: { ($0.path as NSString).lastPathComponent == file }) == true {
                yours = true   // a build GenACGT made, gone from the disk (its record stays)
            } else if source.contains("the file is gone") {
                // Gone, and no record of GenACGT making it: the lab's file the haplogroups were read from.
                yours = false
            } else { continue }   // on a disk not connected: later
            guard let index = sessions.firstIndex(where: { $0.id == session.id }), var card = sessions[index].kitCard else { continue }
            card.replace(.haploFrom, yours ? "Yours" : "Original", source: file)
            try? vault.setKitCard(session.id, card)
            sessions[index].kitCard = card
        }
    }

    /// A closed kit's card takes the chip's mtDNA name its call kept (`HaplogroupResults.mtChipOnPath`), so Previous Kits
    /// shows "K1c1>K1c1e2*" as the open session's title bar does; from the database alone, no file read.
    /// A call without one is named first, from its kept variants (`HaploStore.chipName`), and kept.
    func fillMTChip() async {
        for session in sessions where session.id != workspace?.sessionID {
            guard let card = session.kitCard, card[.mtChip] == nil, let fact = card.fact(.mtHaplogroup), fact.origin == .haplogroup,
                  let file = fact.file, let data = try? vault.fileResult("haplogroups", named: file),
                  var results = try? JSONDecoder().decode(HaplogroupResults.self, from: data),
                  card[.mtHaplogroup]?.trimmingCharacters(in: CharacterSet(charactersIn: "?")) == results.mtYFull?.branch else { continue }
            if results.mtChip == nil, let name = await haploStore.chipName(results.mt, model: self) {
                results.mtChip = name
                results.chip = results.chip ?? "23andMe v5"
                results.save(named: file)
            }
            guard results.mtChipOnPath != nil, let index = sessions.firstIndex(where: { $0.id == session.id }),
                  var now = sessions[index].kitCard else { continue }
            now.takeMTChip(results, file: file)
            try? vault.setKitCard(session.id, now)
            sessions[index].kitCard = now
        }
    }

    // MARK: New badges

    static func newKey(_ key: KitCard.Key) -> String { "new." + key.rawValue }

    /// What a haplogroup was before a new tree changed it: the New badge shows until the session has been open.
    func markNew(_ id: UUID, _ key: KitCard.Key, was: String) {
        perform {
            try vault.setOverride(id, key: Self.newKey(key), value: was)
            sessions = try vault.allSessions()
        }
    }

    func clearNew(_ id: UUID, _ key: KitCard.Key) {
        perform {
            try vault.setOverride(id, key: Self.newKey(key), value: nil)
            sessions = try vault.allSessions()
        }
    }

    func clearNew(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }),
              [KitCard.Key.yHaplogroup, .mtHaplogroup].contains(where: { session.overrides[Self.newKey($0)] != nil }) else { return }
        perform {
            for key in [KitCard.Key.yHaplogroup, .mtHaplogroup] { try vault.setOverride(id, key: Self.newKey(key), value: nil) }
            sessions = try vault.allSessions()
        }
    }
}

extension WGSSession {
    /// The haplogroup before a new YFull tree changed it, while its New badge shows.
    func wasBefore(_ key: KitCard.Key) -> String? { overrides[AppModel.newKey(key)] }
}

/// "New" beside a haplogroup a new YFull tree changed; its help says what it was. A click puts it away.
struct NewBadge: View {
    let was: String
    var dismiss: (() -> Void)? = nil
    /// The help when it is not about a haplogroup's old value (the bottom bar's trees, while kits are checked again).
    var help: String? = nil

    var body: some View {
        Button { dismiss?() } label: {
            Text("New")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.accentText)
                .padding(.horizontal, Space.xs)
                .background(Capsule().fill(.tint.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help ?? "Changed with YFull’s newest tree: was \(was)" + (dismiss == nil ? "" : ". Click to put the badge away."))
    }
}

/// The bottom bar's right end: the YFull trees GenACGT reads haplogroups with, and their update. Click: Settings › References.
struct TreeVersions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let downloader = model.yfull
        let _ = downloader.revision
        let data = downloader.data
        let mtree = data.mtreeVersion.map { String($0.split(separator: "_").first ?? Substring($0)) }
        Button { model.showSettings(.references) } label: {
            HStack(spacing: Space.md) {
                // Each tree: Y or M and a tree for its name, its version centred under it; New beside the YTree while kits are checked.
                BarItem(title: "Y", systemImage: "tree", imageFollows: true, centered: true) {
                    HStack(spacing: Space.xs) {
                        if downloader.isWorking || model.retrace != nil { ProgressView().controlSize(.mini) }
                        Text(ytreeText(data.treeVersion, downloader: downloader)).monospacedDigit().lineLimit(1)
                        if model.retrace != nil {
                            NewBadge(was: "", help: "A new YFull tree is in: the kits are checked on it now. Their New badges show what changed.")
                        }
                    }
                }
                BarItem(title: "M", systemImage: "tree", imageFollows: true, centered: true) {
                    HStack(spacing: Space.xs) {
                        if case .downloading = downloader.mtreeState { ProgressView().controlSize(.mini) }
                        Text(mtreeText(mtree, downloader: downloader)).monospacedDigit().lineLimit(1)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help(ytree: data.treeVersion, mtree: data.mtreeVersion, keptPositions: data.positionsAreKept))
    }

    private func ytreeText(_ version: String?, downloader: YFullDownloader) -> String {
        if downloader.isWorking { return "Updating…" }
        if let retrace = model.retrace { return "Kit \(retrace.done + 1) of \(retrace.of)" }
        return version ?? "not downloaded"
    }

    private func mtreeText(_ version: String?, downloader: YFullDownloader) -> String {
        if case .downloading = downloader.mtreeState { return "Updating…" }
        return version ?? "not downloaded"
    }

    private func help(ytree: String?, mtree: String?, keptPositions: Bool) -> String {
        var lines = ["YFull’s trees the haplogroups are read with: YTree \(ytree ?? "not downloaded"), MTree \(mtree ?? "not downloaded")."]
        if keptPositions { lines.append("YBrowse could not be used: the YTree’s SNP positions are the ones known before, and its newest branches wait for YBrowse.") }
        lines.append("GenACGT looks for newer ones at launch and every 6 hours, and checks every kit again on a new one (New beside what changed).")
        if let retrace = model.retrace { lines.append("Now: \(retrace.kit), \(retrace.done + 1) of \(retrace.of).") }
        let waiting = model.sessions.filter { model.retraceWaiting.contains($0.id) }.map(\.name).sorted()
        if !waiting.isEmpty {
            lines.append("\(waiting.count == 1 ? "1 kit waits" : "\(waiting.count) kits wait") for its disk to be checked on the new trees, placed meanwhile from what was kept: "
                         + waiting.formatted(.list(type: .and)) + ". Each is checked when its disk is connected.")
        }
        lines.append("Click for Settings › References.")
        return lines.joined(separator: "\n")
    }
}
