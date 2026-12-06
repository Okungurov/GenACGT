import Foundation

/// Where in the genome a reader of a position-sorted BAM is, from the byte it has reached in the file (`OpenFiles.readPosition`)
/// and the BAM's index (.bai): the index's linear part gives, for every 16 kb window of each chromosome, the byte where its
/// reads begin. Read once per run (a 30x genome's .bai is about 9 MB). A CRAM, or a BAM with no .bai, has none.
public final class BAMReadPosition: @unchecked Sendable {
    /// The file's chromosomes, in the index's order (the header's @SQ order).
    public let contigs: [Contig]
    /// Per chromosome, the compressed byte where each 16 kb window's reads begin (0 for a window with none).
    private let windows: [[Int64]]
    /// Per chromosome, the first byte with reads on it (nil: none).
    private let starts: [Int64?]

    public static let windowSize = 16_384

    init(contigs: [Contig], windows: [[Int64]]) {
        self.contigs = contigs
        // Windows with no reads take the offset of the window before them, so the list only grows.
        var filled: [[Int64]] = []
        var starts: [Int64?] = []
        for list in windows {
            starts.append(list.first { $0 > 0 })
            var last: Int64 = 0
            filled.append(list.map { offset in last = max(last, offset); return last })
        }
        self.windows = filled
        self.starts = starts
    }

    /// The map of `bam`: its header's chromosomes and its index's windows; nil for a CRAM, an unsorted file, or no .bai.
    public static func load(_ bam: URL) -> BAMReadPosition? {
        guard !bam.isCRAM else { return nil }
        let candidates = [URL(fileURLWithPath: bam.path + ".bai"), bam.deletingPathExtension().appendingPathExtension("bai")]
            + [HaplogroupFinder.cachedIndex(for: bam)].compactMap { $0 }
        guard let index = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let indexData = try? Data(contentsOf: index, options: .mappedIfSafe),
              let windows = linearIndex(indexData),
              let handle = try? FileHandle(forReadingFrom: bam) else { return nil }
        defer { try? handle.close() }
        // The header: BGZF blocks inflated until the chromosome list is whole (a few MB at most, kit cards and @PG lines included).
        var size = 1 << 20
        while size <= 64 << 20 {
            try? handle.seek(toOffset: 0)
            let head = (try? handle.read(upToCount: size)) ?? Data()
            if let contigs = headerContigs(GzipPrefix.inflate(head, limit: 256 << 20)), contigs.count == windows.count {
                return BAMReadPosition(contigs: contigs, windows: windows)
            }
            if head.count < size { break }
            size *= 4
        }
        return nil
    }

    /// The chromosome (its index in `contigs`) and base a reader at compressed byte `offset` has reached; nil before the first read.
    public func locate(_ offset: Int64) -> (contig: Int, position: Int)? {
        guard let contig = starts.indices.last(where: { starts[$0].map { $0 <= offset } == true }) else { return nil }
        let list = windows[contig]
        // The last window whose reads begin at or before the reader.
        var low = 0, high = list.count - 1, found = 0
        while low <= high {
            let middle = (low + high) / 2
            if list[middle] <= offset { found = middle; low = middle + 1 } else { high = middle - 1 }
        }
        return (contig, min(contigs[contig].length, (found + 1) * Self.windowSize))
    }

    /// The genome as readers at `offsets` have read it: done up to the one furthest behind, being read from there to the one
    /// furthest ahead (parts reading the same file side by side keep close together).
    public func progress(_ offsets: [Int64], assembly: String? = nil) -> GenomeProgress? {
        Self.progress(contigs: contigs, points: offsets.compactMap(locate), assembly: assembly)
    }

    /// The strip for readers at `points` of a file of `contigs`: done up to the one furthest behind, being read up to the
    /// one furthest ahead. A point past the last chromosome (`contigs.count`) has read them all.
    static func progress(contigs: [Contig], points: [(contig: Int, position: Int)], assembly: String? = nil) -> GenomeProgress? {
        guard let behind = points.min(by: { ($0.contig, $0.position) < ($1.contig, $1.position) }),
              let ahead = points.max(by: { ($0.contig, $0.position) < ($1.contig, $1.position) }) else { return nil }
        var chromosomes: [GenomeProgress.Chromosome] = []
        for name in BuildDetector.primaryOrder {
            guard let index = contigs.firstIndex(where: { BuildDetector.canonical($0.name) == name }), contigs[index].length > 0 else { continue }
            let length = contigs[index].length
            func upTo(_ point: (contig: Int, position: Int)) -> Int {
                index < point.contig ? length : index == point.contig ? point.position : 0
            }
            let done = upTo(behind), reached = upTo(ahead)
            chromosomes.append(GenomeProgress.Chromosome(name: name, length: length, done: done > 0 ? [1...done] : [],
                                                         running: reached > done ? [(done + 1)...reached] : []))
        }
        return GenomeProgress(chromosomes: chromosomes, assembly: assembly)
    }

    /// The .bai's linear index: per reference, each 16 kb window's first virtual offset, as the compressed byte (offset >> 16).
    static func linearIndex(_ data: Data) -> [[Int64]]? {
        var at = 0
        func int32() -> Int32? {
            guard at + 4 <= data.count else { return nil }
            defer { at += 4 }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) }.littleEndian
        }
        func uint64() -> UInt64? {
            guard at + 8 <= data.count else { return nil }
            defer { at += 8 }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self) }.littleEndian
        }
        guard data.count >= 8, data.prefix(4) == Data("BAI\u{1}".utf8) else { return nil }
        at = 4
        guard let references = int32(), references >= 0 else { return nil }
        var result: [[Int64]] = []
        for _ in 0..<references {
            guard let bins = int32(), bins >= 0 else { return nil }
            for _ in 0..<bins {
                guard int32() != nil, let chunks = int32(), chunks >= 0 else { return nil }
                at += Int(chunks) * 16
                guard at <= data.count else { return nil }
            }
            guard let intervals = int32(), intervals >= 0 else { return nil }
            var list: [Int64] = []
            list.reserveCapacity(Int(intervals))
            for _ in 0..<intervals {
                guard let offset = uint64() else { return nil }
                list.append(Int64(offset >> 16))
            }
            result.append(list)
        }
        return result
    }

    /// The BAM header's chromosomes, from its binary list after the text; nil when the inflated part is too short.
    static func headerContigs(_ data: Data) -> [Contig]? {
        var at = 0
        func int32() -> Int? {
            guard at + 4 <= data.count else { return nil }
            defer { at += 4 }
            return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Int32.self) }.littleEndian)
        }
        guard data.count >= 12, data.prefix(4) == Data("BAM\u{1}".utf8) else { return nil }
        at = 4
        guard let text = int32(), text >= 0 else { return nil }
        at += text
        guard let count = int32(), count >= 0 else { return nil }
        var contigs: [Contig] = []
        for _ in 0..<count {
            guard let nameLength = int32(), nameLength > 0, at + nameLength <= data.count else { return nil }
            let name = String(decoding: data[(data.startIndex + at)..<(data.startIndex + at + nameLength - 1)], as: UTF8.self)
            at += nameLength
            guard let length = int32() else { return nil }
            contigs.append(Contig(name: name, length: length))
        }
        return contigs
    }
}

/// The map of a BAM, made the first time a probe asks (off the main thread, during the run) and kept for the rest of it.
final class BAMReadPositionOnce: @unchecked Sendable {
    private let bam: URL
    private let lock = NSLock()
    private var loaded = false
    private var map: BAMReadPosition?

    init(_ bam: URL) { self.bam = bam }

    var value: BAMReadPosition? {
        lock.lock()
        defer { lock.unlock() }
        if !loaded { map = BAMReadPosition.load(bam); loaded = true }
        return map
    }
}
