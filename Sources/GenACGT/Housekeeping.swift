import AppKit
import GenACGTKit

/// Cache cleanup and Self-Destruct.
enum Housekeeping {
    /// Temporary run folders (genacgt-*) left in Results and Scratch folders by
    /// cancelled or crashed runs, and the app's own caches. A run going works in these: the buttons that clear them wait for it.
    /// A cut-off build that can go on (`CarryOn`) is no cache: Make shows it; only an Uninstall takes it (`cutOffBuilds`).
    static func cacheItems(sessions: [WGSSession], referenceFolder: URL? = nil, indexDownloadGoing: Bool = false, referenceDownloadGoing: Bool = false, cutOffBuilds: Bool = false) -> [URL] {
        func isLeftover(_ item: URL) -> Bool { InputScanner.isWorkFolderName(item.lastPathComponent) && (cutOffBuilds || CarryOn.read(item) == nil) }
        var folders = Set<URL>()
        for session in sessions {
            for url in [session.resultsFolder?.url, session.kitResultsFolder, session.tempFolder] {
                if let url { folders.insert(url.standardizedFileURL) }
            }
        }
        var items: [URL] = []
        for folder in folders {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            items += entries.filter(isLeftover)
            // Partial outputs of runs that did not finish.
            items += entries.filter { $0.lastPathComponent.contains("_partial.") }
        }
        for folder in folders {
            // Run logs wait in Temp/.genacgt-logs while a run goes; what a crash left there is a leftover.
            let logs = folder.appending(path: ".genacgt-logs")
            if FileManager.default.fileExists(atPath: logs.path) { items.append(logs) }
        }
        // In the Reference Genome folders: the work folder of an index download that was cut off (up to 7 GB, hidden),
        // a reference download cut off while unpacking, and a genome's unpacking folder (.genacgt-untar-…). Never while an
        // index or a genome is being unpacked. Downloads a quit cut off (an index's .genacgt-download-<archive>, a genome's
        // .<fasta>.download, each with its .pieces: 4 GB of T2T's index stayed after an Uninstall on the M1, 26 November
        // 2026) go too, never while one goes.
        let referenceFolders = sessions.compactMap { $0.folders[.reference]?.url } + [referenceFolder].compactMap { $0 }
        for folder in Set(referenceFolders.map(\.standardizedFileURL)) {
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if !indexDownloadGoing { items += entries.filter { $0.lastPathComponent.hasPrefix(IndexInstaller.workPrefix) || $0.lastPathComponent.hasPrefix(".genacgt-download-") } }
            // A run's work folder, when Temp was short of room and it worked here (`roomForWork`).
            items += entries.filter(isLeftover)
            // And its log folder.
            items += entries.filter { $0.lastPathComponent == ".genacgt-logs" }
            if !referenceDownloadGoing {
                items += entries.filter { $0.lastPathComponent.hasPrefix(ReferenceDownloader.untarPrefix) }
                items += entries.filter { let name = $0.lastPathComponent; return name.hasPrefix(".") && (name.hasSuffix(".download") || name.hasSuffix(".download.pieces")) }
            }
            items += entries.filter { entry in ReferenceCatalog.downloadable.contains { $0.fileName + ".part" == entry.lastPathComponent } }
        }
        // The app's own caches, network storage, and temporary work (`AppFootprint.caches`); never with a test store.
        if !Store.isOverridden { items += footprint.caches }
        return items
    }

    static func size(of urls: [URL]) -> Int64 {
        urls.map(size).reduce(0, +)
    }

    nonisolated static func size(_ url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        guard isDirectory.boolValue else { return InputScanner.size(url) }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let file = enumerator?.nextObject() as? URL { total += InputScanner.size(file) }
        return total
    }

    @discardableResult
    static func clear(_ urls: [URL]) -> Int {
        urls.filter { (try? FileManager.default.removeItem(at: $0)) != nil }.count
    }

    /// What Self-Destruct removes: the session database, imported panels, caches, preferences, saved window state, and the
    /// app itself. Never a file of a kit: not the lab's, and not what GenACGT made from them.
    struct Targets {
        var appData: [URL]
        var app: URL?
    }

    /// The session database: GenACGTAllkitsinfo.sqlite with its WAL files, and the build and step times and speed test this
    /// Mac learned. Kept on Uninstall unless you choose otherwise, so a new install opens every session again.
    static var sessionDatabase: [URL] {
        [Store.url, URL(fileURLWithPath: Store.url.path + "-wal"), URL(fileURLWithPath: Store.url.path + "-shm"), RunController.localSpeedBook,
         RunController.localStepSpeeds, SpeedTest.localBook]
    }

    static var sessionDatabaseBytes: Int64 { size(of: sessionDatabase) }

    /// Every place GenACGT writes outside the kits' folders, on this Mac (Kit `AppFootprint`).
    static var footprint: AppFootprint {
        func userFolder(_ name: Int32) -> URL {
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            let length = confstr(name, &buffer, buffer.count)
            return length > 1 ? URL(fileURLWithPath: String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self), isDirectory: true) : FileManager.default.temporaryDirectory
        }
        return AppFootprint(home: .homeDirectory, bundleID: Bundle.main.bundleIdentifier ?? "com.genacgt.app", support: Store.supportFolder,
                            database: sessionDatabase, temp: userFolder(_CS_DARWIN_USER_TEMP_DIR), systemCache: userFolder(_CS_DARWIN_USER_CACHE_DIR))
    }

    static func selfDestructTargets(sessions: [WGSSession], referenceFolder: URL? = nil, keepSessions: Bool = false) -> Targets {
        var data: [URL]
        if Store.isOverridden {
            // Test store: its file, its WAL files, and its own support folder only.
            let kept = keepSessions ? Set(sessionDatabase.map { $0.standardizedFileURL.path }) : []
            let support = (try? FileManager.default.contentsOfDirectory(at: Store.supportFolder, includingPropertiesForKeys: nil)) ?? []
            data = (sessionDatabase.prefix(3) + support).filter { !kept.contains($0.standardizedFileURL.path) }
        } else {
            data = footprint.everything(keepDatabase: keepSessions)
        }
        data += cacheItems(sessions: sessions, referenceFolder: referenceFolder, cutOffBuilds: true)
        // Never the app itself while testing against a /tmp store.
        let app = Store.isOverridden ? nil : Bundle.main.bundleURL
        var seen = Set<String>()
        return Targets(appData: data.filter { FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.path).inserted }, app: app)
    }

    // MARK: Uninstall options

    /// The reference genomes GenACGT downloaded (ReferenceDownloader records each one here).
    static var downloadsFile: URL { Store.supportFolder.appending(path: "downloaded-references.json") }

    /// One genome GenACGT downloaded: where it was put, a bookmark that follows it when its folder is moved in Finder,
    /// and its name and size, which find it in the Reference folder when even the bookmark is lost (a copy to another disk).
    struct DownloadedReference: Codable, Equatable {
        var path: String
        var name: String
        var size: Int64
        var bookmark: Data?

        init(_ fasta: URL) {
            path = fasta.path
            name = fasta.lastPathComponent
            size = InputScanner.size(fasta)
            bookmark = try? fasta.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    static func recordDownload(_ fasta: URL) {
        var records = downloadRecords().filter { $0.path != fasta.path }
        records.append(DownloadedReference(fasta))
        writeDownloadRecords(records)
    }

    /// The list as written: records, or the paths alone of a list from before 24 November 2026.
    static func downloadRecords() -> [DownloadedReference] {
        guard let data = try? Data(contentsOf: downloadsFile) else { return [] }
        if let records = try? JSONDecoder().decode([DownloadedReference].self, from: data) { return records }
        let paths = (try? JSONDecoder().decode([String].self, from: data)) ?? []
        return paths.map { DownloadedReference(URL(fileURLWithPath: $0)) }
    }

    private static func writeDownloadRecords(_ records: [DownloadedReference]) {
        try? FileManager.default.createDirectory(at: Store.supportFolder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(records).write(to: downloadsFile, options: .atomic)
    }

    /// Downloaded FASTAs still on disk, wherever they are now: at their path, where their bookmark leads (the folder was
    /// moved in Finder, to Documents say), or by name and size in `folder` (the Reference folder now). References the
    /// person brought are never listed.
    static func downloadedReferences(in folder: URL? = nil) -> [URL] {
        let fm = FileManager.default
        let inFolder = folder.map { ReferenceGuardian.fastaFiles(in: $0) } ?? []
        var found: [URL] = []
        for record in downloadRecords() {
            let atPath = URL(fileURLWithPath: record.path)
            if fm.fileExists(atPath: atPath.path) { found.append(atPath); continue }
            var stale = false
            if let bookmark = record.bookmark,
               let moved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
               fm.fileExists(atPath: moved.path) {
                found.append(moved)
                continue
            }
            if let match = inFolder.first(where: { $0.lastPathComponent == record.name && (record.size == 0 || InputScanner.size($0) == record.size) }) {
                found.append(match)
            }
        }
        // A genome of GenACGT's mirror (Zenodo) in the folder is GenACGT's, record or not (the person's rule, 26 November 2026):
        // the list of downloads goes with the support folder, and an install made again then read GRCh38 and T2T as brought
        // by the person. Told by name and the size the shipped .fai gives; it can always be downloaded again.
        let mirrored = Set(ReferenceCatalog.downloadable.filter { $0.withMirror.mirror != nil }.map(\.fileName))
        found += inFolder.filter { mirrored.contains($0.lastPathComponent) && FaiStore.fitsShipped(name: $0.lastPathComponent, size: InputScanner.size($0)) }
        var seen = Set<String>()
        return found.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// Downloaded FASTAs no longer in their place (moved to the Trash from Settings › Genomes, which leaves their .fai,
    /// .gzi, and .dict: a few kB) whose small files are still beside where they were: `referenceFiles` then finds those
    /// files, so Uninstall leaves none of them.
    static func goneDownloadedReferences(in folder: URL? = nil) -> [URL] {
        let fm = FileManager.default
        var places = downloadRecords().map { URL(fileURLWithPath: $0.path) }
        if let folder {
            places += downloadRecords().map { folder.appending(path: $0.name) }
            // A mirrored genome's .fai with the genome gone counts too, record or not (hs37d5.fa.fai stayed on the M1 after
            // an install made again had lost the list).
            places += ReferenceCatalog.downloadable.filter { $0.withMirror.mirror != nil }.map { folder.appending(path: $0.fileName) }
        }
        var seen = Set<String>()
        return places.filter { fasta in
            !fm.fileExists(atPath: fasta.path) && !referenceFiles(fasta).isEmpty && seen.insert(fasta.standardizedFileURL.path).inserted
        }
    }

    /// Moves everything in the Reference Genome folder (downloaded FASTAs and indexes, the person's own, subfolders) into
    /// `new`, and points the list of downloaded references at the new paths. All or nothing: a failure moves what already
    /// went back. Returns how many entries moved; the old folder is removed when it is left empty.
    static func moveReferenceFolder(from old: URL, to new: URL) async throws -> Int {
        let count = try await Task.detached(priority: .userInitiated) { try moveReferenceFiles(from: old, to: new) }.value
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        // The list follows: the moved ones point at the new folder, with new bookmarks.
        let records = downloadRecords().map { record -> DownloadedReference in
            guard record.path.hasPrefix(oldPath + "/") else { return record }
            return DownloadedReference(URL(fileURLWithPath: newPath + String(record.path.dropFirst(oldPath.count))))
        }
        if !records.isEmpty { writeDownloadRecords(records) }
        return count
    }

    /// The moving itself, off the main thread: to another disk it is a copy of every genome and index.
    nonisolated private static func moveReferenceFiles(from old: URL, to new: URL) throws -> Int {
        let fm = FileManager.default
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        guard newPath != oldPath, !newPath.hasPrefix(oldPath + "/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        // The Finder's own notes on a folder are in both: they stopped the move, and none of them is a genome.
        let entries = try fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != ".DS_Store" }
        for entry in entries where fm.fileExists(atPath: new.appending(path: entry.lastPathComponent).path) {
            throw CocoaError(.fileWriteFileExists)
        }
        var moved: [(from: URL, to: URL)] = []
        do {
            for entry in entries {
                let target = new.appending(path: entry.lastPathComponent)
                try fm.moveItem(at: entry, to: target)
                moved.append((entry, target))
            }
        } catch {
            for item in moved.reversed() { try? fm.moveItem(at: item.to, to: item.from) }
            throw error
        }
        if (try? fm.contentsOfDirectory(atPath: oldPath))?.allSatisfy({ $0 == ".DS_Store" }) == true { try? fm.removeItem(atPath: oldPath) }
        return moved.count
    }

    /// A downloaded FASTA and every index GenACGT builds next to it.
    static func referenceFiles(_ fasta: URL) -> [URL] {
        let suffixes = ["", ".fai", ".gzi", ".amb", ".ann", ".bwt", ".pac", ".sa", ".0123", ".bwt.2bit.64", ".bwa4tsa16", ".mbw", ".l2b"]
        var files = suffixes.map { URL(fileURLWithPath: fasta.path + $0) }
        files.append(fasta.deletingPathExtension().appendingPathExtension("dict"))
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Deletes everything in `targets`, moves the app to the Trash, and quits. Quitting writes some of it again
    /// (window frames into the settings, the window state), so a sweeper started here removes those places once the
    /// app's process has ended (Kit `UninstallSweeper`), and has the system forget the settings and the privacy
    /// permissions. `tools/leftovers.sh` lists what is still there afterwards: nothing, on a clean uninstall.
    /// The removal runs off the main thread (15 GB of references took the window with it: it froze before quitting), the app
    /// is taken away by the sweeper once it has quit (never moved to the Trash: a cleaner that watches the Trash, such as
    /// Pearcleaner's Sentinel, opens at once and lists the person's genomes by their folder names), and then it quits.
    @MainActor
    static func selfDestruct(_ targets: Targets, deleteReferences: [URL] = [], keepDatabase: Bool = true, referenceFolder: URL? = nil) async {
        // Downloads still going stop with the app; their files in the system's temporary folder go first (13.6 GB were
        // left on the M1 on 24 November 2026).
        DownloadTempFiles.removeNoted()
        // Read on the main actor, used off it.
        let own = footprint
        let referenceFiles = deleteReferences.flatMap { Self.referenceFiles($0) }
        let appData = targets.appData
        let domains = Store.isOverridden ? [] : [own.bundleID, own.name]
        let pythonFolder = own.pythonBytecode.deletingLastPathComponent()
        let pythonStop = own.home.appending(path: "Library/Caches/com.apple.python", directoryHint: .isDirectory)
        let defaultReference = own.support.appending(path: "Reference", directoryHint: .isDirectory)
        // A Reference folder the person moved (Documents, another disk) goes too once its files are gone, with the GenACGT
        // folder Move… made round it; one the person chose with other files in it stays.
        let movedReference = referenceFolder.flatMap { $0.standardizedFileURL == defaultReference.standardizedFileURL ? nil : $0 }
        await Task.detached(priority: .userInitiated) {
            removeFiles(referenceFiles: referenceFiles, appData: appData, domains: domains,
                        pythonFolder: pythonFolder, pythonStop: pythonStop, support: own.support, referenceFolder: defaultReference)
            if let movedReference, !referenceFiles.isEmpty {
                let parent = movedReference.deletingLastPathComponent()
                EmptyFolders.prune(from: movedReference, upTo: parent.lastPathComponent == "GenACGT" ? parent.deletingLastPathComponent() : parent)
            }
        }.value
        finish(targets, keepDatabase: keepDatabase)
    }

    /// What takes time: references with their indexes, the settings, the support folder.
    nonisolated static func removeFiles(referenceFiles: [URL], appData: [URL], domains: [String],
                                        pythonFolder: URL, pythonStop: URL, support: URL, referenceFolder: URL) {
        for url in referenceFiles { try? FileManager.default.removeItem(at: url) }
        // Settings first through the system (cfprefsd would write its copy back), then the files.
        for id in domains { UserDefaults.standard.removePersistentDomain(forName: id) }
        if !domains.isEmpty { UserDefaults.standard.synchronize() }
        for url in appData { try? FileManager.default.removeItem(at: url) }
        // The folder GenACGT made for a database the person moved (Settings › Folders › Database), once it is empty.
        for folder in Set(appData.map { $0.deletingLastPathComponent() }) where folder.lastPathComponent == DatabaseLocation.folderName || folder.lastPathComponent == DatabaseLocation.earlierFolderName {
            EmptyFolders.prune(from: folder, upTo: folder.deletingLastPathComponent())
        }
        // The folders the compiled Python modules leave empty, under Caches/com.apple.python and no higher.
        EmptyFolders.prune(from: pythonFolder, upTo: pythonStop)
        // The Reference folder and the support folder go only when nothing is left in them: a kept reference or database stays.
        EmptyFolders.prune(from: referenceFolder, upTo: support)
        EmptyFolders.prune(from: support, upTo: support.deletingLastPathComponent())
    }

    /// The sweeper (it waits for the app to end, then forgets the settings and permissions, and removes what quitting
    /// writes again, and the app itself), the sheets closed, and the quit.
    @MainActor
    static func finish(_ targets: Targets, keepDatabase: Bool) {
        let own = footprint
        if !Store.isOverridden {
            try? UninstallSweeper.process(appPID: ProcessInfo.processInfo.processIdentifier, domains: [own.bundleID, own.name],
                                          paths: own.afterQuit(keepDatabase: keepDatabase), footprint: own, bundle: targets.app,
                                          homebrew: HomebrewInstall.detect()).run()
        }
        // Leave at once. Closing the sheets first made the window go and come back (SwiftUI shows a sheet again while its
        // flag is still set), and a normal quit put itself off while a sheet was open (an M1, 20 November 2026). The
        // sweeper waits for this process to end, then removes what is left and the app.
        exit(0)
    }
}
