import GenACGTKit
import SwiftUI

/// Downloads an aligner index GenACGT's list offers for a FASTA (Kit `IndexCatalog`) in place of building it: the
/// FASTA is checked against the list by MD5, the archive fetched (it survives a dropped connection:
/// `RetryingDownload`), checked by SHA-256, unpacked, and its files put beside the FASTA (`IndexInstaller`). Any
/// check that fails leaves the folder as it was, and the index can be built here as before.
@Observable
final class IndexDownloader {
    enum State: Equatable {
        /// The FASTA is read for its MD5 before anything is fetched: how far, once it is known.
        case checking(Double?)
        case downloading(RetryingDownload.Progress?)
        case unpacking
        case failed(String)

        var isWorking: Bool { if case .failed = self { false } else { true } }
    }

    /// By `key(_:_:)`: a FASTA's path and the aligner.
    private(set) var states: [String: State] = [:]
    /// Counts the indexes installed, for views that list references to look again.
    private(set) var installed = 0
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// What waits on each download, told when it ends: a build that asked while the download was already going (started
    /// again at launch) waits for it too (25 November 2026, M1: GRCh38's index came and the build never started).
    @ObservationIgnored private var waiters: [String: [(Outcome) -> Void]] = [:]
    /// Each download's speed now, bytes a second, smoothed; by `key(_:_:)`.
    private(set) var rates: [String: Double] = [:]
    @ObservationIgnored private var lastSample: [String: (bytes: Int64, time: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var loaded: IndexCatalog?
    /// The app's bundled data folder, set once by the model.
    @ObservationIgnored var bundledData: URL?
    /// A test's list in place of the bundled one.
    @ObservationIgnored var override: IndexCatalog? { didSet { loaded = nil } }

    var catalog: IndexCatalog {
        if let loaded { return loaded }
        let catalog = override ?? IndexCatalog.load(from: bundledData?.appending(path: "indexes/catalog.json"), published: false)
        loaded = catalog
        return catalog
    }

    var isWorking: Bool { states.values.contains(where: \.isWorking) }

    static func key(_ fasta: URL, _ engine: AlignerEngine) -> String { fasta.path + "|" + engine.rawValue }

    func state(_ fasta: URL, _ engine: AlignerEngine) -> State? { states[Self.key(fasta, engine)] }

    /// The index the list offers for this reference and aligner; nil when it has none, or the FASTA is packed.
    func entry(for reference: ReferenceStatus, engine: AlignerEngine) -> IndexCatalog.Entry? {
        guard reference.compression == .none else { return nil }
        return catalog.entry(forFastaOfSize: InputScanner.size(reference.fasta), engine: engine)
    }

    /// One line per step of an index download, in ~/Library/Logs/GenACGT/index-download.log (the unified log does not keep it).
    static func trace(_ line: String) {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/GenACGT", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "index-download.log")
        let text = "\(Date.now.formatted(.iso8601)) \(line)\n"
        if let data = text.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: file) {
                _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data); try? handle.close()
            } else {
                try? data.write(to: file)
            }
        }
    }

    /// How a download ended, for what waits on it: a build goes on when it is installed, builds the index itself when it
    /// failed, and waits for the person when they stopped it (it started the download again before: a loop).
    enum Outcome { case installed, failed, stopped }

    func start(_ entry: IndexCatalog.Entry, for fasta: URL, finished: @escaping (Outcome) -> Void = { _ in }) {
        Self.trace("start requested: \(entry.url.lastPathComponent) for \(fasta.lastPathComponent)")
        guard entry.isPublished else { Self.trace("not published, nothing started"); return }
        guard let engine = entry.alignerEngine else { return }
        let key = Self.key(fasta, engine)
        guard states[key]?.isWorking != true else {
            Self.trace("already downloading: the caller waits for it")
            waiters[key, default: []].append(finished)
            return
        }
        // Moved to the Trash from Settings › References, the same files of the same sizes: taken back, nothing downloaded.
        ReferenceTrash.restore(beside: fasta, genome: false, parts: ReferenceTrash.indexParts(engine), sizes: entry.files)
        let fiveFiles = [".amb", ".ann", ".bwt", ".pac", ".sa"].allSatisfy { FileManager.default.fileExists(atPath: fasta.path + $0) }
        let back = engine == .minibwa ? [".mbw", ".l2b"].allSatisfy { FileManager.default.fileExists(atPath: fasta.path + $0) } : fiveFiles
        if back {
            Self.trace("index \(entry.url.lastPathComponent): taken back from the Trash")
            installed += 1
            finished(.installed)
            return
        }
        states[key] = .checking(nil)
        waiters[key, default: []].append(finished)
        Self.trace("index \(entry.url.lastPathComponent) for \(fasta.lastPathComponent): checking the FASTA")
        tasks[key] = Task {
            var outcome = Outcome.installed
            var downloaded = false
            // Where a download in pieces lands: beside the FASTA, hidden. Stopped or done, the pieces go; a download that
            // failed before it was whole keeps them, as a quit does, so Download again goes on from them (13 December 2026,
            // #11: minibwa's GRCh38 index is 4.1 GB, and a network gone for a minute threw all of it away).
            let partial = fasta.deletingLastPathComponent().appending(path: ".genacgt-download-" + entry.url.lastPathComponent)
            defer {
                if !(outcome == .failed && !downloaded) {
                    try? FileManager.default.removeItem(at: partial)
                    try? FileManager.default.removeItem(at: ChunkedDownload.piecesFile(partial))
                }
            }
            do {
                let folder = fasta.deletingLastPathComponent()
                // The archive lands in the system's temporary folder, the index beside the FASTA.
                if let free = DiskRoom.free(at: folder), free < entry.unpackedBytes {
                    throw IndexInstallError.noRoom(needs: entry.unpackedBytes, free: free)
                }
                // The genome's MD5 checked before (its download, an earlier index) is not read again.
                if let kept = FastaMD5.known(fasta), InputScanner.size(fasta) == entry.fastaBytes {
                    guard kept == entry.fastaMD5.lowercased() else { throw IndexInstallError.otherFasta(fasta.lastPathComponent) }
                } else {
                    guard try await Self.matches(fasta, entry, progress: { fraction in
                        Task { @MainActor in if case .checking = self.states[key] { self.states[key] = .checking(fraction) } }
                    }) else { throw IndexInstallError.otherFasta(fasta.lastPathComponent) }
                    FastaMD5.keep(fasta, entry.fastaMD5)
                }
                Self.trace("index \(entry.url.lastPathComponent): the FASTA matches, downloading")
                states[key] = .downloading(nil)
                let began = ContinuousClock.now
                // In pieces side by side when the server serves ranges (several times faster); else whole, as before.
                let inPieces = try await ChunkedDownload.fetch(entry.url, to: partial) { got, total in
                    Task { @MainActor in
                        self.states[key] = .downloading(RetryingDownload.Progress(received: got, total: total, attempt: 1))
                        self.sample(key, got)
                    }
                }
                let archive = inPieces ? partial : try await RetryingDownload.fetch(entry.url, from: entry.url.host() ?? "The server", what: entry.url.lastPathComponent) { progress in
                    self.states[key] = .downloading(progress)
                    self.sample(key, progress.received)
                }
                downloaded = true
                rates[key] = nil; lastSample[key] = nil
                DownloadSpeed.note(bytes: InputScanner.size(archive), since: began)
                defer { try? FileManager.default.removeItem(at: archive) }
                states[key] = .unpacking
                try await Self.install(archive, entry, fasta)
                // bwa's .pac, .ann, and .amb are made from the genome here, in seconds, byte for byte the archive's of
                // version 1 (an archive of version 2 holds .bwt and .sa only, 22% smaller).
                if engine == .bwaMem, !FileManager.default.fileExists(atPath: fasta.path + ".pac") {
                    guard let bwa = bundledData?.appending(path: "bin/bwa"), await Self.fa2pac(bwa, fasta) else {
                        throw IndexInstallError.damaged(entry.url.lastPathComponent)
                    }
                }
                states[key] = nil
                installed += 1
                IndexSpace.noteUse(fasta, engine)
            } catch is CancellationError {
                Self.trace("index \(entry.url.lastPathComponent): stopped")
                states[key] = nil
                outcome = .stopped
            } catch let error as URLError where error.code == .cancelled {
                Self.trace("index \(entry.url.lastPathComponent): stopped")
                states[key] = nil
                outcome = .stopped
            } catch {
                outcome = .failed
                Self.trace("index \(entry.url.lastPathComponent) failed: \(error.localizedDescription)")
                states[key] = .failed(error.localizedDescription)
            }
            if outcome == .installed { Self.trace("index \(entry.url.lastPathComponent): installed") }
            tasks[key] = nil
            let waiting = waiters.removeValue(forKey: key) ?? []
            for waiter in waiting { waiter(outcome) }
        }
    }

    /// The speed from the bytes received since the last report, smoothed so it does not jump with each chunk.
    private func sample(_ key: String, _ bytes: Int64) {
        let now = ContinuousClock.now
        guard let last = lastSample[key] else { lastSample[key] = (bytes, now); return }
        let elapsed = now - last.time
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0.2 else { return }
        let instant = Double(max(0, bytes - last.bytes)) / seconds
        rates[key] = rates[key].map { 0.3 * instant + 0.7 * $0 } ?? instant
        lastSample[key] = (bytes, now)
    }

    func rate(_ fasta: URL, _ engine: AlignerEngine) -> Double? { rates[Self.key(fasta, engine)] }

    func cancel(_ fasta: URL, _ engine: AlignerEngine) {
        let key = Self.key(fasta, engine)
        tasks[key]?.cancel()
        if case .failed = states[key] { states[key] = nil }
    }

    @concurrent
    private static func matches(_ fasta: URL, _ entry: IndexCatalog.Entry, progress: @escaping @Sendable (Double) -> Void) async throws -> Bool {
        try await IndexInstaller.matches(fasta, entry, progress: progress)
    }

    /// `bwa fa2pac -f <fasta> <fasta>`: the .pac, .ann, and .amb beside the FASTA.
    @concurrent
    private static func fa2pac(_ bwa: URL, _ fasta: URL) async -> Bool {
        let process = Process()
        process.executableURL = bwa
        process.arguments = ["fa2pac", "-f", fasta.path, fasta.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0 && ["pac", "ann", "amb"].allSatisfy { FileManager.default.fileExists(atPath: fasta.path + "." + $0) }
    }

    @concurrent
    private static func install(_ archive: URL, _ entry: IndexCatalog.Entry, _ fasta: URL) async throws {
        try IndexInstaller.install(archive: archive, entry: entry, beside: fasta)
    }
}
