import Foundation

// Y haplogroups in YFull's own nomenclature (E-V13, E-BY6550, …), from public data downloaded on request:
//   YFull's YTree (github.com/YFullTeam/YTree, CC BY 4.0): every branch and the SNPs that define it, no positions;
//   YBrowse's Y-SNP list (ybrowse.org, Thomas Krahn, YSEQ; CC BY 4.0, as he confirmed on 23 November 2026): hg38 position, ancestral and derived allele per SNP name.
// GenACGT joins them once into a marker list, reads the file at every marker, and walks the tree.

/// YFull's tree: branches by index, root first.
public struct YFullTree: Sendable {
    public struct Node: Sendable {
        /// "E-V13", "E-V13*" (a paragroup), "E-BY6550".
        public var id: String
        /// Equivalent SNP names per marker: [["L542", "PF2220"], …].
        public var groups: [[String]]
        public var children: [Int]
        public var parent: Int?
        /// Years before present, when YFull gives them.
        public var formed: Int?
        public var tmrca: Int?
    }

    public var nodes: [Node]

    /// current_tree.json from the YTree repository: each branch's SNPs, "L542/PF2220, CTS1408", as groups of names.
    public static func parse(_ data: Data) throws -> YFullTree {
        YFullTree(nodes: try YFullTreeFile.nodes(data, children: \.children) { raw, parent in
            let groups = (raw.snps ?? "").split(separator: ",").map { group in
                group.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }.filter { !$0.isEmpty }
            return Node(id: raw.id ?? "", groups: groups, children: [], parent: parent, formed: raw.formed?.value, tmrca: raw.tmrca?.value)
        })
    }

    /// The branch path from the root to a node, root excluded: ["A0-T", …, "E-V13"].
    public func path(to index: Int) -> [String] {
        YFullTreeFile.path(to: index, id: { nodes[$0].id }, parent: { nodes[$0].parent })
    }
}

/// One YFull SNP with a position: the branch it defines, its names, hg38 position, alleles.
public struct YFullMarker: Sendable, Equatable, LiftableYSNP {
    public var node: Int
    public var name: String
    public var position: Int
    public var ancestral: Character
    public var derived: Character

    public init(node: Int, name: String, position: Int, ancestral: Character, derived: Character) {
        (self.node, self.name, self.position, self.ancestral, self.derived) = (node, name, position, ancestral, derived)
    }
    /// Branch and name: one marker of the tree, in any build.
    var key: String { "\(node)|\(name)" }
    public var liftIdentity: String { key }
}

public enum YFullMarkers {
    /// Joins the tree with YBrowse's VCF (read line by line): one marker per SNP group that YBrowse places.
    /// YBrowse: CHROM POS ID REF ALT … INFO with AA=<ancestral>; the derived allele is the other one.
    public static func join(tree: YFullTree, ybrowseVCFLines: (( (Substring) -> Void) -> Void)) -> [YFullMarker] {
        // Every branch a name is on: a recurrent SNP (the same mutation on two lines) is a marker of each.
        var lookup: [String: [(node: Int, group: Int)]] = [:]
        for (n, node) in tree.nodes.enumerated() {
            for (g, group) in node.groups.enumerated() {
                for name in group where !(lookup[name]?.contains { $0 == (n, g) } ?? false) { lookup[name, default: []].append((n, g)) }
            }
        }
        var placed: [Int: [Int: YFullMarker]] = [:]
        ybrowseVCFLines { line in
            guard !line.hasPrefix("#") else { return }
            let f = line.split(separator: "\t", maxSplits: 8, omittingEmptySubsequences: false)
            guard f.count >= 8, let position = Int(f[1]) else { return }
            // YBrowse lists an SNP's names comma-joined ("FGC10176,Y2915"): any of them may be the tree's.
            let names = f[2].split(separator: ",").map(String.init)
            guard let name = names.first(where: { lookup[$0] != nil }), let places = lookup[name],
                  f[3].count == 1, f[4].count == 1, let ref = f[3].first, let alt = f[4].first,
                  let aa = f[7].split(separator: ";").first(where: { $0.hasPrefix("AA=") })?.dropFirst(3).first else { return }
            let ancestral = Character(aa.uppercased())
            let derived = ancestral == Character(ref.uppercased()) ? Character(alt.uppercased()) : Character(ref.uppercased())
            guard "ACGT".contains(ancestral), "ACGT".contains(derived), ancestral != derived else { return }
            for (node, group) in places where placed[node]?[group] == nil {
                placed[node, default: [:]][group] = YFullMarker(node: node, name: name, position: position, ancestral: ancestral, derived: derived)
            }
        }
        return placed.values.flatMap(\.values).sorted { $0.position < $1.position }
    }

    /// Joins the tree with the positions an earlier join found (by SNP name): one marker per SNP group with a name among
    /// them. What a new tree is placed with when YBrowse's list can't be had: a position never changes, so only SNPs no
    /// earlier list placed (the tree's newest) are missing.
    public static func join(tree: YFullTree, known: [String: YFullMarker]) -> [YFullMarker] {
        var markers: [YFullMarker] = []
        for (n, node) in tree.nodes.enumerated() {
            for group in node.groups {
                guard let name = group.first(where: { known[$0] != nil }), let found = known[name] else { continue }
                markers.append(YFullMarker(node: n, name: name, position: found.position, ancestral: found.ancestral, derived: found.derived))
            }
        }
        return markers.sorted { $0.position < $1.position }
    }

    /// The positions a marker list holds, by SNP name.
    public static func positions(_ markers: [YFullMarker]) -> [String: YFullMarker] {
        Dictionary(markers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// node, name, position, ancestral, derived.
    public static func tsv(_ markers: [YFullMarker]) -> String {
        markers.map { "\($0.node)\t\($0.name)\t\($0.position)\t\($0.ancestral)\t\($0.derived)" }.joined(separator: "\n") + "\n"
    }

    /// markers_hg38.tsv read a line at a time from the mapped file: the same markers as `parse(tsv:)`, without the
    /// whole text and a Substring per line and field (415,000 markers: 251 ms and a 92 MB peak that way). Nil when the
    /// file can't be read.
    public static func read(_ url: URL) -> [YFullMarker]? {
        var markers: [YFullMarker] = []
        markers.reserveCapacity(450_000)
        func number(_ field: Slice<UnsafeBufferPointer<UInt8>>) -> Int? {
            guard !field.isEmpty else { return nil }
            var value = 0
            for byte in field {
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                value = value * 10 + Int(byte - 0x30)
            }
            return value
        }
        let read = GzipPrefix.forEachLine(in: url) { line in
            var fields: [Slice<UnsafeBufferPointer<UInt8>>] = []
            fields.reserveCapacity(5)
            var start = line.startIndex
            for i in line.indices where line[i] == 0x09 {
                fields.append(line[start..<i])
                start = i + 1
                if fields.count == 5 { break }
            }
            if fields.count < 5 {
                var end = line.endIndex
                if end > start, line[end - 1] == 0x0D { end -= 1 }
                fields.append(line[start..<end])
            }
            guard fields.count >= 5, let node = number(fields[0]), let position = number(fields[2]),
                  let a = fields[3].first, let d = fields[4].first, !fields[1].isEmpty else { return }
            markers.append(YFullMarker(node: node, name: String(decoding: fields[1], as: UTF8.self), position: position,
                                       ancestral: Character(Unicode.Scalar(a)), derived: Character(Unicode.Scalar(d))))
        }
        return read ? markers : nil
    }

    /// markers_hg38.tsv's positions alone (its third column), read a line at a time: the export's Y sites need no more.
    public static func positions(_ url: URL) -> [Int]? {
        var positions: [Int] = []
        positions.reserveCapacity(450_000)
        func number(_ field: Slice<UnsafeBufferPointer<UInt8>>) -> Int? {
            guard !field.isEmpty else { return nil }
            var value = 0
            for byte in field {
                guard byte >= 0x30, byte <= 0x39 else { return nil }
                value = value * 10 + Int(byte - 0x30)
            }
            return value
        }
        // The lines `read(_:)` keeps, by its rule (node, name, position, alleles), without making the markers.
        let read = GzipPrefix.forEachLine(in: url) { line in
            var fields: [Slice<UnsafeBufferPointer<UInt8>>] = []
            fields.reserveCapacity(5)
            var start = line.startIndex
            for i in line.indices where line[i] == 0x09 {
                fields.append(line[start..<i])
                start = i + 1
                if fields.count == 5 { break }
            }
            if fields.count < 5 {
                var end = line.endIndex
                if end > start, line[end - 1] == 0x0D { end -= 1 }
                fields.append(line[start..<end])
            }
            guard fields.count >= 5, number(fields[0]) != nil, let position = number(fields[2]),
                  !fields[3].isEmpty, !fields[4].isEmpty, !fields[1].isEmpty else { return }
            positions.append(position)
        }
        return read ? positions : nil
    }

    public static func parse(tsv text: String) -> [YFullMarker] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.split(separator: "\t")
            guard f.count >= 5, let node = Int(f[0]), let position = Int(f[2]), let a = f[3].first, let d = f[4].first else { return nil }
            return YFullMarker(node: node, name: String(f[1]), position: position, ancestral: a, derived: d)
        }
    }
}

/// A call in YFull's tree.
public struct YFullHaplogroup: Sendable, Equatable, Codable {
    /// YFull's branch: "E-BY6550".
    public var branch: String
    /// From the root: ["A0-T", "A1", …, "E-V13", "E-BY6550"].
    public var path: [String]
    /// The branch's own markers read derived and ancestral.
    public var derived: Int
    public var ancestral: Int
    /// Derived share over every marker read on the path: 1.0 is a clean call.
    public var pathAgreement: Double
    /// Sub-branches read ancestral (the sample is not in them), with their counts.
    public var notIn: [String]
    /// Sub-branches with no marker read: the call may go deeper.
    public var unread: Int
    /// Formed and TMRCA, years before present, from YFull.
    public var formed: Int?
    public var tmrca: Int?
    /// The YTree version the call used.
    public var treeVersion: String
    /// A branch of this tree the sample is in only in part: its SNPs read derived for some and ancestral for the rest,
    /// each clearly. YFull splits such a branch when a sample like this one arrives, naming the new one by an SNP it
    /// holds: PersonE read YP4649 derived and YP4647, YP4650, YP4652, YP4655 ancestral in R-YP4647 of YTree 14.06, and
    /// YFull's live tree has R-YP4649 above R-YP4647. The branch then reads as that SNP's (R-YP4649).
    public var splitOf: String? = nil
    /// Markers of the list set aside for this build, by reason (`YMarkerQuality.Reason`'s raw value), and the sites read
    /// by too few reads to count (kept for review): what the call did not stand on.
    public var setAside: [String: Int]? = nil
    public var review: Int? = nil
    public var isConfident: Bool { derived >= 1 && pathAgreement >= 0.95 }

    /// One line for the Y's help: what was left out and why.
    public var qualityNote: String? {
        var parts: [String] = []
        if let setAside, !setAside.isEmpty {
            let total = setAside.values.reduce(0, +)
            let why = YMarkerQuality.Reason.allCases.compactMap { r in setAside[r.rawValue].map { "\($0.formatted()) \(r.words)" } }
            parts.append("\(total.formatted()) markers set aside: " + why.joined(separator: ", "))
        }
        if let review, review > 0 { parts.append("\(review.formatted()) read by 1 or 2 reads, not counted") }
        return parts.isEmpty ? nil : parts.joined(separator: "; ") + "."
    }

    public init(branch: String, path: [String], derived: Int, ancestral: Int, pathAgreement: Double, notIn: [String], unread: Int,
                formed: Int? = nil, tmrca: Int? = nil, treeVersion: String) {
        self.branch = branch
        self.path = path
        self.derived = derived
        self.ancestral = ancestral
        self.pathAgreement = pathAgreement
        self.notIn = notIn
        self.unread = unread
        self.formed = formed
        self.tmrca = tmrca
        self.treeVersion = treeVersion
    }
}

public enum YFullPredictor {
    /// Same calling as yleaf: enough reads, a clear majority, and the base is one of the two alleles.
    public static func states(_ markers: [YFullMarker], pileup: [Int: PileupCall], minReads: Int = 1, majority: Double = 0.9) -> [Int: (d: Int, a: Int)] {
        var counts: [Int: (d: Int, a: Int)] = [:]
        for marker in markers {
            guard let call = pileup[marker.position], call.informative >= minReads, let (base, share) = call.called, share >= majority else { continue }
            if base == marker.derived { counts[marker.node, default: (0, 0)].d += 1 } else if base == marker.ancestral { counts[marker.node, default: (0, 0)].a += 1 }
        }
        return counts
    }

    /// From the root, into the sub-branch with the best evidence below it, while that evidence is positive.
    /// A branch's evidence: derived − 2 × ancestral markers, plus the best of its sub-branches (so a branch with
    /// no marker read can still lead to a derived one below it).
    /// from: the branch to start below (yleaf's major clade, "N"), so reads from X mapped onto Y's X-transposed region
    /// (GRCh37, GRCh38) cannot lead the walk into a sister clade; the root by default.
    /// Places the Y on a tree from the counts kept in the database (per branch id), the walk anchored where findY anchored
    /// it: no file is read, so a kit whose files are gone or moved keeps its Y through a new tree.
    public static func replay(tree: YFullTree, states: [String: [Int]], anchor: String?, version: String) -> YFullHaplogroup? {
        var index: [String: Int] = [:]
        for (i, node) in tree.nodes.enumerated() { index[node.id] = i }
        var counts: [Int: (d: Int, a: Int)] = [:]
        for (id, pair) in states where pair.count == 2 {
            if let i = index[id] { counts[i] = (d: pair[0], a: pair[1]) }
        }
        return predict(tree: tree, counts: counts, version: version, anchor: anchor.flatMap { index[$0] })
    }

    /// The walk from the root, started again below `anchor` (yleaf's branch) when it stopped above it on its line (yleaf's
    /// curated markers reach deeper: Strelka's O-F2137 under O-A9459) or left the anchor's major clade ("N" of N-L708:
    /// reads from X on Y's X-transposed region lead it into a sister clade, IJ for an N man). A walk that took another line
    /// inside the clade stands: an ancient kit's one damaged read (C>T) made yleaf's deepest SNP FGC13685 and pulled
    /// X000001 from R-Y286226, read on 14 markers with none against, onto R-YP420 (14 December 2026).
    public static func predict(tree: YFullTree, counts: [Int: (d: Int, a: Int)], version: String, anchor start: Int?) -> YFullHaplogroup? {
        let call = predict(tree: tree, counts: counts, version: version)
        guard let start else { return call }
        let anchorID = tree.nodes[start].id
        let anchorPath = tree.path(to: start)
        let clade = anchorID.split(separator: "-").first.map(String.init).flatMap { name in tree.nodes.first { $0.id == name }?.id } ?? anchorID
        if let found = call, found.path.contains(anchorID) || (found.path.contains(clade) && !anchorPath.contains(found.branch)) {
            return call
        }
        return predict(tree: tree, counts: counts, version: version, from: start)
            ?? YFullHaplogroup(branch: anchorID, path: tree.path(to: start), derived: 0, ancestral: 0, pathAgreement: 0,
                               notIn: [], unread: 0, treeVersion: version)
    }

    /// Below the call: a sub-branch whose SNPs read clearly derived for some (6 reads or more, 90% one base) and clearly
    /// ancestral for the others. The call then goes onto the split part, named by the first derived SNP in YFull's order.
    public static func splitBelow(_ call: YFullHaplogroup, tree: YFullTree, markers: [YFullMarker], pileup: [Int: PileupCall],
                                  minReads: Int = 6) -> YFullHaplogroup? {
        guard let at = tree.nodes.firstIndex(where: { $0.id == call.branch }), let letter = call.branch.split(separator: "-").first else { return nil }
        let byNode = Dictionary(grouping: markers, by: \.node)
        var best: (child: Int, derived: [String], ancestral: Int)?
        for child in tree.nodes[at].children {
            var derived: Set<String> = [], ancestral = 0
            for marker in byNode[child] ?? [] {
                guard let read = pileup[marker.position], read.informative >= minReads, let (base, share) = read.called, share >= 0.9 else { continue }
                if base == marker.derived { derived.insert(marker.name) } else if base == marker.ancestral { ancestral += 1 }
            }
            guard !derived.isEmpty, ancestral > 0 else { continue }
            // YFull's order of the branch's SNPs (its first group's names first).
            let order = tree.nodes[child].groups.flatMap { $0 }
            let named = derived.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
            if best == nil || named.count > best!.derived.count { best = (child, named, ancestral) }
        }
        guard let best, let name = best.derived.first else { return nil }
        var split = call
        split.branch = "\(letter)-\(name)"
        split.path = call.path + [split.branch]
        split.derived = best.derived.count
        split.ancestral = 0
        split.splitOf = tree.nodes[best.child].id
        split.notIn = []
        return split
    }

    public static func predict(tree: YFullTree, counts: [Int: (d: Int, a: Int)], version: String, from start: Int = 0) -> YFullHaplogroup? {
        guard !tree.nodes.isEmpty else { return nil }
        var best = [Int](repeating: 0, count: tree.nodes.count)
        for index in tree.nodes.indices.reversed() {   // children come after their parent
            let own = counts[index].map { $0.d - 2 * $0.a } ?? 0
            best[index] = own + max(0, tree.nodes[index].children.map { best[$0] }.max() ?? 0)
        }
        var current = start
        while let next = tree.nodes[current].children.max(by: { best[$0] < best[$1] }), best[next] > 0 {
            current = next
        }
        guard current != 0 else { return nil }
        // Agreement over the whole path from the root, the anchor's branches included.
        var pathD = 0, pathA = 0, walk: Int? = current
        while let index = walk, index != 0 {
            pathD += counts[index]?.d ?? 0
            pathA += counts[index]?.a ?? 0
            walk = tree.nodes[index].parent
        }
        let node = tree.nodes[current]
        var notIn: [String] = [], unread = 0
        for child in node.children where !tree.nodes[child].groups.isEmpty {
            if let c = counts[child], c.a > 0, c.d == 0 { notIn.append(tree.nodes[child].id) } else if counts[child] == nil { unread += 1 }
        }
        return YFullHaplogroup(branch: node.id, path: tree.path(to: current), derived: counts[current]?.d ?? 0, ancestral: counts[current]?.a ?? 0,
                               pathAgreement: pathD + pathA == 0 ? 0 : Double(pathD) / Double(pathD + pathA),
                               notIn: notIn, unread: unread, formed: node.formed, tmrca: node.tmrca, treeVersion: version)
    }
}

/// Reads a .gz file line by line, without holding it whole (ClinVar's VCF, YBrowse's SNPs): in the app, not through
/// /usr/bin/gzip, so a BGZF file (both are) goes through libdeflate block by block and a plain gzip through zlib
/// (`GzipPrefix.forEachLine`, 5 December 2026). Empty lines are left out, as before.
public enum GzipLines {
    public static func forEach(_ url: URL, _ body: (Substring) -> Void) throws {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        GzipPrefix.forEachLine(in: url) { line in
            guard !line.isEmpty else { return }
            body(Substring(String(decoding: line, as: UTF8.self)))
        }
    }
}

/// Where the downloaded YFull data lives, and what it holds.
public struct YFullData: Sendable {
    public var folder: URL
    public init(folder: URL) { self.folder = folder }

    public var treeURL: URL { folder.appending(path: "current_tree.json") }
    public var markersURL: URL { folder.appending(path: "markers_hg38.tsv") }
    public var versionURL: URL { folder.appending(path: "version.txt") }
    public var hg19ChainURL: URL { folder.appending(path: "hg38ToHg19.over.chain.gz") }
    /// Where the markers' positions came from: "ybrowse <date>" (YBrowse's list as downloaded then), or "kept <date>"
    /// (since that day the tree is placed with the positions known before: YBrowse's list could not be had, or placed
    /// clearly fewer SNPs). No file: YBrowse's, as before 20 November 2026.
    public var positionsURL: URL { folder.appending(path: "positions.txt") }

    /// The YTree version as YFull names it (14.06.0): what is compared with YFull's current one, and what is shown.
    public var treeVersion: String? {
        (try? String(contentsOf: versionURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The markers' positions are the ones known before: the SNPs this tree added since have none until YBrowse answers.
    public var positionsAreKept: Bool { positionsNote?.hasPrefix("kept") == true }
    /// Since when the positions are kept ones.
    public var keptSince: Date? {
        guard positionsAreKept, let note = positionsNote, let date = note.split(separator: " ").last else { return nil }
        return try? Date(String(date), strategy: .iso8601)
    }
    private var positionsNote: String? {
        (try? String(contentsOf: positionsURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The version calls are made on and judged by (`HaplogroupResults.yIsStale`, a card's "YFull tree v…"): the tree's,
    /// marked `keptMark` while its positions are kept ones, so every call made meanwhile is found again once YBrowse's
    /// list is in, as on a new tree.
    public var version: String? { treeVersion.map { positionsAreKept ? $0 + Self.keptMark : $0 } }
    public static let keptMark = "+kept"

    public var isReady: Bool { [treeURL, markersURL, versionURL].allSatisfy { FileManager.default.fileExists(atPath: $0.path) } }

    /// The sources, downloaded in this order.
    public static let sources: [(name: String, url: URL)] = [
        ("current_tree.json", URL(string: "https://raw.githubusercontent.com/YFullTeam/YTree/master/current_tree.json")!),
        ("current_version.txt", URL(string: "https://raw.githubusercontent.com/YFullTeam/YTree/master/current_version.txt")!),
        ("snps_hg38.vcf.gz", URL(string: "https://ybrowse.org/gbrowse2/gff/snps_hg38.vcf.gz")!),
        ("hg38ToHg19.over.chain.gz", URL(string: "https://hgdownload.soe.ucsc.edu/goldenPath/hg38/liftOver/hg38ToHg19.over.chain.gz")!),
    ]

    /// What a preparation gave.
    public struct Prepared: Sendable, Equatable {
        public var markers: Int
        /// The tree was placed with the positions known before: YBrowse's list was not there, or placed clearly fewer.
        public var keptPositions: Bool
        /// SNPs of the tree YBrowse's list placed, when it came.
        public var placedByYBrowse: Int?
    }

    /// YBrowse's list must place at least this share of what the positions known before place on the same tree; fewer
    /// is a changed or cut file, and the known positions stand.
    public static let freshShare = 0.9

    /// After the downloads: joins the tree with YBrowse's list into markers_hg38.tsv and keeps the tree, version, and
    /// chain. `downloads` holds what came: the tree and its version (a new tree), YBrowse's list, the chain; what did not
    /// come is taken from what is kept (the tree, when only the positions were asked again; the chain, which never
    /// changes). Without YBrowse's list, or with one that places clearly fewer SNPs than the positions known before, the
    /// tree is joined with those positions (`positionsAreKept`): a new tree never waits for YBrowse, and only the SNPs no
    /// earlier list placed wait for it.
    public func prepare(downloads: URL, now: Date = .now) throws -> Prepared {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let came = { (name: String) -> URL? in
            let url = downloads.appending(path: name)
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        let tree = try YFullTree.parse(try Data(contentsOf: came("current_tree.json") ?? treeURL))
        // The positions the markers hold now, read before they are written again.
        let known = YFullMarkers.read(markersURL).map(YFullMarkers.positions) ?? [:]
        let fromKnown = known.isEmpty ? [] : YFullMarkers.join(tree: tree, known: known)
        let fresh = came("snps_hg38.vcf.gz").map { vcf in YFullMarkers.join(tree: tree) { body in try? GzipLines.forEach(vcf, body) } }
        let freshHolds = fresh.map { $0.count > 1000 && Double($0.count) >= Self.freshShare * Double(fromKnown.count) } ?? false
        let markers = freshHolds ? fresh ?? [] : fromKnown
        guard markers.count > 1000 else {
            throw HaplogroupFinder.Failure.tool(fresh.map { "YBrowse placed only \($0.count) of YFull’s SNPs." }
                                                ?? "YBrowse’s SNP positions could not be downloaded, and none are kept from before.")
        }
        try YFullMarkers.tsv(markers).write(to: markersURL, atomically: true, encoding: .utf8)
        // Kept since the first day YBrowse failed, not the last.
        let note = freshHolds ? "ybrowse \(now.ISO8601Format())" : (positionsAreKept ? positionsNote : nil) ?? "kept \(now.ISO8601Format())"
        try (note + "\n").write(to: positionsURL, atomically: true, encoding: .utf8)
        for name in ["current_tree.json", "hg38ToHg19.over.chain.gz"] {
            guard let source = came(name) else { continue }
            let target = folder.appending(path: name)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: source, to: target)
        }
        if let version = came("current_version.txt").flatMap({ try? String(contentsOf: $0, encoding: .utf8) })?.trimmingCharacters(in: .whitespacesAndNewlines) {
            try version.write(to: versionURL, atomically: true, encoding: .utf8)
        } else if treeVersion == nil {
            try "unknown".write(to: versionURL, atomically: true, encoding: .utf8)
        }
        // The compact copy every Y search reads, made now from the tree just parsed (`YFullTree.load`).
        if let stamp = CompactTree.stamp(of: treeURL) { try? CompactTree.write(tree, stamp: stamp).write(to: CompactTree.url(beside: treeURL), options: .atomic) }
        return Prepared(markers: markers.count, keptPositions: !freshHolds, placedByYBrowse: fresh?.count)
    }
}
