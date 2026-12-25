import Foundation

/// Whose DNA a kit is: its bases at some 2,400 common SNPs spread over the 22 autosomes, kept with its file, so two kits
/// are compared in a moment with neither file read again. The SNPs (`Site`) are ones every genome shows and most chips
/// read, with their places on GRCh37, GRCh38 and T2T, so a chip compares with a genome of any build.
/// The comparison never joins two kits: it offers, and the person says (23 December 2026, the person's rule).
public struct KitDNA: Sendable, Equatable, Codable {
    /// The `FileResults` kind it is kept under.
    public static let kind = "dna"
    public static let currentVersion = 1

    public var version = KitDNA.currentVersion
    /// One letter for each site, in the list's order: 0, 1 or 2 copies of the site's second base (a genotype), "a" or "b"
    /// when a few reads show the first or the second base alone (the other may be missed), "h" when a few reads show both,
    /// "." when nothing is known.
    public var calls: String
    /// A kept reading of an older list of sites is read again.
    public var isCurrent: Bool { version == Self.currentVersion }
    public var known: Int { calls.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: ".") ? 0 : 1) } }

    public init(calls: String) { self.calls = calls }

    public struct Site: Sendable, Equatable {
        public var rsID: String
        public var chromosome: String
        public var grch37: Int, grch38: Int, t2t: Int
        public var first: Character, second: Character

        public func position(on build: GenomeBuild) -> Int? {
            switch build {
            case .ncbi36: nil
            case .grch37: grch37
            case .grch38: grch38
            case .t2t: t2t
            }
        }
    }

    /// The bundled list (`BundledResources/people/sites.tsv.gz`).
    public static func sites(_ file: URL) -> [Site] { Gzip.text(of: file).map(parse) ?? [] }

    static func parse(_ text: String) -> [Site] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t")
            guard f.count >= 7, let g37 = Int(f[2]), let g38 = Int(f[3]), let t2t = Int(f[4]),
                  let first = f[5].first, let second = f[6].first else { return nil }
            return Site(rsID: String(f[0]), chromosome: String(f[1]), grch37: g37, grch38: g38, t2t: t2t, first: first, second: second)
        }
    }

    // MARK: Reading

    /// Reads over a site from which its genotype is certain: under this, one base seen alone says nothing of the other.
    static let certainDepth = 8

    /// One site's letter from the reads that show each of its bases.
    static func call(first: Int, second: Int, other: Int = 0) -> Character {
        let depth = first + second
        guard depth > 0, other * 5 <= depth else { return "." }
        if depth < certainDepth {
            if second == 0 { return "a" }
            return first == 0 ? "b" : "h"
        }
        let share = Double(second) / Double(depth)
        return share < 0.1 ? "0" : share > 0.9 ? "2" : (0.2...0.8).contains(share) ? "1" : "."
    }

    /// One site's letter from a chip's two bases, on either strand (no site is A/T or C/G, so the strand is never in doubt).
    static func call(alleles: [Character], at site: Site) -> Character {
        guard alleles.count == 2 else { return "." }
        func copies(_ bases: [Character]) -> Character? {
            guard bases.allSatisfy({ $0 == site.first || $0 == site.second }) else { return nil }
            return ["0", "1", "2"][bases.filter { $0 == site.second }.count]
        }
        let pair: [Character: Character] = ["A": "T", "T": "A", "C": "G", "G": "C"]
        return copies(alleles) ?? copies(alleles.compactMap { pair[$0] }) ?? "."
    }

    /// A chip's raw data (23andMe's, AncestryDNA's, FTDNA's columns, a VCF): its SNPs by rsID, so its build does not matter.
    public static func read(chip text: String, isVCF: Bool, sites: [Site]) -> KitDNA {
        let index = Dictionary(sites.enumerated().map { ($1.rsID, $0) }, uniquingKeysWith: { first, _ in first })
        var calls = [Character](repeating: ".", count: sites.count)
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let f = line.split(whereSeparator: { $0 == "\t" || $0 == "," }).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \r")) }
            guard f.count >= 4, let at = index[isVCF ? f[2] : f[0]] else { continue }
            let alleles: [Character]
            if isVCF {
                guard f.count >= 10 else { continue }
                let options = [f[3]] + f[4].split(separator: ",").map(String.init)
                alleles = (f[9].split(separator: ":").first ?? ".").split(whereSeparator: { $0 == "/" || $0 == "|" })
                    .compactMap { Int($0).flatMap { options.indices.contains($0) ? options[$0] : nil } }
                    .compactMap { $0.count == 1 ? $0.first : nil }
            } else {
                alleles = Array(f.count >= 5 && f[3].count == 1 ? f[3] + f[4] : f[3])
            }
            calls[at] = call(alleles: alleles, at: sites[at])
        }
        return KitDNA(calls: String(calls))
    }

    /// An indexed BAM or CRAM read at the sites alone, through its index: seconds to a minute.
    /// A CRAM needs the genome it was written with.
    public static func read(_ file: URL, build: GenomeBuild, reference: URL?, sites: [Site], samtools: URL, bcftools: URL,
                            environment: [String: String], progress: ((Double) -> Void)? = nil) throws -> KitDNA {
        if file.isCRAM, reference == nil { throw HaplogroupFinder.Failure.needsReference("Reading a CRAM") }
        let indexed = try HaplogroupFinder.indexedPath(file, samtools: samtools, environment: environment)
        let names = Dictionary(HaplogroupFinder.contigs(file, samtools: samtools, environment: environment)
            .map { (BuildDetector.canonical($0.name), $0.name) }, uniquingKeysWith: { first, _ in first })
        var places: [String: Int] = [:]
        var lines: [String] = []
        for (i, site) in sites.enumerated() {
            guard let name = names[site.chromosome], let position = site.position(on: build) else { continue }  // grid: ok a place in the genome
            places["\(name)\t\(position)"] = i
            lines.append("\(name)\t\(position)")
        }
        guard !lines.isEmpty else { throw HaplogroupFinder.Failure.noChromosome("1") }
        let list = FileManager.default.temporaryDirectory.appending(path: "genacgt-dna-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        try lines.joined(separator: "\n").appending("\n").write(to: list, atomically: true, encoding: .utf8)
        var calls = [Character](repeating: ".", count: sites.count)
        var told = 0
        let status = ForensicsReader.forEachLine(bcftools, ["mpileup"] + (reference.map { ["-f", $0.path] } ?? ["--no-reference"])
            + ["-R", list.path, "-B", "-I", "-q", "20", "-Q", "20", "-d", "250", "--ignore-RG", "-a", "FORMAT/AD", "-Ov", indexed],
                                                 environment: environment, bytes: 64 << 20) { line in
            guard let (place, bases) = depths(line), let at = places[place] else { return }
            let site = sites[at]
            // The sites are in the genome's order: how far the reading is.
            if let progress, at - told >= 50 { told = at; progress(Double(at) / Double(sites.count)) }
            let first = bases[site.first] ?? 0, second = bases[site.second] ?? 0
            calls[at] = call(first: first, second: second, other: bases.values.reduce(0, +) - first - second)
        }
        guard status == 0 else { throw HaplogroupFinder.Failure.tool("bcftools mpileup stopped (status \(status)); its words are in Window › Activity.") }
        return KitDNA(calls: String(calls))
    }

    /// The reads that show each base in one line of `bcftools mpileup` (its AD), with the line's place.
    static func depths(_ line: Substring) -> (place: String, bases: [Character: Int])? {
        guard !line.hasPrefix("#") else { return nil }
        let f = line.split(separator: "\t")
        guard f.count >= 10, let field = f[8].split(separator: ":").firstIndex(of: "AD") else { return nil }
        let values = f[9].split(separator: ":")
        guard values.indices.contains(field) else { return nil }
        var bases: [Character: Int] = [:]
        for (allele, count) in zip([f[3]] + f[4].split(separator: ","), values[field].split(separator: ",")) where allele.count == 1 {
            bases[Character(allele.uppercased()), default: 0] += Int(count) ?? 0
        }
        return ("\(f[0])\t\(f[1])", bases)
    }

    // MARK: Comparing

    public enum Verdict: String, Sendable { case same, different, unsure }

    public struct Match: Sendable, Equatable {
        public var verdict: Verdict
        /// The sites both kits show, and the share of them that agree.
        public var sites: Int
        public var share: Double
    }

    /// How often a person's two bases differ at the listed sites: the mean over the world's people (gnomAD's frequencies).
    static let differing = 0.426

    /// Two kits' DNA. The surest kind of evidence that has enough sites is used:
    /// two genotypes (the same person's agree at 99%, a parent's and a child's at about 57%); a genotype of two equal bases
    /// against thin reads (98%, and 80% for close relatives); thin reads against thin reads, where each kit misses one of
    /// the bases at many sites, so the share to expect is worked out from how often the kits did see both, and a close
    /// relative stays some 11 points under it. In between: unsure, and nothing is said. Identical twins compare as one person.
    public static func compare(_ x: KitDNA, _ y: KitDNA) -> Match {
        guard x.version == y.version, x.calls.utf8.count == y.calls.utf8.count else { return Match(verdict: .unsure, sites: 0, share: 0) }
        var both = (n: 0, same: 0), one = (n: 0, same: 0), none = (n: 0, same: 0)
        for (p, q) in zip(x.calls, y.calls) where p != "." && q != "." {
            switch (thin(p), thin(q)) {
            case (false, false):
                both.n += 1
                if p == q { both.same += 1 }
            case (true, true):
                guard p != "h", q != "h" else { continue }
                none.n += 1
                if p == q { none.same += 1 }
            case (let pThin, _):
                let (few, sure) = pThin ? (p, q) : (q, p)
                guard sure != "1" else { continue }
                one.n += 1
                if few == (sure == "0" ? "a" : "b") { one.same += 1 }
            }
        }
        func match(_ count: (n: Int, same: Int), same: Double, different: Double) -> Match {
            let share = Double(count.same) / Double(max(count.n, 1))
            return Match(verdict: share >= same ? .same : share <= different ? .different : .unsure, sites: count.n, share: share)
        }
        if both.n >= 200 { return match(both, same: 0.93, different: 0.8) }
        if one.n >= 150 { return match(one, same: 0.93, different: 0.88) }
        if none.n >= 500 {
            let hidden = differing * x.missed * y.missed
            let expected = 1 - 0.5 * hidden / (1 - differing + hidden)
            return match(none, same: expected - 0.04, different: expected - 0.07)
        }
        return Match(verdict: .unsure, sites: both.n + one.n + none.n, share: 0)
    }

    private static func thin(_ call: Character) -> Bool { call == "a" || call == "b" || call == "h" }

    /// The share of the differing sites where this kit's few reads showed one base alone.
    private var missed: Double {
        let few = calls.reduce(into: (all: 0, both: 0)) { count, call in
            guard Self.thin(call) else { return }
            count.all += 1
            if call == "h" { count.both += 1 }
        }
        return max(0, 1 - Double(few.both) / Double(max(few.all, 1)) / Self.differing)
    }
}
