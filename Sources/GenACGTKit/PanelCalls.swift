import Foundation

/// The panel's calls read from bcftools query's chunk files one file at a time, line by line: the chip tables' genotypes
/// (`MicroarrayExport.parseCalls`' rule) and, when asked, the panel VCF's records (`VCFExport.panelRecords`' rule), in one
/// pass. Before (6 December 2026) every chunk was joined into one text of a million lines and read whole three times, with
/// a copy of each field: GenACGT's footprint rose by about 250 MB on that step (PersonC, 30x, 1,068,523 sites) and malloc
/// kept most of it. The results are the same as the joined text's, line for line (`PanelCallsTests`).
public struct PanelCalls: Sendable {
    public private(set) var calls: [String: String] = [:]
    public private(set) var records: [VCFRecord] = []

    /// A position's key: its chromosome's number (in the order first met) and position as one integer. Strings for a
    /// million positions were 100+ MB on PersonC's export panel step (7 December 2026: 1,031 MB peak).
    private var chromNumbers: [String: UInt64] = [:]
    private var recordKeys = Set<UInt64>()
    private let rsids: [UInt64: String]?
    private let minDepth: Int
    private let wantCalls: Bool

    /// `manifest` nil: no panel VCF asked, no records made. `wantCalls` false: only the records (a second pass for the
    /// panel VCF does not build the calls again).
    init(manifest: MicroarrayManifest?, minDepth: Int, wantCalls: Bool = true) {
        self.minDepth = minDepth
        self.wantCalls = wantCalls
        var numbers: [String: UInt64] = [:]
        rsids = manifest.map { manifest in
            var rsids: [UInt64: String] = [:]
            for site in manifest.sites where site.rsid != "." {
                let chrom = BuildDetector.canonical(site.chrom)
                if numbers[chrom] == nil { numbers[chrom] = UInt64(numbers.count) }
                rsids[Self.packed(numbers[chrom]!, site.position)] = site.rsid
            }
            return rsids
        }
        chromNumbers = numbers
    }

    private mutating func key(_ chrom: String, _ position: Int) -> UInt64 {
        if chromNumbers[chrom] == nil { chromNumbers[chrom] = UInt64(chromNumbers.count) }
        return Self.packed(chromNumbers[chrom]!, position)
    }

    private static func packed(_ chrom: UInt64, _ position: Int) -> UInt64 {
        chrom << 40 | UInt64(truncatingIfNeeded: position) & ((1 << 40) - 1)
    }

    /// Reads the chunk files in order, as if joined (a missing file reads as nothing). `anchorIndels`: a gVCF's calls, whose
    /// indels are anchored first (`MicroarrayExport.anchorIndels`).
    public static func read(_ files: [URL], anchorIndels: Bool, manifest: MicroarrayManifest?, minDepth: Int,
                            wantCalls: Bool = true) -> PanelCalls {
        var result = PanelCalls(manifest: manifest, minDepth: minDepth, wantCalls: wantCalls)
        if anchorIndels {
            var anchor = Anchor()
            forEachLine(files) { anchor.add($0) }
            for row in anchor.rows { result.add(row[...]) }
        } else {
            forEachLine(files) { result.add($0, emit: nil) }
        }
        return result
    }

    /// Each record of the files, in their order, as it is read (no record is kept).
    static func stream(_ files: [URL], manifest: MicroarrayManifest, minDepth: Int, emit: @escaping (VCFRecord) -> Void) {
        var result = PanelCalls(manifest: manifest, minDepth: minDepth, wantCalls: false)
        forEachLine(files) { result.add($0, emit: emit) }
    }

    /// Every line of the files as the joined text would split them (a last line without its newline runs on into the next file).
    static func forEachLine(_ files: [URL], _ body: (Substring) -> Void) {
        var carry = ""
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            var chunk = carry.isEmpty ? text : carry + text
            carry = ""
            if let last = chunk.last, !last.isNewline, let cut = chunk.lastIndex(where: \.isNewline) {
                carry = String(chunk[chunk.index(after: cut)...])
                chunk = String(chunk[...cut])
            } else if let last = chunk.last, !last.isNewline {
                carry = chunk
                continue
            }
            for line in chunk.split(whereSeparator: \.isNewline) { body(line) }
        }
        if !carry.isEmpty {
            for line in carry.split(whereSeparator: \.isNewline) { body(line) }
        }
    }

    /// One line: its call (the first per position) and its record (the first per position, when records are made).
    mutating func add(_ line: Substring, emit: ((VCFRecord) -> Void)? = nil) {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 5 else { return }
        let chrom = BuildDetector.canonical(String(f[0]))
        let depth = f.count >= 6 ? Int(f[5]) : nil
        if wantCalls {
            let key = "\(chrom):\(f[1])"
            if calls[key] == nil {
                calls[key] = MicroarrayExport.genotype(ref: String(f[2]), alt: String(f[3]), gt: String(f[4]), depth: depth)
            }
        }
        guard rsids != nil, let position = Int(f[1]) else { return }
        let recordKey = key(chrom, position)
        guard recordKeys.insert(recordKey).inserted else { return }
        var record = VCFRecord(chrom: chrom, position: position, rsid: rsids?[recordKey], ref: String(f[2]), alt: String(f[3]),
                               genotype: VCFExport.genotype(String(f[4])), depth: depth)
        if (record.depth ?? 0) < minDepth { record.genotype = nil }
        if let emit { emit(record) } else { records.append(record) }
    }

    /// `MicroarrayExport.anchorIndels` line by line: each position's first row, an indel anchored to its first base, and a
    /// later SNP at the position taking the place of an indel there.
    struct Anchor {
        var rows: [String] = []
        private var index: [String: Int] = [:]
        private var isSNP: [Bool] = []

        mutating func add(_ line: Substring) {
            var f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5 else { return }
            let alleles = [f[2]] + (f[3] == "." ? [] : f[3].split(separator: ",").map(String.init))
            let snp = alleles.allSatisfy { $0.count == 1 || $0 == "<*>" }
            if !snp, let first = f[2].first {
                let copies = f[4].split(whereSeparator: { $0 == "/" || $0 == "|" })
                f[2] = String(first)
                f[3] = "."
                f[4] = copies.contains(".") ? f[4] : copies.map { _ in "0" }.joined(separator: "/")
            }
            let key = "\(f[0]):\(f[1])"
            let row = f.joined(separator: "\t")
            if let at = index[key] {
                if snp, !isSNP[at] { rows[at] = row; isSNP[at] = true }
                return
            }
            index[key] = rows.count
            rows.append(row)
            isSNP.append(snp)
        }
    }
}

extension VCFExport {
    /// `header` then `body(records, order:)` written to `url` in pieces of about 1 MB, the same bytes, without the whole
    /// file as one string (a panel VCF is about 47 MB, a million lines). Written beside it and moved into place.
    public static func write(header: String, records: [VCFRecord], order: [String], to url: URL) throws {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        // Only the contigs the header declares (`VCFExport.body`).
        let records = records.filter { rank[$0.chrom] != nil }
        func before(_ a: VCFRecord, _ b: VCFRecord) -> Bool {
            let ra = rank[a.chrom] ?? Int.max, rb = rank[b.chrom] ?? Int.max
            return ra != rb ? ra < rb : a.position < b.position
        }
        // Records from the export come in the order of the chunks, which is the genome's: a copy sorted again would hold
        // another ~80 MB of 638,466 records (PersonC's export panel step, 7 December 2026), so it is made only when needed.
        var inOrder = true
        for i in records.indices.dropFirst() where before(records[i], records[i - 1]) { inOrder = false; break }
        let sorted = inOrder ? records : records.sorted(by: before)
        // Where an atomic write puts its copy: a folder on the same disk that the Finder and the Source list never show.
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let partial = scratch.appending(path: url.lastPathComponent)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        do {
            var buffer = Data(header.utf8)
            buffer.reserveCapacity(1 << 21)
            for r in sorted {
                let gt = r.genotype ?? "./."
                let dp = r.depth.map(String.init) ?? "."
                buffer.append(contentsOf: "\(r.chrom)\t\(r.position)\t\(r.rsid ?? ".")\t\(r.ref)\t\(r.alt)\t.\tPASS\t.\tGT:DP\t\(gt):\(dp)\n".utf8)
                if buffer.count >= 1 << 20 {
                    try handle.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try handle.write(contentsOf: buffer)
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: url)
        }
    }
}

/// The panel VCF written as the depth chunks are read, a record at a time: the records are never all in memory (the
/// PersonC's export panel step held 638,466 of them, about 500 MB, 7 December 2026). The chunks are in the genome's order, so
/// the lines come out sorted; a chunk out of that order makes this return nil (nothing kept), and the caller writes the
/// records the way it did before (`VCFExport.write`, which sorts).
public enum PanelVCFStream {
    public struct Result: Sendable, Equatable {
        public var sites: Int
        public var called: Int
        /// Set when a line came before the one ahead of it ("chr2:5 after chr2:9"): nothing was kept, write it sorted instead.
        public var outOfOrder: String?
    }

    public static func write(header: String, files: [URL], manifest: MicroarrayManifest, minDepth: Int,
                             order: [String], to url: URL) throws -> Result {
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let partial = scratch.appending(path: url.lastPathComponent)
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        let writer = Writer(handle: handle, rank: rank)
        do {
            try handle.write(contentsOf: Data(header.utf8))
            PanelCalls.stream(files, manifest: manifest, minDepth: minDepth) { writer.append($0) }
            try writer.flush()
            if let failure = writer.failure { throw failure }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if let disorder = writer.disorder { return Result(sites: 0, called: 0, outOfOrder: disorder) }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: url)
        }
        return Result(sites: writer.sites, called: writer.called, outOfOrder: nil)
    }

    /// The lines as `VCFExport.write` writes them, buffered in about 1 MB pieces.
    final class Writer {
        let handle: FileHandle
        let rank: [String: Int]
        var buffer = Data()
        var sites = 0
        var called = 0
        var disorder: String?
        var failure: Error?
        private var last: (rank: Int, position: Int, chrom: String)?

        init(handle: FileHandle, rank: [String: Int]) {
            self.handle = handle
            self.rank = rank
            buffer.reserveCapacity(1 << 21)
        }

        func append(_ r: VCFRecord) {
            guard disorder == nil else { return }
            // A contig the header does not declare (an unplaced one a lifted chip position fell on) gets no line.
            guard let contig = rank[r.chrom] else { return }
            let here = (rank: contig, position: r.position, chrom: r.chrom)
            if let last, (here.rank, here.position) < (last.rank, last.position) {
                disorder = "\(r.chrom):\(r.position) after \(last.chrom):\(last.position)"
                return
            }
            last = here
            sites += 1
            if r.genotype != nil { called += 1 }
            let gt = r.genotype ?? "./."
            let dp = r.depth.map(String.init) ?? "."
            buffer.append(contentsOf: "\(r.chrom)\t\(r.position)\t\(r.rsid ?? ".")\t\(r.ref)\t\(r.alt)\t.\tPASS\t.\tGT:DP\t\(gt):\(dp)\n".utf8)
            if buffer.count >= 1 << 20 {
                do { try handle.write(contentsOf: buffer) } catch { failure = failure ?? error }
                buffer.removeAll(keepingCapacity: true)
            }
        }

        func flush() throws {
            try handle.write(contentsOf: buffer)
            buffer.removeAll()
        }
    }
}

/// The chip tables' genotypes kept small: a position is one integer (its chromosome's number and position) and a genotype
/// two bytes, in arrays sorted by position, looked up by halving. `PanelCalls.calls`, a dictionary of a million "1:12345"
/// keys and "AG" values, took about 150 MB on PersonC's export (8 December 2026); this holds the same in about 20 MB.
/// The genotypes are `PanelCalls`' to the letter: each position's first line, or with `anchorIndels` its first SNP line when
/// its first line is an indel (`MicroarrayExport.anchorIndels`). Nil when one chromosome comes under two names ("chr1" and
/// "1"), which the rule keys apart, or a genotype has more than two letters: the caller reads `PanelCalls` then.
public struct PanelGenotypes: Sendable {
    private var numbers: [String: UInt64] = [:]
    private var keys: [UInt64] = []
    private var codes: [UInt16] = []
    public private(set) var anyCalled = false
    public var count: Int { keys.count }

    public static func read(_ files: [URL], anchorIndels: Bool) -> PanelGenotypes? {
        var result = PanelGenotypes()
        var rawNames: [String: String] = [:]
        var keys: [UInt64] = [], codes: [UInt16] = [], snp: [Bool] = []
        var mixed = false
        PanelCalls.forEachLine(files) { line in
            guard !mixed else { return }
            var f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 5, let position = Int(f[1]) else { return }
            let chrom = BuildDetector.canonical(f[0])
            if let raw = rawNames[chrom], raw != f[0] { mixed = true; return }
            rawNames[chrom] = f[0]
            var isSNP = true
            if anchorIndels {
                let alleles = [f[2]] + (f[3] == "." ? [] : f[3].split(separator: ",").map(String.init))
                isSNP = alleles.allSatisfy { $0.count == 1 || $0 == "<*>" }
                if !isSNP, let first = f[2].first {
                    let copies = f[4].split(whereSeparator: { $0 == "/" || $0 == "|" })
                    f[2] = String(first)
                    f[3] = "."
                    f[4] = copies.contains(".") ? f[4] : copies.map { _ in "0" }.joined(separator: "/")
                }
            }
            let depth = f.count >= 6 ? Int(f[5]) : nil
            let genotype = MicroarrayExport.genotype(ref: f[2], alt: f[3], gt: f[4], depth: depth)
            // Two bytes hold one or two letters: anything longer (a polyploid call) is read the old way.
            guard let code = Self.code(genotype) else { mixed = true; return }
            keys.append(result.key(chrom, position))
            codes.append(code)
            snp.append(isSNP)
        }
        guard !mixed else { return nil }
        // Lines in the genome's order come out sorted already; a gVCF block read for two regions comes twice, later.
        var order = Array(0..<Int32(keys.count))
        if zip(keys, keys.dropFirst()).contains(where: { $0 > $1 }) {
            order.sort { (keys[Int($0)], $0) < (keys[Int($1)], $1) }
        }
        var start = 0
        while start < order.count {
            let key = keys[Int(order[start])]
            var end = start + 1
            while end < order.count, keys[Int(order[end])] == key { end += 1 }
            // The first line, unless it is an indel and a SNP line follows (anchoring: the SNP takes its place).
            var chosen = order[start]
            if anchorIndels, !snp[Int(chosen)], let first = order[(start + 1)..<end].first(where: { snp[Int($0)] }) { chosen = first }
            result.keys.append(key)
            let code = codes[Int(chosen)]
            result.codes.append(code)
            if code != Self.none { result.anyCalled = true }
            start = end
        }
        return result
    }

    /// The genotype read at a position ("AG", "A", "--"), nil when no line named it.
    public func genotype(_ chrom: String, _ position: Int) -> String? {
        guard let number = numbers[chrom] else { return nil }
        let key = Self.packed(number, position)
        var low = 0, high = keys.count
        while low < high {
            let mid = (low + high) / 2
            if keys[mid] < key { low = mid + 1 } else { high = mid }
        }
        guard low < keys.count, keys[low] == key else { return nil }
        return Self.text(codes[low])
    }

    private mutating func key(_ chrom: String, _ position: Int) -> UInt64 {
        if numbers[chrom] == nil { numbers[chrom] = UInt64(numbers.count) }
        return Self.packed(numbers[chrom]!, position)
    }

    private static func packed(_ chrom: UInt64, _ position: Int) -> UInt64 {
        chrom << 40 | UInt64(truncatingIfNeeded: position) & ((1 << 40) - 1)
    }

    /// "--" is 0; otherwise up to two letters as bytes.
    static let none: UInt16 = 0

    static func code(_ genotype: String) -> UInt16? {
        guard genotype != "--" else { return none }
        let bytes = Array(genotype.utf8)
        guard (1...2).contains(bytes.count), bytes.allSatisfy({ $0 != 0 }) else { return nil }
        return UInt16(bytes[0]) << 8 | UInt16(bytes.count == 2 ? bytes[1] : 0)
    }

    static func text(_ code: UInt16) -> String {
        guard code != none else { return "--" }
        let first = Character(Unicode.Scalar(UInt8(code >> 8)))
        let second = UInt8(code & 0xFF)
        return second == 0 ? String(first) : String([first, Character(Unicode.Scalar(second))])
    }
}
