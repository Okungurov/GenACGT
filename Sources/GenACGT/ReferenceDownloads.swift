import AppKit
import GenACGTKit
import SwiftUI

/// How fast downloads came on this Mac lately (the last genome's or index's, start to end), for "~30 min" before one starts.
enum DownloadSpeed {
    static let key = "downloads.lastRate"
    /// Zenodo's speed measured from England on 24 November 2026, until this Mac has measured its own.
    static let assumed: Double = 2_000_000

    static var last: Double? {
        let rate = UserDefaults.standard.double(forKey: key)
        return rate > 0 ? rate : nil
    }

    static func note(bytes: Int64, since start: ContinuousClock.Instant) {
        let elapsed = ContinuousClock.now - start
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard !Store.isOverridden, bytes > 50_000_000, seconds > 1 else { return }
        UserDefaults.standard.set(Double(bytes) / seconds, forKey: key)
    }

    /// Seconds to download `bytes` at the last speed (else the assumed one).
    static func seconds(_ bytes: Int64) -> Double { Double(bytes) / (last ?? assumed) }

    /// "~30 min", "~1.5 h": as a build's time is written.
    static func text(_ bytes: Int64) -> String {
        let seconds = seconds(bytes)
        let minutes = Int((seconds / 60).rounded())
        return minutes < 90 ? "~\(max(1, (minutes + 4) / 5 * 5)) min" : String(format: "~%.1f h", seconds / 3600).replacingOccurrences(of: ".0 h", with: " h")
    }
}

/// Downloads reference genomes into a folder, one at a time from a queue, then unpacks each to a FASTA and makes its .fai.
/// Each comes from GenACGT's mirror first (the Zenodo record, `ReferenceDownload.mirror`) and from its own source when the
/// mirror fails or is not published yet; whichever it came from, the FASTA must have the MD5 the list gives (`fastaMD5`),
/// else it goes and the next place is tried. Settings › Genomes shows every state on the genome's own row.
@Observable
final class ReferenceDownloader {
    enum State: Equatable {
        case waiting
        /// Each source is tried for a moment, to start with the fastest.
        case choosing
        case downloading(Double)
        case unpacking
        case checking
        case indexing
        case done
        case failed(String)

        /// Waiting or on its way: the row shows its progress and Stop, not its Download.
        var isActive: Bool {
            switch self {
            case .waiting, .choosing, .downloading, .unpacking, .checking, .indexing: true
            case .done, .failed: false
            }
        }
    }

    /// How far a download has come: bytes, of how many, and how fast now.
    struct Progress: Equatable {
        var received: Int64
        var total: Int64
        /// Bytes a second, smoothed; nil until it is moving.
        var rate: Double?

        /// "120 MB of 873 MB · 4.2 MB/s · about 3 min left"
        var text: String {
            let style = ByteCountFormatStyle(style: .file)
            var text = "\(received.formatted(style)) of \(total.formatted(style))"
            if let rate, rate > 0 {
                text += " · \(Int64(rate).formatted(style))/s"
                let left = Double(max(0, total - received)) / rate
                text += " · " + Self.timeLeft(left)
            }
            return text
        }

        static func timeLeft(_ seconds: Double) -> String {
            if seconds < 60 { return "under a minute left" }
            let minutes = Int((seconds / 60).rounded())
            if minutes < 60 { return "about \(minutes) min left" }
            return "about \(minutes / 60) h \(minutes % 60) min left"
        }
    }

    private struct Job {
        let entry: ReferenceDownload
        let folder: URL
        let samtools: URL?
        let done: @MainActor () -> Void
    }

    private(set) var states: [String: State] = [:]
    /// Where each one is coming from now ("GenACGT’s mirror (Zenodo)", "NCBI").
    private(set) var from: [String: String] = [:]
    private(set) var progress: [String: Progress] = [:]
    /// How fast each source answered before the download chose one, bytes a second, by source name.
    private(set) var speeds: [String: [String: Double]] = [:]
    /// The one downloading now, by id; the rest wait in `queue`.
    private(set) var current: String?
    private var queue: [Job] = []
    @ObservationIgnored private var task: URLSessionDownloadTask?
    /// A download in pieces side by side (`ChunkedDownload`), while it goes.
    @ObservationIgnored private var pieces: Task<Bool, Error>?
    @ObservationIgnored private var lastSample: (bytes: Int64, time: ContinuousClock.Instant, rate: Double)?
    @ObservationIgnored private var cancelled = false

    var isWorking: Bool { current != nil || !queue.isEmpty }

    func state(_ entry: ReferenceDownload) -> State? { states[entry.id] }

    /// What the queue and the one downloading now still need on disk while unpacking (download and FASTA together).
    var bytesPending: Int64 {
        let ids = Set(queue.map(\.entry.id) + (current.map { [$0] } ?? []))
        return ReferenceCatalog.downloadable.filter { ids.contains($0.id) }.map { $0.downloadBytes + $0.diskBytes }.reduce(0, +)
    }

    typealias Place = (url: URL, packing: String, from: String)

    /// Where a download from `url` lands while it comes: .<fasta>.download for the mirror (as before), .<fasta>.source.download
    /// for the genome's own source, so the two packings' pieces never overwrite each other (13 December 2026, #11).
    static func part(_ entry: ReferenceDownload, url: URL, in folder: URL) -> URL {
        let own = entry.mirror != nil && url == entry.url
        return folder.appending(path: "." + entry.fileName + (own ? ".source" : "") + ".download")
    }

    /// The places it can come from: GenACGT's mirror (gzip) and the source as it packs it. `fastestFirst` orders them.
    static func places(_ entry: ReferenceDownload) -> [Place] {
        (entry.mirror.map { [($0, entry.mirrorPacking, "GenACGT’s mirror (Zenodo)")] } ?? []) + [(entry.url, entry.sourcePacking, entry.source)]
    }

    /// The places ordered by how fast each answers now: the first 2 MB of each, side by side, at most 8 seconds. One that
    /// fails comes last; with nothing measured the list stays as it is (the mirror first). Whichever is used, the FASTA is
    /// checked by MD5, so a faster source never means another genome.
    @concurrent
    static func fastestFirst(_ places: [Place]) async -> (places: [Place], rates: [String: Double]) {
        guard places.count > 1 else { return (places, [:]) }
        let rates = await withTaskGroup(of: (String, Double?).self) { group in
            for place in places {
                group.addTask { (place.from, await probe(place.url)) }
            }
            var rates: [String: Double] = [:]
            for await (from, rate) in group { if let rate { rates[from] = rate } }
            return rates
        }
        let ordered = places.enumerated().sorted { a, b in
            let ra = rates[a.element.from] ?? -1, rb = rates[b.element.from] ?? -1
            return ra != rb ? ra > rb : a.offset < b.offset
        }.map(\.element)
        return (ordered, rates)
    }

    /// Bytes a second over the first 2 MB of `url` (an HTTP range; a server that sends the whole file is cut off there).
    @concurrent
    private static func probe(_ url: URL) async -> Double? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("bytes=0-2097151", forHTTPHeaderField: "Range")
        let started = ContinuousClock.now
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            var count = 0
            for try await _ in bytes {
                count += 1
                if count >= 2_097_152 { break }
                if count % 65_536 == 0, ContinuousClock.now - started > .seconds(8) { break }
            }
            let elapsed = ContinuousClock.now - started
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            return count > 0 && seconds > 0 ? Double(count) / seconds : nil
        } catch {
            return nil
        }
    }

    /// Puts a genome in the queue; it starts at once when nothing else is downloading. `done` runs when its FASTA is in
    /// the folder (never when it fails or is stopped). A genome already waiting or on its way is not queued twice.
    func enqueue(_ entry: ReferenceDownload, into folder: URL, samtools: URL?, done: @escaping @MainActor () -> Void) {
        guard states[entry.id]?.isActive != true else { return }
        states[entry.id] = .waiting
        progress[entry.id] = nil
        queue.append(Job(entry: entry, folder: folder, samtools: samtools, done: done))
        runNext()
    }

    /// Stops this genome: the one downloading now is cancelled, a waiting one leaves the queue.
    func cancel(_ entry: ReferenceDownload) {
        if current == entry.id {
            cancelled = true
            task?.cancel()
            pieces?.cancel()
        } else {
            queue.removeAll { $0.entry.id == entry.id }
            states[entry.id] = nil
        }
    }

    /// Clears a failure, so the row offers its Download again.
    func dismiss(_ entry: ReferenceDownload) {
        if case .failed = states[entry.id] { states[entry.id] = nil }
    }

    private func runNext() {
        guard current == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        current = job.entry.id
        cancelled = false
        Task {
            await run(job)
            current = nil
            runNext()
        }
    }

    private func run(_ job: Job) async {
        let entry = job.entry.withMirror
        let fasta = job.folder.appending(path: entry.fileName)
        var failure: Error?
        var inPlace = false
        states[entry.id] = .choosing
        var (places, measured) = await Self.fastestFirst(Self.places(entry))
        speeds[entry.id] = measured
        // Pieces already in place from one of them (a download that failed or was quit): that one first, so a try again goes
        // on from them rather than from nothing at another (13 December 2026, #11: the mirror and the source pack the genome
        // differently, so their pieces can't be shared).
        // Each place keeps its own part file (`part(_:url:in:)`), so a mirror that stops answering and hands over to the source
        // leaves its pieces for the next try. The one with the most pieces in place goes first.
        let kept = places.map { place in ChunkedDownload.savedSource(Self.part(entry, url: place.url, in: job.folder)).flatMap { $0.url == place.url.absoluteString ? $0.pieces : nil } ?? 0 }
        if let most = kept.max(), most > 0, let index = kept.firstIndex(of: most), index > 0 {
            places.insert(places.remove(at: index), at: 0)
        }
        for place in places where !cancelled {
            do {
                from[entry.id] = place.from
                let got = try await download(entry, url: place.url, from: place.from, into: job.folder)
                states[entry.id] = .unpacking
                let part = try await Self.unpack(got, packing: place.packing, for: fasta)
                // Checked before it takes the name: a wrong genome never replaces a file already there.
                if let expected = entry.fastaMD5 {
                    states[entry.id] = .checking
                    guard await Self.md5(part) == expected else {
                        try? FileManager.default.removeItem(at: part)
                        throw DownloadError.differs(entry.fileName, place.from)
                    }
                }
                try? FileManager.default.removeItem(at: fasta)
                try FileManager.default.moveItem(at: part, to: fasta)
                if let expected = entry.fastaMD5 { FastaMD5.keep(fasta, expected) }
                inPlace = true
                failure = nil
                break
            } catch {
                failure = error
            }
        }
        progress[entry.id] = nil
        let parts = Self.places(entry).map { Self.part(entry, url: $0.url, in: job.folder) }
        // Stopped once the checked genome is in its place: it is whole, so it stays and is indexed and recorded as any other.
        if cancelled, !inPlace {
            for part in parts {
                try? FileManager.default.removeItem(at: part)
                try? FileManager.default.removeItem(at: ChunkedDownload.piecesFile(part))
            }
            states[entry.id] = nil
            return
        }
        if let failure {
            states[entry.id] = .failed(failure.localizedDescription)
            return
        }
        // In its place and checked: the record of the pieces it came in goes too (it stays until here, so a quit while it
        // unpacked goes on from the whole download).
        // The other place's pieces are of no more use either.
        for part in parts {
            try? FileManager.default.removeItem(at: ChunkedDownload.piecesFile(part))
            if FileManager.default.fileExists(atPath: part.path) { try? FileManager.default.removeItem(at: part) }
        }
        Housekeeping.recordDownload(fasta)
        // Every step reads the FASTA through its .fai: made here, in seconds, so it is never a step of its own.
        if let samtools = job.samtools {
            states[entry.id] = .indexing
            await Self.faidx(samtools, fasta, keptIn: FaiStore.ownFolder)
        }
        states[entry.id] = .done
        job.done()
    }

    private func download(_ entry: ReferenceDownload, url source: URL, from: String, into folder: URL) async throws -> URL {
        states[entry.id] = .downloading(0)
        let began = ContinuousClock.now
        let target = Self.part(entry, url: source, in: folder)
        // In pieces side by side when the server serves ranges (several times faster); else whole, below.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = entry.id
        lastSample = nil
        let inPieces = Task { [weak self] in try await ChunkedDownload.fetch(source, to: target) { got, total in
            Task { @MainActor in self?.pieceProgress(id, got, total) }
        } }
        pieces = inPieces
        defer { pieces = nil }
        if try await inPieces.value {
            DownloadSpeed.note(bytes: InputScanner.size(target), since: began)
            return target
        }
        // Stopped while the pieces found the server sends only the whole file: there is no task yet to cancel.
        guard !cancelled else { throw CancellationError() }
        let temp: URL = try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: source) { url, response, error in
                if let error { return continuation.resume(throwing: error) }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return continuation.resume(throwing: DownloadError.http(http.statusCode, from))
                }
                guard let url else { return continuation.resume(throwing: DownloadError.http(0, from)) }
                // The file is removed when this handler returns: move it first.
                let kept = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".download")
                do {
                    try FileManager.default.moveItem(at: url, to: kept)
                    continuation.resume(returning: kept)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            self.task = task
            task.resume()
            Task { [weak self] in
                // The speed: bytes since the last sample over the time since, smoothed so it does not jump with each chunk.
                var lastBytes: Int64 = 0, lastTime = ContinuousClock.now, rate: Double = 0
                while task.state == .running || task.state == .suspended {
                    let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : Int64(entry.downloadBytes)
                    let received = task.countOfBytesReceived
                    let now = ContinuousClock.now
                    let elapsed = now - lastTime
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    if seconds > 0 {
                        let instant = Double(received - lastBytes) / seconds
                        rate = rate == 0 ? instant : 0.3 * instant + 0.7 * rate
                        lastBytes = received
                        lastTime = now
                    }
                    self?.states[entry.id] = .downloading(min(1, Double(received) / Double(max(1, total))))
                    self?.progress[entry.id] = Progress(received: received, total: total, rate: rate > 0 ? rate : nil)
                    DownloadTempFiles.note()
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        // The chosen folder may not exist yet (the default Reference folder is made only when first used).
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        DownloadSpeed.note(bytes: InputScanner.size(target), since: began)
        return target
    }

    /// How far a download in pieces has come, and its speed, smoothed as the whole download's is.
    private func pieceProgress(_ id: String, _ got: Int64, _ total: Int64) {
        let now = ContinuousClock.now
        var rate = lastSample?.rate ?? 0
        if let last = lastSample {
            let elapsed = now - last.time
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            // Pieces side by side report within microseconds of each other: a speed over that is no speed (688 GB/s was shown).
            if seconds > 0.2 {
                let instant = Double(max(0, got - last.bytes)) / seconds
                rate = rate == 0 ? instant : 0.3 * instant + 0.7 * rate
                lastSample = (got, now, rate)
            }
        } else { lastSample = (got, now, 0) }
        states[id] = .downloading(min(1, Double(got) / Double(max(1, total))))
        progress[id] = Progress(received: got, total: total, rate: rate > 0 ? rate : nil)
    }

    /// The hidden folder a genome is taken out of its archive in, beside the references; a quit while it unpacks leaves it
    /// (1.5 GB on the M1, 25 November 2026), and the launch sweep removes it (`AppModel.sweepWorkFolders`).
    nonisolated static let untarPrefix = ".genacgt-untar-"

    /// The download made into a FASTA under its .part name: gzip unpacked, a plain FASTA moved, a tar archive's FASTA taken
    /// out; the download goes.
    @concurrent
    private static func unpack(_ got: URL, packing: String, for fasta: URL) async throws -> URL {
        defer { try? FileManager.default.removeItem(at: got) }
        try FileManager.default.createDirectory(at: fasta.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = URL(fileURLWithPath: fasta.path + ".part")
        try? FileManager.default.removeItem(at: part)
        if packing == "plain" {
            try FileManager.default.moveItem(at: got, to: part)
        } else if packing.hasPrefix("tar:") {
            let member = String(packing.dropFirst(4))
            let work = fasta.deletingLastPathComponent().appending(path: untarPrefix + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            // The mirror's xz on every core (`XZArchive`); the GDC's gzip by tar, which tells the packing itself.
            if XZArchive.isXZ(got) {
                do { try XZArchive.extract(got, into: work, members: [member]) } catch { throw DownloadError.unpack(got.lastPathComponent) }
            } else {
                guard run("/usr/bin/tar", ["-xf", got.path, "-C", work.path, member]) == 0 else { throw DownloadError.unpack(got.lastPathComponent) }
            }
            try FileManager.default.moveItem(at: work.appending(path: member), to: part)
        } else {
            FileManager.default.createFile(atPath: part.path, contents: nil)
            let out = try FileHandle(forWritingTo: part)
            defer { try? out.close() }
            // A BGZF genome on every core through libdeflate (`BGZF.decompress`); a plain gzip, one stream, through gzip as before
            // (libdeflate takes whole buffers: three gigabytes of genome would have to be held).
            let inBlocks: Bool
            do { inBlocks = try BGZF.decompress(got, into: out) } catch {
                try? FileManager.default.removeItem(at: part)
                throw DownloadError.unpack(got.lastPathComponent)
            }
            if !inBlocks, run("/usr/bin/gzip", ["-dc", got.path], stdout: out) != 0 {
                try? FileManager.default.removeItem(at: part)
                throw DownloadError.unpack(got.lastPathComponent)
            }
        }
        return part
    }

    /// The FASTA's .fai beside it: GenACGT's own copy when it has one that fits the file (`FaiStore`: at once), else
    /// samtools faidx (it reads the whole genome), whose result is then kept. A failure leaves none; the References tab
    /// offers to make it.
    @concurrent
    static func faidx(_ samtools: URL, _ fasta: URL, keptIn own: URL?) async {
        if FaiStore.place(beside: fasta, own: own) { return }
        _ = run(samtools.path, ["faidx", fasta.path])
        FaiStore.keep(beside: fasta, own: own)
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String], stdout: FileHandle? = nil) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = stdout ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The FASTA's MD5 (/sbin/md5: a 3 GB genome in seconds).
    @concurrent
    private static func md5(_ file: URL) async -> String? {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/md5")
        process.arguments = ["-q", file.path]
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum DownloadError: LocalizedError {
        case http(Int, String)
        case unpack(String)
        case differs(String, String)
        var errorDescription: String? {
            switch self {
            case .http(let code, let source): "\(source) answered \(code). Try again later."
            case .unpack(let name): "\(name) could not be unpacked. It may be incomplete; download it again."
            case .differs(let name, let source): "\(name) from \(source) is not the reference GenACGT expects (its MD5 differs): it was removed."
            }
        }
    }
}

/// A FASTA's MD5, once checked (a download's, an index's check): kept by path, size, and date, so the next index download
/// does not read the 3 GB again (on the M1 the check stood a minute at "checking the genome first").
@MainActor
enum FastaMD5 {
    static let key = "fasta.md5"

    private static func stamp(_ fasta: URL) -> String {
        let date = (try? fasta.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(InputScanner.size(fasta))|\(Int(date))"
    }

    static func keep(_ fasta: URL, _ md5: String) {
        guard !Store.isOverridden else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        all[fasta.standardizedFileURL.path] = stamp(fasta) + "|" + md5.lowercased()
        UserDefaults.standard.set(all, forKey: key)
    }

    /// The kept MD5 while the file is as it was (same size and date), else nil.
    static func known(_ fasta: URL) -> String? {
        guard let line = (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[fasta.standardizedFileURL.path] else { return nil }
        let parts = line.split(separator: "|").map(String.init)
        return parts.count == 3 && parts[0] + "|" + parts[1] == stamp(fasta) ? parts[2] : nil
    }
}

/// URLSession writes a download into the system's temporary folder (CFNetworkDownload_….tmp) and removes it when the
/// download ends; a GenACGT that quit mid-download left it there (on the M1 on 24 November 2026, four of 1–1.7 GB). The
/// folder is every app's, so only the files that appear while GenACGT downloads are noted, and the next launch removes
/// those left over that nothing wrote for an hour.
@MainActor
enum DownloadTempFiles {
    static let key = "downloads.tempFiles"
    private static var atLaunch: Set<String> = []
    private static var lastLook = Date.distantPast

    private static func current() -> [URL] {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("CFNetworkDownload_") && $0.hasSuffix(".tmp") }.map { folder.appending(path: $0) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// At launch: the files an earlier GenACGT noted and left, when nothing wrote them for an hour, go.
    static func sweepAtLaunch() {
        guard !Store.isOverridden else { return }
        let noted = UserDefaults.standard.stringArray(forKey: key) ?? []
        let folder = FileManager.default.temporaryDirectory
        for name in noted {
            let file = folder.appending(path: name)
            if FileManager.default.fileExists(atPath: file.path), Date.now.timeIntervalSince(modified(file)) > 3600 {
                try? FileManager.default.removeItem(at: file)
            }
        }
        UserDefaults.standard.set([String](), forKey: key)
        atLaunch = Set(current().map(\.lastPathComponent))
    }

    /// Uninstall: every file GenACGT noted goes now, whatever its age (the app is about to quit, its downloads with it).
    static func removeNoted() {
        guard !Store.isOverridden else { return }
        note(force: true)
        let folder = FileManager.default.temporaryDirectory
        for name in UserDefaults.standard.stringArray(forKey: key) ?? [] {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
        UserDefaults.standard.set([String](), forKey: key)
    }

    /// While a download goes: a file that appeared since launch and is being written is GenACGT's. At most every 10 s.
    static func note(force: Bool = false) {
        guard !Store.isOverridden, force || Date.now.timeIntervalSince(lastLook) > 10 else { return }
        lastLook = .now
        var noted = UserDefaults.standard.stringArray(forKey: key) ?? []
        for file in current() where !atLaunch.contains(file.lastPathComponent) && !noted.contains(file.lastPathComponent)
            && Date.now.timeIntervalSince(modified(file)) < 30 {
            noted.append(file.lastPathComponent)
        }
        UserDefaults.standard.set(noted, forKey: key)
    }
}
