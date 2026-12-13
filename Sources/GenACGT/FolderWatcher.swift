import Foundation
import GenACGTKit

/// Tells when the files in a Source folder (or the Reference Genome folder) change: a file added, removed, or renamed
/// there or one folder down. A file still being copied is waited for: the change is reported once the sizes stop growing.
/// Hidden files are not looked at, so a download GenACGT keeps hidden until it is done is no change.
nonisolated enum FolderWatcher {
    /// One element per settled change. Ends when the task that reads it is cancelled.
    /// `results`: the folder is a kit's folder whose GenACGT-FASTQ, GenACGT-BAM… folders are what is watched (Results in
    /// the new layout, where Source and Results share the folder), not the lab's files beside them.
    static func changes(of folder: URL, results: Bool = false) -> AsyncStream<Void> {
        AsyncStream { continuation in
            let watcher = Watcher(folder: folder, results: results) { continuation.yield() }
            continuation.onTermination = { _ in watcher.stop() }
            watcher.start()
        }
    }

    /// Name and size of every file, two levels deep: equal twice in a row means a copy has finished.
    static func snapshot(_ folder: URL, results: Bool = false) -> [String: Int64] {
        var result: [String: Int64] = [:]
        for entry in results ? SourceEntry.list(folder, showResults: true, include: ResultsLayout.isPrefixedName) : SourceEntry.list(folder) {
            result[entry.url.path] = entry.size
            for child in entry.children { result[child.url.path] = child.size }
        }
        return result
    }

    nonisolated private final class Watcher: @unchecked Sendable {
        let folder: URL
        let results: Bool
        let changed: @Sendable () -> Void
        private var sources: [DispatchSourceFileSystemObject] = []
        private var pending: DispatchWorkItem?
        private var last: [String: Int64]
        private let queue = DispatchQueue(label: "GenACGT.FolderWatcher")

        init(folder: URL, results: Bool, changed: @escaping @Sendable () -> Void) {
            self.folder = folder
            self.results = results
            self.changed = changed
            self.last = FolderWatcher.snapshot(folder, results: results)
        }

        func start() { queue.async { self.arm() } }

        func stop() {
            queue.async {
                self.pending?.cancel()
                self.sources.forEach { $0.cancel() }
                self.sources = []
            }
        }

        /// Watches the folder and its subfolders (lanes often sit one level down).
        private func arm() {
            sources.forEach { $0.cancel() }
            sources = []
            let subfolders = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                              options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                // The kit's results beside its Source (GenACGT) are not Source: a run writing there is no change to it.
                .filter { !InputScanner.isWorkFolderName($0.lastPathComponent) }
                .filter { results ? ResultsLayout.isPrefixedName($0.lastPathComponent)
                                   : !InputScanner.isResultsFolderName($0.lastPathComponent) || InputScanner.isResultsFolderName(folder.lastPathComponent) }
            for url in [folder] + subfolders {
                let fd = open(url.path, O_EVTONLY)
                guard fd >= 0 else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: queue)
                source.setEventHandler { [weak self] in self?.schedule(after: 1.5) }
                source.setCancelHandler { close(fd) }
                source.resume()
                sources.append(source)
            }
        }

        /// Waits for quiet, then until the sizes stop changing (a copy in progress), then reports once.
        private func schedule(after seconds: Double) {
            pending?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let now = FolderWatcher.snapshot(self.folder, results: self.results)
                if now == self.last { return }
                // Still growing? Look again in a moment.
                let again = FolderWatcher.snapshot(self.folder, results: self.results)
                Thread.sleep(forTimeInterval: 2)
                if FolderWatcher.snapshot(self.folder, results: self.results) != again {
                    self.schedule(after: 2)
                    return
                }
                self.last = again
                self.arm()
                self.changed()
            }
            pending = item
            queue.asyncAfter(deadline: .now() + seconds, execute: item)
        }
    }
}
