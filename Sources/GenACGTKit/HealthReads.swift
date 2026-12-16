import Foundation

/// What a genome's reads said at each ClinVar site, kept with the file (file_results kind healthreads) when Analyze Health
/// reads it: the genotype bcftools called there and its allele depths, at every site with a read over it. A new ClinVar
/// release (or a new rule) is then applied to these in seconds, with the file's disk away: the findings change when ClinVar
/// reclassifies a variant, and the reads at that site do not. Sites a release added since the reading stay unread.
/// About 1 MB for a genome. Health data: it goes with the kit's findings when consent is withdrawn.
public struct HealthRead: Sendable, Equatable {
    /// "1"…"22", "X", "Y", "MT".
    public var chrom: String
    public var position: Int
    public var ref: String
    public var alts: [String]
    /// The genotype's allele numbers (0 the reference, 1 the first alt…).
    public var genotype: [Int]
    /// Reads per allele, the reference first.
    public var depths: [Int]

    public init(chrom: String, position: Int, ref: String, alts: [String], genotype: [Int], depths: [Int]) {
        self.chrom = chrom; self.position = position; self.ref = ref; self.alts = alts; self.genotype = genotype; self.depths = depths
    }

    public var depth: Int { depths.reduce(0, +) }
}

public enum HealthReads {
    public static let kind = "healthreads"

    /// The records of a calls VCF (bcftools call -m with FORMAT/AD, or a lab's VCF) that have reads over them.
    public static func parse(_ calls: String) -> [HealthRead] {
        var reads: [HealthRead] = []
        for line in calls.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 10, let position = Int(f[1]) else { continue }
            // A record its caller filtered out (a lab's LowGQ, LowQual) is no reading of the site.
            guard f[6] == "PASS" || f[6] == "." else { continue }
            let format = f[8].split(separator: ":")
            let values = f[9].split(separator: ":")
            func field(_ name: String) -> Substring? { format.firstIndex(of: Substring(name)).flatMap { $0 < values.count ? values[$0] : nil } }
            // Without AD (some labs' VCFs give GT and DP only) the reads are DP, which allele each carries unknown: one
            // number, so a finding there has no count of its variant's reads.
            let depths = field("AD").map { $0.split(separator: ",").map { Int($0) ?? 0 } } ?? field("DP").flatMap { Int($0) }.map { [$0] } ?? []
            guard depths.reduce(0, +) > 0 else { continue }
            let alts = f[4] == "." ? [] : f[4].split(separator: ",").map(String.init)
            let genotype = (field("GT") ?? "./.").split(whereSeparator: { $0 == "/" || $0 == "|" }).compactMap { Int($0) }
            reads.append(HealthRead(chrom: BuildDetector.canonical(String(f[0])), position: position, ref: String(f[3]),
                                    alts: alts, genotype: genotype, depths: depths))
        }
        return reads
    }

    private static let bases: [Character] = ["A", "C", "G", "T"]

    /// Packed by column: where each run of a chromosome starts, the gaps between positions, a byte for the usual record (one
    /// reference base, no variant, a homozygous reference call, one depth), and the others written out; zlib.
    public static func pack(_ reads: [HealthRead], madeAt: Date = .now) -> Data {
        var head: [UInt8] = []
        Varint.write(Int(madeAt.timeIntervalSince1970), to: &head)
        var runs: [(chrom: String, count: Int)] = []
        for read in reads {
            if runs.last?.chrom == read.chrom { runs[runs.count - 1].count += 1 } else { runs.append((read.chrom, 1)) }
        }
        Varint.write(runs.count, to: &head)
        for run in runs {
            let name = Array(run.chrom.utf8)
            Varint.write(name.count, to: &head); head += name
            Varint.write(run.count, to: &head)
        }
        var kinds: [UInt8] = [], gaps: [UInt8] = [], depths: [UInt8] = [], others: [UInt8] = []
        var last = 0, previous: String?
        for read in reads {
            if read.chrom != previous { last = 0; previous = read.chrom }
            Varint.write(read.position - last, to: &gaps); last = read.position
            if read.ref.count == 1, let base = bases.firstIndex(of: read.ref.first!), read.alts.isEmpty, read.genotype == [0, 0], read.depths.count == 1 {
                kinds.append(UInt8(base))
                Varint.write(read.depths[0], to: &depths)
            } else {
                kinds.append(4)
                func text(_ s: String) { let b = Array(s.utf8); Varint.write(b.count, to: &others); others += b }
                text(read.ref)
                text(read.alts.joined(separator: ","))
                Varint.write(read.genotype.count, to: &others); read.genotype.forEach { Varint.write($0, to: &others) }
                Varint.write(read.depths.count, to: &others); read.depths.forEach { Varint.write($0, to: &others) }
            }
        }
        var body = head
        Varint.write(reads.count, to: &body)
        Varint.write(gaps.count, to: &body); Varint.write(depths.count, to: &body); Varint.write(others.count, to: &body)
        body += kinds; body += gaps; body += depths; body += others
        return Packing.deflate(body)
    }

    public static func unpack(_ data: Data) -> (reads: [HealthRead], madeAt: Date)? {
        guard let raw = Packing.inflate(data) else { return nil }
        var reader = Varint.Reader(raw)
        guard let seconds = reader.next(), let runCount = reader.next() else { return nil }
        var runs: [(chrom: String, count: Int)] = []
        for _ in 0..<runCount {
            guard let length = reader.next(), let name = reader.take(length), let count = reader.next() else { return nil }
            runs.append((String(decoding: name, as: UTF8.self), count))
        }
        guard let total = reader.next(), let gapsLength = reader.next(), let depthsLength = reader.next(), let othersLength = reader.next(),
              let kinds = reader.take(total), let gapBytes = reader.take(gapsLength), let depthBytes = reader.take(depthsLength),
              let otherBytes = reader.take(othersLength) else { return nil }
        var gaps = Varint.Reader(gapBytes), depths = Varint.Reader(depthBytes), others = Varint.Reader(otherBytes)
        var reads: [HealthRead] = []
        reads.reserveCapacity(total)
        var index = 0
        for run in runs {
            var position = 0
            for _ in 0..<run.count {
                guard index < total, let gap = gaps.next() else { return nil }
                position += gap
                let kind = kinds[index]; index += 1
                if kind < 4 {
                    guard let d = depths.next() else { return nil }
                    reads.append(HealthRead(chrom: run.chrom, position: position, ref: String(bases[Int(kind)]), alts: [], genotype: [0, 0], depths: [d]))
                } else {
                    func text() -> String? { others.next().flatMap { others.take($0) }.map { String(decoding: $0, as: UTF8.self) } }
                    func numbers() -> [Int]? {
                        guard let n = others.next() else { return nil }
                        var list: [Int] = []
                        for _ in 0..<n { guard let v = others.next() else { return nil }; list.append(v) }
                        return list
                    }
                    guard let ref = text(), let alts = text(), let genotype = numbers(), let counts = numbers() else { return nil }
                    reads.append(HealthRead(chrom: run.chrom, position: position, ref: ref, alts: alts.isEmpty ? [] : alts.split(separator: ",").map(String.init),
                                            genotype: genotype, depths: counts))
                }
            }
        }
        return (reads, Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// The reads kept for a file, and when they were read.
    public static func cached(for file: URL) -> (reads: [HealthRead], madeAt: Date)? {
        FileResults.read(kind, for: file).flatMap(unpack)
    }

    public static func save(_ reads: [HealthRead], for file: URL) {
        FileResults.write(kind, pack(reads), for: file)
    }
}

/// A variant in its shortest form: the bases REF and ALT share at the end, then at the start, taken off while each keeps
/// one. bcftools writes an indel with the repeat it sits in (TAAAAAAAAAAAA > TAAAAAAAAAAA), ClinVar and GIAB the shortest
/// (TA > T); the same variant written both ways is one.
public struct MinimalVariant: Hashable, Sendable {
    public var position: Int
    public var ref: String
    public var alt: String

    public init(position: Int, ref: String, alt: String) {
        var ref = Array(ref.utf8), alt = Array(alt.utf8), position = position
        while ref.count > 1, alt.count > 1, ref.last == alt.last { ref.removeLast(); alt.removeLast() }
        var start = 0
        while ref.count - start > 1, alt.count - start > 1, ref[start] == alt[start] { start += 1 }
        position += start
        self.position = position
        self.ref = String(decoding: ref[start...], as: UTF8.self)
        self.alt = String(decoding: alt[start...], as: UTF8.self)
    }
}

extension ClinVar {
    /// A genome's calls at the sites (from `HealthReads.parse`, or the reads kept): what it carries, and how many sites it
    /// read (a call with reads over it). A site and a call are one variant when their shortest forms are: matched by their
    /// letters as written, 7.8% of HG002's 11,934 true indels on chromosome 20 met their call, by the shortest form 97.0%.
    public static func findings(reads: [HealthRead], sites: [ClinVarSite]) -> (read: Int, findings: [HealthFinding]) {
        var byPosition: [String: [ClinVarSite]] = [:]
        for site in sites { byPosition["\(site.chrom):\(site.position)", default: []].append(site) }
        var read = Set<String>()
        var found: [HealthFinding] = []
        for record in reads {
            let key = "\(record.chrom):\(record.position)"
            let called = record.alts.map { MinimalVariant(position: record.position, ref: record.ref, alt: $0) }
            // A call's shortest form may start further on than the record (REF CA, ALT C,CG: the second is A>G one base
            // on), so the sites there are candidates too.
            let moved = Set(called.map(\.position)).subtracting([record.position]).sorted()
            let candidates = (byPosition[key] ?? []) + moved.flatMap { byPosition["\(record.chrom):\($0)"] ?? [] }
            guard !candidates.isEmpty, record.depth > 0 else { continue }
            read.insert(key)
            for site in candidates {
                guard let index = called.firstIndex(of: MinimalVariant(position: site.position, ref: site.ref, alt: site.alt)) else { continue }
                let copies = record.genotype.filter { $0 == index + 1 }.count
                guard copies > 0 else { continue }
                found.append(HealthFinding(site: site, copies: copies, depth: record.depth,
                                           altReads: index + 1 < record.depths.count ? record.depths[index + 1] : nil, fromChip: false))
            }
        }
        return (read.count, sorted(found))
    }
}
