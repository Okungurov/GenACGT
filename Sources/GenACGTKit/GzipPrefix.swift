import Foundation
import zlib

/// The beginning of a gzip file, inflated here: whole members (BGZF is thousands of them) and what a cut last one
/// still gives. /usr/bin/gzip does the same but ends in an error on a cut file, and a caller that takes a failed
/// tool's words for its output (`ForensicsReader.output`) then has none: every FASTQ over 4 MB had no read estimate,
/// and from 10 November 2026 the runs that checked their FASTQ by it failed after writing it.
/// A BGZF file's whole blocks go through libdeflate (`BGZF`, 5 December 2026); a plain gzip, and a cut last block, through
/// zlib, which reads a stream as it comes. Both give the same bytes.
public enum GzipPrefix {
    /// Every line of a gzip file (or a plain one), without its newline, handed over as bytes a megabyte of text at a
    /// time: a list of 600,000 lines is read with the file mapped and one buffer, never its whole text or a String per
    /// line. False when the file can't be read or its gzip breaks off.
    @discardableResult
    public static func forEachLine(in url: URL, _ body: (UnsafeBufferPointer<UInt8>) -> Void) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return false }
        var carry: [UInt8] = []
        // A chunk's whole lines go to `body`; the cut one at its end waits for the next chunk.
        func lines(of chunk: UnsafeBufferPointer<UInt8>) {
            var start = 0
            for i in 0..<chunk.count where chunk[i] == 0x0A {
                if carry.isEmpty {
                    body(UnsafeBufferPointer(rebasing: chunk[start..<i]))
                } else {
                    carry.append(contentsOf: chunk[start..<i])
                    carry.withUnsafeBufferPointer(body)
                    carry.removeAll(keepingCapacity: true)
                }
                start = i + 1
            }
            carry.append(contentsOf: chunk[start...])
        }
        let gzip = data.count > 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
        let complete: Bool = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard gzip else { lines(of: bytes); return true }
            // BGZF's blocks through libdeflate, each whole; what is left (a plain gzip, a cut block) through zlib.
            var at = 0
            while let length = BGZF.blockLength(bytes, at), let block = BGZF.inflateBlock(bytes, at, length) {
                block.withUnsafeBufferPointer { lines(of: $0) }
                at += length
            }
            if at == bytes.count { return true }
            var stream = z_stream()
            guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return false }
            defer { inflateEnd(&stream) }
            stream.next_in = UnsafeMutablePointer(mutating: bytes.baseAddress! + at)
            stream.avail_in = uInt(bytes.count - at)
            let room = 1 << 20
            var buffer = [UInt8](repeating: 0, count: room)
            while true {
                let (status, made): (Int32, Int) = buffer.withUnsafeMutableBufferPointer { space in
                    stream.next_out = space.baseAddress
                    stream.avail_out = uInt(room)
                    let status = zlib.inflate(&stream, Z_NO_FLUSH)
                    return (status, room - Int(stream.avail_out))
                }
                if made > 0 { buffer.withUnsafeBufferPointer { lines(of: UnsafeBufferPointer(rebasing: $0[0..<made])) } }
                if status == Z_STREAM_END {
                    // One member ended; the next begins where this one stopped.
                    if stream.avail_in == 0 { return true }
                    if inflateReset(&stream) != Z_OK { return false }
                } else if status != Z_OK || made == 0 {
                    return false
                }
            }
        }
        if !carry.isEmpty { carry.withUnsafeBufferPointer(body) }
        return complete
    }

    /// Up to `limit` bytes of what `data` inflates to; empty when it is not gzip.
    public static func inflate(_ data: Data, limit: Int = 128 << 20) -> Data {
        guard data.count > 2 else { return Data() }
        // BGZF: its whole blocks through libdeflate, then a cut last one (a head of a file) through zlib.
        if BGZF.starts(data) {
            let (text, end) = BGZF.inflateWholeBlocks(data, limit: limit)
            guard text.count < limit, end < data.count else { return text }
            return text + zlibInflate(data.suffix(from: data.startIndex + end), limit: limit - text.count)
        }
        return zlibInflate(data, limit: limit)
    }

    /// zlib, member after member, and what a cut last one gives.
    static func zlibInflate(_ data: Data, limit: Int) -> Data {
        guard data.count > 2 else { return Data() }
        var stream = z_stream()
        // 15: the largest window; + 32: take a gzip or a zlib header.
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return Data() }
        defer { inflateEnd(&stream) }
        var out = Data()
        let room = 1 << 20
        var buffer = [UInt8](repeating: 0, count: room)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let start = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: start)
            stream.avail_in = uInt(raw.count)
            while out.count < limit {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { space in
                    stream.next_out = space.baseAddress
                    stream.avail_out = uInt(room)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
                let made = room - Int(stream.avail_out)
                if made > 0 { out.append(contentsOf: buffer[0..<made]) }
                if status == Z_STREAM_END {
                    // One member ended; the next begins where this one stopped.
                    if stream.avail_in == 0 || inflateReset(&stream) != Z_OK { break }
                } else if status != Z_OK || made == 0 {
                    // Z_BUF_ERROR: the input ends inside a member (the cut). Anything else: not gzip from here on.
                    break
                }
            }
        }
        return out.count > limit ? out.prefix(limit) : out
    }
}
