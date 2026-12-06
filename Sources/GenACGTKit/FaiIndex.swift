import Foundation

/// A FASTA's .fai, the table of contents every tool reads a genome through (name, length, offset, bases and bytes per
/// line). It is a few kB and the same for every copy of the same file, so GenACGT keeps one per genome and lays it beside
/// the FASTA when the FASTA comes (a download, back from the Trash) instead of reading 3 GB to make it again.
public enum FaiIndex {
    public struct Entry: Sendable, Equatable {
        public var name: String
        public var length: Int64
        public var offset: Int64
        public var lineBases: Int64
        public var lineBytes: Int64
    }

    public static func parse(_ text: String) -> [Entry]? {
        var entries: [Entry] = []
        for line in text.split(separator: "\n") where !line.isEmpty {
            let f = line.split(separator: "\t")
            guard f.count >= 5, let length = Int64(f[1]), let offset = Int64(f[2]), let bases = Int64(f[3]), let bytes = Int64(f[4]),
                  bases > 0, bytes >= bases else { return nil }
            entries.append(Entry(name: String(f[0]), length: length, offset: offset, lineBases: bases, lineBytes: bytes))
        }
        return entries.isEmpty ? nil : entries
    }

    /// Where the FASTA ends by this table: the last sequence's start, its bases, and the line ends after each of its lines.
    public static func fileEnd(_ entries: [Entry]) -> Int64? {
        guard let last = entries.max(by: { $0.offset < $1.offset }) else { return nil }
        let lines = (last.length + last.lineBases - 1) / last.lineBases
        return last.offset + last.length + lines * (last.lineBytes - last.lineBases)
    }

    /// Whether this .fai describes a plain FASTA of `fileSize` bytes: it ends where the table says (a stray last newline
    /// or two allowed). A table of another file of the same name ends elsewhere.
    public static func fits(_ text: String, fileSize: Int64) -> Bool {
        guard let entries = parse(text), let end = fileEnd(entries) else { return false }
        return fileSize >= end && fileSize <= end + 2
    }
}
