import Darwin
import Foundation
import zlib

/// The kit's own reads where GenACGT's tools are reading them now, for the Dock's reading (S-039; 5 December 2026, the
/// person's wish: as close to reality as it can be, their own DNA, not a stand-in). GenACGT sequences nothing: the lab's
/// sequencer read the DNA, and the runs work through its reads. So the Dock shows those reads, as the sequencer read
/// them, from the place in the file a tool has reached:
///
/// - a BAM or a block-gzipped FASTQ (samtools writes BGZF: GenACGT's own FASTQ and a build's parts) is opened at the
///   byte the tool reached, the BGZF block there inflated;
/// - a FASTQ in one gzip stream (a lab's, as its pipeline packed it) can't be opened midway, so it is inflated from the
///   start behind the tool, keeping pace with it (`GzipFollower`), and read where it got to;
/// - a plain FASTQ is read at the byte;
/// - a CRAM decodes only with its reference, which this can't do: while samtools turns one into FASTQ, the reads it
///   has just written are read from the end of that FASTQ instead (`Place.writing`).
///
/// A read from a BAM on the reverse strand is turned back (reverse complement) to the bases as sequenced. Nothing read
/// here is kept or written anywhere.
public final class LiveReads: @unchecked Sendable {
    /// A read's bases as the sequencer read them: 0 A, 1 C, 2 G, 3 T (an N left out).
    public typealias Read = [Int]

    /// Where the kit's reads are read now: a file and the byte reached in it, or, `writing`, a FASTQ being written, at
    /// its end.
    public struct Place: Equatable, Sendable {
        public var file: URL
        public var offset: Int64
        public var writing: Bool

        public init(file: URL, offset: Int64, writing: Bool = false) {
            self.file = file
            self.offset = offset
            self.writing = writing
        }
    }

    private let lock = NSLock()
    private var followers: [String: GzipFollower] = [:]
    private var headers: [String: Int] = [:]

    public init() {}

    /// Where the running tools read the kit's reads: the first (a chain's first command reads the source) that has a BAM
    /// or FASTQ of its arguments open, at its read offset; else a FASTQ that one of them writes (samtools fastq turning a
    /// CRAM into reads), at its end. Nil when none works on reads (a download, an index build, a reference).
    /// `kit`: the kit's own folders (its Source and its results); `temp`: Temp, where only a FASTQ is read (the reads a CRAM
    /// was unpacked into), never a build's work (its bins, their FIFOs, an unsorted BAM). Empty: any file, as before.
    public static func place(_ running: [ToolLog.Entry], kit: [URL] = [], temp: URL? = nil,
                             position: (URL, Int32) -> Int64? = { OpenFiles.readPosition(of: $0.path, in: [$1]) }) -> Place? {
        func allowed(_ file: URL) -> Bool {
            guard !kit.isEmpty || temp != nil else { return true }
            let path = file.standardizedFileURL.path
            if kit.contains(where: { path.hasPrefix($0.standardizedFileURL.path + "/") }) { return true }
            if let temp, path.hasPrefix(temp.standardizedFileURL.path + "/") {
                let name = file.lastPathComponent.lowercased()
                return [".fastq", ".fq", ".fastq.gz", ".fq.gz"].contains { name.hasSuffix($0) }
            }
            return false
        }
        for entry in running {
            for file in readFiles(entry.arguments, written: false) where !file.isCRAM && !isDataless(file) && allowed(file) {
                if let offset = position(file, entry.pid) { return Place(file: file, offset: offset) }
            }
        }
        for entry in running {
            for file in readFiles(entry.arguments, written: true) where !isDataless(file) && allowed(file) {
                let size = InputScanner.size(file)
                if size > 0 { return Place(file: file, offset: size, writing: true) }
            }
        }
        return nil
    }

    /// The files of reads among a command's arguments (a BAM, CRAM, or FASTQ; an index path after ## left out): those it
    /// reads, or, `written`, those it writes (what follows -o, -1, -2, -s).
    static func readFiles(_ arguments: [String], written: Bool) -> [URL] {
        let outputs: Set<String> = ["-o", "-1", "-2", "-0", "-s", "--output"]
        return arguments.indices.compactMap { index -> URL? in
            let argument = String(arguments[index].split(separator: "#").first ?? "")
            guard argument.hasPrefix("/"), argument != "/dev/null" else { return nil }
            let isOutput = index > 0 && outputs.contains(arguments[index - 1])
            guard isOutput == written else { return nil }
            let name = argument.lowercased()
            let kinds = [".bam", ".cram", ".fastq", ".fq", ".fastq.gz", ".fq.gz"]
            guard kinds.contains(where: { name.hasSuffix($0) }), !isSpecialFile(argument) else { return nil }
            return URL(fileURLWithPath: argument)
        }
    }

    /// A plain file only: never a FIFO, whose bytes a read takes from the tool at its other end (15 December 2026: the
    /// sorted bins flow into markdup through FIFOs named s0005.bam; the Dock's reading opened one, took bytes from the
    /// stream, and `genacgt-bins cat` read a damaged block: "BGZF block too large", two whole builds failed on the M5).
    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// There, and not a plain file (a FIFO, a device).
    static func isSpecialFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) != S_IFREG
    }

    /// Kept only in iCloud: never opened (that would download it).
    static func isDataless(_ file: URL) -> Bool {
        var info = stat()
        return stat(file.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Up to `count` reads at `place`, in the file's order; none when nothing whole can be read there.
    public func reads(at place: Place, count: Int) -> [Read] {
        lock.withLock {
            guard let kind = Self.kind(of: place.file) else { return [] }
            let size = InputScanner.size(place.file)
            // At the end of a file being written: the last few blocks, its newest reads.
            let offset = place.writing ? max(0, size - (4 << 16)) : place.offset
            let reads: [Read]
            switch kind {
            case .bam:
                guard let references = references(of: place.file) else { return [] }
                reads = Self.bamReads(Self.bgzf(place.file, at: offset, last: place.writing), references: references)
            case .bgzfFASTQ:
                reads = Self.fastqReads(Self.bgzf(place.file, at: offset, last: place.writing))
            case .gzipFASTQ:
                let follower = followers[place.file.path] ?? GzipFollower(place.file)
                followers[place.file.path] = follower
                follower?.advance(to: offset)
                reads = Self.fastqReads(follower?.recent ?? Data())
            case .fastq:
                reads = Self.fastqReads(Self.plain(place.file, at: offset))
            }
            // The newest of a file being written, and of a stream inflated up to the place (what it holds ends there); else
            // the first after the place, as the tool reads on.
            return place.writing || kind == .gzipFASTQ ? Array(reads.suffix(count)) : Array(reads.prefix(count))
        }
    }

    /// The run ended: the streams kept for one-stream FASTQs go.
    public func forget() {
        lock.withLock {
            followers.removeAll()
            headers.removeAll()
        }
    }

    enum Kind { case bam, bgzfFASTQ, gzipFASTQ, fastq }

    /// What the file is, by its first bytes: BGZF (gzip with the BC field) holding a BAM or FASTQ, one gzip stream, or text.
    static func kind(of file: URL) -> Kind? {
        guard isRegularFile(file.path), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 1 << 16), head.count >= 4 else { return nil }
        let bytes = [UInt8](head)
        if bytes[0] == 0x40 { return .fastq }
        guard bytes[0] == 0x1F, bytes[1] == 0x8B else { return nil }
        if SortedBAMPosition.blockStart(in: head) == 0 {
            let text = GzipPrefix.inflate(head, limit: 4)
            return text.starts(with: [0x42, 0x41, 0x4D, 0x01]) ? .bam : .bgzfFASTQ
        }
        return .gzipFASTQ
    }

    /// How many chromosomes a BAM's header names (a record's soundness is checked against it), read once per file.
    private func references(of bam: URL) -> Int? {
        if let known = headers[bam.path] { return known }
        guard let map = SortedBAMPosition.load(bam) else { return nil }
        headers[bam.path] = map.contigs.count
        return map.contigs.count
    }

    /// What the BGZF blocks from the first one at or after `offset` inflate to (a few megabytes at most); `last`, only the
    /// last few whole blocks there (the newest of a file being written), found by following the blocks' sizes.
    static func bgzf(_ file: URL, at offset: Int64, last: Bool = false) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(max(0, offset)))
        guard let data = try? handle.read(upToCount: 4 << 16), let first = SortedBAMPosition.blockStart(in: data) else { return Data() }
        var start = first
        if last {
            // Each block's header gives its size less one (BSIZE, bytes 16 and 17): block to block to the end.
            let bytes = [UInt8](data)
            var starts = [first]
            while let at = starts.last, at + 18 <= bytes.count {
                let next = at + (Int(bytes[at + 16]) | Int(bytes[at + 17]) << 8) + 1
                guard next + 18 <= bytes.count else { break }
                starts.append(next)
            }
            start = starts[max(0, starts.count - 5)]
        }
        return GzipPrefix.inflate(data.suffix(from: data.startIndex + start), limit: 4 << 20)
    }

    /// A plain file's bytes from `offset`.
    static func plain(_ file: URL, at offset: Int64) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(max(0, offset)))
        return (try? handle.read(upToCount: 1 << 18)) ?? Data()
    }

    /// The bases of a sequence written as text (A, C, G, T in either case; anything else left out).
    static func bases<S: Sequence>(_ text: S) -> Read where S.Element == UInt8 {
        text.compactMap { byte in
            switch byte | 0x20 {
            case 0x61: 0
            case 0x63: 1
            case 0x67: 2
            case 0x74: 3
            default: nil
            }
        }
    }

    /// The whole FASTQ records in a stretch of text that may begin and end mid-record: from the first line that starts
    /// with @ and is followed by bases, a + line, and qualities as long as the bases.
    static func fastqReads(_ data: Data) -> [Read] {
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { $0.last == 0x0D ? $0.dropLast() : $0 }
        func record(at i: Int) -> Bool {
            guard i + 3 < lines.count, lines[i].first == 0x40, lines[i + 2].first == 0x2B, !lines[i + 1].isEmpty,
                  lines[i + 1].count == lines[i + 3].count else { return false }
            return lines[i + 1].allSatisfy { (0x41...0x7A).contains($0) }
        }
        guard let first = lines.indices.first(where: record) else { return [] }
        var reads: [Read] = []
        var i = first
        // The last line may be cut: a record counts only with the line after it begun (its qualities whole).
        while record(at: i), i + 4 < lines.count {
            reads.append(bases(lines[i + 1]))
            i += 4
        }
        return reads.filter { !$0.isEmpty }
    }

    /// The reads of the whole BAM records in an inflated stretch, from the first sound one: primary alignments only
    /// (a secondary or supplementary one repeats a read), each turned back to the strand it was sequenced on.
    static func bamReads(_ data: Data, references: Int) -> [Read] {
        guard let first = SortedBAMPosition.firstRecord(in: data, references: references) else { return [] }
        let bytes = [UInt8](data)
        func int(_ at: Int, _ width: Int) -> Int {
            (0..<width).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        var reads: [Read] = []
        var at = first.start
        while at + 36 <= bytes.count {
            let size = Int(Int32(truncatingIfNeeded: int(at, 4)))
            guard (32...1_000_000).contains(size), at + 4 + size <= bytes.count else { break }
            let nameLength = int(at + 12, 1), cigarOps = int(at + 16, 2), flag = int(at + 18, 2)
            let length = Int(Int32(truncatingIfNeeded: int(at + 20, 4)))
            let seq = at + 36 + nameLength + 4 * cigarOps
            if flag & 0x900 == 0, length > 0, seq + (length + 1) / 2 <= at + 4 + size {
                // Four bits a base, "=ACMGRSVTWYHKDBN": A 1, C 2, G 4, T 8.
                let codes: [Int?] = [nil, 0, 1, nil, 2, nil, nil, nil, 3, nil, nil, nil, nil, nil, nil, nil]
                var read: Read = []
                read.reserveCapacity(length)
                for i in 0..<length {
                    let byte = Int(bytes[seq + i / 2])
                    if let base = codes[i % 2 == 0 ? byte >> 4 : byte & 0xF] { read.append(base) }
                }
                if flag & 0x10 != 0 { read = read.reversed().map { 3 - $0 } }
                if !read.isEmpty { reads.append(read) }
            }
            at += 4 + size
        }
        return reads
    }
}

/// A FASTQ in one gzip stream, inflated from its start behind the tool that reads it, as far as the tool has got, with
/// what it last inflated kept (a few hundred kB): the reads there are the ones the tool has just read. It goes at most
/// 256 MB of the file further a call (about a second's work), so a call never takes long; it catches up over the next.
final class GzipFollower {
    private let handle: FileHandle
    private let stream: UnsafeMutablePointer<z_stream>
    private var fed: Int64 = 0
    private var broken = false
    private(set) var recent = Data()
    private static let kept = 1 << 19, step = 1 << 20, reach: Int64 = 256 << 20

    init?(_ file: URL) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        stream = .allocate(capacity: 1)
        stream.initialize(to: z_stream())
        guard inflateInit2_(stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            stream.deallocate()
            try? handle.close()
            return nil
        }
        self.handle = handle
    }

    deinit {
        inflateEnd(stream)
        stream.deallocate()
        try? handle.close()
    }

    /// Inflates on to compressed byte `offset` (or `reach` further, whichever is nearer).
    func advance(to offset: Int64) {
        let target = min(offset, fed + Self.reach)
        var output = [UInt8](repeating: 0, count: Self.step * 4)
        while !broken, fed < target {
            guard let chunk = try? handle.read(upToCount: Int(min(Int64(Self.step), target - fed))), !chunk.isEmpty else { return }
            fed += Int64(chunk.count)
            chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                stream.pointee.avail_in = uInt(raw.count)
                while stream.pointee.avail_in > 0 {
                    let (status, made): (Int32, Int) = output.withUnsafeMutableBufferPointer { space in
                        stream.pointee.next_out = space.baseAddress
                        stream.pointee.avail_out = uInt(space.count)
                        let status = zlib.inflate(stream, Z_NO_FLUSH)
                        return (status, space.count - Int(stream.pointee.avail_out))
                    }
                    if made > 0 { keep(output[0..<made]) }
                    if status == Z_STREAM_END {
                        // One member ended; the next begins where it stopped.
                        if inflateReset(stream) != Z_OK { broken = true; return }
                    } else if status != Z_OK && status != Z_BUF_ERROR {
                        broken = true
                        return
                    } else if made == 0 {
                        return
                    }
                }
            }
        }
    }

    private func keep(_ bytes: ArraySlice<UInt8>) {
        recent.append(contentsOf: bytes)
        if recent.count > Self.kept * 2 { recent = Data(recent.suffix(Self.kept)) }
    }
}
