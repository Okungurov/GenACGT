import Foundation

/// AlphaMissense's table is BGZF (blocks of at most 64 kB, each inflated on its own) and sorted by chromosome and position:
/// a map of where each block begins in the genome lets a report inflate only the blocks its variants fall in, not the whole
/// table (71.7 million lines: 85 s with gzip | awk on an M5 Pro, 5 December 2026). The map is made once from the table
/// (every block inflated by libdeflate on every core, `BGZF`), kept beside it (`AlphaMissense.index`), and made again when
/// the table's size or date changes.
public struct AlphaMissenseIndex: Sendable, Codable, Equatable {
    /// The chromosomes in the table's order (chr1, chr10, chr11…: it is sorted as text).
    public var chromosomes: [String]
    /// Each block's offset in the file, then the chromosome (index into `chromosomes`) and position of the first whole line
    /// that begins in it. A block with none (the empty block that ends the file) takes the next one's, the last ones past
    /// every place (`beyond`): a search never starts in a block that holds nothing.
    public var offsets: [Int64]
    public var chromosome: [UInt8]
    public var position: [UInt32]
    /// The table it was made from.
    public var tableSize: Int64
    public var tableDate: Double

    /// The kept map when it is the table's, else one made now and kept (written beside itself, put in place whole).
    public static func load(table: URL, kept: URL) throws -> (index: AlphaMissenseIndex, made: Bool) {
        let (size, date) = stamp(table)
        if let data = try? Data(contentsOf: kept), let index = try? JSONDecoder().decode(AlphaMissenseIndex.self, from: data),
           index.tableSize == size, index.tableDate == date, !index.offsets.isEmpty {
            return (index, false)
        }
        let index = try build(table: table)
        let partial = kept.appendingPathExtension("partial")
        try JSONEncoder().encode(index).write(to: partial)
        try? FileManager.default.removeItem(at: kept)
        try FileManager.default.moveItem(at: partial, to: kept)
        return (index, true)
    }

    static func stamp(_ url: URL) -> (Int64, Double) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes?[.size] as? NSNumber)?.int64Value ?? 0,
                (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    /// Past every chromosome and position.
    static let beyond: (UInt8, UInt32) = (.max, .max)

    public enum Failure: Error, LocalizedError {
        case notBGZF(Int64)
        public var errorDescription: String? {
            switch self {
            case .notBGZF(let at): "AlphaMissense's table is not in blocks (BGZF) at byte \(at): download it again."
            }
        }
    }

    /// Reads every block's header, then inflates the blocks on every core for each one's first whole line.
    public static func build(table: URL) throws -> AlphaMissenseIndex {
        let data = try Data(contentsOf: table, options: .alwaysMapped)
        let (size, date) = stamp(table)
        var index = AlphaMissenseIndex(chromosomes: [], offsets: [], chromosome: [], position: [], tableSize: size, tableDate: date)
        var lengths: [Int] = []
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var at = 0
            while at < bytes.count {
                guard let length = BGZF.blockLength(bytes, at) else { throw Failure.notBGZF(Int64(at)) }
                index.offsets.append(Int64(at))
                lengths.append(length)
                at += length
            }
        }
        let firsts = Lines(count: index.offsets.count)
        let offsets = index.offsets, blockLengths = lengths
        DispatchQueue.concurrentPerform(iterations: (offsets.count + 255) / 256) { batch in
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in (batch * 256)..<min(offsets.count, batch * 256 + 256) {
                    firsts.set(i, BGZF.inflateBlock(bytes, Int(offsets[i]), blockLengths[i]).flatMap(firstWholeLine))
                }
            }
        }
        // Chromosomes numbered in the table's order, then a block with no line takes the next one's place (`beyond` at the end).
        var names: [String: UInt8] = [:]
        let found: [(UInt8, UInt32)?] = firsts.all.map { first in
            first.map { first in
                let id = names[first.chrom] ?? {
                    let id = UInt8(index.chromosomes.count)
                    index.chromosomes.append(first.chrom)
                    names[first.chrom] = id
                    return id
                }()
                return (id, first.position)
            }
        }
        var next = beyond
        var keys = [(UInt8, UInt32)](repeating: beyond, count: found.count)
        for i in found.indices.reversed() {
            if let key = found[i] { next = key }
            keys[i] = next
        }
        index.chromosome = keys.map(\.0)
        index.position = keys.map(\.1)
        return index
    }

    /// Each block's first whole line, written by many threads.
    private final class Lines: @unchecked Sendable {
        private var items: [(chrom: String, position: UInt32)?]
        private let lock = NSLock()
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ value: (chrom: String, position: UInt32)?) { lock.lock(); items[i] = value; lock.unlock() }
        var all: [(chrom: String, position: UInt32)?] { lock.lock(); defer { lock.unlock() }; return items }
    }

    /// AlphaMissense's lines for `keys` (as `AlphaMissense.variantKeys` writes them: CHROM:POS:REF:ALT, then the genotype's
    /// fields), each followed by its key's fields: what reading the whole table with gzip | awk printed until 5 December 2026 (85 s), in the table's order.
    public func matches(keys text: String, table: URL) throws -> String {
        var fields: [String: String] = [:]
        var targets: [UInt64] = []
        let ids = Dictionary(uniqueKeysWithValues: chromosomes.enumerated().map { ($1, UInt8($0)) })
        for line in text.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let key = line[..<tab]
            let parts = key.split(separator: ":")
            guard parts.count == 4, let id = ids[String(parts[0])], let position = UInt32(parts[1]) else { continue }
            fields[String(key)] = String(line[line.index(after: tab)...])
            targets.append(UInt64(id) << 32 | UInt64(position))
        }
        guard !targets.isEmpty else { return "" }
        let keyOf = (0..<offsets.count).map { UInt64(chromosome[$0]) << 32 | UInt64(position[$0]) }
        // Each place goes to the last block whose first line lies before it: its lines start there or in the blocks after.
        var groups: [Int: Set<UInt64>] = [:]
        for target in Set(targets) {
            var low = 0, high = keyOf.count
            while low < high {
                let middle = (low + high) / 2
                if keyOf[middle] < target { low = middle + 1 } else { high = middle }
            }
            groups[max(0, low - 1), default: []].insert(target)
        }
        let data = try Data(contentsOf: table, options: .alwaysMapped)
        let order = groups.keys.sorted()
        let found = Results(count: order.count)
        let wantedByGroup = groups, fieldsOf = fields, offsets = self.offsets
        // Each group on its own core: it inflates its blocks and keeps its lines (the table's order is kept by the groups').
        DispatchQueue.concurrentPerform(iterations: order.count) { n in
            let first = order[n], wanted = wantedByGroup[first]!, furthest = wanted.max()!
            var result = ""
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let bytes = raw.bindMemory(to: UInt8.self)
                var text: [UInt8] = []
                var block = first, start = 0, done = false
                while !done, block < offsets.count {
                    let end = block + 1 < offsets.count ? Int(offsets[block + 1]) : bytes.count
                    // A block that does not inflate is a damaged table: the lookup fails, never skips its variants.
                    guard let inflated = BGZF.inflateBlock(bytes, Int(offsets[block]), end - Int(offsets[block])) else {
                        found.damaged(); return
                    }
                    text += inflated
                    block += 1
                    // Whole lines only; the rest waits for the next block.
                    while let newline = text[start...].firstIndex(of: 0x0A) {
                        let line = text[start..<newline]
                        start = newline + 1
                        guard let place = Self.place(line, ids: ids) else { continue }
                        if place > furthest { done = true; break }
                        guard wanted.contains(place), let row = String(bytes: line, encoding: .utf8) else { continue }
                        let columns = row.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                        guard columns.count >= 4 else { continue }
                        if let extra = fieldsOf["\(columns[0]):\(columns[1]):\(columns[2]):\(columns[3])"] { result += row + "\t" + extra + "\n" }
                    }
                }
            }
            found.set(n, result)
        }
        if found.isDamaged { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: table.path]) }
        return found.joined()
    }

    /// The groups' lines, each written by its own thread.
    private final class Results: @unchecked Sendable {
        private var parts: [String]
        private var broken = false
        private let lock = NSLock()
        init(count: Int) { parts = Array(repeating: "", count: count) }
        func damaged() { lock.lock(); broken = true; lock.unlock() }
        var isDamaged: Bool { lock.lock(); defer { lock.unlock() }; return broken }
        func set(_ n: Int, _ text: String) { lock.lock(); parts[n] = text; lock.unlock() }
        func joined() -> String { lock.lock(); defer { lock.unlock() }; return parts.joined() }
    }

    /// A line's chromosome and position as one sortable number; nil for a comment or a chromosome the map does not know.
    static func place(_ line: ArraySlice<UInt8>, ids: [String: UInt8]) -> UInt64? {
        guard let first = line.first, first != UInt8(ascii: "#"), let tab = line.firstIndex(of: 0x09),
              let name = String(bytes: line[line.startIndex..<tab], encoding: .ascii), let id = ids[name] else { return nil }
        var position: UInt64 = 0
        var at = tab + 1
        while at < line.endIndex, line[at] >= 0x30, line[at] <= 0x39 {
            position = position * 10 + UInt64(line[at] - 0x30)
            at += 1
        }
        return UInt64(id) << 32 | position
    }

    /// The first line that begins after the block's first newline (the text before it may be a line's end), not a comment.
    static func firstWholeLine(_ text: [UInt8]) -> (chrom: String, position: UInt32)? {
        guard var start = text.firstIndex(of: 0x0A).map({ $0 + 1 }) else { return nil }
        while let end = text[start...].firstIndex(of: 0x0A) {
            let line = text[start..<end]
            start = end + 1
            guard line.first != UInt8(ascii: "#"), let tab = line.firstIndex(of: 0x09),
                  let chrom = String(bytes: line[line.startIndex..<tab], encoding: .ascii) else { continue }
            var position: UInt32 = 0
            var at = tab + 1
            while at < line.endIndex, line[at] >= 0x30, line[at] <= 0x39 {
                position = position &* 10 &+ UInt32(line[at] - 0x30)
                at += 1
            }
            return (chrom, position)
        }
        return nil
    }

    /// The coding stretches AlphaMissense covers (`AlphaMissense.regions`): its positions joined where under 102 bases apart,
    /// one "chrom<TAB>start<TAB>end" line each, as `regionsProgram` (gzip -dc | awk) wrote them, from the blocks inflated
    /// on every core (libdeflate) a thousand at a time and read in order.
    public static func codingStretches(table: URL, to output: URL) throws {
        let data = try Data(contentsOf: table, options: .alwaysMapped)
        var blocks: [(Int, Int)] = []
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var at = 0
            while at < bytes.count {
                guard let length = BGZF.blockLength(bytes, at) else { throw Failure.notBGZF(Int64(at)) }
                blocks.append((at, length))
                at += length
            }
        }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        var out = Data()
        var carry: [UInt8] = []
        var chrom: [UInt8] = [], start = 0, end = 0
        func flush() { if !chrom.isEmpty { out.append(contentsOf: chrom); out.append(contentsOf: Array("\t\(start)\t\(end)\n".utf8)) } }
        func take(_ line: ArraySlice<UInt8>) {
            guard let first = line.first, first != UInt8(ascii: "#"), let tab = line.firstIndex(of: 0x09) else { return }
            var position = 0, at = tab + 1
            while at < line.endIndex, line[at] >= 0x30, line[at] <= 0x39 { position = position * 10 + Int(line[at] - 0x30); at += 1 }
            let name = line[line.startIndex..<tab]
            if name.elementsEqual(chrom), position <= end + 101 {
                if position > end { end = position }
            } else {
                flush()
                chrom = Array(name); start = position; end = position
            }
        }
        let batch = 1024, all = blocks
        for first in stride(from: 0, to: all.count, by: batch) {
            let range = first..<min(all.count, first + batch)
            let texts = Texts(count: range.count)
            DispatchQueue.concurrentPerform(iterations: range.count) { i in
                data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    let (at, length) = all[range.lowerBound + i]
                    texts.set(i, BGZF.inflateBlock(raw.bindMemory(to: UInt8.self), at, length) ?? [])
                }
            }
            for text in texts.all {
                var lineStart = 0
                for i in 0..<text.count where text[i] == 0x0A {
                    if carry.isEmpty { take(text[lineStart..<i]) } else { carry += text[lineStart..<i]; take(carry[...]); carry.removeAll(keepingCapacity: true) }
                    lineStart = i + 1
                }
                carry += text[lineStart...]
            }
            if out.count > 1 << 20 { try handle.write(contentsOf: out); out.removeAll(keepingCapacity: true) }
        }
        if !carry.isEmpty { take(carry[...]) }
        flush()
        try handle.write(contentsOf: out)
    }

    /// The blocks of a batch, inflated by many threads.
    private final class Texts: @unchecked Sendable {
        private var items: [[UInt8]]
        private let lock = NSLock()
        init(count: Int) { items = Array(repeating: [], count: count) }
        func set(_ i: Int, _ value: [UInt8]) { lock.lock(); items[i] = value; lock.unlock() }
        var all: [[UInt8]] { lock.lock(); defer { lock.unlock() }; return items }
    }
}
