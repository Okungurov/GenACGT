import Foundation
import GenACGTKit
import Synchronization

/// Downloads one big file in pieces side by side: Zenodo gives one connection about 2.75 MB/s, four together about
/// 6.5 MB/s, eight 7.4 MB/s (measured from England on 24 November 2026), and another person's line may be slower or faster.
/// So the number of connections is found as it goes: it starts where it ended last time for that server (2 the first
/// time), and one more is added while the whole speed grows by 15% or more, up to 8; the number found is kept per server
/// for the next download. Each piece is a 64 MB range written into its place in the target as it arrives (Kit `RangeDownload`:
/// no temporary file, since 5 December 2026); a piece that fails is fetched again, up to five times. A server that does not serve ranges, or a small
/// file, is left to the caller's whole download. The caller checks what comes (MD5, SHA-256) as before.
enum ChunkedDownload {
    static let pieceBytes: Int64 = 64 << 20
    static let firstParallel = 2
    static let mostParallel = 8
    static let attempts = 5

    /// Beside a download in pieces: the pieces already in place, so a download cut off by a quit goes on from there.
    static func piecesFile(_ target: URL) -> URL { target.appendingPathExtension("pieces") }

    private struct Saved: Codable {
        var url: String
        var total: Int64
        var done: [Int64]
    }

    /// The connections that served this host best last time (UserDefaults downloads.parallel).
    static func remembered(_ host: String) -> Int? {
        (UserDefaults.standard.dictionary(forKey: "downloads.parallel") as? [String: Int])?[host]
    }

    private static func remember(_ count: Int, for host: String) {
        var all = UserDefaults.standard.dictionary(forKey: "downloads.parallel") as? [String: Int] ?? [:]
        all[host] = count
        UserDefaults.standard.set(all, forKey: "downloads.parallel")
    }

    enum Failure: LocalizedError {
        case piece(Int64, Int)
        var errorDescription: String? {
            switch self {
            case .piece(let offset, let status):
                "A piece of the download (at \(offset.formatted(.byteCount(style: .file)))) did not come whole" + (status > 0 ? " (the server answered \(status))." : ".")
            }
        }
    }

    /// The file's size when the server serves byte ranges (a one-byte range answered 206 with its Content-Range), else nil.
    static func size(_ url: URL) async -> Int64? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        var answer: (Data, URLResponse)?
        while answer == nil {
            do { answer = try await URLSession.shared.data(for: request) } catch {
                // Not reached from here (no internet on a connected link): wait for it rather than give up the pieces.
                guard NetworkPath.cannotReach(error), (try? await NetworkPath.waitUntilReachable(url)) != nil else { return nil }
            }
        }
        guard let (_, response) = answer, let http = response as? HTTPURLResponse,
              http.statusCode == 206, let range = http.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }), total > 0 else { return nil }
        return total
    }

    /// Fetches `url` into `target` (made, or replaced). False when the server serves no ranges or the file is small: the
    /// caller then downloads it whole. `progress` hears the bytes in place and the total after each piece.
    static func fetch(_ url: URL, to target: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> Bool {
        guard let total = await size(url), total > 2 * pieceBytes else { return false }
        try await NetworkPath.mayFetch(bytes: total, what: url.lastPathComponent)
        // Pieces of the same file already in place (a download cut off by a quit) are kept; anything else starts afresh.
        let record = piecesFile(target)
        var done: Set<Int64> = []
        if let data = try? Data(contentsOf: record), let saved = try? JSONDecoder().decode(Saved.self, from: data),
           saved.url == url.absoluteString, saved.total == total, InputScanner.size(target) == total {
            done = Set(saved.done)
        } else {
            try? FileManager.default.removeItem(at: target)
            guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(total))
        let descriptor = handle.fileDescriptor
        let all = stride(from: Int64(0), to: total, by: Int(pieceBytes)).map { ($0, min($0 + pieceBytes, total) - 1) }
        let pieces = all.filter { !done.contains($0.0) }
        let save = { (done: Set<Int64>) in
            try? JSONEncoder().encode(Saved(url: url.absoluteString, total: total, done: done.sorted())).write(to: record, options: .atomic)
        }
        let host = url.host() ?? "server"
        var workers = min(mostParallel, max(1, remembered(host) ?? firstParallel))
        var received = all.filter { done.contains($0.0) }.map { $0.1 - $0.0 + 1 }.reduce(0, +)
        if received > 0 { progress(received, total) }
        try await withThrowingTaskGroup(of: (Int64, Int64).self) { group in
            var next = 0, running = 0
            func add() {
                let (first, last) = pieces[next]
                next += 1
                running += 1
                group.addTask { (first, try await piece(url, first, last, into: descriptor)) }
            }
            while running < workers, next < pieces.count { add() }
            // The speed over a window of as many pieces as there are connections, against the best one seen.
            var windowStart = ContinuousClock.now, windowBytes: Int64 = 0, windowPieces = 0, best: Double = 0
            while let (first, bytes) = try await group.next() {
                running -= 1
                received += bytes
                done.insert(first)
                save(done)
                progress(received, total)
                windowBytes += bytes
                windowPieces += 1
                if windowPieces >= workers {
                    let elapsed = ContinuousClock.now - windowStart
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    let rate = seconds > 0 ? Double(windowBytes) / seconds : 0
                    if rate > best * 1.15, workers < mostParallel {
                        workers += 1
                    } else if best > 0, rate < best * 0.85, workers > 1 {
                        // A line that can't take more: one connection fewer.
                        workers -= 1
                    }
                    best = max(best, rate)
                    windowStart = .now; windowBytes = 0; windowPieces = 0
                }
                while running < workers, next < pieces.count { add() }
            }
        }
        // A count found on a phone's hotspot says nothing of the next network.
        if !NetworkPath.isMetered { remember(workers, for: host) }
        // The record stays, every piece in it, until the caller has checked and unpacked the file and removes both: a quit
        // while it unpacks (a 4 GB index on the M1, 25 November 2026) then goes on from the whole file, not from nothing.
        return true
    }

    /// The address the pieces in place beside `target` came from, and how many there are (nil: none kept).
    static func savedSource(_ target: URL) -> (url: String, pieces: Int)? {
        guard let data = try? Data(contentsOf: piecesFile(target)), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              !saved.done.isEmpty else { return nil }
        return (saved.url, saved.done.count)
    }

    /// One range written into its place as it comes (tried again when it fails or comes short: the next try writes over it).
    /// A try that failed while this Mac had no network is not counted: the piece waits for the network and goes on (13 December
    /// 2026, #11: on a laptop a minute without Wi-Fi used up the five tries and failed a genome's download).
    private static func piece(_ url: URL, _ first: Int64, _ last: Int64, into descriptor: Int32) async throws -> Int64 {
        var status = 0
        var attempt = 0
        // The bytes of this piece already in place: a try cut off midway (a dropped connection) leaves them, and the next asks
        // only for the rest (13 December 2026, #11: a 64 MB piece is a minute on a phone's hotspot, and each drop cost every
        // piece under way from its start).
        let got = Mutex<Int64>(0)
        while attempt < attempts {
            try Task.checkCancellation()
            let start = got.withLock { $0 }
            do {
                _ = try await RangeDownload.fetch(url, first + start, last, into: descriptor, written: { bytes in
                    got.withLock { $0 = max($0, start + bytes) }
                })
                return last - first + 1
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                // Ours (the run stopped), or the task cancelled because the answer was not a range: the latter is tried again.
                if Task.isCancelled { throw CancellationError() }
                status = 0
            } catch RangeDownload.Failure.status(let code) {
                status = code
            } catch {
                status = 0
                if NetworkPath.cannotReach(error) {
                    try await NetworkPath.waitUntilReachable(url)
                    continue
                }
            }
            if !NetworkPath.isOnline {
                try await NetworkPath.waitUntilOnline()
                continue
            }
            // Bytes came this try: the connection held for a while, so the try is not counted against the piece.
            if got.withLock({ $0 }) > start { continue }
            attempt += 1
            try await Task.sleep(for: .seconds(Double(attempt) * 3))
        }
        throw Failure.piece(first, status)
    }
}
