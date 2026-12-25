import Foundation

/// The reference genome's real bases at evenly spaced places along a chromosome, for the genome strip (16 December 2026,
/// the person's wish: what lights up is the genome being read, not a made-up pattern). Read through the FASTA's .fai: each
/// place is one short read at a known offset, so a few hundred places cost a few hundred small reads, about a millisecond,
/// and nothing is held but the letters. An uncompressed FASTA only (bgzip and gzip are skipped: no strip from them).
public enum ReferenceSample {
    /// One .fai line: where a contig's bases begin in the file and how its lines are laid out.
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var length: Int
        public var offset: UInt64
        public var lineBases: Int
        public var lineWidth: Int
    }

    /// How far past a place to look for a base when it falls in a gap (N): 2 kb, so a short run of N is passed over and a
    /// centromere or a telomere stays a gap.
    public static let lookAhead = 2_048

    /// The .fai beside `fasta`, by contig name.
    public static func index(of fasta: URL) -> [String: Entry]? {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: fasta.path + ".fai"), encoding: .utf8) else { return nil }
        var entries: [String: Entry] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t")
            guard f.count >= 5, let length = Int(f[1]), let offset = UInt64(f[2]), let bases = Int(f[3]), let width = Int(f[4]),
                  bases > 0, width >= bases else { continue }
            entries[String(f[0])] = Entry(name: String(f[0]), length: length, offset: offset, lineBases: bases, lineWidth: width)
        }
        return entries.isEmpty ? nil : entries
    }

    /// The contig for a chromosome named as the genome strip names it ("1", "X", "MT"), whether the FASTA says "chr1" or "1",
    /// "chrM" or "MT".
    public static func entry(for chromosome: String, in index: [String: Entry]) -> Entry? {
        let names = chromosome == "MT" ? ["MT", "chrM", "chrMT", "M"] : [chromosome, "chr" + chromosome]
        return names.lazy.compactMap { index[$0] }.first
    }

    /// `count` bases, the i-th from the middle of the i-th of `count` equal stretches of the contig; nil where the reference
    /// has only N there (a gap). Upper-cased; soft-masked repeats count as bases.
    public static func bases(of entry: Entry, count: Int, in file: FileHandle) -> [Character?] {
        guard count > 0, entry.length > 0 else { return [] }
        return (0..<count).map { i in
            let position = Int((Double(i) + 0.5) * Double(entry.length) / Double(count))
            return firstBase(of: entry, from: min(position, entry.length - 1), in: file)
        }
    }

    /// The first A, C, G, or T at or after `position` (0-based) within `lookAhead` bases, else nil.
    static func firstBase(of entry: Entry, from position: Int, in file: FileHandle) -> Character? {
        // Most places are a base at once: a short read first, the whole look-ahead only in a gap (6 MB read for a genome
        // became about 0.4 MB, 16 December 2026).
        if let base = firstBase(of: entry, from: position, within: 64, in: file) { return base }
        return firstBase(of: entry, from: position, within: lookAhead, in: file)
    }

    static func firstBase(of entry: Entry, from position: Int, within span: Int, in file: FileHandle) -> Character? {
        let want = min(span, entry.length - position)
        guard want > 0 else { return nil }
        let start = byteOffset(of: entry, position: position)
        let end = byteOffset(of: entry, position: position + want - 1) + 1
        guard (try? file.seek(toOffset: start)) != nil, let data = try? file.read(upToCount: Int(end - start)) else { return nil }
        for byte in data {
            switch byte {
            case UInt8(ascii: "A"), UInt8(ascii: "a"): return "A"
            case UInt8(ascii: "C"), UInt8(ascii: "c"): return "C"
            case UInt8(ascii: "G"), UInt8(ascii: "g"): return "G"
            case UInt8(ascii: "T"), UInt8(ascii: "t"): return "T"
            default: continue
            }
        }
        return nil
    }

    static func byteOffset(of entry: Entry, position: Int) -> UInt64 {
        entry.offset + UInt64(position / entry.lineBases * entry.lineWidth + position % entry.lineBases)
    }
}
