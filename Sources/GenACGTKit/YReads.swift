import Foundation

// The Y's one reader (24 December 2026): YFull's tree and YBrowse's positions, both CC BY 4.0, for a genome, a Big Y, a VCF,
// and a chip's raw data alike. Until then a chip was read, and a genome's walk anchored, by a port of yleaf on ISOGG's tree;
// two readers of one chromosome were one too many, and the walk alone gives the same branches (docs/YQUALITY.md).

/// What the reads show at one position: samtools' depth there, and how many good bases are A, C, G, and T.
public struct PileupCall: Sendable, Equatable {
    /// Reads over the position, with those that skip it (a deletion) or read it badly.
    public var depth: Int
    /// A, C, G, T.
    public var counts: [Int]

    public init(depth: Int, counts: [Int]) {
        self.depth = depth
        self.counts = counts
    }

    static let bases: [Character] = ["A", "C", "G", "T"]

    /// Reads that show a base.
    public var informative: Int { counts.reduce(0, +) }

    /// The base most reads show, and its share of the depth: a deletion or a bad base counts against it. Nil when no read shows one.
    public var called: (base: Character, share: Double)? {
        guard depth > 0, let top = counts.indices.max(by: { counts[$0] < counts[$1] }), counts[top] > 0 else { return nil }
        return (Self.bases[top], Double(counts[top]) / Double(depth))
    }

    /// The base on the other strand; anything but A, C, G, T as it is.
    static func complement(_ base: Character) -> Character {
        switch base {
        case "A": "T"
        case "C": "G"
        case "G": "C"
        case "T": "A"
        default: base
        }
    }
}

/// The branch a chip test (23andMe) would stop at on this Y's line: "R-L1029" of a man at R-Y2915.
public struct YChipLevel: Sendable, Equatable, Codable {
    public var branch: String
    public init(_ branch: String) { self.branch = branch }
    // The key a record kept yleaf's name under: an earlier record's chip name is still read.
    private enum CodingKeys: String, CodingKey { case branch = "short" }

    /// The deepest branch of a found path that such a chip tells: it probes one of the branch's SNPs, and the SNP was known
    /// when the chips' own trees were drawn.
    /// path: the branches from the root; probed: the SNP names at positions the chip reads.
    public static func onPath(_ path: [String], tree: YFullTree, probed: Set<String>) -> YChipLevel? {
        guard !probed.isEmpty else { return nil }
        let wanted = Set(path)
        let groups = Dictionary(tree.nodes.lazy.filter { wanted.contains($0.id) }.map { ($0.id, $0.groups) }, uniquingKeysWith: { first, _ in first })
        return path.last { id in
            groups[id]?.contains { group in group.contains(where: probed.contains) && group.contains(where: isOfChipDays) } == true
        }.map(YChipLevel.init)
    }

    /// The series of SNP names that were in use when 23andMe v5 and its like were designed: the first Y surveys (M, P, V, U,
    /// SRY, Page, 12f2), FTDNA's and ScotlandsDNA's (L, S), and the 1000 Genomes ones (Z, CTS, PF, F, DF). The names whole Y
    /// tests brought later (FGC, Y, YP, BY, FT…) are on no chip's tree, even where a probe happens to sit on one.
    static let chipSeries: Set<String> = ["M", "P", "V", "U", "SRY", "Page", "L", "S", "Z", "CTS", "PF", "F", "DF", "K", "N", "PK", "IMS-JST", "TAT", "MEH"]

    static func isOfChipDays(_ snp: String) -> Bool {
        chipSeries.contains(String(snp.prefix { !$0.isNumber }))
    }
}

extension YFullHaplogroup {
    /// The name a record from before 24 December 2026 holds where the Y was read without YFull's tree (yleaf's, on ISOGG's):
    /// shown until the Y is read again. No tree version, so it is the first to be.
    struct Earlier: Codable, Sendable, Equatable {
        var short: String
        var quality: Double?
        var derivedMarkers: Int?
        var onYFull: YFullHaplogroup {
            YFullHaplogroup(branch: short, path: [short], derived: derivedMarkers ?? 0, ancestral: 0, pathAgreement: quality ?? 0, notIn: [], unread: 0, treeVersion: "")
        }
    }
}

extension HaplogroupFinder {
    /// The Y calls of one reading: YFull's branch, and what a chip would tell of it.
    public struct YCalls: Sendable {
        public var yfull: YFullHaplogroup?
        /// The branch a chip test stops at on the way to `yfull`.
        public var chip: YChipLevel?
        /// The walk with the chip's SNPs alone.
        public var yfullChip: YFullHaplogroup?
        /// Why the downloaded tree could not be used, when the one GenACGT comes with was.
        public var problem: String?
        /// The derived and ancestral counts per YFull branch id: kept where the reads themselves are not.
        public var states: [String: [Int]]?
        /// The reads at every marker, kept in the database so the Y is placed again without the file.
        public var pileup: YPileup?
        /// The whole chrY of the file (`YPicture`), kept beside the reads at the markers.
        public var picture: YPicture?
    }

    /// YFull's tree with its markers in one build's coordinates, less those the list sets aside there (`YMarkerQuality`).
    struct YGround {
        var tree: YFullTree
        var markers: [YFullMarker]
        var setAside: [YMarkerQuality.Reason: Int]
        var version: String
        /// The markers (`YFullMarker.key`) at positions the chip reads.
        var onChip: Set<String> = []
        var problem: String?
    }

    /// The ground of a Y call: the downloaded tree when it can be read, else the one GenACGT comes with (`data`/yfull), so
    /// a Y is always placed. T2T and GRCh37 take hg38's markers moved by chain; only chrY's chains are loaded.
    static func yGround(build: GenomeBuild, data: URL, yfull: YFullData?, chip: ChipPanel? = nil) throws -> YGround {
        guard build != .ncbi36 else { throw Failure.tool("NCBI36 (hg18) files have no Y marker list. Realign to GRCh37, GRCh38, or T2T.") }
        func chain(_ url: URL, _ name: String) throws -> ChainFile {
            guard let chain = ChainFile.load(url, only: ["Y"]) else { throw Failure.missingData(name) }
            return chain
        }
        func ground(_ source: YFullData) throws -> YGround {
            guard let hg38 = YFullMarkers.read(source.markersURL) else { throw Failure.missingData("YFull’s markers") }
            let tree = try YFullTree.load(source.treeURL)
            let probes = chip?.y ?? []
            let hg19 = build == .grch37 || !probes.isEmpty ? hg38.lifted(with: try chain(source.hg19ChainURL, "hg38 to hg19 chain")) : []
            let markers = switch build {
            case .grch37: hg19
            case .t2t: hg38.lifted(with: try chain(data.appending(path: "grch38-chm13v2.chain.gz"), "GRCh38 to T2T chain"))
            default: hg38
            }
            let screened = YMarkerQuality.load(YMarkerQuality.url(besideHaplogroups: data)).screen(markers, build: build.rawValue)
            return YGround(tree: tree, markers: screened.kept, setAside: screened.setAside, version: source.version ?? "",
                           onChip: Set(hg19.lazy.filter { probes.contains($0.position) }.map(\.key)))
        }
        let shipped = YFullData(folder: data.appending(path: "yfull", directoryHint: .isDirectory))
        guard let yfull, yfull.isReady else {
            guard shipped.isReady else { throw Failure.missingData("YFull’s tree") }
            return try ground(shipped)
        }
        do { return try ground(yfull) } catch {
            guard shipped.isReady, var found = try? ground(shipped) else { throw error }
            found.problem = "The downloaded YFull tree can’t be used (\(error.localizedDescription)); the Y is placed on the one GenACGT comes with."
            return found
        }
    }

    /// Every Y call of one reading. `read` gives the reads at the positions asked for: from a file, or kept ones.
    static func callY(build: GenomeBuild, data: URL, yfull: YFullData?, chip: ChipPanel?,
                      read: ([Int]) throws -> [Int: PileupCall]) throws -> YCalls {
        let ground = try yGround(build: build, data: data, yfull: yfull, chip: chip)
        let (tree, markers) = (ground.tree, ground.markers)
        let pileup = try read(markers.map(\.position))
        // A site counts on 3 reads or more, unless the whole Y is thin.
        let minReads = YMarkerQuality.minReads(for: pileup)
        let counts = YFullPredictor.states(markers, pileup: pileup, minReads: minReads)

        var call = YFullPredictor.predict(tree: tree, counts: counts, version: ground.version)
        // Part of a branch only (YFull has split it since this tree): the split part, by its derived SNP.
        if let found = call, let split = YFullPredictor.splitBelow(found, tree: tree, markers: markers, pileup: pileup, counts: counts) { call = split }
        call?.setAside = ground.setAside.isEmpty ? nil : Dictionary(uniqueKeysWithValues: ground.setAside.map { ($0.key.rawValue, $0.value) })
        let review = markers.count { marker in pileup[marker.position].map { $0.informative > 0 && $0.informative < minReads } ?? false }
        call?.review = review > 0 ? review : nil

        var result = YCalls(yfull: call, problem: ground.problem)
        result.pileup = YPileup(build: build.rawValue, calls: pileup)
        result.states = Dictionary(counts.compactMap { i, c in tree.nodes.indices.contains(i) ? (tree.nodes[i].id, [c.d, c.a]) : nil },
                                   uniquingKeysWith: { first, _ in first })
        let onChip = ground.onChip.isEmpty ? [] : markers.filter { ground.onChip.contains($0.key) }
        if !onChip.isEmpty {
            result.chip = call.flatMap { YChipLevel.onPath($0.path, tree: tree, probed: Set(onChip.map(\.name))) }
            result.yfullChip = YFullPredictor.predict(tree: tree, counts: YFullPredictor.states(onChip, pileup: pileup, minReads: minReads),
                                                      version: ground.version, against: chipAgainst)
        }
        return result
    }

    /// A chip reads one or two SNPs of a branch, or none: a probe that reads ancestral weighs as much as one derived, not
    /// twice (23andMe's L392 reads A in an N-L550 man whose L550 and VL29 below it are both derived).
    static let chipAgainst = 1

    /// Names a man's Y from a chip's raw data: the base called at each GRCh37 position, walked as a genome's.
    /// The tree and its markers are read at the first man's file and kept for the others.
    public static func chipY(data: URL, yfull: YFullData? = nil) -> ([Int: Character]) -> YFullHaplogroup? {
        var kept: YGround??
        return { bases in
            if kept == nil { kept = .some(try? yGround(build: .grch37, data: data, yfull: yfull)) }
            guard let ground = kept ?? nil else { return nil }
            let reads = bases.compactMapValues { base in
                PileupCall.bases.firstIndex(of: base).map { i in PileupCall(depth: 1, counts: (0..<4).map { $0 == i ? 1 : 0 }) }
            }
            return YFullPredictor.predict(tree: ground.tree, counts: YFullPredictor.states(ground.markers, pileup: reads),
                                          version: ground.version, against: chipAgainst)
        }
    }
}
