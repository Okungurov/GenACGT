import Foundation

/// Where in the genome a reader of a position-sorted BAM is when the file has no index yet: the BGZF block at the byte the
/// reader has reached is inflated and the first whole record in it read (its chromosome and position). What a build's
/// markdup, Index, and flagstat steps read is such a file: written by the sort a moment before, its .bai made only after
/// (26 November 2026: the genome strip for every step that goes along the genome, not only the exports and FASTQ).
public final class SortedBAMPosition: @unchecked Sendable {
    public let contigs: [Contig]
    private let url: URL

    init(url: URL, contigs: [Contig]) {
        self.url = url
        self.contigs = contigs
    }

    /// The file's chromosomes from its header; nil for a CRAM or a file whose header can't be read.
    public static func load(_ bam: URL) -> SortedBAMPosition? {
        guard !bam.isCRAM, let handle = try? FileHandle(forReadingFrom: bam) else { return nil }
        defer { try? handle.close() }
        var size = 1 << 20
        while size <= 64 << 20 {
            try? handle.seek(toOffset: 0)
            let head = (try? handle.read(upToCount: size)) ?? Data()
            if let contigs = BAMReadPosition.headerContigs(GzipPrefix.inflate(head, limit: 256 << 20)), !contigs.isEmpty {
                return SortedBAMPosition(url: bam, contigs: contigs)
            }
            if head.count < size { break }
            size *= 4
        }
        return nil
    }

    /// The chromosome (its index in `contigs`) and base of the first record at or after compressed byte `offset`; past the
    /// last chromosome (`contigs.count`, 0) where the reads that mapped nowhere begin; nil when no record can be read there.
    public func locate(_ offset: Int64) -> (contig: Int, position: Int)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(max(0, offset)))
        // A BGZF block is 64 kB at most: three of them hold a whole record after the first block start.
        guard let data = try? handle.read(upToCount: 3 << 16), let start = Self.blockStart(in: data) else { return nil }
        let inflated = GzipPrefix.inflate(data.suffix(from: data.startIndex + start), limit: 1 << 20)
        guard let record = Self.firstRecord(in: inflated, references: contigs.count) else { return nil }
        if record.refID < 0 { return (contigs.count, 0) }
        return (record.refID, min(contigs[record.refID].length, max(0, record.pos)))
    }

    /// The genome as readers at `offsets` have read it (`BAMReadPosition.progress`'s rule).
    public func progress(_ offsets: [Int64], assembly: String? = nil) -> GenomeProgress? {
        BAMReadPosition.progress(contigs: contigs, points: offsets.compactMap(locate), assembly: assembly)
    }

    /// The first BGZF block header in `data` (gzip magic, the extra field "BC" of two bytes), as an offset into it.
    static func blockStart(in data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 18 else { return nil }
        for i in 0...(bytes.count - 18) where bytes[i] == 0x1f && bytes[i + 1] == 0x8b && bytes[i + 2] == 8 && bytes[i + 3] == 4
            && bytes[i + 10] == 6 && bytes[i + 11] == 0 && bytes[i + 12] == 0x42 && bytes[i + 13] == 0x43 && bytes[i + 14] == 2 && bytes[i + 15] == 0 {
            return i
        }
        return nil
    }

    /// The first place in an inflated stretch of a BAM where a record begins (`start`, its block length's byte): a block
    /// length, a chromosome of the header (or -1), a position, a read name ending in its NUL, and the record after it just
    /// as sound. A block need not begin with a record, so the start is searched for.
    static func firstRecord(in data: Data, references: Int) -> (refID: Int, pos: Int, start: Int)? {
        let bytes = [UInt8](data)
        func int32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= bytes.count else { return nil }
            return Int(Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24))
        }
        func sound(_ at: Int) -> (refID: Int, pos: Int, next: Int)? {
            guard let size = int32(at), (32...1_000_000).contains(size), let ref = int32(at + 4), (-1..<references).contains(ref),
                  let pos = int32(at + 8), pos >= -1, at + 12 < bytes.count else { return nil }
            let nameLength = Int(bytes[at + 12])
            let name = at + 36
            guard nameLength >= 2, name + nameLength <= bytes.count, 32 + nameLength <= size, bytes[name + nameLength - 1] == 0,
                  bytes[name..<(name + nameLength - 1)].allSatisfy({ (33...126).contains($0) }) else { return nil }
            return (ref, pos, at + 4 + size)
        }
        for at in 0..<min(bytes.count, 1 << 16) {
            guard let first = sound(at) else { continue }
            // The record after it confirms the start, unless the stretch ends first.
            if first.next + 36 > bytes.count { return (first.refID, first.pos, at) }
            if let second = sound(first.next), second.refID >= first.refID || second.refID == -1 { return (first.refID, first.pos, at) }
        }
        return nil
    }
}

/// The map of a sorted BAM with no index, made the first time a probe asks and kept for the rest of the step.
final class SortedBAMPositionOnce: @unchecked Sendable {
    private let bam: URL
    private let lock = NSLock()
    private var loaded = false
    private var map: SortedBAMPosition?

    init(_ bam: URL) { self.bam = bam }

    var value: SortedBAMPosition? {
        lock.lock()
        defer { lock.unlock() }
        if !loaded {
            map = SortedBAMPosition.load(bam)
            // The file may still be coming (the step before it wrote it); asked again next time.
            loaded = map != nil
        }
        return map
    }
}
