import Foundation

/// A sample holding more than one person's DNA, taken apart where it can be:
/// - Y, per man: Y is single-copy and only men carry it, so where two men's Y differ the reads split in the men's
///   share (64:36, say). The bigger allele is man 1's, the smaller man 2's; a read pair crossing such a site belongs to
///   that man. Reads crossing none are the same in both men's Y and go into both files. Two Y BAMs come out, each with
///   only its man's reads at every site where they differ; each is called on YFull's tree on its own.
/// - mtDNA, per profile: each person has one mitochondrial sequence, so a site's share is the sum of the shares of the
///   people carrying it. The shares that explain every site best (2 to 4 people) split the variants into profiles,
///   each named on YFull's MTree. Which profile is whose can't be read from the reads.
/// The autosomes are not split: two copies per person in a mix of three can't be told apart.
public enum PersonSplit {
    public struct Man: Sendable, Equatable, Codable {
        /// "Man 1" is the one with the most Y reads; "Woman" has no Y.
        public var label: String
        /// The mtDNA profile given to this person by share (the biggest to man 1): a guess the reads can't prove.
        public var mt: String? = nil
        /// Share of the Y reads at the sites where the men differ.
        public var share: Double
        public var file: String
        public var yfull: YFullHaplogroup?
        public var yleaf: YHaplogroup?
        public var branch: String { yfull?.branch ?? yleaf?.short ?? "unknown" }
    }

    public struct MTProfile: Sendable, Equatable, Codable {
        public var share: Double
        public var variants: [String]
        public var haplogroup: MTHaplogroup?
        /// A call's quality of 0.9 or more (the MTree path's agreement; haplogrep's in a split made before November 2026) and
        /// 15% of the reads or more: a real profile, not NUMT noise.
        public var isConfident: Bool { (haplogroup?.quality ?? 0) >= 0.9 && share >= 0.15 }
    }

    public struct Result: Sendable, Equatable, Codable {
        /// As the database keeps it (file_results kind split, dates ISO 8601).
        public static func decode(_ data: Data) -> Result? {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try? decoder.decode(Result.self, from: data)
        }

        public var encoded: Data? {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try? encoder.encode(self)
        }

        public var men: [Man]
        /// The person without Y (the third profile of the mitochondrion), with an MT-only BAM.
        public var woman: Man? = nil
        public var mt: [MTProfile]
        /// Y sites where the men differ, and read pairs given to each man (and left out as ties).
        public var ySites: Int
        public var pairs: [Int]
        public var ties: Int
        public var madeAt: Date
    }

    // MARK: Y

    /// The Y's X-transposed region, GRCh37's 2.9–6.7 Mb lifted onto GRCh38 (UCSC's hg19ToHg38) and from there onto T2T
    /// (the GRCh38 → CHM13 chain), 14 December 2026: before, GRCh38 and T2T kept its X reads as a second man's sites.
    public static func xTransposed(_ build: GenomeBuild?) -> ClosedRange<Int>? {
        switch build {
        case .grch37: 2_900_000...6_700_000
        case .grch38: 3_031_959...6_831_959
        case .t2t: 2_709_122...6_484_282
        default: nil
        }
    }

    /// bcftools query "%POS\t%REF\t%ALT\t[%AD]": sites read with two alleles, the smaller 15–50% of the reads, at
    /// 6 reads or more. The X-transposed region (where X reads land on Y) is left out on every build it is known on.
    public static func ySites(query text: String, build: GenomeBuild?) -> [Int: (major: Character, minor: Character)] {
        let xtr = xTransposed(build)
        var sites: [Int: (Character, Character)] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t")
            guard f.count >= 4, let position = Int(f[0]) else { continue }
            if let xtr, xtr.contains(position) { continue }
            let alleles = [String(f[1])] + f[2].split(separator: ",").map(String.init)
            let counts = f[3].split(separator: ",").compactMap { Int($0) }
            guard counts.count == alleles.count else { continue }
            let ranked = zip(counts, alleles).sorted { $0.0 > $1.0 }
            guard ranked.count >= 2 else { continue }
            let (c1, a1) = ranked[0], (c2, a2) = ranked[1]
            let total = c1 + c2
            guard c2 >= 2, total >= 6, a1.count == 1, a2.count == 1, let m1 = a1.first, let m2 = a2.first else { continue }
            let minor = Double(c2) / Double(total)
            guard minor >= 0.15, minor <= 0.5 else { continue }
            sites[position] = (m1, m2)
        }
        return sites
    }

    /// SAM records over the sites: each read name's votes for man 1 (the major allele) or man 2 (the minor one).
    public static func votes(sam text: String, sites: [Int: (major: Character, minor: Character)]) -> [String: (Int, Int)] {
        let positions = sites.keys.sorted()
        var votes: [String: (Int, Int)] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("@") {
            let f = line.split(separator: "\t", maxSplits: 10, omittingEmptySubsequences: false)
            guard f.count >= 10, let start = Int(f[3]) else { continue }
            let name = String(f[0]), sequence = Array(f[9].utf8)
            var reference = start, query = 0, number = 0
            for c in f[5].utf8 {
                if c >= 48 && c <= 57 { number = number * 10 + Int(c - 48); continue }
                switch c {
                case 77, 61, 88:   // M = X
                    var j = lowerBound(positions, reference)
                    while j < positions.count, positions[j] < reference + number {
                        let offset = query + positions[j] - reference
                        if offset < sequence.count, let site = sites[positions[j]] {
                            let base = Character(UnicodeScalar(sequence[offset])).uppercased().first
                            var v = votes[name] ?? (0, 0)
                            if base == site.major { v.0 += 1 } else if base == site.minor { v.1 += 1 }
                            votes[name] = v
                        }
                        j += 1
                    }
                    reference += number; query += number
                case 73, 83: query += number           // I S
                case 68, 78: reference += number       // D N
                default: break
                }
                number = 0
            }
        }
        return votes
    }

    private static func lowerBound(_ array: [Int], _ value: Int) -> Int {
        var low = 0, high = array.count
        while low < high { let mid = (low + high) / 2; if array[mid] < value { low = mid + 1 } else { high = mid } }
        return low
    }

    // MARK: mtDNA

    /// SAM records on the mitochondrion: for each read name, the profiles it can belong to. At a site where the profiles
    /// differ, the alternative base keeps the profiles carrying it, the reference base those without it.
    public static func mtCandidates(sam text: String, profiles: [[String]]) -> [String: Set<Int>] {
        var sites: [Int: (alt: Character, carriers: Set<Int>)] = [:]
        for (index, variants) in profiles.enumerated() {
            for variant in variants {
                guard let alt = variant.last, "ACGT".contains(alt), let position = Int(variant.dropLast()) else { continue }
                sites[position, default: (alt, [])].carriers.insert(index)
            }
        }
        let everyone = Set(profiles.indices)
        sites = sites.filter { $0.value.carriers != everyone }
        let positions = sites.keys.sorted()
        var candidates: [String: Set<Int>] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("@") {
            let f = line.split(separator: "\t", maxSplits: 10, omittingEmptySubsequences: false)
            guard f.count >= 10, let start = Int(f[3]) else { continue }
            let name = String(f[0]), sequence = Array(f[9].utf8)
            var keep = candidates[name] ?? everyone
            var reference = start, query = 0, number = 0
            for c in f[5].utf8 {
                if c >= 48 && c <= 57 { number = number * 10 + Int(c - 48); continue }
                switch c {
                case 77, 61, 88:
                    var j = lowerBound(positions, reference)
                    while j < positions.count, positions[j] < reference + number {
                        let offset = query + positions[j] - reference
                        if offset < sequence.count, let site = sites[positions[j]] {
                            let base = Character(UnicodeScalar(sequence[offset])).uppercased().first
                            if base == site.alt { keep.formIntersection(site.carriers) } else { keep.subtract(site.carriers) }
                        }
                        j += 1
                    }
                    reference += number; query += number
                case 73, 83: query += number
                case 68, 78: reference += number
                default: break
                }
                number = 0
            }
            candidates[name] = keep
        }
        return candidates
    }

    /// samtools mpileup over the mitochondrion (with the reference): sites whose second allele is 6% or more of
    /// 200 reads or more, in haplogrep's notation (16519C) with its share.
    public static func mtSites(pileup text: String) -> [(variant: String, share: Double)] {
        var sites: [(String, Double)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 5, let position = Int(f[1]), let ref = f[2].uppercased().first, "ACGT".contains(ref) else { continue }
            var counts: [Character: Int] = ["A": 0, "C": 0, "G": 0, "T": 0]
            let chars = Array(f[4]); var i = 0
            while i < chars.count {
                let c = chars[i]
                if c == "^" { i += 2; continue }
                if c == "+" || c == "-" {
                    var j = i + 1, n = 0
                    while j < chars.count, let d = chars[j].wholeNumberValue { n = n * 10 + d; j += 1 }
                    i = j + n; continue
                }
                if c == "." || c == "," { counts[ref]! += 1 } else if let u = c.uppercased().first, counts[u] != nil { counts[u]! += 1 }
                i += 1
            }
            let total = counts.values.reduce(0, +)
            guard total >= 200, let alt = counts.filter({ $0.key != ref }).max(by: { $0.value < $1.value }) else { continue }
            let share = Double(alt.value) / Double(total)
            if share >= 0.06 { sites.append(("\(position)\(alt.key)", share)) }
        }
        return sites
    }

    /// The shares of 2 to 4 people that explain every site's share as a sum of carriers' shares, a little cost for each
    /// person more; then each site's carriers. Profiles come back biggest first.
    public static func fitMT(_ sites: [(variant: String, share: Double)]) -> [(share: Double, variants: [String])] {
        guard !sites.isEmpty else { return [] }
        var best: (score: Double, shares: [Double])?
        let grid = Array(stride(from: 0.04, through: 0.96, by: 0.01))
        func subsets(_ shares: [Double]) -> [(Double, [Int])] {
            (1..<(1 << shares.count)).map { mask in
                let members = (0..<shares.count).filter { mask & (1 << $0) != 0 }
                return (members.map { shares[$0] }.reduce(0, +), members)
            }
        }
        func consider(_ shares: [Double]) {
            guard let last = shares.last, last > 0.03 else { return }
            let sums = subsets(shares).map(\.0)
            var error = 0.0
            for site in sites { error += pow(sums.map { abs(site.share - $0) }.min() ?? 1, 2) }
            let score = error + 0.002 * Double(shares.count) * Double(sites.count) / 40
            if best == nil || score < best!.score { best = (score, shares) }
        }
        for a in grid { consider([a, 1 - a]) }
        for (i, a) in grid.enumerated() { for b in grid[(i + 1)...] where a + b < 0.97 { consider([a, b, 1 - a - b]) } }
        for (i, a) in grid.enumerated() {
            for (j, b) in grid.enumerated() where j > i && a + b < 0.93 {
                for c in grid[(j + 1)...] where a + b + c < 0.97 { consider([a, b, c, 1 - a - b - c]) }
            }
        }
        guard let shares = best?.shares else { return [] }
        let options = subsets(shares)
        var profiles = shares.map { ($0, [String]()) }
        for site in sites {
            guard let fit = options.min(by: { abs(site.share - $0.0) < abs(site.share - $1.0) }) else { continue }
            for member in fit.1 { profiles[member].1.append(site.variant) }
        }
        return profiles.sorted { $0.0 > $1.0 }
    }
}

extension PersonSplit {
    /// Takes a mixed BAM or CRAM apart: two Y BAMs in `folder` named `<base>_man<N>_Y_<branch>.bam`, each called on YFull's
    /// tree, and the mitochondrion's profiles. Seconds to a few minutes: only Y's and MT's reads are read.
    public static func run(_ file: URL, build: GenomeBuild?, reference: URL, samtools: URL, bcftools: URL,
                           environment: [String: String], data: URL, yfull: YFullData?, folder: URL, base: String) async throws -> Result {
        let indexed = try HaplogroupFinder.indexedPath(file, samtools: samtools, environment: environment)
        let contigs = HaplogroupFinder.contigs(file, samtools: samtools, environment: environment)
        guard let y = contigs.first(where: { BuildDetector.canonical($0.name) == "Y" })?.name else { throw HaplogroupFinder.Failure.noChromosome("Y") }
        let work = FileManager.default.temporaryDirectory.appending(path: "genacgt-split-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        func run(_ tool: URL, _ arguments: [String], limit: Int = 64 << 20) throws -> String {
            let out = ForensicsReader.output(tool, arguments, environment: environment, limit: limit)
            guard out.status == 0 else { throw HaplogroupFinder.Failure.tool("\(tool.lastPathComponent) stopped: \(out.text.suffix(200))") }
            return out.text
        }

        // 1. Where the men's Y differ.
        let pile = work.appending(path: "y.bcf"), called = work.appending(path: "y.called.bcf")
        _ = try run(bcftools, ["mpileup", "-r", y, "-q", "20", "-Q", "20", "-a", "AD", "-I", "-f", reference.path, "-Ob", "-o", pile.path, indexed])
        _ = try run(bcftools, ["call", "-m", "-v", "--ploidy", "2", "-Ob", "-o", called.path, pile.path])
        let sites = ySites(query: try run(bcftools, ["query", "-f", "%POS\t%REF\t%ALT\t[%AD]\n", called.path]), build: build)
        guard sites.count >= 100 else {
            throw HaplogroupFinder.Failure.tool("Only \(sites.count) Y sites read two alleles: this sample does not hold two men’s Y.")
        }

        // 2. Each read pair over them, to the man whose allele it reads.
        let bed = work.appending(path: "sites.bed")
        try sites.keys.sorted().map { "\(y)\t\($0 - 1)\t\($0)" }.joined(separator: "\n").write(to: bed, atomically: true, encoding: .utf8)
        let sam = try run(samtools, ["view", "-q", "1", "-M", "-L", bed.path, indexed, y], limit: 1 << 30)
        let tally = votes(sam: sam, sites: sites)
        let first = Set(tally.filter { $0.value.0 > $0.value.1 }.keys), second = Set(tally.filter { $0.value.1 > $0.value.0 }.keys)
        let ties = Set(tally.filter { $0.value.0 == $0.value.1 }.keys)

        // 3. Two Y BAMs: everything on Y but the other man's (and the undecided) pairs.
        var men: [Man] = []
        for (index, others) in [second.union(ties), first.union(ties)].enumerated() {
            let names = work.appending(path: "not\(index).txt")
            try others.sorted().joined(separator: "\n").appending("\n").write(to: names, atomically: true, encoding: .utf8)
            let draft = folder.appending(path: "\(base)_Y_man\(index + 1).bam")
            _ = try run(samtools, ["view", "-b", "-q", "1", "-N", "^" + names.path, "-o", draft.path, indexed, y])
            _ = try run(samtools, ["index", "-@", Pipelines.indexThreads, draft.path])
            let calls = try await HaplogroupFinder.findY(draft, build: build ?? .grch37, reference: reference, samtools: samtools,
                                                         environment: environment, data: data, yfull: yfull)
            var man = Man(label: "Man \(index + 1)", share: Double(index == 0 ? first.count : second.count) / Double(max(1, first.count + second.count)),
                          file: draft.path, yfull: calls.yfull, yleaf: calls.yleaf)
            // Named by the man and his branch: Dante_GFX0000002_man1_Y_N-FT269439.bam. The man's number keeps two men of
            // one branch (or two unknown) apart: by the branch alone the second file replaced the first.
            let named = folder.appending(path: "\(base)_man\(index + 1)_Y_\(man.branch.replacingOccurrences(of: "/", with: "-")).bam")
            if named != draft {
                try? FileManager.default.removeItem(at: named)
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: named.path + ".bai"))
                try FileManager.default.moveItem(at: draft, to: named)
                try FileManager.default.moveItem(at: URL(fileURLWithPath: draft.path + ".bai"), to: URL(fileURLWithPath: named.path + ".bai"))
                man.file = named.path
            }
            men.append(man)
        }

        // 4. The mitochondrion's profiles.
        var profiles: [MTProfile] = []
        // Only a mitochondrion that is rCRS: the sites are named by its positions (hg19's Yoruba and T2T's rotated one would give
        // false variants), so on those builds no profile is made.
        let mtContig = contigs.first { BuildDetector.canonical($0.name) == "MT" }
        if let mt = mtContig?.name, let length = mtContig?.length, HaplogroupFinder.mitochondrionIsRCRS(length: length, md5: nil, build: build),
           let namer = MTNamer.bundled(in: data) {
            let pileup = try run(samtools, ["mpileup", "-A", "-Q", "20", "-q", "20", "-d", "100000", "-r", mt, "-f", reference.path, indexed], limit: 256 << 20)
            // Each profile named on YFull's MTree (haplogrep and Java did this until November 2026).
            for (share, variants) in fitMT(mtSites(pileup: pileup)) {
                profiles.append(MTProfile(share: share, variants: variants, haplogroup: namer.name(variants)))
            }
        }
        // 5. Each person's mitochondrion, by share: the biggest profile to man 1, the next to man 2, the next to the woman
        //    (smaller ones are left out as noise). Their MT reads join the men's Y files; the woman gets an MT-only file.
        var woman: Man?
        if let mt = contigs.first(where: { BuildDetector.canonical($0.name) == "MT" })?.name, profiles.count >= 2 {
            let mtSam = try run(samtools, ["view", "-q", "20", indexed, mt], limit: 1 << 30)
            let candidates = mtCandidates(sam: mtSam, profiles: profiles.map(\.variants))
            func mtFile(for profile: Int, named name: String) throws -> URL {
                // Out: reads that can't be this profile's (they read another's alleles where the profiles differ).
                let others = candidates.filter { !$0.value.contains(profile) }.keys
                let list = work.appending(path: "mt-not\(profile).txt")
                try others.sorted().joined(separator: "\n").appending("\n").write(to: list, atomically: true, encoding: .utf8)
                let out = work.appending(path: name)
                _ = try run(samtools, ["view", "-b", "-q", "20", "-N", "^" + list.path, "-o", out.path, indexed, mt])
                return out
            }
            for index in men.indices where index < profiles.count {
                let mtPart = try mtFile(for: index, named: "mt\(index).bam")
                let y = URL(fileURLWithPath: men[index].file)
                let joined = work.appending(path: "joined\(index).bam")
                _ = try run(samtools, ["cat", "-o", joined.path, y.path, mtPart.path])
                let hg = profiles[index].haplogroup?.haplogroup ?? "mt"
                let final = folder.appending(path: "\(base)_\(men[index].label.replacingOccurrences(of: " ", with: "").lowercased())_Y_\(men[index].branch.replacingOccurrences(of: "/", with: "-"))_mt_\(hg.replacingOccurrences(of: "/", with: "-")).bam")
                // Never over the man's own Y file, which is read here.
                guard final != y else { throw CocoaError(.fileWriteFileExists) }
                try? FileManager.default.removeItem(at: final)
                _ = try run(samtools, ["sort", "-o", final.path, joined.path])
                _ = try run(samtools, ["index", "-@", Pipelines.indexThreads, final.path])
                try? FileManager.default.removeItem(at: y)
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: y.path + ".bai"))
                men[index].file = final.path
                men[index].mt = hg
            }
            if profiles.count >= 3 {
                let hg = profiles[2].haplogroup?.haplogroup ?? "mt"
                let part = try mtFile(for: 2, named: "mt2.bam")
                let final = folder.appending(path: "\(base)_woman_mt_\(hg.replacingOccurrences(of: "/", with: "-")).bam")
                try? FileManager.default.removeItem(at: final)
                _ = try run(samtools, ["sort", "-o", final.path, part.path])
                _ = try run(samtools, ["index", "-@", Pipelines.indexThreads, final.path])
                woman = Man(label: "Woman", mt: hg, share: profiles[2].share, file: final.path, yfull: nil, yleaf: nil)
            }
        }
        return Result(men: men, woman: woman, mt: profiles, ySites: sites.count, pairs: [first.count, second.count], ties: ties.count, madeAt: .now)
    }
}
