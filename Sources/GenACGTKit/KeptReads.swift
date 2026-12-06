import CryptoKit
import Foundation

// What GenACGT reads from a file and keeps in the database so that a new tree, new rules, or a new list (YFull's SNPs,
// ClinVar's variants) can be applied again with the file gone or on a disk not connected. Kept small (21 November 2026:
// 23 Y readings were 30 MB of base64 in JSON, 2 MB a file, the same for a BAM and its CRAM):
//  - a reading is its own row (kind ypileup), named by a hash of its bytes: the same reads, however many files carry them,
//    are one row, and the haplogroup record holds only the name (`HaplogroupResults.pileupRef`);
//  - the positions are one list per build (kind ypositions), which only grows: a reading is the counts in the list's order;
//  - counts are stored by column: the base most reads carry and its count, the others only where there are any.

/// A varint writer and reader, the one encoding every kept reading uses.
enum Varint {
    static func write(_ value: Int, to out: inout [UInt8]) {
        var v = UInt64(max(0, value))
        while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }

    /// Signed: zigzag, so small negatives stay small.
    static func writeSigned(_ value: Int, to out: inout [UInt8]) {
        write(value >= 0 ? value << 1 : ((-value) << 1) - 1, to: &out)
    }

    struct Reader {
        let bytes: [UInt8]
        var index = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }
        var isAtEnd: Bool { index >= bytes.count }

        mutating func next() -> Int? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while index < bytes.count {
                let byte = bytes[index]; index += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return Int(value) }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }

        mutating func nextSigned() -> Int? {
            guard let v = next() else { return nil }
            return v & 1 == 0 ? v >> 1 : -((v + 1) >> 1)
        }

        mutating func take(_ count: Int) -> [UInt8]? {
            guard count >= 0, index + count <= bytes.count else { return nil }
            defer { index += count }
            return Array(bytes[index..<index + count])
        }
    }
}

enum Packing {
    static func deflate(_ bytes: [UInt8]) -> Data {
        let data = Data(bytes)
        return Deflate.pack(data) ?? data
    }

    static func inflate(_ data: Data) -> [UInt8]? {
        Deflate.unpackKept(data).map { [UInt8]($0) }
    }

    /// A short name for bytes: the first 16 bytes of their SHA-256, in hex.
    static func name(of data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The reads at each position of a build, in the compact form the database keeps (`YPileup`).
enum KeptCounts {
    /// Positions come with the reading (inline) or are the build's shared list (shared).
    enum Mode: UInt8 { case inline = 1, shared = 2 }

    /// A position the list holds but this reading never asked about.
    static let absent: UInt8 = 0xFF

    /// Counts A, C, G, T as one byte: the base most reads carry (bits 0–1), which of the other three have any (bits 2–4), and
    /// whether the depth is more than the counts add up to (bit 5: deletions, other bases).
    static func pack(build: String, mode: Mode, positions: [Int]?, entries: [PileupCall?]) -> Data {
        var head: [UInt8] = [mode.rawValue]
        let name = Array(build.utf8)
        Varint.write(name.count, to: &head)
        head += name
        Varint.write(entries.count, to: &head)
        var places: [UInt8] = []
        if mode == .inline, let positions {
            var last = 0
            for p in positions { Varint.writeSigned(p - last, to: &places); last = p }
        }
        var flags: [UInt8] = [], tops: [UInt8] = [], extra: [UInt8] = []
        flags.reserveCapacity(entries.count)
        for entry in entries {
            guard let call = entry else { flags.append(absent); continue }
            var c = call.counts + [0, 0, 0, 0]
            c = Array(c.prefix(4))
            var top = 0
            for k in 1..<4 where c[k] > c[top] { top = k }
            let others = (0..<4).filter { $0 != top }
            var mask: UInt8 = 0
            for (j, k) in others.enumerated() where c[k] > 0 { mask |= 1 << UInt8(j) }
            let surplus = call.depth - c.reduce(0, +)
            flags.append(UInt8(top) | mask << 2 | (surplus != 0 ? 1 << 5 : 0))
            Varint.write(c[top], to: &tops)
            for (j, k) in others.enumerated() where mask & (1 << UInt8(j)) != 0 { Varint.write(c[k], to: &extra) }
            if surplus != 0 { Varint.writeSigned(surplus, to: &extra) }
        }
        var body = head
        Varint.write(places.count, to: &body); body += places
        Varint.write(tops.count, to: &body)
        Varint.write(extra.count, to: &body)
        body += flags; body += tops; body += extra
        return Packing.deflate(body)
    }

    struct Header { var mode: Mode; var build: String }

    static func header(_ packed: Data) -> Header? {
        guard let raw = Packing.inflate(packed), let first = raw.first, let mode = Mode(rawValue: first) else { return nil }
        var reader = Varint.Reader(raw); reader.index = 1
        guard let length = reader.next(), let name = reader.take(length) else { return nil }
        return Header(mode: mode, build: String(decoding: name, as: UTF8.self))
    }

    /// The entries in order, with their positions: from the reading itself (inline) or from `list` (shared).
    static func unpack(_ packed: Data, list: [Int]?) -> [(position: Int, call: PileupCall)]? {
        guard let raw = Packing.inflate(packed), let first = raw.first, let mode = Mode(rawValue: first) else { return nil }
        var reader = Varint.Reader(raw); reader.index = 1
        guard let nameLength = reader.next(), reader.take(nameLength) != nil, let count = reader.next(),
              let placesLength = reader.next(), let places = reader.take(placesLength),
              let topsLength = reader.next(), let extraLength = reader.next(),
              let flags = reader.take(count), let tops = reader.take(topsLength), let extra = reader.take(extraLength) else { return nil }
        var positions: [Int] = []
        if mode == .inline {
            var p = Varint.Reader(places), last = 0
            while !p.isAtEnd { guard let d = p.nextSigned() else { return nil }; last += d; positions.append(last) }
        } else if let list {
            guard list.count >= count else { return nil }
            positions = Array(list.prefix(count))
        } else { return nil }
        guard positions.count == count else { return nil }
        var top = Varint.Reader(tops), more = Varint.Reader(extra)
        var result: [(Int, PileupCall)] = []
        result.reserveCapacity(count)
        for (i, flag) in flags.enumerated() where flag != absent {
            let t = Int(flag & 3), mask = (flag >> 2) & 7
            guard let topCount = top.next() else { return nil }
            var c = [0, 0, 0, 0]
            c[t] = topCount
            for (j, k) in (0..<4).filter({ $0 != t }).enumerated() where mask & (1 << UInt8(j)) != 0 {
                guard let n = more.next() else { return nil }
                c[k] = n
            }
            var surplus = 0
            if flag & (1 << 5) != 0 { guard let s = more.nextSigned() else { return nil }; surplus = s }
            result.append((positions[i], PileupCall(depth: c.reduce(0, +) + surplus, counts: c)))
        }
        return result
    }
}

/// The positions the readings of one build are counted at, in the order they were first needed. Only ever grows, so a
/// reading made earlier stays right: its counts are the first `n` of the list.
enum KeptPositions {
    static let kind = "ypositions"

    static func load(_ build: String, in vault: SessionVault) -> [Int] {
        guard let data = (try? vault.shared(kind, build)) ?? nil, let raw = Packing.inflate(data) else { return [] }
        var reader = Varint.Reader(raw), last = 0, list: [Int] = []
        while !reader.isAtEnd { guard let d = reader.nextSigned() else { break }; last += d; list.append(last) }
        return list
    }

    static func save(_ list: [Int], _ build: String, in vault: SessionVault) throws {
        var out: [UInt8] = [], last = 0
        for p in list { Varint.writeSigned(p - last, to: &out); last = p }
        try vault.setShared(kind, build, Packing.deflate(out))
    }
}

/// The reads at each Y marker of one file (A, C, G, T counts by position, in the file's build): what every Y call is
/// made from, kept with the results so a new YFull tree or new rules place the Y again when the file is gone or on a
/// disk not connected. Made from a search it carries its own positions; in the database it is one row named by a hash of
/// its bytes, over the build's shared position list (`store`, `load`): about 0.3 MB for a 30x genome.
public struct YPileup: Sendable, Equatable {
    public var build: String
    var packed: Data
    /// The build's list, when `packed` is in shared form (loaded from the database).
    var list: [Int]?

    public init(build: String, calls: [Int: PileupCall]) {
        self.build = build
        let positions = calls.keys.sorted()
        packed = KeptCounts.pack(build: build, mode: .inline, positions: positions, entries: positions.map { calls[$0] })
    }

    init(build: String, packed: Data, list: [Int]?) {
        self.build = build
        self.packed = packed
        self.list = list
    }

    public var calls: [Int: PileupCall] {
        guard let entries = KeptCounts.unpack(packed, list: list) else { return [:] }
        return Dictionary(entries.map { ($0.position, $0.call) }, uniquingKeysWith: { first, _ in first })
    }

    static let kind = "ypileup"

    /// The reading as a row of its own, over the build's shared list; returns the row's name. The same reads again are the
    /// same row, so nothing is written twice.
    public func store(in vault: SessionVault) throws -> String {
        let calls = self.calls
        var list = KeptPositions.load(build, in: vault)
        var index = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, $0) })
        let before = list.count
        for position in calls.keys.sorted() where index[position] == nil {
            index[position] = list.count
            list.append(position)
        }
        if list.count != before { try KeptPositions.save(list, build, in: vault) }
        // Trailing positions this reading never asked about are left off, so the same reads are the same bytes.
        let last = calls.keys.compactMap { index[$0] }.max() ?? -1
        var entries = [PileupCall?](repeating: nil, count: last + 1)
        for (position, call) in calls { entries[index[position]!] = call }
        let blob = KeptCounts.pack(build: build, mode: .shared, positions: nil, entries: entries)
        let name = Packing.name(of: blob)
        if (try vault.shared(Self.kind, name)) == nil { try vault.setShared(Self.kind, name, blob) }
        return name
    }

    /// A reading from the database by its name; nil when it is not there.
    public static func load(_ name: String, in vault: SessionVault) -> YPileup? {
        guard let blob = (try? vault.shared(kind, name)) ?? nil, let header = KeptCounts.header(blob) else { return nil }
        let list = header.mode == .shared ? KeptPositions.load(header.build, in: vault) : nil
        return YPileup(build: header.build, packed: blob, list: list)
    }

    /// The reading as GenACGT kept it before 21 November 2026 (positions as deltas, depth and four counts as varints,
    /// zlib, in the record's JSON): its calls.
    static func legacyCalls(_ packed: Data) -> [Int: PileupCall] {
        guard let raw = Packing.inflate(packed) else { return [:] }
        var reader = Varint.Reader(raw)
        var result: [Int: PileupCall] = [:], position = 0
        while !reader.isAtEnd {
            guard let delta = reader.next(), let depth = reader.next(), let a = reader.next(), let c = reader.next(),
                  let g = reader.next(), let t = reader.next() else { break }
            position += delta
            result[position] = PileupCall(depth: depth, counts: [a, c, g, t])
        }
        return result
    }
}
