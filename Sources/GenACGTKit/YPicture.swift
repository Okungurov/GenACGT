import Foundation

/// The whole chrY of one file, kept small (9 December 2026, the person's plan): what the file shows beyond the reference
/// and where it was read, so the SNPs of a tree that does not exist yet are placed with no file, as `YPileup` does for the
/// markers known today. About 99.9% of a kit's Y bases are the reference's, so only these are kept:
///  - the runs a read covered, in depth bands (a base of a run is read the band's lower bound of times);
///  - the positions where reads differ from the reference by 10% or more of them, or any read of three or fewer
///    (the same 0.9 majority the calls use; a lone sequencing error under 4+ reads is noise and is left out), with their A, C, G, T.
/// The reference's own base is not kept: a new marker's position gets it from the build's FASTA (`reference`).
public struct YPicture: Sendable, Equatable {
    public var build: String
    var packed: Data

    static let kind = "ypicture"
    /// A band's lower bound: depth 1, 2, 3, 4–5, 6–9, 10–19, 20–39, 40 or more.
    static let bands = [1, 2, 3, 4, 6, 10, 20, 40]

    static func band(of depth: Int) -> Int? {
        guard depth >= 1 else { return nil }
        return bands.lastIndex { $0 <= depth }
    }

    public init(build: String, packed: Data) {
        self.build = build
        self.packed = packed
    }

    /// Built from chrY's pileup a line at a time, never held whole.
    public struct Builder {
        var runs: [UInt8] = []
        var variants: [UInt8] = []
        var runStart = 0, runEnd = 0, runBand = -1
        var lastRunEnd = 0, lastVariant = 0
        public private(set) var covered = 0, differing = 0
        /// chrY of the build's genome, for a file read with none: mpileup gives N for every reference base then, and with no
        /// base to compare with every position was kept as differing (23 December 2026: 21.5 MB for one 22.1x GRCh38 BAM
        /// against 0.5–3.6 for the others). The genome is not given to mpileup for this: with one it adjusts the base
        /// qualities (BAQ), and the reads counted, so the calls, could change.
        let bases: YReferenceBases?

        public init(bases: YReferenceBases? = nil) { self.bases = bases }

        /// One position: reference base letter, depth, A, C, G, T counts.
        public mutating func add(position: Int, ref: UInt8, depth: Int, counts: [Int]) {
            if let band = YPicture.band(of: depth) {
                if band == runBand, position == runEnd {
                    runEnd += 1
                } else {
                    closeRun()
                    runStart = position; runEnd = position + 1; runBand = band
                }
                covered += 1
            }
            let total = counts.reduce(0, +)
            guard total > 0 else { return }
            let refIndex = YPicture.index(of: ref) ?? bases?.index(at: position)
            guard YPicture.differs(counts, total: total, refIndex: refIndex) else { return }
            Varint.write(position - lastVariant, to: &variants); lastVariant = position
            for c in counts { Varint.write(c, to: &variants) }
            differing += 1
        }

        mutating func closeRun() {
            guard runBand >= 0 else { return }
            Varint.write(runStart - lastRunEnd, to: &runs)
            Varint.write(runEnd - runStart, to: &runs)
            runs.append(UInt8(runBand))
            lastRunEnd = runEnd
            runBand = -1
        }

        public mutating func finish(build: String) -> YPicture {
            closeRun()
            var body: [UInt8] = []
            let name = Array(build.utf8)
            Varint.write(name.count, to: &body); body += name
            Varint.write(runs.count, to: &body)
            Varint.write(variants.count, to: &body)
            body += runs; body += variants
            return YPicture(build: build, packed: Packing.deflate(body))
        }
    }

    /// Whether the reads of a position are kept as differing from the reference; with its base not known, always.
    static func differs(_ counts: [Int], total: Int, refIndex: Int?) -> Bool {
        let other = refIndex.map { total - counts[$0] } ?? total
        return other > 0 && (total <= 3 || Double(other) / Double(total) >= 0.1)
    }

    /// Far more than a file read against its genome leaves (0.5–3.6 MB): it was read with none, and `slimmed` is due.
    public var holdsReference: Bool { packed.count > 6 << 20 }

    /// A picture read with no genome, with the positions that only hold the reference's own base taken out, as if the bases
    /// had been known when it was read. Gone through a position at a time: opened whole, the 23.5 million of one BAM are
    /// as many arrays. nil when it cannot be read.
    public func slimmed(by bases: YReferenceBases) -> YPicture? {
        guard let raw = Packing.inflate(packed) else { return nil }
        var reader = Varint.Reader(raw)
        guard let n = reader.next(), let name = reader.take(n), let runLength = reader.next(), let variantLength = reader.next(),
              let runs = reader.take(runLength), reader.index + variantLength <= raw.count else { return nil }
        let end = reader.index + variantLength
        var kept: [UInt8] = [], position = 0, last = 0, counts = [0, 0, 0, 0]
        while reader.index < end {
            guard let delta = reader.next() else { return nil }
            position += delta
            for i in 0..<4 { guard let c = reader.next() else { return nil }; counts[i] = c }
            guard Self.differs(counts, total: counts.reduce(0, +), refIndex: bases.index(at: position)) else { continue }
            Varint.write(position - last, to: &kept); last = position
            for c in counts { Varint.write(c, to: &kept) }
        }
        var body: [UInt8] = []
        Varint.write(name.count, to: &body); body += name
        Varint.write(runs.count, to: &body)
        Varint.write(kept.count, to: &body)
        body += runs; body += kept
        return YPicture(build: build, packed: Packing.deflate(body))
    }

    static func index(of base: UInt8) -> Int? {
        switch base {
        case 65, 97: 0
        case 67, 99: 1
        case 71, 103: 2
        case 84, 116: 3
        default: nil
        }
    }

    /// One `samtools mpileup` line (chr, position, reference base, depth, bases, qualities) by its bytes: the whole of chrY
    /// is a few tens of millions of lines. Indels and read marks are skipped, "." and "," the
    /// reference base.
    public static func parse(_ line: Substring) -> (position: Int, ref: UInt8, call: PileupCall)? {
        var line = line
        return line.withUTF8 { bytes -> (Int, UInt8, PileupCall)? in
            var fields: [Range<Int>] = []
            fields.reserveCapacity(6)
            var start = 0
            for i in 0..<bytes.count where bytes[i] == 9 {
                fields.append(start..<i); start = i + 1
                if fields.count == 5 { break }
            }
            if fields.count == 4 { fields.append(start..<bytes.count) }
            guard fields.count >= 5, fields[1].count > 0, fields[2].count > 0 else { return nil }
            var position = 0
            for i in fields[1] { guard bytes[i] >= 48, bytes[i] <= 57 else { return nil }; position = position * 10 + Int(bytes[i] - 48) }
            var depth = 0
            for i in fields[3] { guard bytes[i] >= 48, bytes[i] <= 57 else { return nil }; depth = depth * 10 + Int(bytes[i] - 48) }
            let ref = bytes[fields[2].lowerBound] & 0xDF
            let refIndex = index(of: ref)
            var counts = [0, 0, 0, 0]
            var i = fields[4].lowerBound
            let end = fields[4].upperBound
            while i < end {
                let c = bytes[i]
                switch c {
                case 94: i += 1                       // ^ and the mapping quality after it
                case 43, 45:                          // + or -: an indel's length and its bases
                    var j = i + 1, length = 0
                    while j < end, bytes[j] >= 48, bytes[j] <= 57 { length = length * 10 + Int(bytes[j] - 48); j += 1 }
                    i = j + length - 1
                case 46, 44: if let refIndex { counts[refIndex] += 1 }
                default: if let k = index(of: c) { counts[k] += 1 }
                }
                i += 1
            }
            return (position, ref, PileupCall(depth: depth, counts: counts))
        }
    }

    /// The picture opened: runs and differing positions to look up.
    public struct Opened: Sendable {
        var starts: [Int] = [], ends: [Int] = [], bands: [UInt8] = []
        var variantPositions: [Int] = [], variantCounts: [[Int]] = []

        /// The reads at a position: the differing ones as read; else, inside a run, the band's depth all on the
        /// reference base; else nil (not read, or the reference is not known).
        public func call(at position: Int, reference: Character?) -> PileupCall? {
            if let v = variantPositions.binarySearch(position) {
                let counts = variantCounts[v]
                return PileupCall(depth: counts.reduce(0, +), counts: counts)
            }
            guard let r = reference?.asciiValue.flatMap({ YPicture.index(of: $0) }) else { return nil }
            // The last run starting at or before the position.
            var lo = 0, hi = starts.count
            while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= position { lo = mid + 1 } else { hi = mid } }
            guard lo > 0, position < ends[lo - 1] else { return nil }
            let depth = YPicture.bands[Int(bands[lo - 1])]
            var counts = [0, 0, 0, 0]
            counts[r] = depth
            return PileupCall(depth: depth, counts: counts)
        }
    }

    public func opened() -> Opened? {
        guard let raw = Packing.inflate(packed) else { return nil }
        var reader = Varint.Reader(raw)
        guard let n = reader.next(), reader.take(n) != nil, let runLength = reader.next(), let variantLength = reader.next(),
              let runBytes = reader.take(runLength), let variantBytes = reader.take(variantLength) else { return nil }
        var result = Opened()
        var r = Varint.Reader(runBytes), at = 0
        while !r.isAtEnd {
            guard let gap = r.next(), let length = r.next(), let band = r.take(1) else { return nil }
            at += gap
            result.starts.append(at); result.ends.append(at + length); result.bands.append(band[0])
            at += length
        }
        var v = Varint.Reader(variantBytes), position = 0
        while !v.isAtEnd {
            guard let delta = v.next() else { return nil }
            position += delta
            var counts: [Int] = []
            for _ in 0..<4 { guard let c = v.next() else { return nil }; counts.append(c) }
            result.variantPositions.append(position); result.variantCounts.append(counts)
        }
        return result
    }

    /// The reading as a row of its own; its name is a hash of its bytes (the same picture, the same row).
    public func store(in vault: SessionVault) throws -> String {
        let name = Packing.name(of: packed)
        if (try vault.shared(Self.kind, name)) == nil { try vault.setShared(Self.kind, name, packed) }
        return name
    }

    public static func load(_ name: String, in vault: SessionVault) -> YPicture? {
        guard let blob = (try? vault.shared(kind, name)) ?? nil, let raw = Packing.inflate(blob) else { return nil }
        var reader = Varint.Reader(raw)
        guard let n = reader.next(), let build = reader.take(n) else { return nil }
        return YPicture(build: String(decoding: build, as: UTF8.self), packed: blob)
    }
}

private extension Array where Element == Int {
    /// The index of a value in a sorted array.
    func binarySearch(_ value: Int) -> Int? {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if self[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo < count && self[lo] == value ? lo : nil
    }
}

/// chrY's bases of a build's FASTA, so a marker the file covered with the reference's own base is read as that base.
public struct YReferenceBases: Sendable {
    let first: Int
    let bases: [UInt8]

    /// chrY from the FASTA by `samtools faidx` (an index is made beside it when missing); nil when it has no Y or cannot be read.
    public static func load(fasta: URL, samtools: URL, environment: [String: String]) -> YReferenceBases? {
        for name in ["chrY", "Y"] {
            let out = ForensicsReader.output(samtools, ["faidx", fasta.path, name], environment: environment, limit: 100 << 20)
            guard out.status == 0 else { continue }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(out.text.utf8.count)
            for line in out.text.split(separator: "\n").dropFirst() { bytes += Array(line.utf8) }
            if !bytes.isEmpty { return YReferenceBases(first: 1, bases: bytes) }
        }
        return nil
    }

    /// The base at a 1-based position as its place in A, C, G, T; nil as `base(at:)`.
    func index(at position: Int) -> Int? {
        let i = position - first
        return i >= 0 && i < bases.count ? YPicture.index(of: bases[i]) : nil
    }

    /// The base at a 1-based position, upper case; nil outside the contig or for a base other than A, C, G, T.
    public func base(at position: Int) -> Character? {
        let i = position - first
        guard i >= 0, i < bases.count else { return nil }
        switch bases[i] {
        case 65, 97: return "A"
        case 67, 99: return "C"
        case 71, 103: return "G"
        case 84, 116: return "T"
        default: return nil
        }
    }
}
