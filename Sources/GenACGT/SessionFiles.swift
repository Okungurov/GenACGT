import AppKit
import Foundation
import GenACGTKit
import SwiftUI

/// The session's files on disk: names that follow Lab and Kit ID, the kit's Results folder, lab files' indexes,
/// and GenACGT's own files deleted.
extension AppModel {
    /// Results for this kit only: a folder the person chose, or nil to put them back beside its Source (<Source>/GenACGT).
    /// The files already made move there when the session opens (`tidyResults`, same disk only).
    func setResultsFolder(_ url: URL?, for id: UUID) {
        let value = url.map { $0.standardizedFileURL.path } ?? WGSSession.besideSource
        perform { try vault.setOverride(id, key: WGSSession.resultsPlaceKey, value: value) }
        cacheOverride(id, key: WGSSession.resultsPlaceKey, value: value)
        note(.edit, url == nil ? "Results go beside Source" : "Results go into \(url!.lastPathComponent)",
             sessions.first { $0.id == id }?.kitResultsFolder?.path ?? "", session: id)
        refreshWorkspace()
        tidyResults(id)
    }

    /// Storage › Use GenACGT-… Folders for This Kit…: a kit made before 16 November 2026 keeps its files in the earlier folders
    /// (GenACGT/FASTQ, GenACGT/BAM…); this moves the files GenACGT has a record of into GenACGT-FASTQ, GenACGT-BAM… beside the
    /// lab's files (the same disk: a rename, the record follows), then removes the earlier folders that are left empty.
    func useNewResultsFolders() {
        guard let session = selectedSession, let workspace, workspace.sessionID == session.id, let old = session.resultsLayout else { return }
        let alert = NSAlert()
        guard old.plainNames else {
            alert.messageText = "This kit already uses GenACGT-… folders"
            alert.informativeText = "Its files are in GenACGT-FASTQ, GenACGT-BAM… beside the lab’s files."
            alert.runModal()
            return
        }
        guard !runs.isBusy else { errorMessage = "A run is going. Move the folders when it has finished."; return }
        let files = workspace.artifacts.filter { !$0.isDeleted && FileManager.default.fileExists(atPath: $0.path) }
        let size = files.map(\.size).reduce(0, +)
        alert.messageText = "Use GenACGT-… folders for this kit?"
        alert.informativeText = "Its \(files.count) files (\(size.formatted(.byteCount(style: .file)))) move from \(old.root.lastPathComponent) into GenACGT-FASTQ, GenACGT-BAM… beside the lab’s files. Nothing is copied: they stay on their disk and their records follow. Files GenACGT has no record of stay where they are, and the earlier folders go when they are empty."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        perform { try vault.setOverride(session.id, key: WGSSession.resultsLayoutKey, value: WGSSession.newLayout) }
        cacheOverride(session.id, key: WGSSession.resultsLayoutKey, value: WGSSession.newLayout)
        note(.moved, "GenACGT-… folders for this kit", "From \(old.root.path)", session: session.id)
        refreshWorkspace()
        tidyResults(session.id)
        if let root = sessions.first(where: { $0.id == session.id })?.resultsLayout?.root {
            for stage in ArtifactStage.allCases { EmptyFolders.prune(from: old.folder(for: stage), upTo: root) }
        }
    }

    /// Session › Choose This Kit’s Results Folder…: the panel, starting where the kit's results go now.
    func chooseKitResultsFolder() {
        guard let session = selectedSession else { return }
        Task {
            if let url = await FolderPicker.choose(role: .output, current: session.kitResultsFolder ?? session.folders[.input]?.url,
                                                   message: "Where should GenACGT save this kit’s results?") {
                setResultsFolder(url, for: session.id)
            }
        }
    }

    func tidyResults(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }), !runs.isRunning(session: id),
              let workspace, workspace.sessionID == id, let folders = workspace.folders(for: session) else { return }
        let fm = FileManager.default
        var moved = 0
        // What moved and what was followed, said once each at the end: one line for the lot (eight files followed into a
        // renamed folder were eight lines in one second).
        var followed: [(name: String, folder: URL)] = []
        var carried: [(name: String, from: URL, to: URL)] = []
        for artifact in workspace.artifacts where !artifact.isDeleted {
            let target = folders.folder(for: artifact.stage, file: artifact.url.lastPathComponent)
            let source = artifact.url
            // A test or snapshot store (APP_STORE) may point at real files: it moves only what lives in /tmp.
            if Store.isOverridden, !Store.isTemporary(source) { continue }
            // The person renamed the kit's folder (GenACGT-BAM to 6543210-GenACGT-BAM): the file is there under the new name.
            if !fm.fileExists(atPath: source.path), source.deletingLastPathComponent().standardizedFileURL != target.standardizedFileURL {
                let files = [artifact.path] + artifact.companions
                let there = files.map { target.appending(path: URL(fileURLWithPath: $0).lastPathComponent).path }
                if fm.fileExists(atPath: there[0]) {
                    perform { try vault.updateArtifactPaths(artifact.id, path: there[0], companions: Array(there.dropFirst())) }
                    moved += 1
                    followed.append((artifact.url.lastPathComponent, target))
                    continue
                }
            }
            guard source.deletingLastPathComponent().standardizedFileURL != target.standardizedFileURL,
                  fm.fileExists(atPath: source.path),
                  // Prepared lab files can be links to the lab's own BAM: those stay.
                  (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
            // Only a rename on one disk: a move across disks copies, and a disk the system can't name is not taken for the same.
            guard DiskRoom.movesByRename(source, to: target) else { continue }
            // Never into or out of a cloud drive: a file there is the person's cold storage (13 December 2026: six of
            // PersonP's files were taken back out of Google Drive while it uploaded the kit, and the CRAM's upload was
            // cancelled). Google Drive's folder sits on the Mac's own disk, so a rename looked like a move on one disk.
            guard DatabaseLocation.syncService(of: source.deletingLastPathComponent()) == nil,
                  DatabaseLocation.syncService(of: target) == nil else { continue }
            let files = [artifact.path] + artifact.companions
            guard !files.contains(where: { fm.fileExists(atPath: target.appending(path: URL(fileURLWithPath: $0).lastPathComponent).path) }) else { continue }
            try? fm.createDirectory(at: target, withIntermediateDirectories: true)
            // The record follows only what moved: a file that stayed (a move refused) keeps its path, so it is not lost to the kit.
            var newPaths: [String] = []
            var done: [(from: String, to: String)] = []
            for path in files {
                let to = target.appending(path: URL(fileURLWithPath: path).lastPathComponent).path
                if !fm.fileExists(atPath: path) { newPaths.append(to); continue }
                if (try? fm.moveItem(atPath: path, toPath: to)) != nil { newPaths.append(to); done.append((path, to)) } else { newPaths.append(path) }
            }
            // The file itself stayed: its companions go back beside it, and the record is left as it was.
            guard newPaths[0] != artifact.path else {
                for move in done { try? fm.moveItem(atPath: move.to, toPath: move.from) }
                continue
            }
            perform { try vault.updateArtifactPaths(artifact.id, path: newPaths[0], companions: Array(newPaths.dropFirst())) }
            moved += 1
            carried.append((artifact.url.lastPathComponent, source.deletingLastPathComponent(), target))
        }
        if let one = followed.first, followed.count == 1 {
            note(.moved, "Followed \(one.name) into \(one.folder.lastPathComponent)", "The folder was renamed: now \(one.folder.path)", session: id)
        } else if !followed.isEmpty {
            note(.moved, "\(followed.count) files followed into renamed folders",
                 followed.map { "\($0.name) into \($0.folder.path)" }.joined(separator: "\n"), session: id)
        }
        if let one = carried.first, carried.count == 1 {
            note(.moved, "Moved \(one.name) into \(one.to.lastPathComponent)", "From \(one.from.path) to \(one.to.path)", session: id)
        } else if !carried.isEmpty {
            note(.moved, "\(carried.count) files moved into the kit’s GenACGT folders",
                 carried.map { "\($0.name) into \($0.to.lastPathComponent), from \($0.from.path)" }.joined(separator: "\n"), session: id)
        }
        if moved > 0 { workspace.reloadRecords(vault: vault) }
    }


    /// Files GenACGT made that have no record (a kit from before the records, files moved in by hand, a copy from another
    /// Mac) are told by their names (`MadeFile`), recorded as the kit's own, and `tidyResults` then puts them in the kit's
    /// GenACGT-… folders. Runs when a session opens and when its folder changes; not while a run writes; a file still
    /// growing (changed in the last two minutes), one already recorded (gone ones too) and a lab's name are left alone.
    /// Returns true when it recorded any.
    @discardableResult
    func adoptMadeFiles(_ id: UUID) async -> Bool {
        guard let session = sessions.first(where: { $0.id == id }), !runs.isBusy,
              let workspace, workspace.sessionID == id else { return false }
        if Store.isOverridden { return false }
        let known = Set(workspace.artifacts.flatMap(\.allPaths))
        let roots = [session.folders[.input]?.url, session.kitResultsFolder].compactMap { $0?.standardizedFileURL }
        let found = await Task.detached { Self.unrecordedMadeFiles(in: roots, known: known) }.value
        guard !found.isEmpty else { return false }
        for (url, made, size) in found {
            let companions = made.companions.map { url.deletingLastPathComponent().appending(path: $0).path }.filter { FileManager.default.fileExists(atPath: $0) }
            perform {
                try vault.addArtifact(ArtifactRecord(sessionID: id, stage: made.stage, assembly: made.assembly, path: url.path,
                                                     companions: companions, coverage: made.coverage, size: size,
                                                     createdAt: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now))
            }
        }
        note(.made, "\(found.count) \(found.count == 1 ? "file" : "files") GenACGT made found in the kit’s folder",
             found.map { $0.0.lastPathComponent }.sorted().joined(separator: "\n"), session: id)
        workspace.reloadRecords(vault: vault)
        return true
    }

    /// The files under `roots` (three levels down) whose names are GenACGT's and that no record names.
    nonisolated static func unrecordedMadeFiles(in roots: [URL], known: Set<String>) -> [(URL, MadeFile, Int64)] {
        var seen = Set<String>(), result: [(URL, MadeFile, Int64)] = []
        for root in roots {
            guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if walk.level > 3 { walk.skipDescendants(); continue }
                guard !known.contains(url.path), seen.insert(url.path).inserted, let made = MadeFile.classify(url.lastPathComponent),
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      values.isRegularFile == true, let size = values.fileSize, size > 0,
                      Date.now.timeIntervalSince(values.contentModificationDate ?? .now) > 120 else { continue }
                result.append((url, made, Int64(size)))
            }
        }
        return result
    }

    /// The open session's lab BAMs and CRAMs without an index get one at once, as a run (Run window, Pause, Cancel):
    /// x.bam.bai next to the file, or GenACGT's cache when its folder is read-only. Then coverage and sex follow.
    func indexLabFiles(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }), let workspace, workspace.sessionID == id, !runs.isBusy,
              let folders = workspace.folders(for: session), let tools = toolSet else { return }
        // The Source inputs (lab files), then the alignments GenACGT made in the kit's own folders (30 November 2026: the kit's
        // GRCh38 BAM was made here and never got its index, so Measure Again found none). Each is indexed once, as a run.
        var files: [(file: URL, size: Int64, forensics: BAMForensics, isLab: Bool)] = workspace.alignedInputs.compactMap { input in
            workspace.bamForensics(input).map { (input.files[0], input.size, $0, true) }
        }
        files += alignedSources(workspace, session: session).compactMap { source in
            source.forensics.map { (source.url, InputScanner.size(source.url), $0, false) }
        }
        for item in files.sorted(by: { $0.size > $1.size }) {
            let file = item.file
            // A test store (APP_STORE) only indexes files in /tmp.
            if Store.isOverridden, !Store.isTemporary(file) { continue }
            // A lab file that sat inside Source was just moved into Results (tidyResults): its old path is gone.
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            if item.isLab, workspace.artifacts.contains(where: { $0.url.lastPathComponent == file.lastPathComponent }) { continue }
            // Small files (a Y and MT cut) get a quiet index in the cache when read; a run is for genomes.
            guard item.size > 2_000_000_000, !HaplogroupFinder.hasIndex(file), HaplogroupFinder.cachedIndex(for: file) == nil,
                  !offeredIndexes.contains(file.path),
                  item.forensics.isCoordinateSorted else { continue }
            // A CRAM too, before its reference is here: samtools index reads its containers' offsets and decodes no base, so
            // nothing is fetched (checked with no reference and REF_PATH empty, 5 December 2026), and whatever waits for the
            // reference starts the moment it comes.
            offeredIndexes.insert(file.path)
            // Made once (16 December 2026, the person's rule): the index kept in the database goes back beside the file.
            if HaplogroupFinder.restoreIndexBeside(file) {
                note(.made, "Index of \(file.lastPathComponent) put back from the database", "It was made before, for this file as it is now; nothing was read again.", session: id)
                refreshWorkspace()
                return
            }
            // A read-only disk: where every reader looks for it (under another name nothing found it, and each launch made it again).
            let cache = HaplogroupFinder.cachedIndexURL(for: file)
            try? FileManager.default.createDirectory(at: HaplogroupFinder.indexCache, withIntermediateDirectories: true)
            runs.start(Pipelines.indexLabFile(file, size: item.size, elsewhere: cache, folders: folders, plan: hardware.plan, tools: tools),
                       session: id)
            return
        }
    }

    /// Every index beside the kit's BAMs and CRAMs, the lab's and GenACGT's, kept in the database (`HaplogroupFinder.keepIndexes`),
    /// off the main thread. Not in a test store unless the files are in /tmp.
    func keepIndexes(_ workspace: SessionWorkspace) {
        let files = (workspace.alignedInputs.map { $0.files[0] } + workspace.liveArtifactURLs + workspace.unrecordedAlignments)
            .filter { !Store.isOverridden || Store.isTemporary($0) }
        guard !files.isEmpty else { return }
        Task.detached(priority: .utility) { HaplogroupFinder.keepIndexes(of: files) }
    }

    func syncFileNames(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }), !runs.isRunning(session: id) else { return }
        // Still named after the kit ID in the file header ("WGSE") while Lab and Kit ID are typed: "Nebula NG00000001".
        if session.lab != nil || session.kitID != nil, let fromFiles = foundCard(for: session)[.kitID], session.name == fromFiles,
           Self.sessionName(kit(for: session)) != session.name {
            rename(id, to: Self.sessionName(kit(for: session)))
        }
        let artifacts = (try? vault.artifacts(for: id)) ?? []
        guard let moves = ArtifactNaming.moves(for: artifacts, to: kit(for: session)), !moves.isEmpty else { return }
        perform { try renameFiles(of: id, to: kit(for: session)) }
        workspace?.reloadRecords(vault: vault)
    }

    /// Moves the files and updates their records and the run history; undoes the moves on failure.
    func renameFiles(of id: UUID, to new: KitIdentity) throws {
        let artifacts = (try? vault.artifacts(for: id)) ?? []
        guard let moves = ArtifactNaming.moves(for: artifacts, to: new) else {
            throw NamingClash(prefix: new.prefix)
        }
        var done: [(String, String)] = []
        do {
            for move in moves {
                try FileManager.default.moveItem(atPath: move.from, toPath: move.to)
                done.append(move)
            }
        } catch {
            for move in done.reversed() { try? FileManager.default.moveItem(atPath: move.1, toPath: move.0) }
            throw error
        }
        let renamed = Dictionary(done, uniquingKeysWith: { a, _ in a })
        for artifact in artifacts where !artifact.isDeleted {
            let path = renamed[artifact.path] ?? artifact.path
            try vault.updateArtifactPaths(artifact.id, path: path, companions: artifact.companions.map { renamed[$0] ?? $0 })
            if path != artifact.path { try vault.replaceRunOutput(artifact.path, with: path, session: id) }
        }
    }

    struct NamingClash: LocalizedError {
        var prefix: String
        var errorDescription: String? { "Files named \(prefix)… exist already in Results. Choose another Lab or Kit ID." }
    }

    // MARK: Files

    /// Deletes a file GenACGT made, with its index and companions. The record and run history stay.
    func deleteArtifact(_ artifact: ArtifactRecord) {
        guard !runs.isRunning(session: artifact.sessionID) else {
            errorMessage = "Wait for the run to finish before deleting files."
            return
        }
        perform {
            for path in artifact.allPaths where FileManager.default.fileExists(atPath: path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil {
                try FileManager.default.removeItem(atPath: path)
            }
            try vault.markArtifactDeleted(artifact.id)
        }
        workspace?.reloadRecords(vault: vault)
    }
}


extension AppModel {
    /// Run › Copy Error Report of the Last Run (⌃⌥⌘E): what failed in words with no names or numbers of a kit, on the
    /// clipboard. Nothing is sent: the person sends it, or does not.
    func copyErrorReport() {
        guard let failure = runs.lastFailure else { return }
        let version = AppUpdater.shownText
        var report = RunFailure.report(title: failure.title, raw: failure.raw, appVersion: version,
                                       system: ProcessInfo.processInfo.operatingSystemVersionString,
                                       explanation: RunFailure.explain(failure.raw))
        // The run's title names the kit's file: the kit's names go too, as in Make Error Report.
        if let session = runs.lastFailedRecord.flatMap({ record in sessions.first { $0.id == record.sessionID } }) ?? selectedSession {
            report = ErrorReport.scrub(report, names: reportNames(for: session), as: "<\(session.reportID)>")
            report += "\nKit: \(session.reportID) (GenACGT’s number for it, not its name)\n"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        errorMessage = nil
    }
}


extension AppModel {
    /// The chip VCF of the open kit that can become a 23andMe v5 file: Genotek's (hg19, GRCh37 positions).
    var convertibleChipVCF: ChipTest.File? {
        guard let workspace else { return nil }
        return workspace.chips.first { $0.isVCF && $0.lab == "Genotek" }
    }

    /// Run › Convert Chip VCF to 23andMe v5 (⌃⌥⌘V): Genotek's VCF written as 23andMe v5 raw data (`ChipConverter`), into the kit's
    /// GenACGT-Microarray folder, recorded as a file of the kit. A few seconds: no run. Nothing leaves the Mac.
    func convertChipVCFToV5() {
        guard let session = selectedSession, let workspace, workspace.sessionID == session.id, let chip = convertibleChipVCF,
              let manifest = tools.chipManifest, let layout = session.resultsLayout else { return }
        guard session.canWriteResults else { errorMessage = "GenACGT can’t write beside this kit’s files. Choose a results folder first (Session › Choose This Kit’s Results Folder…)."; return }
        let identity = kit(for: session)
        let folder = layout.folder(for: .export)
        let target = folder.appending(path: identity.prefix + "GRCh37.23andMe_v5.txt")
        let id = session.id
        Task {
            let made = await Task.detached { () -> (summary: ExportSummary, sites: Int)? in
                guard let panelText = Gzip.text(of: manifest), let vcf = try? String(contentsOf: chip.url, encoding: .utf8),
                      let out = ChipConverter.twentyThreeAndMeV5(fromVCF: vcf, panel: SNPPanel.parse(panelText, name: "23andMe v5"),
                                                                 source: chip.url.lastPathComponent) else { return nil }
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try out.text.write(to: target, atomically: true, encoding: .utf8)
                } catch { return nil }
                var summary = out.summary
                summary.output = target.path
                if let data = try? JSONEncoder().encode(summary) { FileResults.write("export", data, for: target) }
                return (summary, out.vcfSites)
            }.value
            guard let made else { errorMessage = "\(chip.url.lastPathComponent) could not be converted: it holds no genotypes, or 23andMe v5’s SNP list is missing."; return }
            perform { try vault.addArtifact(ArtifactRecord(sessionID: id, stage: .export, assembly: "GRCh37", path: target.path,
                                                            size: InputScanner.size(target))) }
            note(.made, "Converted \(chip.url.lastPathComponent) to 23andMe v5",
                 "\(made.summary.called.formatted()) of \(made.summary.sites.formatted()) SNPs called (\(made.summary.callRate.formatted(.percent.precision(.fractionLength(1))))) from \(made.sites.formatted()) VCF sites. A VCF holds no line for some SNPs, which stay --.",
                 session: id)
            workspace.reloadRecords(vault: vault)
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }
}


extension AppModel {
    /// Session override: the kit's loose lab files go into a folder of their own when it opens (set when a session is made).
    static let tuckKey = "source.tuck"

    /// The lab's files lying loose in Source's root go into <Source>/<kit name> (`LabFolder`), so the root holds that folder and
    /// GenACGT's, and nothing loose. A rename on the disk; the Source list is brought up to date so it is not read as files lost.
    /// All or nothing (`LabFolder.tuck`): a file that cannot be moved leaves every file where it was, and the kit's history
    /// says which and why, once; that Source is then left alone until the person asks again (`asked`, from the menu).
    /// - Returns: whether anything moved (the page reads the folder again).
    @discardableResult
    func tuckLabFiles(_ id: UUID, asked: Bool = false) -> Bool {
        guard let session = sessions.first(where: { $0.id == id }), !runs.isBusy, !session.name.hasPrefix("New Session"), let root = session.folders[.input]?.url,
              !KitRelocation.isCloud(root), !(Store.isOverridden && !Store.isTemporary(root)) else { return false }
        if asked { tuckRefused[root.path] = nil } else if tuckRefused[root.path] != nil { return false }
        // Not while a build of this kit waits for its genome or index: it keeps its source by path, and a move under it dropped
        // the build as "not in Source" (13 December 2026: GRCh38 asked for while GRCh37 came, #10).
        if (UserDefaults.standard.dictionary(forKey: Self.waitingBuildKey) as? [String: String])?["session"] == id.uuidString {
            if asked { errorMessage = "A build of this kit waits for its genome or index. Move the lab’s files once it has started." }
            return false
        }
        let outcome = LabFolder.tuck(in: root, name: session.name)
        if let failure = outcome.failure {
            tuckRefused[root.path] = "\(failure.file.lastPathComponent) could not be moved: \(failure.reason)."
            note(.problem, "Lab’s files left where they are: \(failure.file.lastPathComponent) could not be moved",
                 "GenACGT puts the lab’s files into a folder named for the kit inside \(root.path), but \(failure.reason). Nothing was moved, and the kit is read where it is. Storage › Put the Lab’s Files in a Folder… tries again.",
                 session: id)
            return false
        }
        let done = outcome.moved
        guard !done.isEmpty else { return false }
        if var list = session.sourceList {
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            for move in done {
                let old = String(move.from.path.dropFirst(prefix.count)), new = String(move.to.path.dropFirst(prefix.count))
                if let size = list.removeValue(forKey: old) { list[new] = size }
            }
            if let data = try? JSONEncoder().encode(list), let text = String(data: data, encoding: .utf8) {
                try? vault.setOverride(id, key: WGSSession.sourceListKey, value: text)
                cacheOverride(id, key: WGSSession.sourceListKey, value: text)
            }
        }
        note(.moved, "Lab’s files put in a folder: \(done.count) into \(done[0].to.deletingLastPathComponent().lastPathComponent)",
             "They lay loose in \(root.path). Moved on the same disk; nothing was copied or changed.\n" + done.map(\.to.lastPathComponent).sorted().joined(separator: "\n"), session: id)
        return true
    }

    /// Storage › Put the Lab’s Files in a Folder…: the same for the open kit, when the person asks.
    func tuckLabFilesFromMenu() {
        guard let session = selectedSession, let root = session.folders[.input]?.url else { return }
        guard !runs.isBusy else { errorMessage = "A run is going. Move the files when it has finished."; return }
        let moves = LabFolder.moves(in: root, name: session.name)
        guard !moves.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No lab files lie loose in this kit’s folder"
            let folder = LabFolder.folder(in: root, name: session.name)?.lastPathComponent ?? "the kit’s folder"
            alert.informativeText = "Nothing to move: the lab’s files are already in folders of their own, or a file of the same name is already in \(folder). Only the lab’s reads and the files named after them are moved."
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Put the lab’s \(moves.count) \(moves.count == 1 ? "file" : "files") in a folder?"
        alert.informativeText = "They move into \(moves[0].to.deletingLastPathComponent().lastPathComponent) inside \(root.lastPathComponent), beside GenACGT’s folders. Nothing is copied or changed in a file."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if tuckLabFiles(session.id, asked: true) {
            refreshWorkspace()
        } else if let why = tuckRefused[root.path] {
            errorMessage = "The lab’s files were left where they are: \(why) Nothing was moved."
        }
    }
}
