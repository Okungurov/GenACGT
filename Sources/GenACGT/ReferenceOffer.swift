import AppKit
import GenACGTKit
import SwiftUI

/// A task that needs a reference genome that is not there asks for it: Settings › Genomes opens with that genome
/// listed, the person starts its download there, and the task carries on when the reference is in the folder.
extension AppModel {
    /// The catalog's entry for a build: hg19 (chr names) when the file names its chromosomes so, else the one the build uses.
    func referenceDownload(for build: GenomeBuild, chrNames: Bool = false) -> ReferenceDownload? {
        let entries = ReferenceCatalog.all.filter { $0.build == build }
        return (chrNames ? entries.first { $0.fileName == "hg19.fa" } : nil) ?? entries.first
    }

    /// What a build on `build` downloads before it starts, when its genome or its aligner's index is not here and GenACGT's
    /// mirror has it: "the minibwa index", "GRCh38 and its minibwa index", with their bytes. Nil: nothing to download.
    func downloadsBefore(_ build: GenomeBuild) -> (what: String, bytes: Int64)? {
        guard let workspace else { return nil }
        let engine = engine(for: build)
        if let reference = workspace.reference(for: build, engine: engine) {
            let has = engine == .minibwa ? reference.hasMinibwaIndex : reference.hasMem4Index
            guard !has, let entry = indexDownloads.entry(for: reference, engine: engine), entry.isPublished else { return nil }
            return ("the \(engine.title) index", entry.bytes)
        }
        guard let genome = referenceDownload(for: build) else { return nil }
        let index = indexDownloads.catalog.indexes.first { $0.fasta == genome.fileName && $0.alignerEngine == engine && $0.isPublished }
        return index.map { ("\(build.short) and its \(engine.title) index", genome.downloadBytes + $0.bytes) } ?? ("\(build.short)", genome.downloadBytes)
    }

    /// The genome a build of `build` is made on: GenACGT's own of that build (GRCh38's analysis set, T2T-CHM13) when the
    /// catalog has one, so every build of a kit and its CRAM share it (30 November 2026: a GRCh38.d1.vd1 alone in the folder
    /// was built on). Nil until it is here, so it is downloaded; a FASTA of the person's own builds as its own row.
    func mainReference(for build: GenomeBuild, engine: AlignerEngine? = nil) -> ReferenceStatus? {
        let picked = workspace?.reference(for: build, engine: engine)
        guard let main = ReferenceCatalog.all.first(where: { $0.build == build && ReferenceCatalog.suggested.contains($0.fileName) })?.fileName else { return picked }
        return picked?.fasta.lastPathComponent == main ? picked : nil
    }

    /// Fetches the reference of `build` (`offerDownload`); `why` says what needs it ("Building GRCh38") when GenACGT knows no
    /// download of that build. `then` runs once it is in the Reference Genome folder (never when the download fails or is cancelled).
    func offerReferenceDownload(_ build: GenomeBuild, chrNames: Bool = false, why: String, startNow: Bool = false, then: (@MainActor () -> Void)? = nil) {
        guard let entry = referenceDownload(for: build, chrNames: chrNames) else {
            errorMessage = "\(why) needs a \(build.short) reference FASTA in the Reference Genome folder."
            return
        }
        offerDownload(entry, ready: { [weak self] in self?.mainReference(for: build) != nil }, startNow: startNow, then: then)
    }

    /// The genomes the open kit's lab files are read with and the folder lacks start coming as soon as the kit opens, with
    /// no window and no click (25 November 2026: a GRCh37 BAM waited on "Open References…"): a CRAM's known reference, and
    /// the catalog's genome of a BAM's build and naming when no FASTA of that build can serve it. Each comes back from the
    /// Trash when it is there, else from the mirror (`startReferenceDownload`); one that failed this launch is not tried again
    /// by itself (its Problem stays). Never in a test store.
    func fetchNeededReferences(_ workspace: SessionWorkspace, session: WGSSession) {
        guard !Store.isOverridden else { return }
        // No Reference folder chosen yet: the one GenACGT used before is looked for first, and nothing is fetched until
        // that is known (the M1, 26 November 2026: the first kit opened after an Uninstall that kept the genomes downloaded one).
        if referenceFolderUnset, !referenceSearchDone {
            let id = session.id
            let search = lookForEarlierReferenceFolder()
            Task { @MainActor [weak self] in
                let found = await search.value
                guard let self else { return }
                // The workspace reads the folder again in the background: go on once it has seen its genomes.
                for _ in 0..<40 where found != nil && self.workspace?.references.isEmpty != false { try? await Task.sleep(for: .milliseconds(250)) }
                guard let workspace = self.workspace, workspace.sessionID == id, let session = self.sessions.first(where: { $0.id == id }) else { return }
                self.fetchNeededReferences(workspace, session: session)
            }
            return
        }
        let sources = alignedSources(workspace, session: session)
        AppModel.log.notice("Checking the open kit's references: \(sources.count) aligned files, waiting: \(sources.filter(\.waitsForReference).map { $0.url.lastPathComponent + " (" + ($0.forensics.flatMap { ReferenceNeed($0).known?.fileName } ?? "unknown") + ")" }.joined(separator: ", "), privacy: .public); \(workspace.references.count) references")
        var needed: [ReferenceDownload] = []
        // Only once the CRAM was tried without a FASTA (`cramEmbeds`): one that carries its reference needs none (30 November
        // 2026: GenACGT's own CRAM, written with embed_ref, had GRCh38.d1.vd1 fetched before that check had run).
        for source in alignedSources(workspace, session: session) where source.waitsForReference && workspace.cramEmbeds[source.url.path] != nil
            && session.overrides[Self.releasedKey(source.url)] == nil {
            if let entry = source.forensics.flatMap({ ReferenceNeed($0).known?.download }) { needed.append(entry) }
        }
        // The inputs of the Source folder, and the alignments GenACGT made (in the kit's own GenACGT folders, which the Source
        // list does not show): a made BAM is a kit's file too (30 November 2026: the kit's GRCh38 BAM was never fetched for).
        var checked: [(forensics: BAMForensics, file: URL)] = workspace.alignedInputs.compactMap { input in
            workspace.bamForensics(input).map { ($0, input.files[0]) }
        }
        checked += alignedSources(workspace, session: session).compactMap { source in source.forensics.map { ($0, source.url) } }
        for (forensics, file) in checked {
            // The build the file says it is on decides the genome, whatever its chromosome names. A mixed naming says nothing: skipped.
            guard let build = forensics.identity.build, forensics.identity.naming != .mixed else { continue }
            // A BAM is read with its genome (mtDNA, exports, health) when it is sorted by position; an unsorted one (hg002's
            // Novoalign BAM) is realigned instead, which needs no genome of its own: nothing to fetch. Its index GenACGT builds.
            guard !file.isCRAM, workspace.fileStatus(file).map({ $0.sort == .coordinate || $0.sort == .unknown }) ?? true else { continue }
            // The known genome whose contigs the header names is the one to have: a genome of the same build with other contigs
            // (the set without ALT, which this BAM does not use) does not count (30 November 2026: it was taken for the match).
            if let known = ReferenceNeed(forensics).known {
                if workspace.references.contains(where: { $0.fasta.lastPathComponent == known.fileName }) { continue }
                let entry: ReferenceDownload? = known.download
                if let entry { needed.append(entry) }
                continue
            }
            let wanted = forensics.identity.naming
            if workspace.reference(matching: forensics)?.identity?.naming == wanted { continue }
            let sameBuild = workspace.references.filter { $0.assembly == build }
            // One of the build GenACGT can copy with the file's names: the Problem's Make … does that, nothing to fetch.
            if sameBuild.contains(where: { $0.identity?.naming == wanted || ($0.compression == .none && [.ucsc, .ensembl].contains($0.identity?.naming ?? .unknown)) }) { continue }
            // Only the known genome whose contigs this file's header names (30 November 2026: the first GRCh38 in the catalog, the
            // set without ALT contigs, was fetched for a BAM with 2,779 contigs, and its CRAM could not be written). No match: none.
            if let entry = ReferenceNeed(forensics).known?.download { needed.append(entry) }
        }
        if !needed.isEmpty {
            AppModel.log.notice("Reference needed by the open kit: \(needed.map(\.fileName).joined(separator: ", "), privacy: .public)")
        }
        for entry in needed where !autoFetchedReferences.contains(entry.id) && referenceDownloads.state(entry) == nil {
            autoFetchedReferences.insert(entry.id)
            AppModel.log.notice("Fetching \(entry.fileName, privacy: .public) by itself (the Trash, else the mirror)")
            if !wantedReferences.contains(where: { $0.id == entry.id }) { wantedReferences.append(entry) }
            startReferenceDownload(entry)
        }
    }

    /// No Reference folder chosen (a first launch, or after an Uninstall that kept the genomes): the folder GenACGT used
    /// before is looked for once a launch, by the catalog's genome names through Spotlight, each checked against the .fai
    /// the app ships (Kit `ReferenceFolderFinder`: only a folder that is GenACGT's), and taken as the Reference folder.
    /// Its value is the folder taken, nil when none was found.
    @discardableResult
    func lookForEarlierReferenceFolder() -> Task<URL?, Never> {
        if let referenceSearch { return referenceSearch }
        let names = Set(ReferenceCatalog.downloadable.map(\.fileName))
        let task = Task { @MainActor [weak self] () -> URL? in
            let found = await Task.detached(priority: .utility) { () -> URL? in
                let query = names.sorted().map { "kMDItemFSName == \"\($0)\"" }.joined(separator: " || ")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
                process.arguments = [query]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return nil }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let files = String(decoding: data, as: UTF8.self).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
                return ReferenceFolderFinder.pick(files,
                    isGenome: { FaiStore.fitsShipped(name: $0.lastPathComponent, size: InputScanner.size($0)) },
                    hasIndex: { FileManager.default.fileExists(atPath: $0.path + ".mbw") })
            }.value
            guard let self else { return nil }
            self.referenceSearchDone = true
            guard let found, self.referenceFolderUnset else { return nil }
            let empty = Self.defaultReferenceFolder
            AppModel.log.notice("The Reference folder used before is \(found.path, privacy: .public): taken again")
            self.setSharedFolder(found, role: .reference)
            // The empty default folder the first launch made goes.
            if (try? FileManager.default.contentsOfDirectory(atPath: empty.path))?.isEmpty == true { try? FileManager.default.removeItem(at: empty) }
            // What the earlier install left there is swept: an unpacking, and downloads it never finished (T2T's index on the
            // M1, 26 November 2026), which go as an Uninstall now removes them instead of coming on by themselves: this
            // install never asked for them, and a build that needs one fetches it again.
            self.sweepWorkFolders()
            for item in (try? FileManager.default.contentsOfDirectory(at: found, includingPropertiesForKeys: nil)) ?? [] {
                let name = item.lastPathComponent
                if name.hasPrefix(".genacgt-download-") || (name.hasPrefix(".") && (name.hasSuffix(".download") || name.hasSuffix(".download.pieces"))) {
                    try? FileManager.default.removeItem(at: item)
                }
            }
            return found
        }
        referenceSearch = task
        return task
    }

    /// A tick in Build CRAM: everything that build needs is asked for at once, in order, without waiting for Build (25
    /// November 2026: "the program asks itself what it needs and fetches it"): the genome a CRAM source is read with, the
    /// build's own genome (the Trash first, else the mirror), then the aligner's index once that genome is here. Each
    /// step that ends starts the next (`continuePreparing`, after every genome that comes); what can't be fetched is said
    /// on the build's row (`buildNeeds`). Unticking stops nothing already coming.
    func prepareBuild(_ target: BuildTarget, from input: BuildInput, engine: AlignerEngine) {
        preparing[Self.preparingKey(target)] = PreparingBuild(target: target, input: input, engine: engine)
        continuePreparing()
    }

    func stopPreparing(_ target: BuildTarget) { preparing[Self.preparingKey(target)] = nil }

    static func preparingKey(_ target: BuildTarget) -> String {
        switch target { case .grch37: "grch37"; case .grch38: "grch38"; case .t2t: "t2t"; case .own(let path): "own:" + path }
    }

    /// One step further for every build being prepared: what is missing and can come starts coming; a build with all of it
    /// here is done preparing.
    func continuePreparing() {
        guard let workspace, let session = selectedSession, workspace.sessionID == session.id else { return }
        for (key, build) in preparing {
            switch buildNeeds(build.target, from: build.input, engine: build.engine, workspace: workspace, session: session) {
            case .sourceGenome(let entry?), .genome(let entry?):
                // Come this launch and in the folder, only not read by the page yet: nothing to download again.
                let folder = session.folders[.reference]?.url ?? sharedFolder(.reference)
                let isHere = folder.map { FileManager.default.fileExists(atPath: $0.appending(path: entry.fileName).path) } ?? false
                let state = referenceDownloads.state(entry)
                if state == nil || (state == .done && !isHere) { startReferenceDownload(entry) }
            case .index(let reference, let entry?):
                if indexDownloads.state(reference.fasta, build.engine) == nil { indexDownloads.start(entry, for: reference.fasta) }
            case .ready:
                preparing[key] = nil
            default:
                continue
            }
        }
    }

    enum BuildNeed: Equatable {
        /// The CRAM the reads come from needs its genome first (nil: one GenACGT can't download).
        case sourceGenome(ReferenceDownload?)
        /// The build's genome (nil: not in the catalog).
        case genome(ReferenceDownload?)
        /// Its aligner's index (nil entry: not on the mirror, built here before the run, about half an hour).
        case index(ReferenceStatus, IndexCatalog.Entry?)
        case ready
    }

    /// The first thing a build still lacks, in the order it is fetched.
    func buildNeeds(_ target: BuildTarget, from input: BuildInput, engine: AlignerEngine, workspace: SessionWorkspace, session: WGSSession) -> BuildNeed {
        if case .bam(let url, _) = input.source, input.needsReference {
            let source = alignedSources(workspace, session: session).first { $0.url == url }
            return .sourceGenome(source?.forensics.flatMap { ReferenceNeed($0).known?.download })
        }
        let reference: ReferenceStatus?
        switch target {
        case .grch37: reference = workspace.reference(for: .grch37, engine: engine)
        case .grch38: reference = workspace.reference(for: .grch38, engine: engine)
        case .t2t: reference = workspace.reference(for: .t2t, engine: engine)
        case .own(let path): reference = workspace.references.first { $0.fasta.path == path }
        }
        guard let reference else {
            // The person's own FASTA, gone from the folder: no genome of GenACGT's list stands in for it.
            let build: GenomeBuild? = switch target { case .grch37: .grch37; case .grch38: .grch38; case .t2t: .t2t; case .own: nil }
            return .genome(build.flatMap { referenceDownload(for: $0) })
        }
        let has = engine == .minibwa ? reference.hasMinibwaIndex : reference.hasMem4Index
        if !has { return .index(reference, indexDownloads.entry(for: reference, engine: engine).flatMap { $0.isPublished ? $0 : nil }) }
        return .ready
    }

    /// After a lab's CRAM became FASTQ: the genome GenACGT downloaded only to read it (hs37d5, hs38DH…, not GRCh38 or T2T,
    /// which it builds on, and never a FASTA the person brought) goes to the Trash with its aligner indexes, its .fai kept,
    /// unless another CRAM of the open kit still reads with it. From then on the kit is built on GRCh38 (its cold-storage
    /// CRAM too), and a genome needed again comes back from the Trash (`ReferenceTrash`) or the mirror. One line in the
    /// kit's history says so.
    /// Session override: the lab's CRAM whose genome went to the Trash once it was FASTQ (value: the genome's file name).
    static func releasedKey(_ cram: URL) -> String { "reference.released|" + cram.lastPathComponent }

    func releaseReadingReference(_ fasta: URL, after cram: URL, session id: UUID) {
        guard !Store.isOverridden, FileManager.default.fileExists(atPath: fasta.path) else { return }
        let name = fasta.lastPathComponent
        guard !ReferenceCatalog.main.contains(where: { $0.fileName == name }), BuildSheet.origin(fasta) != "yours" else { return }
        if let workspace, let session = sessions.first(where: { $0.id == id }),
           alignedSources(workspace, session: session).contains(where: { $0.url != cram && $0.url.isCRAM && $0.reference?.standardizedFileURL == fasta.standardizedFileURL }) {
            return
        }
        let status = ReferenceGuardian.inspect(fasta: fasta)
        var small: Set<String> = Set(status.indexFiles(nil).map(\.path))
        small.insert(fasta.deletingPathExtension().path + ".dict")
        small.insert(fasta.path + ".dict")
        let files = status.allFiles.filter { !small.contains($0.path) }
        let bytes = files.map(InputScanner.size).reduce(0, +)
        let failed = ReferenceTrash.trash(files)
        guard failed.isEmpty else { AppModel.log.error("Could not move \(failed.joined(separator: ", "), privacy: .public) to the Trash"); return }
        FaiStore.keep(beside: fasta, own: FaiStore.ownFolder)
        // The CRAM is read as FASTQ now: its genome is not fetched again by itself, nor asked for as a Problem.
        let key = Self.releasedKey(cram)
        perform { try vault.setOverride(id, key: key, value: name) }
        cacheOverride(id, key: key, value: name)
        referencesTakenBack += 1
        refreshWorkspace()
        note(.storage, "\(name) moved to the Trash",
             "It was downloaded only to read \(cram.lastPathComponent), which is FASTQ now; \(bytes.formatted(.byteCount(style: .file))) free once the Trash is emptied. It comes back from the Trash if a file needs it again.",
             session: id)
    }

    /// A request for a genome (a task, a problem, a CRAM) opens the References window with that genome listed and ticked;
    /// the person starts its download there (`startReferenceDownload`), and `then` runs once it is in the folder.
    /// `startNow`: the person already asked for what needs it (a build), so the download starts at once.
    /// `then` belongs to the kit in work now and runs there (`goOn`); a request with no `then` leaves those waiting as they are.
    func offerDownload(_ entry: ReferenceDownload, ready: @escaping @MainActor () -> Bool, startNow: Bool = false,
                       then: (@MainActor () -> Void)? = nil) {
        if let then {
            let kit = selectedSessionID
            pendingReferenceActions[entry.id, default: []].removeAll { $0.session == kit }
            pendingReferenceActions[entry.id, default: []].append(PendingReference(session: kit, ready: ready, then: then))
        }
        if !wantedReferences.contains(where: { $0.id == entry.id }) { wantedReferences.append(entry) }
        // Asked for by what the person started (a build, a CRAM read): it starts at once and Active shows it coming; no
        // window opens. Only a request with nothing started yet opens Settings › Genomes for the person to look.
        if startNow { startReferenceDownload(entry) } else { showSettings(.genomes) }
    }

    /// Puts one genome in the download queue of the References tab, into the Reference Genome folder (the default one when
    /// none is chosen). When it is in the folder, the request that asked for it carries on (`offerDownload`).
    func startReferenceDownload(_ entry: ReferenceDownload) {
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
        let chosen = selectedSession?.folders[.reference]?.url ?? sharedFolder(.reference)
        let folder = chosen ?? Store.supportFolder.appending(path: "Reference", directoryHint: .isDirectory)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            errorMessage = "The Reference Genome folder could not be made: \(error.localizedDescription)"
            return
        }
        // Moved to the Trash from Settings › Genomes: taken back with its files, and kept only when its MD5 is the list's.
        let fasta = folder.appending(path: entry.fileName)
        // A second click while the one taken back is checked starts nothing.
        guard !takingBack.contains(entry.id) else { return }
        // The genome and its .fai only: an aligner's index comes back when a build asks for it.
        // Its size from the index list, so one trashed in the Finder (no record) is found by name too; MD5 checks it below.
        // A genome with no index on the list (hs37d5) is told by the .fai the app ships: hs37d5.fa sat in the Trash on the M1
        // and was downloaded again (26 November 2026).
        let name = fasta.lastPathComponent
        let trashedSize = indexDownloads.catalog.indexes.first { $0.fasta == name }?.fastaBytes
            ?? ReferenceTrash.trashes(for: fasta).lazy.map { InputScanner.size($0.appending(path: name)) }
                .first { FaiStore.fitsShipped(name: name, size: $0) }
        if ReferenceTrash.holdsGenome(fasta, size: trashedSize),
           !ReferenceTrash.restore(beside: fasta, genome: true, parts: ReferenceTrash.readParts,
                                   sizes: trashedSize.map { ["": $0] } ?? [:]).isEmpty,
           FileManager.default.fileExists(atPath: fasta.path) {
            takingBack.insert(entry.id)
            // The row shows it here at once; the check below takes it away again if it is not the genome expected.
            referencesTakenBack += 1
            Task {
                defer { takingBack.remove(entry.id) }
                // Its MD5 kept from before (same size and date: the Trash keeps the date), else read again.
                let md5: String? = if let known = FastaMD5.known(fasta) { known } else { try? await Checksum.md5(of: fasta) }
                if entry.fastaMD5 == nil || md5 == entry.fastaMD5?.lowercased() {
                    if let md5 { FastaMD5.keep(fasta, md5) }
                    referencesTakenBack += 1
                    genomeCame(entry)
                } else {
                    // Not the genome expected: back to the Trash, not remembered, so the download starts this time.
                    _ = ReferenceTrash.trash([fasta], remember: false)
                    takingBack.remove(entry.id)
                    referencesTakenBack += 1
                    startReferenceDownload(entry)
                }
            }
            return
        }
        // Coming already (a tick in Build CRAM started it): what waits on it is read when it ends, so nothing more to do.
        if referenceDownloads.state(entry)?.isActive == true { return }
        // Room for this one and for those already waiting: each needs its download and its FASTA while it unpacks.
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let need = entry.downloadBytes + entry.diskBytes + referenceDownloads.bytesPending
        if let free, free < need {
            errorMessage = "The Reference Genome folder’s disk has \(size(free)) free; this download needs about \(size(entry.downloadBytes + entry.diskBytes))"
                + (referenceDownloads.isWorking ? " besides the ones already waiting." : ".")
            return
        }
        if chosen == nil { setSharedFolder(folder, role: .reference) }
        referenceDownloads.enqueue(entry, into: folder, samtools: tools.samtools) { [weak self] in
            self?.genomeCame(entry)
        }
    }

    /// A genome is in the folder, downloaded or taken back from the Trash: every kit's work that waited for it goes on, one
    /// after the other, and a build ticked in Build CRAM goes on to its index.
    private func genomeCame(_ entry: ReferenceDownload) {
        // What waits on it is taken when it ends, so a build asked for while it came (after the tick) is not lost.
        let waiting = pendingReferenceActions.removeValue(forKey: entry.id) ?? []
        wantedReferences.removeAll { $0.id == entry.id }
        refreshWorkspace()
        Task { @MainActor in
            for one in waiting {
                // The open kit's page reads the folder again in the background: carry on when it has seen the FASTA.
                for _ in 0..<40 where one.session == openSessionID && !one.ready() { try? await Task.sleep(for: .milliseconds(250)) }
                await goOn(in: one.session, one.then)
            }
        }
        Task { @MainActor in
            for _ in 0..<40 where !(openWorkspace?.references.contains { $0.fasta.lastPathComponent == entry.fileName } ?? false) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            continuePreparing()
        }
    }

    /// A CRAM that waits for its reference: what it was made on, told by its contigs (`ReferenceNeed`), then the download of
    /// that very reference when GenACGT knows where it comes from, else where to get it and where to put it. `then` runs with
    /// the source read again once a FASTA that reads it is there. Before 22 November 2026 a CRAM of a build not recognised was
    /// offered GRCh37's hs37d5, and one on hs38DH the no-ALT GRCh38, which doesn't read its ALT, decoy, and HLA reads.
    func offerReference(for source: AlignedSource, then: @escaping @MainActor (AlignedSource) -> Void) {
        let carryOn: @MainActor () -> Void = { [weak self] in
            guard let self, let workspace = self.workspace, let session = self.selectedSession,
                  let fresh = self.alignedSources(workspace, session: session).first(where: { $0.url == source.url }), !fresh.waitsForReference else { return }
            then(fresh)
        }
        let ready: @MainActor () -> Bool = { [weak self] in
            guard let self, let workspace = self.workspace, let session = self.selectedSession else { return false }
            return self.alignedSources(workspace, session: session).first { $0.url == source.url }?.waitsForReference == false
        }
        guard let forensics = source.forensics else {
            errorMessage = "\(source.url.lastPathComponent)’s header could not be read, so its reference is not known."
            return
        }
        let need = ReferenceNeed(forensics)
        let name = source.url.lastPathComponent
        if let known = need.known, let entry = known.download {
            // Started at once: taken back from the Trash when it is there, else downloaded (the mirror first); the run then goes on.
            offerDownload(entry, ready: ready, startNow: true, then: carryOn)
            return
        }
        let folder = selectedSession?.folders[.reference]?.url ?? sharedFolder(.reference)
        let alert = NSAlert()
        alert.alertStyle = .informational
        if let known = need.known {
            alert.messageText = "\(name) needs \(known.title)"
            alert.informativeText = "A CRAM is read with the reference it was made on. \(known.note)"
        } else {
            alert.messageText = "\(name) needs a reference GenACGT doesn’t know"
            alert.informativeText = "A CRAM is read with the reference it was made on, and this one is \(need.described)"
                + (need.labFileName.map { ": the lab’s file calls it \($0)." } ?? ".")
                + " Ask the lab for that FASTA (or download it where they say), and put it in the Reference Genome folder: GenACGT finds it there and reads the CRAM."
                + " A BAM needs no reference: if the lab can send the BAM, that works at once."
        }
        alert.addButton(withTitle: folder == nil ? "Choose Reference Folder…" : "Show Reference Folder")
        alert.addButton(withTitle: "OK")
        guard answersFirstButton(alert) else { return }
        if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) } else { chooseFolder(.reference) }
    }
}

/// A request waiting for a genome: the kit it is for, how to tell the genome is in the folder, and what to do then.
struct PendingReference {
    let session: UUID?
    let ready: @MainActor () -> Bool
    let then: @MainActor () -> Void
}
