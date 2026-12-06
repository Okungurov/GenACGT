import CLibdeflate
import Foundation

/// libdeflate (CLibdeflate, 1.26, MIT) for what GenACGT inflates and packs itself, as htslib uses it inside samtools and
/// bcftools (5 December 2026, the person's rule: what is better in one place is used everywhere). It takes whole buffers:
/// a BGZF block (at most 64 kB, its size in its trailer) and a buffer the database keeps. A plain one-stream gzip read as it
/// comes (a lab's FASTQ, a file being written) has no such pieces and stays with zlib (`GzipPrefix`, `GzipFollower`).
public enum Deflate {
    /// Raw DEFLATE (RFC 1951, no header), the form Apple's `NSData.compressed(using: .zlib)` wrote before: what the database
    /// keeps (keepsakes, run logs, indexes, kept reads), so every row written before reads the same.
    public static func pack(_ data: Data, level: Int32 = 6) -> Data? {
        guard let compressor = libdeflate_alloc_compressor(level) else { return nil }
        defer { libdeflate_free_compressor(compressor) }
        let bound = libdeflate_deflate_compress_bound(compressor, data.count)
        var out = Data(count: bound)
        let made = out.withUnsafeMutableBytes { (space: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Int in
                libdeflate_deflate_compress(compressor, input.baseAddress, input.count, space.baseAddress, space.count)
            }
        }
        guard made > 0 || data.isEmpty else { return nil }
        out.count = made
        return out
    }

    /// What `pack` (or Apple's .zlib) made: the size is not kept with it, so the room grows until it fits (256 MB at most).
    public static func unpack(_ data: Data, limit: Int = 256 << 20) -> Data? {
        guard let decompressor = libdeflate_alloc_decompressor() else { return nil }
        defer { libdeflate_free_decompressor(decompressor) }
        var room = max(1 << 16, data.count * 4)
        while room <= limit {
            var out = Data(count: room)
            var made = 0
            let result = out.withUnsafeMutableBytes { (space: UnsafeMutableRawBufferPointer) -> libdeflate_result in
                data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> libdeflate_result in
                    libdeflate_deflate_decompress(decompressor, input.baseAddress, input.count, space.baseAddress, space.count, &made)
                }
            }
            switch result {
            case LIBDEFLATE_SUCCESS:
                out.count = made
                return out
            case LIBDEFLATE_INSUFFICIENT_SPACE:
                room *= 4
            default:
                return nil
            }
        }
        return nil
    }

    /// A row the database kept packed: libdeflate first, Apple's decompression for anything it does not take (none is known:
    /// both are raw DEFLATE), nil when neither inflates it (the caller keeps the bytes as they are, as before).
    public static func unpackKept(_ data: Data) -> Data? {
        unpack(data) ?? (try? (data as NSData).decompressed(using: .zlib) as Data)
    }

    /// A whole gzip file in memory, member after member (a BGZF file block by block): nil when it is not gzip, is cut, or would
    /// pass `limit`, as /usr/bin/gzip -dc failed on such a file.
    public static func gunzip(_ data: Data, limit: Int = 2 << 30) -> Data? {
        guard data.count >= 18, data[data.startIndex] == 0x1f, data[data.startIndex + 1] == 0x8b else { return nil }
        if BGZF.starts(data) {
            let (text, end) = BGZF.inflateWholeBlocks(data, limit: limit)
            return end == data.count ? text : nil
        }
        guard let decompressor = libdeflate_alloc_decompressor() else { return nil }
        defer { libdeflate_free_decompressor(decompressor) }
        var out = Data()
        var at = 0
        var room = max(1 << 16, data.count * 4)
        while at < data.count {
            var used = 0, made = 0
            var space = Data(count: room)
            let result = space.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> libdeflate_result in
                data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> libdeflate_result in
                    libdeflate_gzip_decompress_ex(decompressor, input.baseAddress! + at, input.count - at, target.baseAddress, target.count, &used, &made)
                }
            }
            switch result {
            case LIBDEFLATE_SUCCESS:
                out.append(space.prefix(made))
                at += used
                guard out.count <= limit else { return nil }
            case LIBDEFLATE_INSUFFICIENT_SPACE where room < limit:
                room = min(limit, room * 4)
            default:
                return nil
            }
        }
        return out
    }

    /// A whole buffer as one gzip member (what /usr/bin/gzip -9 wrote, read by any gzip).
    public static func gzip(_ data: Data, level: Int32 = 9) -> Data? {
        guard let compressor = libdeflate_alloc_compressor(level) else { return nil }
        defer { libdeflate_free_compressor(compressor) }
        var out = Data(count: libdeflate_gzip_compress_bound(compressor, data.count))
        let made = out.withUnsafeMutableBytes { (space: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Int in
                libdeflate_gzip_compress(compressor, input.baseAddress, input.count, space.baseAddress, space.count)
            }
        }
        guard made > 0 else { return nil }
        out.count = made
        return out
    }

    /// Raw DEFLATE of `count` bytes at `source` that holds exactly `size` bytes (a BGZF block's ISIZE).
    static func inflate(_ source: UnsafeRawPointer, count: Int, size: Int) -> [UInt8]? {
        guard size > 0 else { return [] }
        guard let decompressor = libdeflate_alloc_decompressor() else { return nil }
        defer { libdeflate_free_decompressor(decompressor) }
        var out = [UInt8](repeating: 0, count: size)
        var made = 0
        let result = out.withUnsafeMutableBytes { space in
            libdeflate_deflate_decompress(decompressor, source, count, space.baseAddress, size, &made)
        }
        guard result == LIBDEFLATE_SUCCESS else { return nil }
        if made < size { out.removeLast(size - made) }
        return out
    }
}

/// BGZF: gzip in blocks of at most 64 kB, each a member of its own with its length in its header (the BC field) and its
/// size in its trailer, so any block is inflated alone. BAM, BGZF FASTQ and VCF, AlphaMissense's table.
public enum BGZF {
    /// A BGZF block's length from its header; nil when no BGZF block begins at `at`.
    public static func blockLength(_ bytes: UnsafeBufferPointer<UInt8>, _ at: Int) -> Int? {
        guard at + 18 <= bytes.count, bytes[at] == 0x1f, bytes[at + 1] == 0x8b, bytes[at + 2] == 8, bytes[at + 3] & 4 != 0 else { return nil }
        let extra = Int(bytes[at + 10]) | Int(bytes[at + 11]) << 8
        var field = at + 12
        while field + 4 <= at + 12 + extra, field + 4 <= bytes.count {
            let length = Int(bytes[field + 2]) | Int(bytes[field + 3]) << 8
            if bytes[field] == 0x42, bytes[field + 1] == 0x43, length == 2, field + 6 <= bytes.count {
                let size = (Int(bytes[field + 4]) | Int(bytes[field + 5]) << 8) + 1
                return at + size <= bytes.count ? size : nil
            }
            field += 4 + length
        }
        return nil
    }

    /// Whether `data` begins with a whole BGZF block.
    public static func starts(_ data: Data) -> Bool {
        data.withUnsafeBytes { blockLength($0.bindMemory(to: UInt8.self), 0) != nil }
    }

    /// What the block at `at` (of `length` bytes) holds, through libdeflate; nil when it does not inflate.
    public static func inflateBlock(_ bytes: UnsafeBufferPointer<UInt8>, _ at: Int, _ length: Int) -> [UInt8]? {
        guard length >= 26, let base = bytes.baseAddress else { return nil }
        let extra = Int(bytes[at + 10]) | Int(bytes[at + 11]) << 8
        let start = at + 12 + extra, end = at + length - 8
        guard end >= start else { return nil }
        let size = Int(UInt32(bytes[at + length - 4]) | UInt32(bytes[at + length - 3]) << 8
                       | UInt32(bytes[at + length - 2]) << 16 | UInt32(bytes[at + length - 1]) << 24)
        return Deflate.inflate(UnsafeRawPointer(base + start), count: end - start, size: size)
    }

    /// The whole blocks from the start of `data` inflated, up to `limit` bytes, and the byte where the first block that is
    /// not whole (or not BGZF) begins.
    public static func inflateWholeBlocks(_ data: Data, limit: Int) -> (text: Data, end: Int) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> (Data, Int) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var out = Data()
            var at = 0
            while out.count < limit, let length = blockLength(bytes, at), let block = inflateBlock(bytes, at, length) {
                out.append(contentsOf: block)
                at += length
            }
            return (out.count > limit ? out.prefix(limit) : out, at)
        }
    }

    /// Every block of a BGZF file, inflated in order and handed to `body`; false when a block is not whole or does not
    /// inflate (the caller then reads the file another way).
    public static func forEachBlock(of bytes: UnsafeBufferPointer<UInt8>, _ body: (UnsafeBufferPointer<UInt8>) -> Void) -> Bool {
        var at = 0
        while at < bytes.count {
            guard let length = blockLength(bytes, at), let block = inflateBlock(bytes, at, length) else { return false }
            block.withUnsafeBufferPointer(body)
            at += length
        }
        return true
    }

    public enum Failure: Error, LocalizedError {
        case cut(Int64)
        public var errorDescription: String? {
            switch self { case .cut(let at): "The download is cut or damaged at byte \(at)." }
        }
    }

    /// A whole BGZF file inflated into `output`, a thousand blocks at a time on every core (libdeflate), written in order.
    /// False, with nothing written, when it is not BGZF (a plain gzip: the caller reads it as a stream); throws when a block
    /// further on is not whole.
    public static func decompress(_ source: URL, into output: FileHandle) throws -> Bool {
        let data = try Data(contentsOf: source, options: .alwaysMapped)
        var blocks: [(Int, Int)] = []
        let whole: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            var at = 0
            while at < bytes.count {
                guard let length = blockLength(bytes, at) else { return false }
                blocks.append((at, length))
                at += length
            }
            return true
        }
        guard !blocks.isEmpty else { return false }
        guard whole else { throw Failure.cut(Int64(blocks.last.map { $0.0 + $0.1 } ?? 0)) }
        let all = blocks
        for first in stride(from: 0, to: all.count, by: 1024) {
            let range = first..<min(all.count, first + 1024)
            let texts = Pieces(count: range.count)
            DispatchQueue.concurrentPerform(iterations: range.count) { i in
                data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    let (at, length) = all[range.lowerBound + i]
                    texts.set(i, inflateBlock(raw.bindMemory(to: UInt8.self), at, length))
                }
            }
            for (i, text) in texts.all.enumerated() {
                guard let text else { throw Failure.cut(Int64(all[range.lowerBound + i].0)) }
                try output.write(contentsOf: text)
            }
        }
        return true
    }

    private final class Pieces: @unchecked Sendable {
        private var items: [[UInt8]?]
        private let lock = NSLock()
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ value: [UInt8]?) { lock.lock(); items[i] = value; lock.unlock() }
        var all: [[UInt8]?] { lock.lock(); defer { lock.unlock() }; return items }
    }
}
