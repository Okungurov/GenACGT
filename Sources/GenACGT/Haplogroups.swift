import AppKit
import GenACGTKit
import SwiftUI

/// Y and mtDNA haplogroups of the open session's file: found by the first analysis or on request (a click on the grey
/// field in the session header), kept in the database with the file (`HaplogroupResults.save`).
@Observable
final class HaploStore {
    enum Kind: String { case y, mt }

    private(set) var results: [String: HaplogroupResults] = [:]
    private(set) var running: Set<String> = []
    /// The kits the searches running now are for: a search goes on when its kit is left, and Previous Kits pins that kit.
    private(set) var runningKits: [String: UUID] = [:]
    private(set) var errors: [String: String] = [:]

    private func key(_ kind: Kind, _ source: StatsSource) -> String { kind.rawValue + "|" + source.id }
    func isRunning(_ kind: Kind, _ source: StatsSource) -> Bool { running.contains(key(kind, source)) }
    /// The same by what the search reads: a file's id, or a kit's kept reads (`keptID`).
    func isRunning(_ kind: Kind, id: String) -> Bool { running.contains(kind.rawValue + "|" + id) }
    func error(_ kind: Kind, id: String) -> String? { errors[kind.rawValue + "|" + id] }
    /// The same by the file's id, for the Live Activity: its haplogroup once the search has ended.
    func found(_ kind: Kind, file: String) -> String? {
        guard !isRunning(kind, id: file) else { return nil }
        return (results[file] ?? kept.first { Self.keptID($0.key) == file }?.value.results)?.name(kind)
    }
    func clearErrors() { errors.removeAll() }
    func error(_ kind: Kind, _ source: StatsSource) -> String? { errors[key(kind, source)] }

    /// What an earlier search found.
    func load(_ source: StatsSource) {
        if results[source.id] == nil, let cached = HaplogroupResults.cached(for: source.url) { results[source.id] = cached }
    }

    /// The mtDNA call on YFull's MTree, from its variants (no new read of the file); nil without the tree.
    static func onMTree(_ mt: MTHaplogroup?, model: AppModel) -> YFullMTHaplogroup? {
        guard let mt, !mt.polymorphisms.isEmpty, let mtree = model.yfull.mtree, let rCRS = model.rCRS else { return nil }
        return mtree.tree.classify(mt.polymorphisms, rCRS: rCRS, version: mtree.version, covered: mt.covered)
    }

    /// A kept mtDNA call not yet on the downloaded MTree (found before it, or on an older version): placed now, kept,
    /// and noted. True when it changed.
    @discardableResult
    func placeOnMTree(_ source: StatsSource, model: AppModel) -> Bool {
        guard var found = results[source.id], let mt = found.mt, !found.mtIsStale, let version = model.yfull.mtreeVersion,
              found.mtYFull?.treeVersion != version || found.mtYFull?.isCurrentWalk != true,
              let placed = Self.onMTree(mt, model: model) else { return false }
        let was = found.mtYFull?.branch
        found.mtYFull = placed
        results[source.id] = found
        found.save(for: source.url)
        if let was, placed.branch != was, let session = model.workspace?.sessionID { model.markNew(session, .mtHaplogroup, was: was) }
        if placed.branch != was {
            model.note(.haplogroup, "mtDNA \(placed.branch) · YFull MTree",
                       "YFull MTree v\(version), \(placed.derived) mutations on the path, from its \(mt.variants) variants"
                       + (was.map { "; was \($0)" } ?? ""), session: model.workspace?.sessionID)
        }
        return true
    }

    /// 23andMe v5's Y and MT SNPs, read once (the panel is 5 MB of gzip).
    @ObservationIgnored private var chip: ChipPanel??

    /// PhyloTree 17 (BundledResources/haplogroups/phylotree17), read once off the main thread.
    @ObservationIgnored private var phylo: PhyloTree??

    func phyloTree(_ data: URL?) async -> PhyloTree? {
        if let phylo { return phylo }
        let tree = await Task.detached { data.flatMap(PhyloTree.bundled(in:)) }.value
        phylo = .some(tree)
        return tree
    }

    /// What a chip test (23andMe v5) reports for a mitochondrion: PhyloTree's name from the chip's MT positions alone.
    func chipName(_ mt: MTHaplogroup?, model: AppModel) async -> MTHaplogroup? {
        guard let mt, !mt.polymorphisms.isEmpty, let chip = await chipPanel(model.tools.chipManifest), !chip.mt.isEmpty,
              let tree = await phyloTree(model.tools.haplogroupData) else { return nil }
        return tree.chipName(mt.polymorphisms, covered: chip.mt)
    }

    /// A kept call without the chip's name (read since haplogrep left, 15 November 2026): named now from its variants, no
    /// file read, kept, and the card follows. Once per file a launch.
    @ObservationIgnored private var chipNamed: Set<String> = []

    func nameOnChip(_ source: StatsSource, model: AppModel) {
        guard let found = results[source.id], found.mtChip == nil, found.mt?.polymorphisms.isEmpty == false,
              chipNamed.insert(source.id).inserted else { return }
        Task {
            guard let name = await chipName(found.mt, model: model), var now = results[source.id], now.mtChip == nil else { return }
            now.mtChip = name
            now.chip = now.chip ?? "23andMe v5"
            results[source.id] = now
            now.save(for: source.url)
            if let session = model.selectedSession { model.storeKitCard(for: session) }
        }
    }

    func chipPanel(_ manifest: URL?) async -> ChipPanel? {
        if let chip { return chip }
        let panel = await Task.detached { () -> ChipPanel? in
            manifest.flatMap { ChipPanel(file: $0, name: "23andMe v5") }
        }.value
        chip = .some(panel)
        return panel
    }

    /// A Y call made on an older YFull tree than the one downloaded (branches move between versions): it is found again.
    /// Nothing else finds a call again by itself (9 December 2026, the person's rule): GenACGT's own rules wait for a new
    /// tree or Find Again.
    func isStale(_ source: StatsSource, treeVersion: String?) -> Bool {
        results[source.id]?.yIsOnOlderTree(treeVersion) == true
    }

    /// What a file that is gone found (deleted in Finder, or freed by Optimize): its results were kept in the sessions
    /// database (keepsakes), so the session shows them until a file in it gives new ones.
    struct Kept: Equatable {
        var file: String
        var results: HaplogroupResults
    }
    private(set) var kept: [UUID: Kept] = [:]

    /// A file that is gone, by its name and where it was.
    struct Gone {
        var file: String
        var path: String?
    }

    /// What can be found again with no file here: the Y from its kept reads, the mtDNA from its kept variants (23 December
    /// 2026: until then an open kit whose folder was empty could not be searched, though the database held its reads).
    private var findable: [UUID: Set<Kind>] = [:]
    func canFindKept(_ kind: Kind, _ session: UUID) -> Bool { findable[session]?.contains(kind) == true }
    /// What a search of a kit's kept reads runs under, in place of a file's id.
    static func keptID(_ session: UUID) -> String { "kept:" + session.uuidString }

    /// Which files are gone is asked of the disk off the main thread (a kit on a disk that sleeps would hold the window);
    /// the database is read here, for the one session. y, mt: the files the card's calls came from: shown before any other's.
    func loadKept(_ session: UUID, vault: SessionVault, y: Gone? = nil, mt: Gone? = nil) async {
        let suffix = ".haplogroups.json"
        let keepsakes = ((try? vault.keepsakes(for: session)) ?? []).filter { $0.name.hasSuffix(suffix) }
        let held = try? vault.session(id: session)
        let folder = held?.folders[.input]?.url
        let listed = held?.sourceList.map { Array($0.keys) } ?? []
        let ownPath = y?.path
        let (goneKept, goneListed, ownIsGone) = await Task.detached { () -> (Set<String>, [String], Bool) in
            let fm = FileManager.default
            let kept = Set(keepsakes.map(\.path).filter { !fm.fileExists(atPath: String($0.dropLast(suffix.count))) })
            let listed = folder.map { folder in listed.filter { !fm.fileExists(atPath: folder.appending(path: $0).path) } } ?? []
            return (kept, listed, ownPath.map { !fm.fileExists(atPath: $0) } ?? true)
        }.value
        // A call on YFull's tree first, then the newest.
        var found = keepsakes.filter { goneKept.contains($0.path) }.sorted { $0.savedAt > $1.savedAt }.compactMap { keepsake -> Kept? in
            guard let data = try? vault.keepsakeData(keepsake.path, in: session),
                  let results = try? JSONDecoder().decode(HaplogroupResults.self, from: data) else { return nil }
            return Kept(file: String(keepsake.name.dropLast(suffix.count)), results: results)
        }
        // Files Source held once (the journal's list of them) that are gone: their results are in the database.
        // Only files that are gone, and only calls still worth showing.
        for relative in goneListed {
            let name = URL(fileURLWithPath: relative).lastPathComponent
            guard let results = HaplogroupResults.kept(named: name, path: folder?.appending(path: relative).path, in: vault) else { continue }
            found.append(Kept(file: name, results: results))
        }
        // The file the card's calls came from, wherever it was (a build of GenACGT's own is in no list of Source).
        let own = !ownIsGone ? nil : y.flatMap { gone in
            HaplogroupResults.kept(named: gone.file, path: gone.path, in: vault).map { Kept(file: gone.file, results: $0) }
        }
        kept[session] = own ?? found.first { $0.results.yfull != nil } ?? found.first
        let main = y == nil ? kept[session] : own
        let ofMT = mt.flatMap { $0.file == y?.file ? nil : HaplogroupResults.kept(named: $0.file, path: $0.path, in: vault) }
        var kinds: Set<Kind> = []
        if main?.results.hasPileup == true { kinds.insert(.y) }
        if main != nil, (ofMT ?? main?.results)?.keepsMTVariants == true { kinds.insert(.mt) }
        findable[session] = kinds
    }

    /// The open kit's haplogroup found with no file here, from what the database kept: placed on YFull's newest tree, onto
    /// the card and the page (`AppModel.replayKept`).
    func findKept(_ kind: Kind, session: WGSSession, model: AppModel) {
        let id = kind.rawValue + "|" + Self.keptID(session.id)
        guard running.insert(id).inserted else { return }
        runningKits[id] = session.id
        errors[id] = nil
        Task {
            defer { running.remove(id); runningKits[id] = nil }
            errors[id] = await model.replayKept(session, kinds: [kind], force: true)
        }
    }

    /// The haplogroups the session shows: its haplogroup file's results, else what a gone file found.
    func shown(_ workspace: SessionWorkspace) -> (results: HaplogroupResults, file: String, build: String?, isKept: Bool)? {
        if let source = StatsSource.forHaplogroups(workspace), let found = results[source.id] {
            return (found, source.url.lastPathComponent, (found.genomeBuild ?? source.build)?.short, false)
        }
        // The genome is built but not searched yet: the VCF's preliminary call stays until then.
        if let vcf = StatsSource.genomeVCF(workspace), let found = results[vcf.id], found.yfull != nil || found.mt != nil {
            return (found, vcf.url.lastPathComponent, (found.genomeBuild ?? vcf.build)?.short, false)
        }
        return kept[workspace.sessionID].map { ($0.results, $0.file, $0.results.genomeBuild?.short, true) }
    }

    /// The mtDNA the session shows: from its own file (`StatsSource.forMT`: the Y's, else GRCh38) once that one has a call, else
    /// what `shown` holds (the Y's file, or a gone file's).
    func shownMT(_ workspace: SessionWorkspace) -> (results: HaplogroupResults, file: String, build: String?, isKept: Bool)? {
        if let source = StatsSource.forMT(workspace), let found = results[source.id], found.mt != nil {
            return (found, source.url.lastPathComponent, (found.genomeBuild ?? source.build)?.short, false)
        }
        return shown(workspace)
    }

    /// Drops what is loaded, so the next load reads the file's results again.
    func forget(_ source: StatsSource) { results[source.id] = nil }

    /// how: the Y read from the kept reads, else as Find Again. A T2T Y search reads the kit's GRCh38 file's Y first when it
    /// is not read yet (kept with that file, never the card's Y or a line in the kit's history), so the call is filled in.
    func find(_ kind: Kind, source: StatsSource, model: AppModel, how forced: AppModel.YReading? = nil) {
        let id = key(kind, source)
        guard !running.contains(id) else { return }
        // The kit this search is for, fixed now: its journal, New badge, and card get the result even when another
        // session is open by the time it ends (a search that took PersonE's place on PersonJ's card, once).
        guard let session = model.workspace?.sessionID else { return }
        running.insert(id)
        runningKits[id] = session
        errors[id] = nil
        let manifest = model.tools.chipManifest
        let purpose = "\(kind == .y ? "Y haplogroup" : "mtDNA haplogroup") of \(source.url.lastPathComponent)"
        Task {
            defer { running.remove(id); runningKits[id] = nil }
            do {
                let chip = await chipPanel(manifest)
                // The other search may finish while this one runs: its result is read again after the wait, so
                // neither overwrites the other.
                var read = results[source.id] ?? HaplogroupResults.cached(for: source.url) ?? HaplogroupResults()
                let was = read.yfull?.branch
                switch kind {
                case .y:
                    // From the kept reads when only the rules changed, else from the file (Find Again reads the file).
                    let how = forced ?? model.yReading(read, fileReadable: true, force: !read.chipIsStale) ?? .file
                    if source.build == .t2t, model.workspace?.sessionID == session, let workspace = model.workspace,
                       let grch38 = model.grch38ToReadForY(workspace),
                       HaplogroupFinder.hasIndex(grch38.url) || InputScanner.size(grch38.url) < 2_000_000_000 {
                        var reading = HaplogroupResults.cached(for: grch38.url) ?? HaplogroupResults()
                        do {
                            try await model.readY(grch38, of: session, into: &reading, how: .file, chip: chip,
                                                  purpose: "Y haplogroup of \(grch38.url.lastPathComponent) to fill the T2T call")
                            var kept = results[grch38.id] ?? reading
                            kept.takeY(from: reading)
                            results[grch38.id] = kept
                            kept.save(for: grch38.url)
                        } catch {
                            AppModel.log.error("Y of \(grch38.url.lastPathComponent, privacy: .private) not read to fill the T2T call: \(error.localizedDescription, privacy: .private)")
                        }
                    }
                    let fill = model.workspace?.sessionID == session ? model.yFill(for: source, results: read, in: model.workspace) : nil
                    if let problem = try await model.readY(source, of: session, into: &read, how: how, chip: chip, purpose: purpose, fill: fill) {
                        errors[id] = "YFull tree: " + problem
                    }
                case .mt:
                    try await model.readMT(source, into: &read, chip: chip, purpose: purpose)
                }
                // The other kind's search may have ended meanwhile: its call stays, this kind's is taken.
                var found = results[source.id] ?? read
                if kind == .y { found.takeY(from: read) } else { found.takeMT(from: read) }
                results[source.id] = found
                found.save(for: source.url)
                running.remove(id)
                model.haplogroupsFound(found, kind: kind, source: source, session: session, was: was)
            } catch is HaplogroupFinder.FemaleVCF {
                // No Y to find: the card says Female from the VCF, and nothing failed.
                running.remove(id)
                if model.workspace?.sessionID == session { model.analysisStepDone() }
            } catch {
                errors[id] = error.localizedDescription
            }
        }
    }
}

extension HaplogroupResults {
    /// The haplogroup in one word: YFull's branch, else the other tree's; nil when there is none.
    func name(_ kind: HaploStore.Kind) -> String? {
        switch kind {
        case .y: yfull?.branch
        case .mt: mtYFull?.branch ?? mt.flatMap { $0.isClassified ? $0.haplogroup : nil }
        }
    }
}

/// A haplogroup in the session header: grey "Show" until asked, then the call.
struct HaploField: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    let key: KitCard.Key
    /// False when the title bar shows the build once for both haplogroups.
    var showsBuild = true
    /// The files' card, read once by the title bar for all its fields.
    var card: KitCard?

    /// The build a haplogroup shown in the title bar was read on, and where from; nil when it shows none (typed, not found).
    @MainActor
    /// `card`: the files' card when the caller has it already (the title bar reads it once).
    static func build(of key: KitCard.Key, session: WGSSession, model: AppModel, card found: KitCard? = nil) -> (caption: String, help: String)? {
        let card = found ?? model.foundCard(for: session)
        guard session.overrides[key.rawValue] == nil, card[key] != nil else { return nil }
        if let workspace = model.workspace, workspace.sessionID == session.id,
           let shown = key == .mtHaplogroup ? model.haploStore.shownMT(workspace) : model.haploStore.shown(workspace) {
            guard let caption = shown.build ?? (shown.isKept ? shown.file : nil) else { return nil }
            return (caption, shown.isKept ? "read from \(shown.file), which is no longer here (kept in the sessions database)" : "read from \(shown.file)")
        }
        return (key == .mtHaplogroup ? card[.mtBuild] ?? card[.haploBuild] : card[.haploBuild]).map { ($0, "kept in the sessions database") }
    }

    /// The build as its colored circle, or its text when it is no build (a gone file's name).
    @ViewBuilder
    static func buildTag(_ caption: String, help: String) -> some View {
        Group {
            if let reference = ReferenceBuild(text: caption) {
                BuildTag(build: reference, context: help)
            } else {
                Text(caption).font(.own(.caption2)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .help(help)
    }

    private var kind: HaploStore.Kind { key == .yHaplogroup ? .y : .mt }
    private var source: StatsSource? {
        guard let workspace = model.workspace, workspace.sessionID == session.id else { return nil }
        return kind == .mt ? StatsSource.forMT(workspace) : StatsSource.forHaplogroups(workspace)
    }

    /// What a search here reads: the file, else what the database kept of files that are gone; nil: nothing to search.
    private var searched: String? {
        source?.id ?? (model.haploStore.canFindKept(kind, session.id) && model.workspace?.sessionID == session.id ? HaploStore.keptID(session.id) : nil)
    }

    /// What the header shows: the file's results, else a gone file's kept in the database.
    private var shown: (results: HaplogroupResults, file: String, build: String?, isKept: Bool)? {
        guard let workspace = model.workspace, workspace.sessionID == session.id else { return nil }
        return kind == .mt ? model.haploStore.shownMT(workspace) : model.haploStore.shown(workspace)
    }

    var body: some View {
        let store = model.haploStore
        let typed = session.overrides[key.rawValue]
        let card = self.card ?? model.foundCard(for: session)
        let found = card.facts.first { $0.key == key }
        // The title stacked: "Y" (or "mtDNA") on top, the haplogroup beneath: "R-CTS3402>R-Y533439  T2T".
        VStack(alignment: .center, spacing: 0) {
            LineageTitle(isY: kind == .y).font(.own(.caption2)).foregroundStyle(.secondary)
        HStack(spacing: Space.xs) {
            if let searched, store.isRunning(kind, id: searched) {
                ProgressView().controlSize(.mini)
                Text("Finding…").font(.own(.caption)).foregroundStyle(.secondary)
                    .help(source.map { kind == .y ? "Reading the Y markers of \($0.url.lastPathComponent)" : "Calling the mitochondrion of \($0.url.lastPathComponent)" }
                          ?? (kind == .y ? "Placing the kept Y reads on YFull’s tree" : "Placing the kept mtDNA variants on YFull’s MTree"))
            } else if let value = typed ?? found?.value {
                // The chip's branch, then the deepest one: "E-V13>E-Y328283"; mtDNA the deepest alone.
                // What the call was read from: the build (T2T first, see StatsSource.forHaplogroups).
                if showsBuild, typed == nil, let build = buildCaption(card) {
                    Self.buildTag(build, help: buildHelp)
                }
                Text(Palette.bases(in: KitCard.chipAndDeepest(chip: chipText?.value, deepest: value)))
                    .font(.own(.caption))
                    .fixedSize()
                    // Select and copy like any text; Find Again is the ↻ next to it.
                    .textSelection(.enabled)
                    .help([chipText?.help, found.map { "\($0.source)\(detail)" } ?? "Typed by you"].compactMap { $0 }.joined(separator: "\n\n"))
                if typed == nil, isPreliminary {
                    Text("VCF").font(.own(.caption2)).foregroundStyle(.secondary).help("Preliminary: " + Self.preliminaryHelp)
                }
                // Changed by a new YFull tree: New until the session closes, or a click.
                if let was = session.wasBefore(key) { NewBadge(was: was) { model.clearNew(session.id) } }
                // Find again: always there, in the accent color when YFull's tree is downloaded but not used yet.
                Button(action: find) {
                    Image(systemName: "arrow.clockwise")
                        .imageScale(.small)
                        .foregroundStyle(needsYFull ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
                .buttonStyle(.plain)
                .disabled(searched == nil)
                .help(needsYFull ? "Find again, on YFull’s tree" : source == nil && searched != nil ? "Find again, from the reads kept in the database" : "Find again")
                .accessibilityLabel("Find \(said(key.title)) Again")
                if let link = yfullLink(value) {
                    Link(destination: link) {
                        Image(systemName: "arrow.up.right.square").imageScale(.small).foregroundStyle(.tint)
                    }
                    .help("Open \(link.lastPathComponent) on YFull’s \(kind == .y ? "YTree" : "MTree") in the browser" as String)
                    .accessibilityLabel("Open on YFull")
                }
                if kind == .y, !model.yfull.data.isReady, shown?.results.yfull == nil {
                    yfullButton
                }
                if let searched, let error = store.error(kind, id: searched) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .imageScale(.small)
                        .modifier(WarningSign())
                        .help("The last search stopped: \(said(error))")
                }
            } else if kind == .mt, model.kitCard(for: session)[.testType]?.hasPrefix("Big Y") == true {
                // A Big Y reads the Y alone: no mitochondrion to call, said plainly rather than offered.
                Text("None")
                    .font(.own(.caption))
                    .foregroundStyle(.secondary)
                    .help("A Big Y reads the Y chromosome only: it holds no mtDNA. FTDNA’s mtFull Sequence is a separate test.")
            } else if kind == .mt, let source, HaploRank.holdsMitochondrion(source.url) == false {
                // A Y capture without the mitochondrion (some Strelka kits): its few stray reads tell no haplogroup.
                Text("None")
                    .font(.own(.caption))
                    .foregroundStyle(.secondary)
                    .help("\(source.url.lastPathComponent) holds too few reads on the mitochondrion to read an mtDNA haplogroup: the test did not capture it.")
            } else {
                let error = searched.flatMap { store.error(kind, id: $0) }
                Button(action: find) {
                    if error == nil {
                        Label("Show", systemImage: "eye").font(.own(.caption)).foregroundStyle(.tertiary)
                    } else {
                        Label("Try Again", systemImage: "exclamationmark.triangle").warning(.caption, strong: true)
                    }
                }
                .buttonStyle(.plain)
                .disabled(searched == nil)
                .help(error ?? (searched == nil ? "Once the lab’s BAM or CRAM is in Source or a build has finished"
                                : kind == .y ? "Click to find the Y haplogroup (under a minute on a 30x file)"
                                : "Click to find the mtDNA haplogroup"))
            }
        }
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        // In the title bar a Label would show its icon only ("Show", "YFull").
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .contextMenu {
            Button("Find Again") { find() }.disabled(searched == nil)
            if let value = typed ?? found?.value {
                Button("Copy \(said(key.title))") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(KitCard.chipAndDeepest(chip: chipText?.value, deepest: value), forType: .string)
                }
            }
            if kind == .y { Button("YFull Tree…") { model.showSettings(.genomes) } }
        }
    }

    /// The build the call was read from: T2T, GRCh37, GRCh38; the file's name when a gone file's build isn't known.
    private func buildCaption(_ card: KitCard) -> String? {
        if let shown { return shown.build ?? (shown.isKept ? shown.file : nil) }
        return kind == .mt ? card[.mtBuild] ?? card[.haploBuild] : card[.haploBuild]
    }

    /// Read from the lab's VCF: the kit's BAM or CRAM will say it surely.
    private var isPreliminary: Bool { shown.map { GenomeVCF.isVCF(URL(fileURLWithPath: $0.file)) && model.workspace?.labGenomeVCF?.url.lastPathComponent == $0.file } ?? false }
    static let preliminaryHelp = "the lab’s VCF holds what its caller kept, so the branch may go deeper. The BAM or CRAM, once here, replaces it"

    private var buildHelp: String {
        guard let shown else { return "Kept in the sessions database" }
        return shown.isKept ? "Read from \(shown.file), which is no longer here: GenACGT kept the result in the sessions database. ↻ finds it again from \(source?.url.lastPathComponent ?? (searched == nil ? "a BAM or CRAM in Source" : "the reads kept there"))."
                            : "Read from \(shown.file)" + (isPreliminary ? ". Preliminary: \(Self.preliminaryHelp)" : "")
    }

    /// Y without YFull's tree: one click downloads it (about 55 MB) and finds the Y haplogroup again on it.
    @ViewBuilder
    private var yfullButton: some View {
        let downloader = model.yfull
        if downloader.isWorking {
            HStack(spacing: Space.xs) {
                ProgressView().controlSize(.mini)
                Text("YFull…").font(.own(.caption)).foregroundStyle(.secondary)
            }
            .help("Downloading YFull’s tree and YBrowse’s SNP positions")
        } else {
            Button {
                downloader.download { find() }
            } label: {
                Label("YFull", systemImage: "arrow.down.circle")
                    .font(.own(.caption))
                    .foregroundStyle(.tint)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(searched == nil)
            .help({
                if case .failed(let message) = downloader.state { return "The YFull download stopped: \(said(message)). Click to try again." }
                return "Place this Y on YFull’s tree: downloads YFull’s tree and YBrowse’s SNP positions (about 55 MB), then finds the branch again (E-Y…)"
            }())
        }
    }

    /// What a chip test (23andMe v5) would report for this file: the same calls with only the chip's SNPs.
    /// Y: the deepest branch of the call a chip's own tree has, by YFull's name. mtDNA: no step.
    private var chipText: (label: String, value: String, help: String)? {
        guard let result = shown?.results, let chip = result.chip else { return nil }
        switch kind {
        case .y:
            guard let y = result.yChip ?? nil else { return nil }
            var help = ["\(y.branch) is what a chip test shows; the branch after > is the deepest this file reaches.",
                        "That’s the haplogroup a chip test like 23andMe or FTDNA Family Finder reports: chips carry only a few thousand Y SNPs, so they stop at an intermediate branch."]
            if let f = result.yfullChip, f.branch != y.branch { help.append("All of a \(chip) chip’s Y SNPs together reach \(f.branch).") }
            return ("chip", y.branch, help.joined(separator: "\n"))
        case .mt:
            // The deepest branch alone (22 December 2026, the person's choice); the chip's name stands in the call's help.
            return nil
        }
    }

    /// YFull's tree is downloaded, but this Y call was made without it.
    private var needsYFull: Bool {
        let _ = model.yfull.revision
        guard kind == .y, model.yfull.data.isReady, searched != nil else { return false }
        return shown?.results.yfull == nil
    }

    private var detail: String {
        guard let result = shown?.results else { return "" }
        switch kind {
        case .y:
            var lines: [String] = []
            if let f = result.yfull {
                lines.append("")
                lines.append(f.path.suffix(8).joined(separator: " › "))
                lines.append("\(f.derived) derived, \(f.ancestral) ancestral at \(f.branch); \(Int((f.pathAgreement * 100).rounded()))% of the path’s markers agree")
                if let of = f.splitOf {
                    lines.append("Part of \(of) on YTree v\(f.treeVersion): \(f.branch.split(separator: "-").last ?? "") reads derived, its other SNPs ancestral; YFull’s live tree splits such a branch and names it \(f.branch)")
                }
                if let tmrca = f.tmrca { lines.append("TMRCA about \(tmrca) years ago (YFull)") }
                if !f.notIn.isEmpty { lines.append("Not in: \(f.notIn.prefix(6).joined(separator: ", "))") }
                if f.unread > 0 { lines.append("\(f.unread) sub-branches without a marker read: it may go deeper") }
                if let quality = f.qualityNote { lines.append(quality) }
                if let note = result.buildsNote { lines += ["", note] }
                if !f.isConfident { lines.append("The path’s markers don’t agree well: check the call") }
            }
            return lines.joined(separator: "\n")
        case .mt:
            guard let mt = result.mt else { return "" }
            var lines: [String] = []
            if let yfull = result.mtYFull {
                lines += ["", "YFull MTree v\(yfull.treeVersion): \(yfull.path.suffix(5).joined(separator: " > "))",
                          "\(yfull.derived) mutations on the path read" + (yfull.ancestral > 0 ? ", \(yfull.ancestral) without" : "")]
                if let formed = yfull.formed { lines.append("Formed about \(formed) years ago" + (yfull.tmrca.map { ", common ancestor about \($0)" } ?? "")) }
                if !yfull.notIn.isEmpty { lines.append("Not in: \(yfull.notIn.joined(separator: ", "))") }
                lines += ["", mt.isClassified ? "haplogrep (PhyloTree 17): \(mt.haplogroup)" : "\(mt.variants) variants from rCRS"]
                if let chip = result.mtChip, chip.isClassified {
                    lines.append("On a \(result.chip ?? "chip") (PhyloTree 17): \(chip.haplogroup)")
                }
            } else {
                lines += ["", "For YFull’s mtDNA names (below PhyloTree’s), download YFull’s MTree in Settings › Genomes."]
            }
            lines += ["", mt.polymorphisms.joined(separator: " ")]
            return lines.joined(separator: "\n")
        }
    }

    private func find() { model.findHaplogroup(kind) }

    /// The branch's page on YFull: YTree for Y (the call's branch, else the lab's name), MTree for mtDNA.
    private func yfullLink(_ value: String) -> URL? {
        let branch: String? = switch kind {
        case .y: shown?.results.yfull?.branch ?? value.split(separator: ">").last.map(String.init)
        case .mt: value
        }
        // MTree's paragroups have their own page ("N1a1a1a1*"): the star stays for mtDNA.
        guard let branch = branch?.trimmingCharacters(in: CharacterSet(charactersIn: kind == .mt ? "? " : "?* ")), !branch.isEmpty,
              let escaped = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://www.yfull.com/\(kind == .y ? "tree" : "mtree")/\(escaped)/")
    }
}

/// Where a haplogroup stands in the title bar when there is none to find: its title, and under it, where the haplogroup would
/// be, why in one word (the person, 23 December 2026: "None" under Y for a woman, not "Female" beside it). The tooltip says more.
struct NoHaplogroup: View {
    enum Reason { case woman, chipWithoutY, cutOut }

    let key: KitCard.Key
    let reason: Reason

    /// Also the sessions list's words, so both say the same.
    static func word(_ reason: Reason) -> String { reason == .cutOut ? "Cut out" : "None" }

    static func help(_ reason: Reason, _ key: KitCard.Key) -> String {
        switch reason {
        case .woman: "A woman’s kit: two X chromosomes and no Y, so no Y haplogroup. Her mtDNA is her mother’s line."
        case .chipWithoutY: "The chip’s file holds no Y SNPs, so GenACGT can’t read a Y haplogroup from it. A genome or Big Y tells it"
        case .cutOut where key == .yHaplogroup:
            "The lab’s file holds no read on the Y chromosome: it was cut out, so no Y haplogroup (the sex comes from X alone). A file with Y (the lab’s full download) tells it"
        case .cutOut:
            "The lab’s file holds no read on the mitochondrion: it was cut out, so no mtDNA haplogroup. A file with MT (the lab’s full download) tells it"
        }
    }

    /// Why this card has no such haplogroup, when it can't have one.
    static func reason(_ key: KitCard.Key, _ card: KitCard) -> Reason? {
        if key == .mtHaplogroup { return card.mtIsCutOut ? .cutOut : nil }
        return card.isFemale ? .woman : card.yIsCutOut ? .cutOut : card.isChipWithoutY ? .chipWithoutY : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            LineageTitle(isY: key == .yHaplogroup).font(.own(.caption2))
            Text(Self.word(reason)).font(.own(.caption))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, Space.sm)
        .fixedSize()
        .help(Self.help(reason, key))
    }
}
