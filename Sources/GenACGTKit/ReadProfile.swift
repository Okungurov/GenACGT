import Foundation
import zlib

// ReadProfileDetector: what the first 50,000–100,000 reads (or pairs) of a FASTQ physically are, measured, not guessed
// from the sequencer's name (19 December 2026, the person's design). Names are rewritten by BAM → FASTQ conversions and
// one vendor sells several lengths and chemistries, so every pipeline decision this profile feeds (the Metal kernel's
// width, pairing, how markdup reads optical coordinates, warnings) comes from lengths, qualities, tails and the syntax
// of the read names, and the platform guess is a hint for @RG PL and the kit card only: nothing branches on it.
// Read-only: the reads are never changed or trimmed. Streams the head of a plain or gzip/BGZF file through one small
// buffer, so 100,000 pairs take well under a second and a few MB.

// MARK: Profile (the contract)

public struct ReadProfile: Codable, Sendable, Equatable {
    public enum Layout: String, Codable, Sendable { case pairedEnd = "PairedEnd", singleEnd = "SingleEnd" }

    /// By the 99th percentile of the read length (rare long outliers do not move it).
    public enum ReadClass: String, Codable, Sendable {
        case shortPE = "ShortPE"                 // paired, ≤ 110 bp
        case standardPE = "StandardPE"           // paired, 111–160 bp
        case longPE = "LongPE"                   // paired, 161–500 bp
        case singleEndShort = "SingleEndShort"   // single, ≤ 160 bp
        case singleEndMedium = "SingleEndMedium" // single, 161–500 bp
        case longReadWarning = "LongReadWarning" // > 500 bp: a short-read aligner is not the right tool
    }

    /// The smallest buffer a Farrar-style Metal kernel needs for these reads.
    public enum KernelWidth: String, Codable, Sendable {
        case w128 = "W128", w160 = "W160", w256 = "W256", cpuFallback = "CpuFallback"
        public var length: Int? { switch self { case .w128: 128; case .w160: 160; case .w256: 256; case .cpuFallback: nil } }
        static func fitting(_ length: Int) -> KernelWidth { length <= 128 ? .w128 : length <= 160 ? .w160 : length <= 256 ? .w256 : .cpuFallback }
    }

    /// How a duplicate marker can read the optical position from the read names.
    public enum OpticalMode: String, Codable, Sendable {
        case illuminaTileXY = "IlluminaTileXY"   // instrument:run:flowcell:lane:tile:x:y (Casava 1.8+, DRAGEN, older 5 fields)
        case mgiDnbLCR = "MgiDnbLCR"             // flowcell L lane C column R row + number (field of view, not a pixel)
        case disabled = "Disabled"               // no coordinates or mixed: PCR duplicates only
    }

    public enum NameSyntax: String, Codable, Sendable { case illumina = "Illumina", mgi = "MGI", generic = "Generic" }

    public enum PlatformHint: String, Codable, Sendable {
        case illuminaLike = "IlluminaLike", mgiDnbseq = "MgiDnbseq", ultimaLike = "UltimaLike", unknown = "Unknown"
    }

    public struct LengthStats: Codable, Sendable, Equatable {
        public var count: Int
        public var min: Int
        public var median: Int
        public var p95: Int
        public var p99: Int
        public var max: Int
        /// Share of reads with the most common length.
        public var fixedLengthPct: Double
        public var modalLength: Int
        enum CodingKeys: String, CodingKey {
            case count, min, median, p95, p99, max, fixedLengthPct = "fixed_length_pct", modalLength = "modal_length"
        }
    }

    public struct QualityFlags: Codable, Sendable, Equatable {
        public var phredOffset: Int
        /// Few distinct values (NovaSeq's 4 bins, HiSeq X's 7–8): binned, not the full scale.
        public var isBinnedQ: Bool
        public var distinctQ: Int
        public var q20Pct: Double
        public var q30Pct: Double
        public var q40Pct: Double
        /// Reads ending in 10 or more G at the 3' end with an ordinary GC content before it (two-colour no-signal).
        public var polyGTailPct: Double
        public var nRatePct: Double
        /// 99th percentile of each read's longest homopolymer (poly-G tails left out).
        public var homopolymerP99: Int
        enum CodingKeys: String, CodingKey {
            case phredOffset = "phred_offset", isBinnedQ = "is_binned_q", distinctQ = "distinct_q", q20Pct = "q20_pct",
                 q30Pct = "q30_pct", q40Pct = "q40_pct", polyGTailPct = "poly_g_tail_pct", nRatePct = "n_rate_pct",
                 homopolymerP99 = "homopolymer_p99"
        }
    }

    public struct NameStats: Codable, Sendable, Equatable {
        public var syntax: NameSyntax
        /// Share of read names (R1 and R2) of the recognised syntax; it is recognised at 95% or more.
        public var syntaxPct: Double
        public var illuminaPct: Double
        public var mgiPct: Double
        /// Paired: share of pairs whose R1 and R2 names agree (without /1, /2 and the comment).
        public var mateNamesMatchPct: Double?
        public var example: String?
        enum CodingKeys: String, CodingKey {
            case syntax, syntaxPct = "syntax_pct", illuminaPct = "illumina_pct", mgiPct = "mgi_pct",
                 mateNamesMatchPct = "mate_names_match_pct", example
        }
    }

    public var layout: Layout
    public var r1: LengthStats
    public var r2: LengthStats?
    public var readClass: ReadClass
    public var gpuKernelWidth: KernelWidth
    /// Reads longer than the kernel's width, which go to the CPU (share of reads, R1 and R2).
    public var cpuFallbackPct: Double
    public var markdupOpticalMode: OpticalMode
    public var qualityFlags: QualityFlags
    public var names: NameStats
    public var platformHint: PlatformHint
    public var platformConfidence: Double
    /// Diagnostics for the log and the UI ("poly_g_tails", "variable_lengths", "few_records", ...).
    public var flags: [String]
    public var recordsRead: Int
    public var seconds: Double

    enum CodingKeys: String, CodingKey {
        case layout, r1, r2, readClass = "read_class", gpuKernelWidth = "gpu_kernel_width", cpuFallbackPct = "cpu_fallback_pct",
             markdupOpticalMode = "markdup_optical_mode", qualityFlags = "quality_flags", names,
             platformHint = "platform_hint", platformConfidence = "platform_confidence", flags, recordsRead = "records_read", seconds
    }

    public func json(pretty: Bool = true) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

public enum ReadProfileError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case notFASTQ(String)
    public var description: String {
        switch self {
        case .unreadable(let m): "Cannot read \(m)."
        case .notFASTQ(let m): "\(m) holds no FASTQ record."
        }
    }
}

// MARK: Detector

public enum ReadProfileDetector {
    public static let defaultRecords = 100_000
    /// Under this many records the profile is still made, with the "few_records" flag.
    public static let fewRecords = 1000

    /// Profiles R1 (and R2 when given): the first `records` records of each.
    public static func profile(r1: URL, r2: URL? = nil, records: Int = defaultRecords) throws -> ReadProfile {
        let start = Date()
        let a = try FASTQHead(url: r1)
        let b = try r2.map { try FASTQHead(url: $0) }
        var acc1 = Accumulator(), acc2 = Accumulator()
        var names = NameAccumulator(paired: b != nil)
        var n = 0
        while n < records {
            guard let x = a.next() else { break }
            acc1.add(x)
            var nameB: ArraySlice<UInt8>?
            if let b {
                guard let y = b.next() else { acc1.flags.insert("pair_count_mismatch"); break }
                acc2.add(y); nameB = y.name
            }
            names.add(x.name, nameB)
            n += 1
        }
        if let b, n < records, b.next() != nil { acc2.flags.insert("pair_count_mismatch") }
        if a.truncated || (b?.truncated ?? false) { acc1.flags.insert("truncated_record") }
        if a.malformed || (b?.malformed ?? false) { acc1.flags.insert("malformed_record") }
        guard n > 0 else { throw ReadProfileError.notFASTQ(r1.lastPathComponent) }
        return finish(acc1, b == nil ? nil : acc2, names, seconds: Date().timeIntervalSince(start))
    }

    /// Profiles records already read (a stream the caller holds open): (name, sequence, quality) per read.
    public static func profile(records r1: [(name: String, sequence: String, quality: String)],
                               mates r2: [(name: String, sequence: String, quality: String)]? = nil) throws -> ReadProfile {
        let start = Date()
        var acc1 = Accumulator(), acc2 = Accumulator()
        var names = NameAccumulator(paired: r2 != nil)
        for (i, x) in r1.enumerated() {
            let rx = FASTQHead.Record(name: ArraySlice(x.name.utf8), seq: ArraySlice(x.sequence.utf8), qual: ArraySlice(x.quality.utf8))
            acc1.add(rx)
            var nb: ArraySlice<UInt8>?
            if let r2 {
                guard i < r2.count else { acc1.flags.insert("pair_count_mismatch"); break }
                let y = r2[i]
                let ry = FASTQHead.Record(name: ArraySlice(y.name.utf8), seq: ArraySlice(y.sequence.utf8), qual: ArraySlice(y.quality.utf8))
                acc2.add(ry); nb = ry.name
            }
            names.add(rx.name, nb)
        }
        if let r2, r2.count > r1.count { acc1.flags.insert("pair_count_mismatch") }
        guard !r1.isEmpty else { throw ReadProfileError.notFASTQ("the records given") }
        return finish(acc1, r2 == nil ? nil : acc2, names, seconds: Date().timeIntervalSince(start))
    }

    // MARK: Rules

    static func readClass(paired: Bool, length: Int) -> ReadProfile.ReadClass {
        if length > 500 { return .longReadWarning }
        if paired { return length <= 110 ? .shortPE : length <= 160 ? .standardPE : .longPE }
        return length <= 160 ? .singleEndShort : .singleEndMedium
    }

    /// By the longest read; when the 99th percentile fits a smaller buffer and only the rare longer reads (≤ 1%) need
    /// more, the smaller buffer is chosen and those reads go to the CPU.
    static func kernelWidth(p99: Int, max: Int, longerThan: (Int) -> Double) -> (ReadProfile.KernelWidth, Double) {
        let byMax = ReadProfile.KernelWidth.fitting(max), byP99 = ReadProfile.KernelWidth.fitting(p99)
        if byP99 != byMax, let w = byP99.length {
            let share = longerThan(w)
            if share <= 1.0 { return (byP99, share) }
        }
        return (byMax, byMax == .cpuFallback ? 100 : 0)
    }

    static func finish(_ a: Accumulator, _ b: Accumulator?, _ names: NameAccumulator, seconds: Double) -> ReadProfile {
        var flags = a.flags.union(b?.flags ?? [])
        let s1 = a.lengthStats(), s2 = b?.lengthStats()
        var both = a; if let b { both.merge(b) }
        let all = both.lengthStats()
        let paired = b != nil
        let readClass = readClass(paired: paired, length: all.p99)
        let (width, cpuShare) = kernelWidth(p99: all.p99, max: all.max) { both.shareLonger(than: $0) }
        let q = both.qualityFlags()

        let total = Double(Swift.max(names.count, 1))
        let illumina = 100 * Double(names.illumina) / total, mgi = 100 * Double(names.mgi) / total
        let syntax: ReadProfile.NameSyntax = illumina >= 95 ? .illumina : mgi >= 95 ? .mgi : .generic
        let optical: ReadProfile.OpticalMode = syntax == .illumina ? .illuminaTileXY : syntax == .mgi ? .mgiDnbLCR : .disabled
        let mates = paired ? 100 * Double(names.matesMatch) / Double(Swift.max(names.pairs, 1)) : nil
        let nameStats = ReadProfile.NameStats(syntax: syntax, syntaxPct: syntax == .illumina ? illumina : syntax == .mgi ? mgi : 100 - illumina - mgi,
                                              illuminaPct: illumina, mgiPct: mgi, mateNamesMatchPct: mates, example: names.example)

        // Platform hint: names first; without coordinates, the physics (only for the card and @RG PL).
        var hint = ReadProfile.PlatformHint.unknown, confidence = 0.0
        if syntax == .mgi { hint = .mgiDnbseq; confidence = mgi / 100 }
        else if syntax == .illumina { hint = .illuminaLike; confidence = illumina / 100 }
        else if !paired, all.max > 200, all.fixedLengthPct < 50 { hint = .ultimaLike; confidence = 0.5 }
        else if q.polyGTailPct > 1.5 { hint = .illuminaLike; confidence = 0.5 }  // two-colour chemistry, no names

        if a.count < fewRecords { flags.insert("few_records") }
        if all.fixedLengthPct < 90 { flags.insert("variable_lengths") }
        if q.polyGTailPct > 1.5 { flags.insert("poly_g_tails") }
        if q.phredOffset == 64 { flags.insert("phred64") }
        if q.nRatePct > 1 { flags.insert("high_n_rate") }
        if all.max > 500 { flags.insert("long_reads") }
        if let mates, mates < 99 { flags.insert("mate_names_differ") }
        if syntax == .generic, illumina + mgi > 5 { flags.insert("mixed_name_syntax") }
        if width == .cpuFallback || cpuShare > 0 { flags.insert("reads_beyond_kernel_width") }

        return ReadProfile(layout: paired ? .pairedEnd : .singleEnd, r1: s1, r2: s2, readClass: readClass, gpuKernelWidth: width,
                           cpuFallbackPct: cpuShare, markdupOpticalMode: optical, qualityFlags: q, names: nameStats,
                           platformHint: hint, platformConfidence: (confidence * 1000).rounded() / 1000,
                           flags: flags.sorted(), recordsRead: a.count + (b?.count ?? 0), seconds: seconds)
    }

    // MARK: Read names

    /// Illumina: instrument:run:flowcell:lane:tile:x:y (Casava 1.8+, DRAGEN; a UMI may follow as an 8th field), or the
    /// older instrument:lane:tile:x:y(#index). Numbers where the coordinates are.
    static func isIlluminaName(_ s: ArraySlice<UInt8>) -> Bool {
        var fields: [ArraySlice<UInt8>] = []
        fields.reserveCapacity(8)
        var start = s.startIndex
        for i in s.indices where s[i] == UInt8(ascii: ":") { fields.append(s[start..<i]); start = i + 1; if fields.count > 8 { return false } }
        fields.append(s[start..<s.endIndex])
        func number(_ f: ArraySlice<UInt8>) -> Bool { !f.isEmpty && f.allSatisfy { $0 >= 48 && $0 <= 57 } }
        func numberPrefix(_ f: ArraySlice<UInt8>) -> Bool {  // "1973#0" in the old form
            let cut = f.firstIndex(of: UInt8(ascii: "#")) ?? f.endIndex
            return number(f[f.startIndex..<cut])
        }
        if fields.count == 7 || fields.count == 8 {
            return number(fields[1]) && number(fields[3]) && number(fields[4]) && number(fields[5]) && number(fields[6])
        }
        if fields.count == 5 { return number(fields[1]) && number(fields[2]) && number(fields[3]) && numberPrefix(fields[4]) }
        return false
    }

    /// MGI / DNBSEQ: a flow cell (letters and digits) then L<lane>C<3 digits>R<3 digits><digits>.
    static func isMGIName(_ s: ArraySlice<UInt8>) -> Bool {
        let b = Array(s)
        guard b.count >= 16 else { return false }
        var i = 0
        while i + 9 < b.count {
            if b[i] == UInt8(ascii: "L"), i >= 4, isDigit(b[i + 1]), b[i + 2] == UInt8(ascii: "C"),
               isDigit(b[i + 3]), isDigit(b[i + 4]), isDigit(b[i + 5]), b[i + 6] == UInt8(ascii: "R"),
               isDigit(b[i + 7]), isDigit(b[i + 8]), isDigit(b[i + 9]) {
                // the flow cell before L ends in digits; something follows R### (the read's number)
                return isDigit(b[i - 1]) && i + 10 < b.count && b[(i + 10)...].allSatisfy(isDigit)
            }
            i += 1
        }
        return false
    }
    @inline(__always) static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }

    /// The name without the comment, "/1" or "/2".
    static func baseName(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var end = s.firstIndex(where: { $0 == 32 || $0 == 9 }) ?? s.endIndex
        if end - s.startIndex >= 2, s[end - 2] == UInt8(ascii: "/"), s[end - 1] == UInt8(ascii: "1") || s[end - 1] == UInt8(ascii: "2") { end -= 2 }
        return s[s.startIndex..<end]
    }
}

// MARK: Accumulators

struct NameAccumulator {
    let paired: Bool
    var count = 0, illumina = 0, mgi = 0, pairs = 0, matesMatch = 0
    var example: String?
    init(paired: Bool) { self.paired = paired }
    mutating func add(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>?) {
        let base = ReadProfileDetector.baseName(a)
        if example == nil { example = String(decoding: base, as: UTF8.self) }
        classify(base)
        if let b {
            let bb = ReadProfileDetector.baseName(b)
            classify(bb)
            pairs += 1
            if base.elementsEqual(bb) { matesMatch += 1 }
        }
    }
    mutating func classify(_ s: ArraySlice<UInt8>) {
        count += 1
        if ReadProfileDetector.isMGIName(s) { mgi += 1 } else if ReadProfileDetector.isIlluminaName(s) { illumina += 1 }
    }
}

struct Accumulator {
    var count = 0
    var lengths = [Int](repeating: 0, count: 1024)     // exact up to 1023
    var longLengths: [Int: Int] = [:]
    var qual = [Int](repeating: 0, count: 256)          // quality bytes
    var bases = 0, nBases = 0, polyG = 0
    var homopolymer = [Int](repeating: 0, count: 257)   // longest run per read, capped at 256
    var flags: Set<String> = []

    mutating func add(_ r: FASTQHead.Record) {
        count += 1
        let len = r.seq.count
        if len < lengths.count { lengths[len] += 1 } else { longLengths[len, default: 0] += 1 }
        if r.qual.count != len { flags.insert("quality_length_mismatch") }
        for q in r.qual { qual[Int(q)] += 1 }
        bases += len
        // N, the 3' poly-G tail, the longest homopolymer before the tail, and the GC of the rest.
        var tail = 0
        var j = r.seq.endIndex
        while j > r.seq.startIndex, r.seq[j - 1] | 0x20 == UInt8(ascii: "g") { tail += 1; j -= 1 }
        var gc = 0, acgt = 0, run = 0, best = 0, last: UInt8 = 0
        for i in r.seq.startIndex..<j {
            let c = r.seq[i] & 0xDF  // upper case
            switch c {
            case UInt8(ascii: "N"): nBases += 1
            case UInt8(ascii: "G"), UInt8(ascii: "C"): gc += 1; acgt += 1
            case UInt8(ascii: "A"), UInt8(ascii: "T"): acgt += 1
            default: break
            }
            if c == last { run += 1 } else { run = 1; last = c }
            if run > best { best = run }
        }
        for i in j..<r.seq.endIndex where r.seq[i] & 0xDF == UInt8(ascii: "N") { nBases += 1 }
        if tail >= 10, acgt >= 20 {
            let g = Double(gc) / Double(acgt)
            if g > 0.2, g < 0.8 { polyG += 1 }
        } else if tail > best { best = tail }
        homopolymer[Swift.min(best, 256)] += 1
    }

    mutating func merge(_ o: Accumulator) {
        count += o.count
        for i in lengths.indices { lengths[i] += o.lengths[i] }
        for (k, v) in o.longLengths { longLengths[k, default: 0] += v }
        for i in qual.indices { qual[i] += o.qual[i] }
        bases += o.bases; nBases += o.nBases; polyG += o.polyG
        for i in homopolymer.indices { homopolymer[i] += o.homopolymer[i] }
        flags.formUnion(o.flags)
    }

    func sortedLengths() -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        for (l, n) in lengths.enumerated() where n > 0 { out.append((l, n)) }
        for (l, n) in longLengths.sorted(by: { $0.key < $1.key }) { out.append((l, n)) }
        return out
    }

    func lengthStats() -> ReadProfile.LengthStats {
        let h = sortedLengths()
        guard count > 0, let first = h.first, let lastL = h.last else {
            return .init(count: 0, min: 0, median: 0, p95: 0, p99: 0, max: 0, fixedLengthPct: 0, modalLength: 0)
        }
        func percentile(_ p: Double) -> Int {
            let target = Int((p * Double(count)).rounded(.up))
            var seen = 0
            for (l, n) in h { seen += n; if seen >= Swift.max(target, 1) { return l } }
            return lastL.0
        }
        let mode = h.max { $0.1 < $1.1 }!
        return .init(count: count, min: first.0, median: percentile(0.5), p95: percentile(0.95), p99: percentile(0.99), max: lastL.0,
                     fixedLengthPct: round2(100 * Double(mode.1) / Double(count)), modalLength: mode.0)
    }

    /// Percent of reads longer than `length`.
    func shareLonger(than length: Int) -> Double {
        let n = sortedLengths().filter { $0.0 > length }.reduce(0) { $0 + $1.1 }
        return round2(100 * Double(n) / Double(Swift.max(count, 1)))
    }

    func qualityFlags() -> ReadProfile.QualityFlags {
        let lo = qual.firstIndex { $0 > 0 } ?? 33, hi = qual.lastIndex { $0 > 0 } ?? 33
        // Phred+64 spans '@'..'h'; binned Phred+33 can be all high letters (NovaSeq's 'F'), so +64 needs a low end ≥ 64
        // and a high end above 'K'.
        let offset = lo >= 64 && hi > 75 ? 64 : 33
        var distinct = 0, total = 0, q20 = 0, q30 = 0, q40 = 0
        for (byte, n) in qual.enumerated() where n > 0 {
            distinct += 1; total += n
            let q = byte - offset
            if q >= 20 { q20 += n }
            if q >= 30 { q30 += n }
            if q >= 40 { q40 += n }
        }
        let t = Double(Swift.max(total, 1))
        var hp99 = 0, seen = 0
        let target = Int((0.99 * Double(count)).rounded(.up))
        for (l, n) in homopolymer.enumerated() where n > 0 { seen += n; if seen >= Swift.max(target, 1) { hp99 = l; break } }
        return .init(phredOffset: offset, isBinnedQ: distinct > 0 && distinct <= 8, distinctQ: distinct,
                     q20Pct: round2(100 * Double(q20) / t), q30Pct: round2(100 * Double(q30) / t), q40Pct: round2(100 * Double(q40) / t),
                     polyGTailPct: round2(100 * Double(polyG) / Double(Swift.max(count, 1))),
                     nRatePct: round3(100 * Double(nBases) / Double(Swift.max(bases, 1))), homopolymerP99: hp99)
    }
}

@inline(__always) func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
@inline(__always) func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

// MARK: Streaming head of a FASTQ (plain, gzip, BGZF)

/// Records from the start of a FASTQ, inflated as they are read through one buffer (a few MB at most), so profiling the
/// head of a 60 GB file reads only what it needs.
final class FASTQHead {
    struct Record { var name: ArraySlice<UInt8>; var seq: ArraySlice<UInt8>; var qual: ArraySlice<UInt8> }

    private let handle: FileHandle
    private var gzip = false
    private var stream = z_stream()
    private var streamOpen = false
    private var input = Data()
    private var inputAt = 0
    private var eof = false
    private var buffer: [UInt8] = []
    private var at = 0
    private(set) var truncated = false
    private(set) var malformed = false
    private let chunk = 1 << 20

    init(url: URL) throws {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw ReadProfileError.unreadable(url.path) }
        handle = h
        let head = (try? h.read(upToCount: 2)) ?? Data()
        try? h.seek(toOffset: 0)
        gzip = head.count == 2 && head[head.startIndex] == 0x1F && head[head.startIndex + 1] == 0x8B
        if gzip {
            guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw ReadProfileError.unreadable(url.path)
            }
            streamOpen = true
        }
    }
    deinit {
        if streamOpen { inflateEnd(&stream) }
        try? handle.close()
    }

    /// Adds about a megabyte of text to the buffer; false at the end of the file.
    private func fill() -> Bool {
        if at > 0 { buffer.removeFirst(at); at = 0 }
        guard !eof else { return false }
        if !gzip {
            guard let d = try? handle.read(upToCount: chunk), !d.isEmpty else { eof = true; return false }
            buffer.append(contentsOf: d)
            return true
        }
        var produced = 0
        while produced == 0 {
            if inputAt >= input.count {
                guard let d = try? handle.read(upToCount: chunk), !d.isEmpty else { eof = true; return false }
                input = d; inputAt = 0
            }
            let old = buffer.count
            buffer.append(contentsOf: repeatElement(0, count: chunk))
            var status: Int32 = Z_OK
            input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                buffer.withUnsafeMutableBufferPointer { out in
                    stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress! + inputAt)
                    stream.avail_in = uInt(input.count - inputAt)
                    stream.next_out = out.baseAddress! + old
                    stream.avail_out = uInt(chunk)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    inputAt = input.count - Int(stream.avail_in)
                    produced = chunk - Int(stream.avail_out)
                }
            }
            buffer.removeLast(chunk - produced)
            if status == Z_STREAM_END {
                // A member ended (BGZF is thousands of them): the next one starts where this stopped.
                if inflateReset(&stream) != Z_OK { eof = true; return produced > 0 }
            } else if status != Z_OK && status != Z_BUF_ERROR {
                eof = true; return produced > 0
            }
        }
        return true
    }

    /// The next whole record; nil at the end (a cut last record sets `truncated`, a broken one `malformed`).
    func next() -> Record? {
        while true {
            var ends: [Int] = []
            var i = at
            while ends.count < 4, i < buffer.count {
                if let nl = buffer[i...].firstIndex(of: 0x0A) { ends.append(nl); i = nl + 1 } else { break }
            }
            if ends.count == 4 {
                let s = at
                func line(_ a: Int, _ b: Int) -> ArraySlice<UInt8> {
                    var e = b; if e > a, buffer[e - 1] == 0x0D { e -= 1 }
                    return buffer[a..<e]
                }
                let h = line(s, ends[0]), q = line(ends[2] + 1, ends[3])
                guard h.first == UInt8(ascii: "@"), buffer[ends[1] + 1] == UInt8(ascii: "+") else { malformed = true; return nil }
                at = ends[3] + 1
                return Record(name: h.dropFirst(), seq: line(ends[0] + 1, ends[1]), qual: q)
            }
            if !fill() {
                // A last record without its final newline counts; anything shorter is cut.
                let rest = buffer[at...]
                let lines = rest.split(separator: 0x0A, omittingEmptySubsequences: false)
                if lines.count == 4, lines[0].first == UInt8(ascii: "@"), lines[2].first == UInt8(ascii: "+"), !lines[3].isEmpty {
                    at = buffer.count
                    return Record(name: lines[0].dropFirst(), seq: lines[1], qual: lines[3])
                }
                if rest.contains(where: { $0 != 0x0A && $0 != 0x0D }) { truncated = true }
                return nil
            }
        }
    }
}
