import Foundation

/// A lab file's index kept in the database (file_results kind index), so the cache can go, or the file come back from cold
/// storage, and the index is not made again (minutes for a genome). samtools reads an index only from a file: the copy in
/// the database is unpacked into GenACGT's cache (`HaplogroupFinder.cachedIndexURL`) when that is empty. It is kept with
/// the file's date, and a changed file's copy is not used. A .bai of a 127 GB BAM is 9 MB, a .crai of a 1.8 GB CRAM 65 KB.
public extension HaplogroupFinder {
    static let keptIndexLimit = 64 << 20
    private static let keptThisLaunch = KeptSet()

    private final class KeptSet: @unchecked Sendable {
        private let lock = NSLock()
        private var paths = Set<String>()
        func insert(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return paths.insert(path).inserted }
    }

    private static func modified(_ file: URL) -> Int64 {
        Int64((try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0)
    }

    /// Puts the index made for a file into the database, once a launch. Not without a database (a unit test), not over 64 MB.
    static func keepIndex(_ index: URL, for file: URL) {
        guard FileResults.vault != nil, keptThisLaunch.insert(file.path + "|" + index.path),
              let data = try? Data(contentsOf: index), data.count <= keptIndexLimit, !data.isEmpty,
              let packed = Deflate.pack(data) else { return }
        var stamp = modified(file).bigEndian
        var out = Data(bytes: &stamp, count: 8)
        out.append(packed)
        if let have = FileResults.read("index", for: file), have == out { return }
        FileResults.write("index", out, for: file)
    }

    /// Unpacks the kept index into the cache when the file has none there and the copy is of this file as it is now.
    @discardableResult
    static func restoreIndex(for file: URL, to index: URL) -> Bool {
        guard FileResults.vault != nil, let kept = FileResults.read("index", for: file), kept.count > 8 else { return false }
        let stamp = kept.prefix(8).withUnsafeBytes { Int64(bigEndian: $0.loadUnaligned(as: Int64.self)) }
        guard stamp == modified(file), let data = Deflate.unpackKept(Data(kept.dropFirst(8))) else { return false }
        do {
            try FileManager.default.createDirectory(at: indexCache, withIntermediateDirectories: true)
            try data.write(to: index, options: .atomic)
            return true
        } catch { return false }
    }
}
