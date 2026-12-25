import AppKit
import GenACGTKit
import SwiftUI

extension AppModel {
    /// The open session's files sorted into what stays and what can go (StorageAdvisor). What the page knows is gathered
    /// here; the files are looked at off the main thread (a kit on an external disk that sleeps would hold the window).
    func storagePlan(_ workspace: SessionWorkspace, session: WGSSession) async -> [StorageAdvisor.Item] {
        let lab = workspace.inputs.map { input in
            let stats = statsStore.stats[input.files[0].path]
            // A FASTQ's reads: the lab's own count of each mate file's reads (its lane record), else counted later.
            let reads = input.isAlignment ? stats?.totalReads : workspace.lanes[input.id]?.reads.map { $0 * input.files.count }
            return StorageAdvisor.LabFile(input: input, isOriginal: !isPersonal(input, in: workspace, session: session),
                                          verified: checksums.result(input.files[0], in: session)?.matches == true,
                                          // The lab's FASTQ packed as an unaligned CRAM is reads, not a genome.
                                          wholeGenome: workspace.bamForensics(input)?.isUnaligned == true ? false
                                              : stats?.coversGenome ?? (input.isAlignment && input.size > 10_000_000_000),
                                          reads: reads, unmappedReads: input.isAlignment ? stats?.unmappedReads : nil)
        }
        var folders = [session.kitResultsFolder, session.folders[.scratch]?.url, session.folders[.output]?.url].compactMap { $0 }
        folders += ArtifactStage.allCases.compactMap { stage in session.resultsLayout?.folder(for: stage) }
        // While any run is going or waiting, its work folder (genacgt-…) and half-written files (_partial.) sit in the same
        // Temp and Results every kit shares: none is offered as left over then, or another kit's run would lose its work.
        let busy = runs.isBusy
        let artifacts = workspace.artifacts
        return await Task.detached { [lab] in
            var lab = lab
            // The lab's FASTQ beside its genome BAM: an estimate of its reads, to tell whether the BAM holds them all.
            if lab.contains(where: { $0.input.isAlignment && $0.wholeGenome && $0.isOriginal }) {
                for i in lab.indices where lab[i].input.isFASTQ && lab[i].reads == nil {
                    let counts = lab[i].input.files.map(FASTQSizer.estimateRecords)
                    if counts.allSatisfy({ $0 != nil }) { lab[i].reads = counts.compactMap { $0 }.reduce(0, +) }
                }
            }
            return StorageAdvisor.plan(lab: lab, artifacts: artifacts, leftovers: busy ? [] : StorageAdvisor.leftovers(in: folders))
        }.value
    }

    /// Small files worth more than their size go into the sessions database, so they outlive the files: what GenACGT
    /// made for the kit that a person keeps or sends (microarray files, a panel VCF; `SessionVault.isKeepsake`), 50 MB at
    /// most each. Run logs, kit cards, and results are in the database already.
    /// The files are read and packed off the main thread (up to 50 MB each); the database rows are written here.
    func keepSmallFiles(_ id: UUID) async {
        guard let workspace, workspace.sessionID == id else { return }
        let files = workspace.artifacts.filter { !$0.isDeleted }.flatMap(\.allPaths).map { URL(fileURLWithPath: $0) }
            .filter(SessionVault.isKeepsake)
        // A test store (APP_STORE) keeps only files in /tmp.
        let wanted = files.filter { !Store.isOverridden || Store.isTemporary($0) }
            .compactMap { try? vault.keepsakeWanted($0, in: id) }
        guard !wanted.isEmpty else { return }
        let packed = await Task.detached { wanted.map { (file: $0, data: try? SessionVault.packKeepsake($0.url)) } }.value
        for (file, data) in packed {
            if let data { try? vault.storeKeepsake(file, packed: data, in: id) }
        }
    }

    /// Moves the chosen files to the Trash (or into `archive`), marks what GenACGT made as gone (its record, recipe, and
    /// run history stay), and keeps small companions in the database first. The files move off the main thread: an
    /// archive on another disk is a copy, minutes for a genome, and the window stays alive meanwhile.
    /// Stops an archive move after the piece being copied: the part copied is removed, the original stays; files already
    /// moved stay moved.
    func cancelMove() { moving?.canceller.cancel() }

    func free(_ items: [StorageAdvisor.Item], archive: URL?) async {
        // No run anywhere: Temp and Results are shared by every kit, and a run of another kit (or the next of a chain) may
        // be reading or writing what is ticked here.
        guard let session = selectedSession, !runs.isBusy, !isFreeingSpace else {
            errorMessage = isFreeingSpace ? "GenACGT is still moving the files chosen before." : "Wait for the run to finish before freeing space."
            return
        }
        isFreeingSpace = true
        defer { isFreeingSpace = false }
        await keepSmallFiles(session.id)
        // The archive holds the kit as it lies: a folder named as the kit's own (Source's), each file at its place in it
        // (GenACGT-CRAM/x.cram stays in GenACGT-CRAM). Until 12 December 2026 every file went flat into a folder named
        // after the one above the kit ("KIT").
        let source = session.folders[.input]?.url
        let folder = archive?.appending(path: source?.lastPathComponent ?? session.name, directoryHint: .isDirectory)
        let roots = [source, session.kitResultsFolder].compactMap { $0 }
        // A BAM or CRAM takes every index of its own along (x.bam.bai, x.bai, x.bam.csi, x.cram.crai, x.crai).
        let plans = items.map { item in
            (item, item.files + item.files.flatMap(AlignmentFileStatus.indexes(beside:)).filter { !item.files.contains($0) })
        }
        let targets: [String: URL] = folder.map { folder in
            Dictionary(plans.flatMap(\.1).map { ($0.path, Self.archivePlace(of: $0, under: roots, in: folder)) }) { first, _ in first }
        } ?? [:]
        // An archive move is watched from its target: a copy onto another disk takes minutes, and the sizes the target
        // files reach are how far it is. Active and the Activity window show it; the kit's journal says where and how fast.
        let started = Date.now
        let canceller = MoveCanceller()
        let allFiles = plans.flatMap { $0.1 }
        let total = allFiles.reduce(Int64(0)) { $0 + InputScanner.size($1) }
        var pollTask: Task<Void, Never>?
        if let folder {
            moving = MovingFiles(names: items.map(\.title), destination: folder.path, total: total, started: started, canceller: canceller)
            note(.storage, "Moving \(items.count == 1 ? items[0].title : "\(items.count) items") to \(folder.path)",
                 "\(total.formatted(.byteCount(style: .file))) · from \(allFiles.first?.deletingLastPathComponent().path ?? "")", session: session.id)
            pollTask = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let done = allFiles.reduce(Int64(0)) { sum, file in
                        sum + InputScanner.size(targets[file.path] ?? folder.appending(path: file.lastPathComponent))
                    }
                    self.moving?.done = done
                }
            }
        }
        // Per item: where each file went (its old path to its new one; the Trash's place is no path of the kit's), and the
        // files that could not be moved.
        let results = await Task.detached { () -> [(moved: [String: String], failed: [String])] in
            plans.map { _, files in
                var moved: [String: String] = [:], failed: [String] = []
                for file in files where FileManager.default.fileExists(atPath: file.path) {
                    if canceller.isCancelled { break }
                    do {
                        if let folder {
                            let target = targets[file.path] ?? folder.appending(path: file.lastPathComponent)
                            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try moveFile(file, to: target, canceller: canceller)
                            moved[file.path] = target.path
                        } else {
                            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                            moved[file.path] = ""
                        }
                    } catch MoveError.cancelled {
                        break
                    } catch { failed.append(file.lastPathComponent) }
                }
                return (moved, failed)
            }
        }.value
        pollTask?.cancel()
        moving = nil
        let elapsed = Date.now.timeIntervalSince(started)
        var failed: [String] = []
        // What went, said in one line of the kit's history (nine files to the Trash were nine lines in one second).
        var went: [StorageAdvisor.Item] = []
        var wentFiles: [URL] = []
        for ((item, _), result) in zip(plans, results) {
            failed += result.failed
            // Said and recorded only for what went: an item whose own file stayed (a refused move) keeps its record.
            guard let main = item.files.first, result.moved[main.path] != nil else { continue }
            went.append(item)
            wentFiles += result.moved.keys.map { URL(fileURLWithPath: $0) }
            if let artifact = item.artifact {
                // An archived record follows its file below, with every other record of the kit.
                if archive == nil { perform { try vault.markArtifactDeleted(artifact.id) } }
            }
        }
        // The folders the files sat in (a lane's folder, GenACGT-BAM…) go when nothing is left in them; Source stays.
        if let source = lastFolder(.input, for: session) {
            for item in items {
                for file in item.files {
                    EmptyFolders.prune(from: file.deletingLastPathComponent(), upTo: source)
                }
            }
        }
        // A file archived from a row with no record of its own (a CRAM listed with the lab's files) may still have one: every
        // record of the kit follows its file (10 December 2026: a CRAM went into the archive and its record stayed behind).
        if archive != nil {
            let moves = results.flatMap(\.moved).reduce(into: [String: String]()) { $0[$1.key] = $1.value }
            perform {
                for record in try vault.artifacts(for: session.id) where record.deletedAt == nil {
                    let path = moves[record.path] ?? record.path
                    let companions = record.companions.map { moves[$0] ?? $0 }
                    if path != record.path || companions != record.companions {
                        try vault.updateArtifactPaths(record.id, path: path, companions: companions)
                    }
                }
                try vault.mergeRepeatedArtifacts()
            }
        }
        if !went.isEmpty {
            // The Source list follows, so the next look at Source doesn't tell them again as files gone.
            updateSourceList(session.id, removing: wentFiles)
            let total = went.map(\.bytes).reduce(0, +).formatted(.byteCount(style: .file))
            // Where it went and how fast: the average over the whole move, in the journal's line.
            let movedBytes = went.map(\.bytes).reduce(0, +)
            let pace: String? = archive == nil ? nil :
                "in \(Duration.seconds(elapsed.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))) · \(Int64(Double(movedBytes) / max(elapsed, 1)).formatted(.byteCount(style: .file)))/s on average"
            func line(_ item: StorageAdvisor.Item) -> String {
                [item.title, item.bytes.formatted(.byteCount(style: .file)), item.remake.map { "Make again: \($0)" }].compactMap { $0 }.joined(separator: " · ")
            }
            if went.count == 1, let item = went.first {
                note(.storage, archive == nil ? "Moved \(item.title) to the Trash" : "Archived \(item.title)",
                     [item.bytes.formatted(.byteCount(style: .file)), folder.map { "into \($0.path)" }, pace, item.remake.map { "Make again: \($0)" }]
                        .compactMap { $0 }.joined(separator: " · "), session: session.id)
            } else {
                // The archive's folder on a line of its own: the kit's files are never looked for there (`findMovedSource`).
                let head = folder.map { "into \($0.path) · \(total) in all" + (pace.map { " · \($0)" } ?? "") } ?? "\(total) in all, freed once the Trash is emptied"
                note(.storage, archive == nil ? "\(went.count) files moved to the Trash" : "\(went.count) files archived",
                     ([head] + went.map(line)).joined(separator: "\n"), session: session.id)
            }
        }
        if canceller.isCancelled, let folder = archive {
            note(.storage, "Move cancelled", "\(went.count) of \(items.count) archived into \(folder.path); the part being copied was removed and the original stayed",
                 session: session.id)
        }
        if !failed.isEmpty { errorMessage = "GenACGT couldn’t move \(failed.formatted(.list(type: .and)))." }
        workspace?.reloadRecords(vault: vault)
        refreshWorkspace()
    }

    /// Where a file goes in an archive folder: at its place under the first root that holds it (the kit's Source, then
    /// its results folder), else at the folder's top.
    nonisolated static func archivePlace(of file: URL, under roots: [URL], in folder: URL) -> URL {
        let path = file.standardizedFileURL.path
        for root in roots {
            let base = root.standardizedFileURL.path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(prefix) { return folder.appending(path: String(path.dropFirst(prefix.count))) }
        }
        return folder.appending(path: file.lastPathComponent)
    }

    /// A kit's records, its kept health file, and a chosen results folder under `old` follow it to `new` (Move Whole Kit,
    /// and a kit found moved by hand: `loadReads`).
    func followRecords(of session: WGSSession, from old: String, to new: String) {
        perform {
            for record in try vault.artifacts(for: session.id) {
                let path = Self.rebased(record.path, from: old, to: new)
                let companions = record.companions.map { Self.rebased($0, from: old, to: new) }
                if path != record.path || companions != record.companions {
                    try vault.updateArtifactPaths(record.id, path: path, companions: companions)
                }
            }
            try vault.mergeRepeatedArtifacts()
            try vault.repointResults(from: old, to: new)
        }
        if let kept = session.overrides[Self.healthFileKey], let bar = kept.firstIndex(of: "|") {
            let value = String(kept[..<bar]) + "|" + Self.rebased(String(kept[kept.index(after: bar)...]), from: old, to: new)
            if value != kept {
                perform { try vault.setOverride(session.id, key: Self.healthFileKey, value: value) }
                cacheOverride(session.id, key: Self.healthFileKey, value: value)
            }
        }
        if let chosen = session.chosenResultsFolder?.standardizedFileURL.path, Self.rebased(chosen, from: old, to: new) != chosen {
            let value = Self.rebased(chosen, from: old, to: new)
            perform { try vault.setOverride(session.id, key: WGSSession.resultsPlaceKey, value: value) }
            cacheOverride(session.id, key: WGSSession.resultsPlaceKey, value: value)
        }
    }

    /// A path under `old` written under `new` (a moved kit's records and kept paths); others as they are.
    nonisolated static func rebased(_ path: String, from old: String, to new: String) -> String {
        path == old ? new : path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
    }

    /// Storage › Move Whole Kit…: the kit's Source folder, as it lies (the lab's files, GenACGT's folders beside them),
    /// into `archive` (another disk, a cloud drive kept as cold storage). Source then points there, every record and kept
    /// path follows, and the kit's results stay in the database, so it opens as before; a file kept only in the cloud
    /// is never opened. Across disks it is a whole copy first: a cancel or a failure leaves the kit where it was.
    func moveWholeKit(to archive: URL) async {
        guard let session = selectedSession, let source = session.folders[.input]?.url.standardizedFileURL else { return }
        guard !runs.isBusy, !isFreeingSpace, ToolLog.shared.snapshot().running.isEmpty else {
            errorMessage = "Wait until GenACGT has finished its work: a run or a tool may be reading the kit’s files."
            return
        }
        let target = archive.standardizedFileURL.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
        guard !(target.path + "/").hasPrefix(source.path + "/") else {
            errorMessage = "Choose a folder outside the kit’s own folder."
            return
        }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            errorMessage = "\(archive.path) already holds a folder named \(source.lastPathComponent). Choose another place or rename that folder."
            return
        }
        isFreeingSpace = true
        defer { isFreeingSpace = false }
        await keepSmallFiles(session.id)
        let started = Date.now
        let canceller = MoveCanceller()
        let total = await Task.detached { Self.folderSize(source) }.value
        moving = MovingFiles(names: [source.lastPathComponent], destination: target.path, total: total, started: started, canceller: canceller)
        let poll = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let done = await Task.detached { Self.folderSize(target) }.value
                self.moving?.done = done
            }
        }
        let error = await Task.detached { () -> Error? in
            do { try moveFolder(source, to: target, canceller: canceller); return nil } catch { return error }
        }.value
        poll.cancel()
        moving = nil
        if let error {
            if case MoveError.cancelled = error {
                note(.moved, "Kit move cancelled", "Into \(archive.path); the copy was removed and the kit stayed in \(source.path)", session: session.id)
            } else if FileManager.default.fileExists(atPath: target.path) {
                // The copy is whole but the original folder could not be removed (all or part of it): the kit reads from
                // the copy, and what is left behind is for the person to remove.
                errorMessage = "The kit is copied into \(target.path), but its old folder \(source.path) could not be removed: \(error.localizedDescription)"
            } else {
                errorMessage = "The kit could not be moved: \(error.localizedDescription). It stays in \(source.path)."
            }
            if !FileManager.default.fileExists(atPath: target.path) {
                refreshWorkspace()
                return
            }
        }
        // Every record under the old folder follows, the paths kept with the kit too.
        let old = source.path, new = target.path
        followRecords(of: session, from: old, to: new)
        let elapsed = Date.now.timeIntervalSince(started)
        let pace = "in \(Duration.seconds(elapsed.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))) · \(Int64(Double(total) / max(elapsed, 1)).formatted(.byteCount(style: .file)))/s on average"
        note(.moved, "Kit moved", "From \(old) to \(new) · \(total.formatted(.byteCount(style: .file))) · \(pace)", session: session.id)
        relocations[session.id] = nil
        setFolder(target, role: .input, for: session.id)
        workspace?.reloadRecords(vault: vault)
    }

    nonisolated static func folderSize(_ folder: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    /// Opens a folder panel for Move Whole Kit…, then moves the open kit there.
    func chooseWholeKitArchive() {
        guard let session = selectedSession, let source = session.folders[.input]?.url else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = said("Move Kit Here")
        panel.message = said("Choose where the whole kit goes: its folder \(source.lastPathComponent) as it is, the lab’s files and GenACGT’s folders. Its results stay in GenACGT.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await moveWholeKit(to: folder) }
    }
}

/// Files on their way into an archive: what they are, where, how big, and how far (the sizes the target files have reached).
struct MovingFiles {
    var names: [String]
    var destination: String
    var total: Int64
    var done: Int64 = 0
    var started: Date
    var canceller = MoveCanceller()

    /// Bytes a second so far, on average since it started; nil in the first seconds, when it says little.
    var rate: Double? {
        let seconds = Date.now.timeIntervalSince(started)
        return seconds >= 3 && done > 0 ? Double(done) / seconds : nil
    }
    /// The time left at that rate.
    var remaining: TimeInterval? {
        guard let rate, rate > 0, total > done else { return nil }
        return Double(total - done) / rate
    }
}

/// Session › Optimize Disk Space: what can go because it can be made again, what stays and why, and what the
/// sessions database keeps whatever happens to the files.
struct OptimizeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let workspace: SessionWorkspace
    let session: WGSSession
    @State private var items: [StorageAdvisor.Item] = []
    @State private var chosen: Set<String> = []
    @State private var keepsakes: [SessionVault.Keepsake] = []
    @State private var confirm = false
    /// Why a Make CRAM click did not start, shown here at once: an alert under a sheet only shows after the sheet closes.
    @State private var refusal: String?

    private var freeable: [StorageAdvisor.Item] { items.filter(\.canGo) }
    /// Every row can be ticked by hand: what GenACGT suggests comes ticked, the rest (originals too) waits for you.
    private var chosenItems: [StorageAdvisor.Item] { items.filter { chosen.contains($0.id) } }
    private var chosenOriginals: [StorageAdvisor.Item] { chosenItems.filter { $0.kind == .original } }

    private func tick(_ item: StorageAdvisor.Item) -> Binding<Bool> {
        Binding(get: { chosen.contains(item.id) }, set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } })
    }
    /// Queues a CRAM for each BAM, largest saving first: the first starts now, the rest wait in the run queue.
    private func makeAllCRAM() {
        let starts: [(String, () -> Void)] = smallerAsCRAM.compactMap { item in
            if let artifact = item.artifact { return (item.title, { model.startCRAM(artifact) }) }
            if let bam = item.files.first { return (item.title, { model.startCRAM(lab: bam) }) }
            return nil
        }
        guard let first = starts.first else { return }
        model.errorMessage = nil
        refusal = nil
        first.1()
        guard started() else { return }
        // Watched (`chainStep`): one that starts nothing says so and ends the chain, instead of holding the queue.
        for (title, start) in starts.dropFirst() {
            model.chainStep("Archive \(title) as CRAM", chain: "Optimize Disk Space") { _ in start() }
        }
    }

    /// Make CRAM for one row: a GenACGT BAM from its record, a lab BAM from its file.
    private func makeCRAM(_ item: StorageAdvisor.Item) {
        model.errorMessage = nil
        refusal = nil
        if let artifact = item.artifact { model.startCRAM(artifact) } else if let bam = item.files.first { model.startCRAM(lab: bam) }
        _ = started()
    }

    /// A started run closes the sheet; a refusal stays here, at once, and is taken off the alert it would wait under.
    private func started() -> Bool {
        if model.runs.isRunning { dismiss(); return true }
        refusal = model.errorMessage ?? "The CRAM did not start."
        model.errorMessage = nil
        return false
    }

    private var smallerAsCRAM: [StorageAdvisor.Item] { items.filter { $0.kind == .toCRAM }.sorted { $0.saves > $1.saves } }
    private var staying: [StorageAdvisor.Item] { items.filter { !$0.canGo && $0.kind != .toCRAM } }
    private var selectedBytes: Int64 { chosenItems.map(\.bytes).reduce(0, +) }

    /// A GRCh37 or GRCh38 BAM whose Health Report was not read yet, with Health Reports on: said on its row and before it
    /// goes (26 November 2026: the M1's GRCh38 BAM went to the Trash before its report, and nothing said so).
    static func notReadYet(_ item: StorageAdvisor.Item) -> String? {
        guard HealthModule.isOn, let file = item.files.first, file.pathExtension.lowercased() == "bam",
              let assembly = AssemblyPart.assembly(inFileName: file.lastPathComponent), ["GRCh37", "GRCh38"].contains(assembly),
              FileResults.read("health", for: file) == nil else { return nil }
        return "Its Health Report is not made yet (Health › Analyze Health). Without this BAM it is read from its CRAM, more slowly, or after a new GRCh38 build."
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if freeable.isEmpty {
                        Text("Nothing to free: every file here is an original or the only copy.").foregroundStyle(.secondary)
                    }
                    ForEach(freeable) { item in
                        Toggle(isOn: tick(item)) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(item.bytes.formatted(.byteCount(style: .file))).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(item.reason).font(.own(.caption)).foregroundStyle(.secondary)
                                if let pending = Self.notReadYet(item) {
                                    Label(pending, systemImage: "exclamationmark.triangle").warning(.caption)
                                }
                                if let remake = item.remake {
                                    Label(remake, systemImage: "arrow.clockwise").font(.own(.caption)).foregroundStyle(.tint)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    Heading("Can Be Freed")
                } note: {
                    if !freeable.isEmpty {
                        Text("These can be made again from files that stay. GenACGT keeps their record, how they were made, and the run history.")
                    }
                }
                Section {
                    ForEach(staying + smallerAsCRAM) { item in
                        Toggle(isOn: tick(item)) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(item.bytes.formatted(.byteCount(style: .file))).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(item.reason).font(.own(.caption)).foregroundStyle(.secondary)
                                if item.kind == .original, chosen.contains(item.id) {
                                    Label("The lab’s original: it can’t be made again.", systemImage: "exclamationmark.triangle")
                                        .warning(.caption)
                                }
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    Heading("Stays")
                } note: {
                    Text("Tick any of these to let it go too.")
                }
                if !smallerAsCRAM.isEmpty {
                    Section {
                        ForEach(smallerAsCRAM) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text("saves about \(item.saves.formatted(.byteCount(style: .file)))").monospacedDigit().foregroundStyle(.secondary)
                                }
                                Text(item.reason).font(.own(.caption)).foregroundStyle(.secondary)
                                HStack {
                                    if let remake = item.remake {
                                        Label(remake, systemImage: "arrow.clockwise").font(.own(.caption)).foregroundStyle(.tint)
                                    }
                                    Spacer()
                                    Button("Make CRAM") { makeCRAM(item) }
                                        .disabled(model.runs.isRunning)
                                }
                            }
                        }
                        if smallerAsCRAM.count > 1 {
                            Button("Make CRAM for All (\(smallerAsCRAM.count), one after another)") { makeAllCRAM() }
                                .disabled(model.runs.isBusy)
                        }
                    } header: {
                        Heading("Smaller as CRAM")
                    } note: {
                        let saves = smallerAsCRAM.map(\.saves).reduce(0, +)
                        Text("Together: about \(saves.formatted(.byteCount(style: .file))) saved, \(said(CRAMSpeed.estimate(bytes: smallerAsCRAM.map(\.bytes).reduce(0, +)))), \(CRAMSpeed.measured ? "measured on this Mac" : "an estimate until one is made here"). Largest saving first. A BAM goes only after its CRAM is checked, from Optimize again." as String)
                    }
                }
                if let refusal {
                    Section {
                        Label(refusal, systemImage: "exclamationmark.triangle").warning()
                    }
                }
                if !keepsakes.isEmpty {
                    Section {
                        LabeledContent("\(keepsakes.count) small file\(keepsakes.count == 1 ? "" : "s")" as String,
                                       value: "\(keepsakes.map(\.stored).reduce(0, +).formatted(.byteCount(style: .file))) in the database")
                    } header: {
                        Heading("Kept in the Sessions Database")
                    } note: {
                        Text(keepsakes.prefix(6).map(\.name).joined(separator: ", ") + (keepsakes.count > 6 ? ", …" : "") + "\nKit card, haplogroups, statistics, microarray files, and run logs are copied in, so they stay with the session even when the files go.")
                    }
                }
            }
            .formStyle(.grouped)
            .fitsContent(max: 620)
            Divider()
            HStack {
                Text(selectedBytes == 0 ? "Nothing chosen" : "\(selectedBytes.formatted(.byteCount(style: .file))) chosen").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Move Whole Kit…") {
                    dismiss()
                    model.chooseWholeKitArchive()
                }
                .disabled(model.runs.isBusy || session.folders[.input] == nil)
                .help("Move the kit’s whole folder, as it lies, to another disk or a cloud drive; Source follows it (Control-Option-Command-K)")
                Button("Move to Trash") { confirm = true }
                    .disabled(chosen.isEmpty || model.runs.isBusy)
                Button("Move to Archive…") { archive() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(OwnButton(prominent: true))
                    .disabled(chosen.isEmpty || model.runs.isBusy)
                    .help(model.runs.isBusy ? "Wait for the run to finish: it may be reading or writing these files"
                                            : "Move the chosen files to another folder or disk, kept in the session so GenACGT knows where they are")
            }
            .padding(Space.lg)
        }
        .frame(width: 600)
        .noInitialFocus()
        .task {
            await model.keepSmallFiles(session.id)
            keepsakes = (try? model.vault.keepsakes(for: session.id)) ?? []
            items = await model.storagePlan(workspace, session: session)
            chosen = Set(items.filter { $0.canGo && $0.suggested }.map(\.id))
        }
        .confirmationDialog(said("Move \(chosen.count) item\(chosen.count == 1 ? "" : "s") to the Trash?"), isPresented: $confirm, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                let chosen = chosenItems
                Task { await model.free(chosen, archive: nil) }
                dismiss()
            }
        } message: {
            Text((chosenOriginals.isEmpty ? "" : "\(chosenOriginals.map(\.title).formatted(.list(type: .and))): the lab’s original, it can’t be made again.\n")
                 + chosenItems.compactMap(Self.notReadYet).map { $0 + "\n" }.joined()
                 + "Frees \(selectedBytes.formatted(.byteCount(style: .file))) once the Trash is emptied; until then Finder can put them back.")
        }
    }

    private func archive() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = said("Move Here")
        panel.message = said("Choose where to keep the chosen files (an external disk, say). GenACGT remembers where they went.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let chosen = chosenItems
        Task { await model.free(chosen, archive: folder) }
        dismiss()
    }
}
