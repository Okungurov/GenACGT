import Foundation

/// How a BAM or CRAM is laid out for reading by region: sorted by position (from @HD SO), and indexed (an index
/// beside it, or the one GenACGT keeps in its cache, and not older than the file). Every region read (statistics,
/// haplogroups, microarray exports) needs both; Source, Results, and Source Health show them.
public struct AlignmentFileStatus: Sendable, Equatable {
    public enum Sort: Sendable, Equatable {
        /// SO:coordinate: what an index needs.
        case coordinate
        /// SO:queryname: read pairs together (FASTQ out of a BAM wants this), no index possible.
        case queryname
        /// SO:unsorted, or reads in aligner order.
        case unsorted
        /// No @HD SO: samtools reads it as unsorted, though the reads may be in order.
        case unknown
    }

    public enum Index: Sendable, Equatable {
        /// x.bam.bai, x.bai, x.cram.crai, x.bam.csi next to the file.
        case beside(URL)
        /// GenACGT's own, in ~/Library/Caches/com.genacgt.app/indexes (the lab's folder is never written to).
        case cached(URL)
        /// Beside the file but older than it: the file changed after it was indexed, and reads by region may miss reads.
        case stale(URL)
        case none
    }

    public var sort: Sort
    public var index: Index

    public init(sort: Sort, index: Index) {
        self.sort = sort
        self.index = index
    }

    /// From the header's sort order ("coordinate", "queryname", "unsorted", "unknown") and the files on disk.
    /// fits: whether an index older than the file describes it, read before (`fits(_:file:)`, off the main thread: it
    /// runs gzip); nil judges such an index by its date. Never reads an index itself, so a view may call it.
    public static func of(_ file: URL, sortOrder: String, fits: Bool? = nil) -> AlignmentFileStatus {
        let sort: Sort = switch sortOrder.lowercased() {
        case "coordinate": .coordinate
        case "queryname": .queryname
        case "unsorted": .unsorted
        default: .unknown
        }
        return AlignmentFileStatus(sort: sort, index: index(of: file, fits: fits))
    }

    /// Every index lying beside a file, in each naming labs and tools use (a BAM's x.bam.bai, x.bai, x.bam.csi; a CRAM's
    /// x.cram.crai, x.crai): what goes with the file when it goes, so no index is left behind for a file that is no longer
    /// there. Only names that can be this file's: x.bai beside x.cram is x.bam's, and stays.
    public static func indexes(beside file: URL) -> [URL] {
        let fm = FileManager.default
        let stem = file.deletingPathExtension().path
        let names: [String] = switch file.pathExtension.lowercased() {
        case "bam": [file.path + ".bai", file.path + ".csi", stem + ".bai"]
        case "cram": [file.path + ".crai", file.path + ".csi", stem + ".crai"]
        default: []
        }
        return names.map(URL.init(fileURLWithPath:)).filter { fm.fileExists(atPath: $0.path) }
    }

    /// The index beside a file that is older than it, if any: the one whose fit is worth reading (`fits`).
    public static func olderIndex(of file: URL) -> URL? {
        let fm = FileManager.default
        guard let beside = [file.path + ".bai", file.path + ".crai", file.path + ".csi", file.deletingPathExtension().path + ".bai"]
            .map(URL.init(fileURLWithPath:)).first(where: { fm.fileExists(atPath: $0.path) }),
              let fileDate = modified(file), let indexDate = modified(beside), indexDate < fileDate.addingTimeInterval(-60) else { return nil }
        return beside
    }

    /// The index samtools would use: one beside the file first, then GenACGT's cached one.
    public static func index(of file: URL, fits: Bool? = nil) -> Index {
        let fm = FileManager.default
        let beside = [file.path + ".bai", file.path + ".crai", file.path + ".csi", file.deletingPathExtension().path + ".bai"]
            .map(URL.init(fileURLWithPath:)).first { fm.fileExists(atPath: $0.path) }
        if let beside {
            // Older than the file is only a date: a download that fetched the small index first (tellmeGen's .crai, an hour
            // before its CRAM). What tells is whether the index reaches the file's end; by date only when that can't be read.
            if let fileDate = modified(file), let indexDate = modified(beside), indexDate < fileDate.addingTimeInterval(-60),
               fits != true { return .stale(beside) }
            return .beside(beside)
        }
        if let cached = HaplogroupFinder.cachedIndex(for: file) { return .cached(cached) }
        return .none
    }

    /// Whether an index describes this very file: how far into it the index reaches (a CRAM's containers, a BAM's last
    /// BGZF block) against its size. Nil for an index it can't read (.csi).
    public static func fits(_ index: URL, file: URL) -> Bool? {
        let size = Int64(InputScanner.size(file))
        guard size > 0 else { return nil }
        switch index.pathExtension.lowercased() {
        case "crai":
            // Gzipped text: sequence, start, span, container offset, slice offset, slice size.
            guard let text = Gzip.text(of: index) else { return nil }
            var reach: Int64 = 0
            for line in text.split(separator: "\n") {
                let f = line.split(separator: "\t")
                guard f.count >= 6, let c = Int64(f[3]), let o = Int64(f[4]), let l = Int64(f[5]) else { continue }
                reach = max(reach, c + o + l)
            }
            // The rest is CRAM's end-of-file container (38 bytes) and perhaps one container of unplaced reads.
            return reach > 0 && reach <= size && size - reach < 64 << 20
        case "bai":
            guard let reach = baiReach(index) else { return nil }
            // After the last indexed block come the reads that mapped nowhere (10 GB of a 72 GB Dante BAM), which no index
            // describes: an index of this file points inside it, over most of it; one of an older file points past its end.
            return reach <= size && reach > size / 2
        default:
            return nil
        }
    }

    /// The furthest file offset a BAI points to: the compressed part of its chunks' ends (virtual offset >> 16).
    static func baiReach(_ index: URL) -> Int64? {
        guard let data = try? Data(contentsOf: index, options: .mappedIfSafe), data.count >= 8, data.prefix(4) == Data("BAI\u{1}".utf8) else { return nil }
        var at = 4
        func int32() -> Int32? {
            guard at + 4 <= data.count else { return nil }
            defer { at += 4 }
            return data[data.startIndex + at ..< data.startIndex + at + 4].withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        }
        func uint64() -> UInt64? {
            guard at + 8 <= data.count else { return nil }
            defer { at += 8 }
            return data[data.startIndex + at ..< data.startIndex + at + 8].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        }
        guard let refs = int32(), refs >= 0 else { return nil }
        var reach: UInt64 = 0
        for _ in 0..<refs {
            guard let bins = int32() else { return nil }
            for _ in 0..<bins {
                guard int32() != nil, let chunks = int32() else { return nil }
                for _ in 0..<chunks {
                    guard uint64() != nil, let end = uint64() else { return nil }
                    reach = max(reach, end >> 16)
                }
            }
            guard let intervals = int32() else { return nil }
            at += Int(intervals) * 8
        }
        return Int64(reach)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    public var isSorted: Bool { sort == .coordinate }

    /// For Contents: "sorted · indexed", "sorted · indexed in GenACGT’s cache", "not sorted by position".
    public var text: String {
        [sortText, indexText].compactMap { $0 }.joined(separator: " · ")
    }

    public var sortText: String {
        switch sort {
        case .coordinate: "sorted"
        case .queryname: "sorted by read name, not position"
        case .unsorted: "not sorted"
        case .unknown: "sort order not stated"
        }
    }

    /// Nil where an index can't be (a file not sorted by position).
    public var indexText: String? {
        switch index {
        case .beside: "indexed"
        case .cached: "indexed in GenACGT’s cache"
        case .stale: "index older than the file"
        case .none: sort == .coordinate || sort == .unknown ? "no index" : nil
        }
    }
}

public extension HaplogroupFinder {
    /// The index GenACGT made in its cache for a file without one beside it, when it is there (named by the file's path,
    /// size, and date, so a changed file has none).
    static func cachedIndex(for file: URL) -> URL? {
        let index = cachedIndexURL(for: file)
        return FileManager.default.fileExists(atPath: index.path) ? index : nil
    }

    /// Where GenACGT's cached index of a file goes: named by its path, size, and date, so a changed file gets a new one.
    static func cachedIndexURL(for file: URL) -> URL {
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let stamp = "\(values?.fileSize ?? 0)-\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        let isCRAM = file.isCRAM
        return indexCache.appending(path: "\(file.deletingPathExtension().lastPathComponent)-\(stableHash(file.path))-\(stamp)." + (isCRAM ? "crai" : "bai"))
    }
}

public extension URL {
    /// A CRAM by its name: read only with the reference it was written against (samtools would fetch it otherwise).
    var isCRAM: Bool { pathExtension.lowercased() == "cram" }
}
