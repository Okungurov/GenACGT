import CryptoKit
import Foundation

/// Every BAM's and CRAM's index of a kit kept in the database (file_results kind index; 16 December 2026, the person's
/// rule: an index is made once), so the file can lose it (moved without it, back from cold storage, a copy from another
/// Mac, the cache cleared) and it is not made again (minutes for a genome). samtools reads an index only from a file: the
/// copy is unpacked beside the file, or into GenACGT's cache (`HaplogroupFinder.cachedIndexURL`) when its folder can't be
/// written. It is kept with the file's fingerprint (`indexFingerprint`: its size and the SHA-256 of its first 4 MB, which
/// hold the header with its @PG lines, and of its last 64 KB), read in a moment on any disk; a whole-file hash would cost
/// as much as the index itself. A copy kept before (the file's date) is still read. A .bai of a 30x BAM is 9 MB, 5 MB
/// packed; a .crai 0.1-1.7 MB. They go with the kit when it is deleted with its results, and at launch when no kit holds
/// the file (`SessionVault.removeOrphanIndexes`).
public extension HaplogroupFinder {
    static let keptIndexLimit = 64 << 20
    private static let keptThisLaunch = KeptSet()
    /// The kept copy's first bytes in the fingerprint form.
    private static let fingerprintMagic = Data("GIX2".utf8)

    private final class KeptSet: @unchecked Sendable {
        private let lock = NSLock()
        private var paths = Set<String>()
        func insert(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return paths.insert(path).inserted }
    }

    private static func modified(_ file: URL) -> Int64 {
        Int64((try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0)
    }

    /// The file's size and the SHA-256 of its first 4 MB and last 64 KB: 40 bytes that tell this file from another build.
    static func indexFingerprint(_ file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        var hasher = SHA256()
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: 4 << 20) else { return nil }
        hasher.update(data: head)
        let tail = UInt64(64 << 10)
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        guard let end = try? handle.readToEnd() else { return nil }
        hasher.update(data: end)
        var big = size.bigEndian
        var out = Data(bytes: &big, count: 8)
        out.append(contentsOf: hasher.finalize())
        return out
    }

    /// The index beside a BAM or CRAM that can be its own (`AlignmentFileStatus.indexes(beside:)`).
    static func indexBeside(_ file: URL) -> URL? { AlignmentFileStatus.indexes(beside: file).first }

    /// Puts a file's index into the database, once a launch. Not without a database (a unit test), not over 64 MB, not
    /// an index older than its file (it may not be this file's).
    static func keepIndex(_ index: URL, for file: URL) {
        guard FileResults.vault != nil, keptThisLaunch.insert(file.path + "|" + index.path),
              (try? index.resourceValues(forKeys: [.fileSizeKey]).fileSize).map({ $0 > 0 && $0 <= keptIndexLimit }) == true,
              let fingerprint = indexFingerprint(file) else { return }
        // Kept already for this file as it is: nothing read or packed again.
        if let have = FileResults.read("index", for: file), have.starts(with: fingerprintMagic + fingerprint) { return }
        guard let data = try? Data(contentsOf: index), let packed = Deflate.pack(data) else { return }
        FileResults.write("index", fingerprintMagic + fingerprint + packed, for: file)
    }

    /// Every index beside these files, kept (off the main thread: each file's fingerprint reads 4 MB).
    static func keepIndexes(of files: [URL]) {
        for file in files where ["bam", "cram"].contains(file.pathExtension.lowercased()) {
            if let index = indexBeside(file) { keepIndex(index, for: file) }
        }
    }

    /// Unpacks the kept index to `index` when the copy is of this file as it is now (its fingerprint, or before that
    /// its date).
    @discardableResult
    static func restoreIndex(for file: URL, to index: URL) -> Bool {
        guard FileResults.vault != nil, let kept = FileResults.read("index", for: file), kept.count > 8 else { return false }
        let packed: Data
        if kept.starts(with: fingerprintMagic) {
            let length = fingerprintMagic.count + 40
            guard kept.count > length, let fingerprint = indexFingerprint(file),
                  kept.subdata(in: kept.startIndex + fingerprintMagic.count ..< kept.startIndex + length) == fingerprint else { return false }
            packed = kept.subdata(in: kept.startIndex + length ..< kept.endIndex)
        } else {
            let stamp = kept.prefix(8).withUnsafeBytes { Int64(bigEndian: $0.loadUnaligned(as: Int64.self)) }
            guard stamp == modified(file) else { return false }
            packed = Data(kept.dropFirst(8))
        }
        guard let data = Deflate.unpackKept(packed) else { return false }
        do {
            try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: index, options: .atomic)
            // Newer than the file, as samtools expects of an index (an older one draws its warning).
            try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: index.path)
            return true
        } catch { return false }
    }

    /// The kept index put back beside the file (x.bam.bai, x.cram.crai), or into the cache when its folder can't be
    /// written: true when the file has an index now.
    static func restoreIndexBeside(_ file: URL) -> Bool {
        let beside = URL(fileURLWithPath: file.path + (file.isCRAM ? ".crai" : ".bai"))
        if FileManager.default.isWritableFile(atPath: file.deletingLastPathComponent().path), restoreIndex(for: file, to: beside) { return true }
        return restoreIndex(for: file, to: cachedIndexURL(for: file))
    }
}
