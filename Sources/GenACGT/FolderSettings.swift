import AppKit
import GenACGTKit
import SwiftUI

/// Settings > Folders: the Reference Genome, Results, and Temp folders every session uses.
/// Each session picks only its Reads (and may pick its own reference on its page).
struct FoldersSettings: View {
    @Environment(AppModel.self) private var model
    @State private var moveTo: URL?

    var body: some View {
        Section {
            databaseRow
        } header: {
            Heading("Database")
        } note: {
            MoreText("All GenACGT knows of your kits, in one file. Keep it out of iCloud Drive and Google Drive: syncing can damage it.",
                     more: "Every kit’s card, haplogroups, health findings, history, and the small files GenACGT keeps, in one file, \(DatabaseLocation.fileName). Keep it on this Mac or on a disk you connect: a folder that iCloud Drive or Google Drive syncs can damage it, and the file holds personal genetic data.")
        }
        Section {
            row(.reference, fallback: "Not chosen", move: { chosen in if CloudFolder.confirmForReferences(chosen) { moveTo = DatabaseLocation.place("Reference", in: chosen) } })
        } header: {
            Heading("Reference Genome")
        } note: {
            MoreText("Your FASTA files and their indexes, for every kit.",
                     more: "The folder with your FASTA files and their indexes, for every session. References lists what it holds. Move… carries what is in it to GenACGT/Reference in the folder you choose. A folder outside GenACGT’s own (Documents, say) is not removed by Uninstall: its files stay there, the ones GenACGT downloaded go with the switch in Uninstall.")
        }
        .alert("Move the Reference Genome folder?", isPresented: Binding(get: { moveTo != nil }, set: { if !$0 { moveTo = nil } })) {
            Button("Move") {
                if let target = moveTo { Task { await model.moveReferenceFolder(to: target) } }
                moveTo = nil
            }
            Button("Cancel", role: .cancel) { moveTo = nil }
        } message: {
            Text("Everything in \(((model.sharedFolder(.reference)?.path ?? "the folder") as NSString).abbreviatingWithTildeInPath) moves to \(((moveTo?.path ?? "") as NSString).abbreviatingWithTildeInPath): the FASTAs and indexes GenACGT downloaded, and yours. On the same disk it takes a moment; across disks it takes as long as copying them.")
        }
        Section {
            row(.output, fallback: "Not chosen")
        } header: {
            Heading("Results")
        } note: {
            MoreText("Results go beside each kit’s own files. This folder takes them when they can’t.",
                     more: "Each kit’s results (BAM, CRAM, FASTQ, exports) go beside its files, into its Source folder’s GenACGT subfolder, unless you choose another folder for that kit (Session › Choose This Kit’s Results Folder…). This folder takes them when Source can’t: a read-only folder or iCloud Drive, and kits made before this rule.")
        }
        Section {
            row(.scratch, fallback: "The Mac’s internal disk")
            if let temp = model.sharedFolder(.scratch) { TempDiskNote(folder: temp) }
        } header: {
            Heading("Temp")
        } note: {
            MoreText("Work files, deleted when a run ends. Fastest on the Mac’s internal disk, with room for a build’s work: about 140 GB for a 40x genome.",
                     more: "Temporary files while sorting, deleted when a run ends. As a rule the Mac’s internal disk is several times faster than an external one, and sorting is bound by how fast it writes, so Temp is best kept inside. Each build says what it needs before it starts. Without room there, the run works beside Results.")
        }
    }

    private var databaseRow: some View {
        let url = Store.url
        return LabeledContent {
            HStack(spacing: Space.sm) {
                Button("Move…") { chooseDatabaseFolder() }
                    .fixedSize()
                    .disabled(model.runs.isBusy || Store.isOverridden)
                    .help(model.runs.isBusy ? "Wait for the run to end" : "Move the database to another folder on this Mac or a connected disk")
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 0) {
                    Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Text("\(url.lastPathComponent) · \(Housekeeping.sessionDatabaseBytes.formatted(.byteCount(style: .file)))").font(.own(.caption)).foregroundStyle(.secondary)
                }
                .help(url.path)
            } icon: {
                FinderButton(url: url)
            }
        }
    }

    /// Asks for a folder, refuses one a service syncs, then moves the database there at once (no restart).
    private func chooseDatabaseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = said("Move Here")
        panel.message = said("Choose the folder the database goes into. GenACGT puts it in GenACGT/\(DatabaseLocation.folderName) there.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if let service = DatabaseLocation.syncService(of: folder) {
            model.errorMessage = "\(service) syncs that folder. A database kept there can be damaged by the sync. Choose a folder on this Mac or on a connected disk."
            return
        }
        let target = DatabaseLocation.folder(in: folder)
        guard target.appending(path: DatabaseLocation.fileName).standardizedFileURL != Store.url.standardizedFileURL else { return }
        guard !FileManager.default.fileExists(atPath: target.appending(path: DatabaseLocation.fileName).path) else {
            model.errorMessage = "\(target.path) already holds a \(DatabaseLocation.fileName): GenACGT does not replace it."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move the database to \((target.path as NSString).abbreviatingWithTildeInPath)?"
        alert.informativeText = "GenACGT copies the database into it, checks the copy, and switches to it at once, without restarting. The old files go to the Trash. Take the whole \(DatabaseLocation.folderName) folder to back it up or move it to another Mac."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.moveDatabase(to: folder)
    }

    private func row(_ role: FolderRole, fallback: String, move: ((URL) -> Void)? = nil) -> some View {
        let url = model.sharedFolder(role)
        return LabeledContent {
            HStack(spacing: Space.sm) {
                if let move, url != nil {
                    Button("Move…") {
                        Task { if let target = await FolderPicker.choose(role: role, current: url, message: "Choose the new Reference Genome folder. Its files move there.") { move(target) } }
                    }
                    .fixedSize()
                    .disabled(model.referenceDownloads.isWorking || model.runs.isBusy)
                    .help(model.runs.isBusy || model.referenceDownloads.isWorking ? "Wait for the run or the download to end" : "Move the folder and its files to another folder")
                }
                Button(url == nil ? "Choose…" : "Change…") { model.chooseFolder(role) }
                    .fixedSize()
                if url != nil, role != .reference {
                    Button(role == .output ? "Clear" : "Use Internal Disk") { model.setSharedFolder(nil, role: role) }
                        .fixedSize()
                        .help(role == .output ? "No shared Results folder: a kit whose Source can’t take its results asks where to save them" : "Write temporary files on the Mac’s internal disk")
                }
            }
        } label: {
            Label {
                Text(url.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? fallback)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(url == nil ? .secondary : .primary)
                    .help(url?.path ?? fallback)
            } icon: {
                if let url { FinderButton(url: url) } else { Image(systemName: role.symbol).foregroundStyle(.tint) }
            }
        }
    }
}


/// A folder a cloud service keeps in step: by its path (iCloud Drive, Google Drive, Dropbox, OneDrive, Box), or iCloud's
/// Desktop and Documents, which macOS marks as iCloud's own whatever the path says (on the M1 the Desktop is so).
enum CloudFolder {
    static func service(of folder: URL) -> String? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place = place.deletingLastPathComponent() }
        if let service = DatabaseLocation.syncService(of: place) { return service }
        if FileManager.default.isUbiquitousItem(at: place) { return "iCloud Drive" }
        let status = try? place.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status == nil ? nil : "iCloud Drive"
    }

    /// Asks before reference genomes go where a cloud keeps them; true to go on (no cloud, or the person's choice).
    @MainActor
    static func confirmForReferences(_ folder: URL) -> Bool {
        guard let service = service(of: folder) else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(service) keeps this folder in the cloud"
        alert.informativeText = "Reference genomes are about 3 GB each, and up to about 15 GB with their indexes. \(service) uploads all of it, and macOS may keep a genome only in the cloud to free space: GenACGT can’t read it until it is downloaded back to this Mac, and a run that needs it stops. A folder on this Mac or on a disk you connect is better."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use It Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// How Indexes Work, for someone new to it: what each file is for, how big it is, and when it is needed.
private struct IndexGuide: View {
    private struct Kind: Identifiable {
        let id: String, what: String, size: String
    }

    private var kinds: [Kind] {
        [
            Kind(id: "Genome", what: "The reference itself: the sequence of every chromosome, in a FASTA file (.fa, .fna). Needed to read a lab’s CRAM, and for every analysis on its build.", size: "about 3 GB"),
            Kind(id: ".fai", what: "The genome’s table of contents. GenACGT makes it by itself, in seconds.", size: "a few kB"),
            Kind(id: "minibwa", what: "Needed only to build a CRAM or BAM of your own on the genome. Download it, or build it here (\(IndexTime.minibwaText())).", size: "about 7 GB"),
            Kind(id: "bwa-mem4", what: "Needed for haplogroup data (the T2T file YFull takes). On GRCh38 only if you choose bwa-mem4 for a build. Ready ones to download, for these two.", size: "about 11 GB"),
        ]
    }

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.md, verticalSpacing: Space.sm) {
            ForEach(kinds) { kind in
                if kind.id != kinds.first?.id { Divider() }
                GridRow {
                    Text(kind.id).font(.own(.callout)).fixedSize()
                    Text(kind.what).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(kind.size).font(.own(.callout)).monospacedDigit().fixedSize().gridColumnAlignment(.trailing)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }
}

/// Settings › Genomes: the Reference Genome folder, the two genomes GenACGT builds on (GRCh38, then T2T-CHM13) with
/// their aligner indexes, and the other genomes it only reads a lab's files with. Every download starts here and shows
/// how far it has come on its own row; several wait in a queue.
struct ReferencesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var references: [ReferenceStatus] = []
    @State private var loading = true
    @State private var freeBytes: Int64?
    /// What the folder holds on the disk, every file in it and its subfolders.
    @State private var usedBytes: Int64?
    /// FASTAs whose .fai GenACGT already tried to make this time, so a failure is not tried at every look.
    @State private var faiTried: Set<String> = []
    @State private var freesIndexes = IndexSpace.isOn

    private var folder: URL? { model.sharedFolder(.reference) }
    /// The folder shown: the chosen one, else the one the first download makes.
    private var shownFolder: URL { folder ?? Store.supportFolder.appending(path: "Reference", directoryHint: .isDirectory) }

    private func inFolder(_ entry: ReferenceDownload) -> ReferenceStatus? {
        references.first { $0.fasta.lastPathComponent == entry.fileName }
    }

    /// Every FASTA in the folder that is not a main genome, then a genome a request asked for or one on its way.
    private var others: [OtherGenome] {
        let isMain = { (name: String) in ReferenceCatalog.main.contains { $0.fileName == name } }
        var rows = references.filter { !isMain($0.fasta.lastPathComponent) }.map { reference in
            OtherGenome(entry: ReferenceCatalog.downloadable.first { $0.fileName == reference.fasta.lastPathComponent }, reference: reference)
        }
        // Only a genome a kit's file needs (a CRAM's, a BAM's build), or one on its way: the rest of what GenACGT could
        // download is not listed (25 November 2026: a list of twelve genomes nobody asked for says nothing to a person).
        let asked = model.wantedReferences + ReferenceCatalog.downloadable.filter { model.referenceDownloads.state($0) != nil }
        for entry in asked where !isMain(entry.fileName) && !rows.contains(where: { $0.id == entry.fileName }) {
            rows.append(OtherGenome(entry: entry, reference: nil))
        }
        return rows
    }

    var body: some View {
        Section {
            HStack(spacing: Space.sm) {
                Text("Reference").frame(maxWidth: .infinity, alignment: .leading)
                    .help("The reference genome: its build (38, T2T, 37) and name. Hover a row for its full name and file.")
                Text("Genome").frame(width: ReferenceColumns.cell)
                    .help("The genome file itself, about 3 GB: the sequence of every chromosome (a FASTA file). ✓ here, ↓ its size to download.")
                Text("minibwa").frame(width: ReferenceColumns.cell)
                    .help("minibwa’s index, about 7 GB: needed only to build your own BAM on this genome.")
                Text("bwa-mem4").frame(width: ReferenceColumns.cell)
                    .help("bwa-mem4’s index, about 11 GB: needed for haplogroup data (the T2T file YFull takes); on GRCh38 only if you choose bwa-mem4.")
                Color.clear.frame(width: ReferenceColumns.actions, height: 1)
            }
            .font(.own(.caption))
            .foregroundStyle(.secondary)
            ForEach(ReferenceCatalog.main) { entry in
                GenomeRow(entry: entry, reference: inFolder(entry), main: true) { Task { await load() } }
            }
        } header: {
            folderHeader
        } note: {
            MoreText("GRCh38 for health and microarray files, T2T-CHM13 for the Y and mtDNA.",
                     more: "GenACGT builds on these two: GRCh38 for health reports and the microarray files, T2T-CHM13 for the Y and mtDNA. Each comes from GenACGT’s mirror on Zenodo, else its official source, and is checked by MD5.")
        }
        Section {
            if others.isEmpty {
                Text("None. Put the genome a lab used in the folder, and GenACGT reads that lab’s CRAM and BAM with it.")
                    .foregroundStyle(.secondary)
            }
            ForEach(others) { row in
                GenomeRow(entry: row.entry, reference: row.reference, main: false) { Task { await load() } }
            }
        } header: {
            Heading("To Read a Lab’s CRAM or BAM")
        } note: {
            MoreText("A lab’s CRAM opens only with the genome it was made on.",
                     more: "A lab’s CRAM can’t be opened without the genome it was made on, and a lab’s BAM or CRAM on another build (37, say) is analysed with its own genome: mtDNA, health, exports. A BAM needs no genome to become FASTQ. Index one to build on it: Build CRAM then offers it.")
        }
        Section {
            Toggle("Offer to unload indexes a day after the last build", isOn: $freesIndexes)
                .onChange(of: freesIndexes) { IndexSpace.isOn = freesIndexes }
                .disabled(Store.isOverridden)
        } header: {
            Heading("Disk Space")
        } note: {
            MoreText("GenACGT asks first. An index of about 7 GB downloads again when a build needs it.",
                     more: "A day after the last build that used them, and when nothing else is going on, GenACGT asks to unload the indexes its mirror has (about 7 GB each): Unload, or Keep Them, which turns this off. An unloaded index downloads again by itself with the next build that needs it. Indexes built on this Mac and the genomes always stay.")
        }
        Section {
            IndexGuide()
        } header: {
            Heading("How Indexes Work")
        }
        YFullSettings()
        .task(id: folder?.path) { await load() }
        .onChange(of: model.runs.historyVersion) { Task { await load() } }
        .onChange(of: model.referenceDownloads.current) { Task { await load() } }
        .onChange(of: model.indexDownloads.installed) { Task { await load() } }
        .onChange(of: model.referencesTakenBack) { Task { await load() } }
    }

    /// The folder: its sign shows it in Finder, its path (right-click: Show in Finder), the room left, and Change Folder.
    private var folderHeader: some View {
        let exists = FileManager.default.fileExists(atPath: shownFolder.path)
        return HStack(spacing: Space.sm) {
            FinderButton(url: shownFolder, help: exists ? "Show the folder in Finder" : "The folder is made with the first download")
            Text((shownFolder.path as NSString).abbreviatingWithTildeInPath)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(shownFolder.path)
                .contextMenu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([shownFolder]) }
                        .disabled(!exists)
                }
            Spacer()
            if let target = model.referenceMoveTarget {
                ProgressView().controlSize(.small)
                Text("Moving to \((target.path as NSString).abbreviatingWithTildeInPath)…")
                    .font(.own(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help("The genomes and indexes are moving there; another disk takes as long as copying them")
            } else if usedBytes != nil || freeBytes != nil {
                Text([usedBytes.map { "\($0.formatted(.byteCount(style: .file))) used" },
                      freeBytes.map { "\($0.formatted(.byteCount(style: .file))) free" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.own(.caption)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize()
                    .help("The folder holds \((usedBytes ?? 0).formatted(.byteCount(style: .file))): every genome, its indexes, and anything else in it. Its disk has \((freeBytes ?? 0).formatted(.byteCount(style: .file))) free. A row’s … menu moves a genome or an index to the Trash.")
            }
            Button("Move…") { Task { await move() } }
                .disabled(model.referenceDownloads.isWorking || model.runs.isBusy || !exists || model.referenceMoveTarget != nil)
                .help(model.referenceDownloads.isWorking || model.runs.isBusy ? "Wait for the downloads and the run to end"
                      : "Move the folder and every file in it to another place, into GenACGT/Reference there")
            Button("Change Folder…") { Task { await change() } }
                .disabled(model.referenceDownloads.isWorking || model.referenceMoveTarget != nil)
                .help(model.referenceDownloads.isWorking ? "Wait for the downloads to end" : "Use another folder that holds reference genomes; nothing is moved")
        }
    }

    /// Move…: the folder's files go to GenACGT/Reference in the place chosen; a cloud's folder is asked about first.
    private func move() async {
        guard let chosen = await FolderPicker.choose(role: .reference, current: folder,
                                                     message: "Choose where the Reference Genome folder goes. Its files move into GenACGT/Reference there.") else { return }
        guard CloudFolder.confirmForReferences(chosen) else { return }
        let target = DatabaseLocation.place("Reference", in: chosen)
        let alert = NSAlert()
        alert.messageText = "Move the Reference Genome folder?"
        alert.informativeText = "Everything in \((shownFolder.path as NSString).abbreviatingWithTildeInPath) moves to \((target.path as NSString).abbreviatingWithTildeInPath): the genomes and indexes GenACGT downloaded, and yours. On the same disk it takes a moment; to another disk as long as copying them. GenACGT keeps track of it there, and Uninstall finds it too."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await model.moveReferenceFolder(to: target)
        await load()
    }

    /// Change Folder…: another folder that already holds genomes; a cloud's folder is asked about first.
    private func change() async {
        guard let chosen = await FolderPicker.choose(role: .reference, current: folder,
                                                     message: "Choose a folder that holds reference genomes. Nothing is moved.") else { return }
        guard CloudFolder.confirmForReferences(chosen) else { return }
        model.setSharedFolder(chosen, role: .reference)
    }

    private func load() async {
        loading = true
        let folder = shownFolder
        // A FASTA without its .fai takes GenACGT's kept copy first; every .fai here is kept (a few kB) for when it comes again.
        let own = FaiStore.ownFolder
        let read: @Sendable () -> [ReferenceStatus] = {
            let fastas = ReferenceGuardian.fastaFiles(in: folder)
            for fasta in fastas { FaiStore.place(beside: fasta, own: own); FaiStore.keep(beside: fasta, own: own) }
            return fastas.map(ReferenceGuardian.inspect)
        }
        var found = await Task.detached(operation: read).value
        // Every FASTA gets its .fai by itself (seconds), but not one still being downloaded or placed.
        let busy = Set(ReferenceCatalog.downloadable.filter { model.referenceDownloads.state($0)?.isActive == true }.map(\.fileName))
        if let samtools = model.tools.samtools {
            let missing = found.filter { !$0.hasFAI && !$0.isPlainGzip && !busy.contains($0.fasta.lastPathComponent) && !faiTried.contains($0.fasta.path) }
            for reference in missing {
                faiTried.insert(reference.fasta.path)
                await ReferenceDownloader.faidx(samtools, reference.fasta, keptIn: own)
            }
            if !missing.isEmpty { found = await Task.detached(operation: read).value }
        }
        let free = await Task.detached { Self.free(near: folder) }.value
        let used = await Task.detached { Self.size(of: folder) }.value
        // Another folder chosen while this one was read (a slow disk): its own read shows it.
        guard folder == shownFolder else { return }
        (references, freeBytes, usedBytes) = (found, free, used)
        loading = false
    }

    /// Every file in the folder and its subfolders (a download's or an index's work folder too), as the disk counts them.
    nonisolated private static func size(of folder: URL) -> Int64? {
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    /// The room left on the folder's disk; a folder not made yet is measured by the nearest one above it.
    nonisolated private static func free(near folder: URL) -> Int64? {
        var place = folder
        while !FileManager.default.fileExists(atPath: place.path), place.path != "/" { place = place.deletingLastPathComponent() }
        return (try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
}

/// A row of For Reading the Lab's Files: a FASTA in the folder, or a genome asked for that is not there yet.
private struct OtherGenome: Identifiable {
    let entry: ReferenceDownload?
    let reference: ReferenceStatus?
    var id: String { reference?.fasta.lastPathComponent ?? entry?.fileName ?? "" }
}

/// Widths of the reference table's columns at the right: each holds a size with its symbol ("↓ 4.08 GB").
private enum ReferenceColumns {
    static let cell: CGFloat = 84
    /// The row's … menu: Show in Finder, an index or the genome to the Trash.
    static let actions: CGFloat = 24
}

/// One genome: its build and short name (the full one in its help), then the genome itself and, for a main genome, its
/// minibwa and bwa indexes, each ✓ here, ↓ its size to download, ◷ to build here, or a ring while it comes. What is going
/// on is said in words under it: waiting, downloading with its speed and time left, unpacking, checking, or why it failed.
private struct GenomeRow: View {
    @Environment(AppModel.self) private var model
    /// The catalog's genome: its download and names. Nil for a FASTA the catalog does not list.
    let entry: ReferenceDownload?
    /// The FASTA in the folder, once it is there.
    let reference: ReferenceStatus?
    /// GRCh38 or T2T: its aligner indexes are shown. The others are only read.
    let main: Bool
    var changed: () -> Void = {}
    @State private var pendingTrash: (files: [URL], what: String)?

    private var downloadState: ReferenceDownloader.State? { entry.flatMap { model.referenceDownloads.state($0) } }
    private var downloading: Bool { downloadState?.isActive == true }
    /// In the folder, and not one still being placed there.
    private var present: ReferenceStatus? { downloading ? nil : reference }

    private var buildText: String {
        if let reference, reference.identity?.isHg19 == true { return "hg19" }
        if let title = reference?.assembly?.title { return title }
        return entry?.title ?? "Unknown build"
    }

    private var build: ReferenceBuild? { ReferenceBuild(text: buildText) }

    /// The name after the build's mark: hg38, CHM13 v2.0, hs37d5, else the file's name.
    private var shortName: String {
        let file = reference?.fasta.lastPathComponent ?? entry?.fileName ?? ""
        switch file {
        case "GCA_000001405.15_GRCh38_no_alt_analysis_set.fna": return "hg38"
        case "chm13v2.0.fa": return "CHM13 v2.0"
        default:
            // NCBI's long file names (GCA_000001405.15_GRCh38_full_plus_hs38d1_analysis_set) read by the list's title instead.
            let stem = (file as NSString).deletingPathExtension
            if stem.count > 22, let title = entry?.title ?? reference.flatMap({ KnownReferences.identify($0.contigs ?? [])?.title }) { return title }
            return stem
        }
    }

    /// Everything about it, for the help: the reference by its contigs or the catalog, the file, its size, its source.
    private var fullName: String {
        var parts: [String] = []
        if let reference, let known = KnownReferences.identify(reference.contigs ?? []) { parts.append(known.title) }
        else if let entry { parts.append(entry.title) }
        if let reference {
            parts.append("\(reference.fasta.lastPathComponent), \(InputScanner.size(reference.fasta).formatted(.byteCount(style: .file)))")
        } else if let entry {
            parts.append("\(entry.fileName), not downloaded")
        }
        if let entry { parts.append("From \(entry.source). \(entry.note)") }
        return parts.joined(separator: "\n")
    }

    private var isYours: Bool { reference.map { BuildSheet.origin($0.fasta) == "yours" } ?? false }

    /// A kit asked for this genome (a lab's file on its build, a CRAM made on it): yellow until it is here, like a main one.
    private var isAskedFor: Bool { entry.map { wanted in model.wantedReferences.contains { $0.id == wanted.id } } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                nameCell.frame(maxWidth: .infinity, alignment: .leading)
                genomeCell.frame(width: ReferenceColumns.cell)
                // Every genome in the folder can be indexed: the main ones need theirs; another one only when you build on it
                // (Build CRAM then offers it). One not here yet has nothing to index.
                indexCell("minibwa", .minibwa).frame(width: ReferenceColumns.cell)
                indexCell("bwa-mem4", .bwaMem).frame(width: ReferenceColumns.cell)
                actionsMenu.frame(width: ReferenceColumns.actions)
            }
            status
        }
        .confirmationDialog("Move \(said(pendingTrash?.what ?? "")) to the Trash?",
                            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }),
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                if let files = pendingTrash?.files { trash(files) }
                pendingTrash = nil
            }
        } message: {
            let files = pendingTrash?.files ?? []
            let bytes = files.map(InputScanner.size).reduce(0, +)
            Text("\(files.map(\.lastPathComponent).joined(separator: ", "))\n\nFrees \(bytes.formatted(.byteCount(style: .file))) once the Trash is emptied. Until then a download of them takes them back from the Trash instead.")
        }
    }

    private var nameCell: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Space.xs) {
                if let build { BuildTag(build: build) }
                Text(shortName).lineLimit(1).truncationMode(.middle)
                if isYours {
                    Label("Yours", systemImage: "person.crop.circle").font(.own(.caption)).foregroundStyle(.secondary)
                        .help("You put this FASTA in the Reference Genome folder; GenACGT did not download it.")
                }
            }
            // Whether it is here is the Genome column's (✓ its size, ↓ to download), not said again under the name.
        }
        .contentShape(Rectangle())
        .help(fullName)
        .contextMenu { actions }
    }

    /// The row's … button: the same items as a right-click on the name.
    @ViewBuilder
    private var actionsMenu: some View {
        if present == nil {
            Color.clear.frame(height: 1)
        } else {
            Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Show in Finder, or move an index or the genome to the Trash")
                .accessibilityLabel("Actions for \(shortName)")
        }
    }

    /// Show in Finder, each index here to the Trash, then the genome with every index. Not while a run may read them,
    /// nor an index still coming.
    @ViewBuilder
    private var actions: some View {
        if let present {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([present.fasta]) }
            Divider()
            ForEach([("minibwa", AlignerEngine.minibwa), ("bwa-mem4", .bwaMem)], id: \.0) { name, engine in
                let files = present.indexFiles(engine)
                if !files.isEmpty {
                    Button("Move the \(name) Index to Trash (\(bytes(files)))…") {
                        pendingTrash = (files, "the \(name) index of \(present.fasta.lastPathComponent)")
                    }
                    .disabled(model.runs.isBusy || model.indexDownloads.state(present.fasta, engine)?.isWorking == true)
                }
            }
            genomeTrashButton(present)
        }
    }

    /// The genome and its aligner indexes to the Trash (an index without its genome is no use). Its .fai, .gzi, and .dict
    /// stay: a few kB, and ready when the genome comes back.
    private func genomeTrashButton(_ present: ReferenceStatus) -> some View {
        let small = Set(present.indexFiles(nil).map(\.path) + [".dict"].flatMap { [present.fasta.deletingPathExtension().path + $0, present.fasta.path + $0] })
        let files = present.allFiles.filter { !small.contains($0.path) }
        return Button("Move the Genome and Its Indexes to Trash (\(bytes(files)))…") {
            pendingTrash = (files, "\(present.fasta.lastPathComponent) with its aligner indexes")
        }
        .disabled(model.runs.isBusy || [.minibwa, .bwaMem].contains { model.indexDownloads.state(present.fasta, $0)?.isWorking == true })
    }

    private func bytes(_ files: [URL]) -> String {
        files.map(InputScanner.size).reduce(0, +).formatted(.byteCount(style: .file))
    }

    /// The genome: ✓ its size when here, ↓ its download size, or Stop while it comes.
    @ViewBuilder
    private var genomeCell: some View {
        if let entry, downloading {
            Button { model.referenceDownloads.cancel(entry) } label: {
                Label("Stop", systemImage: "stop.circle").font(.own(.caption))
            }
            .buttonStyle(.borderless)
            .help("Stop this download")
        } else if let present {
            Label(InputScanner.size(present.fasta).formatted(.byteCount(style: .file)), systemImage: "checkmark.circle.fill")
                .font(.own(.caption)).monospacedDigit().foregroundStyle(.green)
                .help("\(present.fasta.lastPathComponent) is in the folder. Right-click to move it, with its indexes, to the Trash.")
                .contextMenu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([present.fasta]) }
                    Divider()
                    genomeTrashButton(present)
                }
        } else if let entry {
            Button { model.startReferenceDownload(entry) } label: {
                Label(entry.downloadBytes.formatted(.byteCount(style: .file)), systemImage: "arrow.down.circle.fill").font(.own(.caption)).monospacedDigit()
            }
            .buttonStyle(.borderless)
            .labelStyle(DownloadLabelStyle(isNeeded: main || isAskedFor))
            .help("Download \(entry.title): \(entry.downloadBytes.formatted(.byteCount(style: .file))), \(entry.diskBytes.formatted(.byteCount(style: .file))) once unpacked. Others wait in a queue.")
            .accessibilityLabel("Download \(entry.title)")
        }
    }

    /// The title of the run that builds this index here, while it runs.
    private func isBuilding(_ name: String) -> Bool {
        guard let present else { return false }
        return model.runs.active?.plan.title == "Build the \(name) index of \(present.fasta.lastPathComponent)"
    }

    /// An index: ✓ here; a ring while it downloads or builds (✕ stops a download); ↓ its size to download; ◷ to build it here.
    @ViewBuilder
    private func indexCell(_ name: String, _ engine: AlignerEngine) -> some View {
        let needed = isNeeded(engine)
        let optional = !needed
        if let present {
            let ready = engine == .minibwa ? present.hasMinibwaIndex : present.hasMem4Index
            if ready {
                Label(bytes(present.indexFiles(engine)), systemImage: "checkmark.circle.fill")
                    .font(.own(.caption)).monospacedDigit()
                    .foregroundStyle(.green)
                    .accessibilityLabel("\(name) index ready")
                    .help("\(name) index here, \(bytes(present.indexFiles(engine))). The row’s … menu, or a right-click, moves it to the Trash.")
                    .contextMenu {
                        Button("Move the \(name) Index to Trash…") {
                            pendingTrash = (present.indexFiles(engine), "the \(name) index of \(present.fasta.lastPathComponent)")
                        }
                        .disabled(model.runs.isBusy || present.indexFiles(engine).isEmpty)
                    }
            } else if let state = model.indexDownloads.state(present.fasta, engine) {
                HStack(spacing: Space.xs) {
                    if state.isWorking {
                        if case .downloading(let progress) = state, let fraction = progress?.fraction {
                            ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } else {
                        Button { start(engine) } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Try again")
                    }
                    Button { model.indexDownloads.cancel(present.fasta, engine) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(state.isWorking ? "Stop the download" : "Dismiss")
                        .accessibilityLabel(state.isWorking ? "Stop the download of the \(name) index" : "Dismiss")
                }
            } else if isBuilding(name) {
                ProgressView().controlSize(.small).help("Building the \(name) index here: the Run card shows how far, and stops it.")
            } else if let mirror = model.indexDownloads.entry(for: present, engine: engine), mirror.isPublished {
                Button { start(engine) } label: {
                    Label(mirror.bytes.formatted(.byteCount(style: .file)), systemImage: "arrow.down.circle.fill").font(.own(.caption)).monospacedDigit()
                }
                .buttonStyle(.borderless)
                .labelStyle(DownloadLabelStyle(isNeeded: needed))
                .help("Download the \(name) index: \(mirror.bytes.formatted(.byteCount(style: .file))), \(mirror.unpackedBytes.formatted(.byteCount(style: .file))) once unpacked. The genome is checked by MD5 first."
                      + (needed ? " Needed before the first build on it." : " Optional: only if you build on it with \(name)."))
                .accessibilityLabel("Download the \(name) index")
            } else if engine == .bwaMem, !BWAMem4.indexesHere(present.fasta) {
                // Made once by GenACGT for GRCh38 and T2T: no other genome has one, and minibwa builds on it.
                Text("—").foregroundStyle(.tertiary)
                    .help("GenACGT has no \(name) index for this genome: builds on it use minibwa.")
                    .accessibilityLabel("No \(name) index for this genome")
            } else {
                Button { model.indexReference(present, engine: engine) } label: {
                    Label("Build", systemImage: "clock").font(.own(.caption))
                }
                .buttonStyle(.borderless)
                .labelStyle(DownloadLabelStyle(isNeeded: needed))
                .disabled(model.runs.isBusy || present.isPlainGzip)
                .help("Not on GenACGT’s mirror: click to build the \(name) index here (\(engine == .minibwa ? IndexTime.minibwaText() : IndexTime.text(engine, memory: ProcessInfo.processInfo.physicalMemory, inBlocks: false))). Otherwise it is built before the first run that needs it."
                      + (optional ? " Optional: only if you build on it with \(name)." : " Needed before the first build on it."))
            }
        } else {
            Text("—").foregroundStyle(.tertiary).accessibilityLabel("No genome yet")
        }
    }

    /// What a main genome needs before its first build: minibwa (every build), and bwa-mem4 on T2T (the file YFull takes).
    /// Another genome needs nothing until you build on it.
    private func isNeeded(_ engine: AlignerEngine) -> Bool {
        guard main else { return false }
        return engine == .minibwa || build == .t2t
    }

    private func start(_ engine: AlignerEngine) {
        guard let present, let mirror = model.indexDownloads.entry(for: present, engine: engine) else { return }
        model.indexDownloads.start(mirror, for: present.fasta)
    }

    /// What is going on, in words, with a bar while something downloads.
    @ViewBuilder
    private var status: some View {
        if isAskedFor, present == nil, downloadState?.isActive != true {
            Label("Needed to read the open kit’s lab file, made on this genome.", systemImage: "exclamationmark.triangle")
                .warning(.caption)
        }
        if let entry, let state = downloadState {
            switch state {
            case .waiting:
                note("Waiting: it starts when the download before it ends.")
            case .choosing:
                working("Finding the fastest source: GenACGT’s mirror or \(entry.source)…")
            case .downloading(let fraction):
                DNAProgressBar(fraction)
                note("Downloading the genome \(percent(fraction))"
                     + (model.referenceDownloads.progress[entry.id].map { " · \($0.text)" } ?? "")
                     + (model.referenceDownloads.from[entry.id].map { " · from \($0)" } ?? "")
                     + sourceComparison(entry))
            case .unpacking:
                working("Unpacking the genome…")
            case .checking:
                working("Checking it is the genome expected (MD5)…")
            case .indexing:
                working("Making its .fai…")
            case .done:
                EmptyView()
            case .failed(let why):
                HStack(spacing: Space.sm) {
                    Label("Not downloaded: \(said(why))", systemImage: "exclamationmark.triangle")
                        .warning(.caption)
                    Button("Dismiss") { model.referenceDownloads.dismiss(entry) }.font(.own(.caption))
                }
            }
        }
        if let present {
            indexStatus("minibwa", .minibwa, present)
            indexStatus("bwa-mem4", .bwaMem, present)
            let lacking = [("minibwa", AlignerEngine.minibwa), ("bwa-mem4", .bwaMem)].filter { name, engine in
                isNeeded(engine) && !(engine == .minibwa ? present.hasMinibwaIndex : present.hasMem4Index)
                    && model.indexDownloads.state(present.fasta, engine) == nil && !isBuilding(name)
            }
            if !lacking.isEmpty {
                Label("Still needed before the first build: the \(lacking.map(\.0).formatted(.list(type: .and))) index.", systemImage: "exclamationmark.triangle")
                    .warning(.caption)
            }
            if main, build == .grch38, !present.hasMem4Index, model.indexDownloads.state(present.fasta, .bwaMem) == nil {
                note("bwa-mem4 index optional: GRCh38 builds use minibwa; bwa-mem4 only if you choose it for a build.")
            }
            if !present.hasFAI, !present.isPlainGzip {
                HStack(spacing: Space.sm) {
                    note("No .fai yet: every step reads the genome through it.")
                    Button("Make It") { model.indexReference(present, engine: nil) }
                        .font(.own(.caption))
                        .disabled(model.runs.isBusy)
                }
            }
            if present.isPlainGzip {
                note("Packed with plain gzip, which can’t be indexed: unpack it (double-click it in Finder).")
            }
        }
    }

    @ViewBuilder
    private func indexStatus(_ name: String, _ engine: AlignerEngine, _ present: ReferenceStatus) -> some View {
        switch model.indexDownloads.state(present.fasta, engine) {
        case .checking(let fraction)?:
            working("\(name) index: checking the genome first (MD5)" + (fraction.map { " \(percent($0))" } ?? "") + "…")
        case .downloading(let progress)?:
            if let fraction = progress?.fraction { DNAProgressBar(fraction) }
            note("\(name) index: downloading" + (progress?.fraction.map { " \(percent($0))" } ?? "")
                 + (progress.map { " · \($0.text)" } ?? "")
                 + (model.indexDownloads.rate(present.fasta, engine).map { " · \(Int64($0).formatted(.byteCount(style: .file)))/s" } ?? ""))
        case .unpacking?:
            working("\(name) index: unpacking and checking it…")
        case .failed(let why)?:
            Label("\(name) index not downloaded: \(said(why))", systemImage: "exclamationmark.triangle")
                .warning(.caption)
        case nil:
            let ready = engine == .minibwa ? present.hasMinibwaIndex : present.hasMem4Index
            if !ready, IndexSpace.isUnloaded(present.fasta, engine) {
                note("\(name) index unloaded to free the room: it downloads with the next build.")
            }
            if isBuilding(name) {
                working("Building the \(name) index here" + (model.runs.active?.progress.fraction.map { " · \(percent($0))" } ?? "") + ": the Run card shows how far, and stops it.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: Space.sm) {
            ProgressView().controlSize(.small)
            note(text)
        }
    }

    /// "(the faster now: 12 MB/s, the other 3 MB/s)" when both sources answered the check before the download.
    private func sourceComparison(_ entry: ReferenceDownload) -> String {
        guard let speeds = model.referenceDownloads.speeds[entry.id], speeds.count > 1,
              let chosen = model.referenceDownloads.from[entry.id], let mine = speeds[chosen] else { return "" }
        let others = speeds.filter { $0.key != chosen }.values.map { Int64($0).formatted(.byteCount(style: .file)) + "/s" }
        return " (faster now: \(Int64(mine).formatted(.byteCount(style: .file)))/s, the other \(others.joined(separator: ", ")))"
    }

    private func percent(_ fraction: Double) -> String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    private func trash(_ files: [URL]) {
        let failed = ReferenceTrash.trash(files)
        if !failed.isEmpty { model.errorMessage = "GenACGT couldn’t move \(failed.formatted(.list(type: .and))) to the Trash." }
        // The open kit reads its references again: a CRAM on this genome then says it waits for it.
        model.refreshWorkspace()
        changed()
    }
}

/// Temp's disk, said by how it is connected (read off the main thread): a USB disk sorts more slowly; a Thunderbolt NVMe one
/// may or may not (M1 Pro, 2TB on Thunderbolt: the internal disk's times; M5 Pro, a 4 TB Crucial P310 on Thunderbolt, QLC:
/// a whole kit's sort 30.5 min against 8.7 on the internal disk, 15 December 2026). The bus can't tell the two apart, and
/// the speed test's 1 GB fits in a QLC disk's cache, so a Thunderbolt Temp is said plainly, not called fast.
private struct TempDiskNote: View {
    let folder: URL
    @State private var link: DiskLink?

    var body: some View {
        Group {
            switch link {
            case .usb?, .other?:
                Label("Temp is on a USB disk: runs sort more slowly than on the internal one or a Thunderbolt disk.", systemImage: "exclamationmark.triangle")
                    .warning(.caption)
            case .thunderbolt?:
                Label("Temp is on a Thunderbolt disk. Many sort as fast as the internal disk, but a QLC SSD slows once its cache is full: a whole genome then sorts several times slower. The internal disk is the safe choice.", systemImage: "bolt.horizontal")
                    .font(.own(.caption)).foregroundStyle(.secondary)
            default: EmptyView()
            }
        }
        .task(id: folder.path) {
            let url = folder
            link = await Task.detached { DiskLink.of(url) }.value
        }
    }
}

/// A download or a build of an index: what the first build waits for has a warning's sign, the rest is grey.
private struct DownloadLabelStyle: LabelStyle {
    let isNeeded: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            if isNeeded {
                configuration.icon.modifier(WarningSign())
                configuration.title.foregroundStyle(.primary)
            } else {
                configuration.icon.foregroundStyle(.secondary)
                configuration.title.foregroundStyle(.secondary)
            }
        }
    }
}
