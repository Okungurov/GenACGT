import Foundation

/// A BAM's .bai moved by the bytes its header grew or shrank by, in place of indexing the whole file again (6 December 2026,
/// Write Kit Card into Files: `samtools index` read PersonC's 46 GB BAM again, in one thread, for a header that changed by a
/// few hundred bytes). `samtools reheader` writes the new header into its own BGZF blocks and copies every block after it
/// byte for byte, so every record moves by the same number of compressed bytes: each virtual offset of the index
/// (compressed offset << 16 | offset in the block) gains that number << 16. The pseudo-bin 37450's second pair holds the
/// counts of mapped and unmapped reads, not offsets: it stays. Checked against `samtools index` byte for byte.
public enum BAIShift {
    public enum Failure: Error, Equatable {
        case notABAI
        case truncated
        case offsetBeforeStart
    }

    /// The index for the same reads `delta` compressed bytes further on (negative: nearer the start).
    public static func shifted(_ bai: Data, by delta: Int64) throws -> Data {
        var bytes = [UInt8](bai)
        guard bytes.count >= 8, bytes[0] == 0x42, bytes[1] == 0x41, bytes[2] == 0x49, bytes[3] == 0x01 else { throw Failure.notABAI }
        var at = 4
        func int32() throws -> Int32 {
            guard at + 4 <= bytes.count else { throw Failure.truncated }
            defer { at += 4 }
            return Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        func uint64(at position: Int) -> UInt64 {
            (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[position + $1]) << (8 * UInt64($1)) }
        }
        func put(_ value: UInt64, at position: Int) {
            for i in 0..<8 { bytes[position + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))) }
        }
        /// One virtual offset moved; 0 (nothing there) stays 0.
        func shiftOffset() throws {
            guard at + 8 <= bytes.count else { throw Failure.truncated }
            let value = uint64(at: at)
            if value != 0 {
                let moved = Int64(bitPattern: value >> 16) + delta
                guard moved >= 0 else { throw Failure.offsetBeforeStart }
                put(UInt64(moved) << 16 | (value & 0xFFFF), at: at)
            }
            at += 8
        }
        let references = try int32()
        for _ in 0..<max(0, references) {
            let bins = try int32()
            for _ in 0..<max(0, bins) {
                let bin = UInt32(bitPattern: try int32())
                let chunks = try int32()
                for chunk in 0..<max(0, chunks) {
                    if bin == 37450 && chunk == 1 {
                        // The counts of mapped and unmapped reads.
                        guard at + 16 <= bytes.count else { throw Failure.truncated }
                        at += 16
                    } else {
                        try shiftOffset()
                        try shiftOffset()
                    }
                }
            }
            let intervals = try int32()
            for _ in 0..<max(0, intervals) { try shiftOffset() }
        }
        // An optional count of reads with no coordinate follows: a count, not an offset.
        return Data(bytes)
    }

    /// The smallest compressed offset the index points to: where the first indexed record's block starts.
    public static func firstBlock(_ bai: Data) -> Int64? {
        let bytes = [UInt8](bai)
        guard bytes.count >= 8, bytes[0] == 0x42, bytes[1] == 0x41, bytes[2] == 0x49, bytes[3] == 0x01 else { return nil }
        var at = 4, smallest: UInt64?
        func int32() -> Int32? {
            guard at + 4 <= bytes.count else { return nil }
            defer { at += 4 }
            return Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        func offset() -> Bool {
            guard at + 8 <= bytes.count else { return false }
            let value = (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
            at += 8
            if value != 0 { smallest = min(smallest ?? value, value) }
            return true
        }
        guard let references = int32() else { return nil }
        for _ in 0..<max(0, references) {
            guard let bins = int32() else { return nil }
            for _ in 0..<max(0, bins) {
                guard let binValue = int32(), let chunks = int32() else { return nil }
                for chunk in 0..<max(0, chunks) {
                    if UInt32(bitPattern: binValue) == 37450 && chunk == 1 { at += 16; continue }
                    guard offset(), offset() else { return nil }
                }
            }
            guard let intervals = int32() else { return nil }
            for _ in 0..<max(0, intervals) { guard offset() else { return nil } }
        }
        return smallest.map { Int64($0 >> 16) }
    }

    /// A BGZF block starts at `offset` of the file (its gzip magic and BGZF's extra field).
    public static func blockStarts(at offset: Int64, in file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil, let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return head == Data([0x1F, 0x8B, 0x08, 0x04])
    }

    /// The block a BAM's first indexed record is in, as its index names it: where it starts and its bytes. Read before the
    /// header is rewritten, to find the same block in the new file (`shiftIndex`).
    public static func firstDataBlock(bai: URL, bam: URL) -> (offset: Int64, bytes: Data)? {
        guard let data = try? Data(contentsOf: bai), let first = firstBlock(data) else { return nil }
        return block(at: first, in: bam).map { (first, $0) }
    }

    /// The whole BGZF block starting at `offset` (its size is in its header's BC field), nil when none starts there.
    static func block(at offset: Int64, in file: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil, let head = try? handle.read(upToCount: 18), head.count == 18,
              head.prefix(4) == Data([0x1F, 0x8B, 0x08, 0x04]) else { return nil }
        let size = (Int(head[16]) | Int(head[17]) << 8) + 1
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil, let whole = try? handle.read(upToCount: size), whole.count == size else { return nil }
        return whole
    }

    /// Where `wanted` (a whole block) starts in `file`, walking its blocks from the start, within `limit` bytes: the header's
    /// blocks come first, then the records' blocks as the old file had them.
    static func find(_ wanted: Data, in file: URL, limit: Int64 = 256 << 20) -> Int64? {
        var offset: Int64 = 0
        while offset <= limit, let block = block(at: offset, in: file) {
            if block == wanted { return offset }
            offset += Int64(block.count)
        }
        return nil
    }

    /// The .bai of `bam`, whose header was just rewritten, moved to fit it: `old` is the block its first indexed record was
    /// in before (`firstDataBlock`); the same block found in the new file gives how far every record moved. (The size of
    /// the file does not: `samtools reheader` adds a second end-of-file block, 28 bytes.) Nothing is written when the block
    /// is not found or the moved index does not point to it; the caller indexes the file again.
    public static func shiftIndex(_ bai: URL, of bam: URL, from old: (offset: Int64, bytes: Data)) -> Int64? {
        guard let now = find(old.bytes, in: bam), let data = try? Data(contentsOf: bai) else { return nil }
        let delta = now - old.offset
        guard let moved = try? shifted(data, by: delta), firstBlock(moved) == now,
              (try? moved.write(to: bai, options: .atomic)) != nil else { return nil }
        return delta
    }
}
