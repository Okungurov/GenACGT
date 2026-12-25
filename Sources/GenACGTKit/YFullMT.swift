import Foundation

// mtDNA haplogroups in YFull's MTree nomenclature (D4e4-a1a), from YFull's public MTree (github.com/YFullTeam/MTree,
// CC BY 4.0): every branch with the mutations that define it ("C2789A"; "T16189C!" is a back mutation). PhyloTree 17,
// haplogrep's tree, stops higher up (D4e4): YFull places thousands of newer full sequences below it.
// The sample's differences from rCRS (haplogrep's polymorphisms, kept with every call) give its base at each position,
// so the walk needs no new read of the file.

/// YFull's mtDNA tree: branches by index, root first.
public struct YFullMTree: Sendable {
    /// "C2789A": rCRS-numbered position, the base before, the base after.
    public struct Mutation: Sendable, Equatable {
        public var position: Int
        public var from: Character
        public var to: Character
        /// Marked ! in the tree: recurrent or a back mutation, so reading it ancestral is weak evidence against a branch.
        public var recurrent = false
        public var name: String { "\(from)\(position)\(to)" }
    }

    public struct Node: Sendable {
        /// "D4e4-a1a", "D4e4*" (a paragroup, no mutations of its own).
        public var id: String
        public var mutations: [Mutation]
        public var children: [Int]
        public var parent: Int?
        /// Years before present, when YFull gives them.
        public var formed: Int?
        public var tmrca: Int?
    }

    public var nodes: [Node]

    /// current_mtree.json from the MTree repository: each branch's mutations, "C2789A, T16189C!".
    public static func parse(_ data: Data) throws -> YFullMTree {
        YFullMTree(nodes: try YFullTreeFile.nodes(data, children: \.children) { raw, parent in
            Node(id: raw.id ?? "", mutations: (raw.snps ?? "").split(separator: ",").compactMap(mutation), children: [],
                 parent: parent, formed: raw.formed?.value, tmrca: raw.tmrca?.value)
        })
    }

    /// "C2789A", "T16189C!" (back mutation), "!G15649A": a substitution. Insertions and deletions ("8281-8289d") are left out.
    static func mutation(_ token: Substring) -> Mutation? {
        let recurrent = token.contains("!")
        // A base, 1 to 5 digits, a base, read off the bytes: a Regex per mutation made the MTree's 40,000 nodes take
        // 0.74 s to read (the first mtDNA call, on the main thread).
        let text = Array(token.trimmingCharacters(in: CharacterSet(charactersIn: " !*()")).utf8)
        func base(_ byte: UInt8) -> Character? {
            switch byte { case UInt8(ascii: "A"): "A"; case UInt8(ascii: "C"): "C"; case UInt8(ascii: "G"): "G"; case UInt8(ascii: "T"): "T"; default: nil }
        }
        guard (3...7).contains(text.count), let from = base(text[0]), let to = base(text[text.count - 1]) else { return nil }
        var position = 0
        for byte in text[1..<(text.count - 1)] {
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            position = position * 10 + Int(byte - 0x30)
        }
        guard (1...16569).contains(position) else { return nil }
        return Mutation(position: position, from: from, to: to, recurrent: recurrent)
    }

    /// The branch path from the root to a node, root excluded: ["L1'2'3'4'5'6'7", …, "D4e4-a1a"].
    public func path(to index: Int) -> [String] {
        YFullTreeFile.path(to: index, id: { nodes[$0].id }, parent: { nodes[$0].parent })
    }

    /// The sample's base at every position: rCRS, changed by its substitutions ("2789A") and deletions ("8281d").
    public static func bases(_ polymorphisms: [String], rCRS: String) -> [Character] {
        var bases = Array(rCRS.uppercased())
        for variant in polymorphisms where !variant.contains(".") {
            if let match = variant.wholeMatch(of: /([0-9]+)([ACGT])/), let position = Int(match.1), position >= 1, position <= bases.count {
                bases[position - 1] = Character(String(match.2))
            } else if let match = variant.wholeMatch(of: /([0-9]+)d/), let position = Int(match.1), position >= 1, position <= bases.count {
                bases[position - 1] = "-"
            }
        }
        return bases
    }

    /// The best path from the root, judged whole: each branch the sample may enter carries more of its mutations than
    /// not (one at least), and of those the path with the most derived − 2 × ancestral to its end wins (then the most
    /// derived, then the deepest). One step's tie is no guide: at R, P's A15607G is also on T's path (a recurrent
    /// mutation), and a T1a1b sample entered P* while R2'JT → JT → T held 13 more.
    /// covered: the positions that were read at all, when not the whole mitochondrion (a chip reads a few thousand).
    /// A mutation elsewhere is then not read either way, and a branch with none of its mutations read is passed
    /// through to a deeper one that is carried: without that a chip's walk stopped at the first unread branch.
    public func classify(_ polymorphisms: [String], rCRS: String, version: String, covered: Set<Int>? = nil) -> YFullMTHaplogroup? {
        guard !nodes.isEmpty, rCRS.count >= 16_000 else { return nil }
        let bases = Self.bases(polymorphisms, rCRS: rCRS)
        func reads(_ m: Mutation) -> Bool? {
            guard m.position <= bases.count else { return nil }
            if let covered, !covered.contains(m.position) { return nil }
            let base = bases[m.position - 1]
            return base == m.to ? true : base == m.from ? false : nil
        }
        // penalty: what the ancestral reads cost the score: 2 each, 1 for a recurrent (!) mutation (T2j1's G11914A! read
        // ancestral on a chip kept a carried T2j1 out at T2*, where Genotek says T2j1).
        func count(_ node: Node) -> (derived: Int, ancestral: Int, penalty: Int) {
            node.mutations.reduce(into: (0, 0, 0)) { sum, m in
                switch reads(m) { case true?: sum.0 += 1; case false?: sum.1 += 1; sum.2 += m.recurrent ? 1 : 2; case nil: break }
            }
        }
        // How often a mutation stands in the tree: two sibling branches carried alike (H2a1c on G3834A, H2a1ah on C10655T)
        // tie on everything else, and the order of the tree's file chose, so a new tree moved the call. The rarer mutation
        // is the better evidence (C10655T defines 3 branches, G3834A 22).
        let slots = bases.count + 1
        var seen = [Int](repeating: 0, count: slots * 128)
        for node in nodes { for m in node.mutations where m.position < slots { seen[m.position * 128 + Int(m.to.asciiValue ?? 0)] += 1 } }
        func rarity(_ node: Node) -> Double {
            node.mutations.reduce(0) { reads($1) == true ? $0 + 1 / Double(seen[$1.position * 128 + Int($1.to.asciiValue ?? 0)]) : $0 }
        }
        struct Best { var score: Int; var derived: Int; var ancestral: Int; var rarity = 0.0; var path: [Int] }
        // Below a node: the best path through the children it may enter (none: the node itself ends it).
        func best(_ index: Int) -> Best {
            var chosen = Best(score: 0, derived: 0, ancestral: 0, path: [])
            for child in nodes[index].children {
                let own = count(nodes[child])
                // A tie may be entered: a branch whose one mutation a deeper one reverses (H27's G11719A on R0's A11719G)
                // still holds its path down; the score below decides which branch wins.
                let unread = covered != nil && own.derived == 0 && own.ancestral == 0
                // A branch of one mutation read ancestral (N-a's T16223C on a sample that reads 16223T) is a door a deeper path
                // may still go through: it costs its penalty, and only a path with 3 carried mutations or more below pays it.
                let weakDoor = own.derived == 0 && own.ancestral == 1 && nodes[child].mutations.count == 1
                guard unread || weakDoor || (own.derived > 0 && own.derived >= own.ancestral) else { continue }
                let below = best(child)
                if weakDoor, below.derived < 3 { continue }
                // An unread branch counts only as the way to one below it that is carried.
                if unread, below.path.isEmpty { continue }
                let candidate = Best(score: own.derived - own.penalty + below.score, derived: own.derived + below.derived,
                                     ancestral: own.ancestral + below.ancestral,
                                     rarity: rarity(nodes[child]) + below.rarity, path: [child] + below.path)
                if (candidate.score, candidate.derived, candidate.path.count, candidate.rarity) > (chosen.score, chosen.derived, chosen.path.count, chosen.rarity) { chosen = candidate }
            }
            return chosen
        }
        let walk = best(0)
        guard let at = walk.path.last else { return nil }
        let derived = walk.derived, ancestral = walk.ancestral
        // The branches just below that it is not in: what it would need to go deeper.
        let notIn = nodes[at].children.flatMap { nodes[$0].mutations }.filter { reads($0) == false }.map(\.name)
        let node = nodes[at]
        // In none of its sub-branches: YFull's paragroup, "N1a1a1a1*" (its own node in the tree, with its own page).
        let branch = node.children.map { nodes[$0].id }.first { $0 == node.id + "*" } ?? node.id
        return YFullMTHaplogroup(branch: branch, treeVersion: version, derived: derived, ancestral: ancestral,
                                 path: path(to: at), formed: node.formed, tmrca: node.tmrca, notIn: Array(notIn.prefix(8)),
                                 walk: YFullMTHaplogroup.currentWalk)
    }
}

/// Names a mitochondrion's variants on YFull's MTree, in Swift: what haplogrep (and Java) did on PhyloTree until
/// November 2026. The tree is the one downloaded, else the copy shipped with the app, so a call needs no network.
public struct MTNamer: Sendable {
    public var tree: YFullMTree
    public var version: String
    /// rCRS as bases, no header.
    public var rCRS: String

    public init(tree: YFullMTree, version: String, rCRS: String) {
        self.tree = tree; self.version = version; self.rCRS = rCRS
    }

    /// The tree and rCRS in a folder (BundledResources/haplogroups: current_mtree.json, mtree_version.txt, rCRS.fa).
    public static func bundled(in folder: URL) -> MTNamer? {
        guard let raw = try? Data(contentsOf: folder.appending(path: "current_mtree.json")), let tree = try? YFullMTree.parse(raw),
              let fasta = try? String(contentsOf: folder.appending(path: "rCRS.fa"), encoding: .utf8) else { return nil }
        let version = (try? String(contentsOf: folder.appending(path: "mtree_version.txt"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "bundled"
        return MTNamer(tree: tree, version: version, rCRS: fasta.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }.joined())
    }

    public func place(_ variants: [String], covered: Set<Int>? = nil) -> YFullMTHaplogroup? {
        tree.classify(variants, rCRS: rCRS, version: version, covered: covered)
    }

    /// The name as an `MTHaplogroup`: YFull's branch, and as its quality the share of the path's read mutations the
    /// sample carries (haplogrep's quality stood here; 0.9 and up is a clear call as before).
    public func name(_ variants: [String], covered: Set<Int>? = nil) -> MTHaplogroup? {
        guard let placed = place(variants, covered: covered) else { return nil }
        return MTHaplogroup(haplogroup: placed.branch, quality: placed.agreement, variants: variants.count, polymorphisms: variants)
    }
}

/// An mtDNA haplogroup on YFull's MTree.
public struct YFullMTHaplogroup: Sendable, Equatable, Codable {
    /// The share of the path's mutations that were read and are carried: 1 when none reads ancestral.
    public var agreement: Double { derived + ancestral == 0 ? 0 : Double(derived) / Double(derived + ancestral) }

    /// "D4e4-a1a"
    public var branch: String
    public var treeVersion: String
    /// Mutations along the path the sample carries, and those it reads without (back mutations, hotspots).
    public var derived: Int
    public var ancestral: Int
    /// Root to branch: ["L1'2'3'4'5'6'7", …, "D4e4-a1a"].
    public var path: [String]
    /// When the branch formed and its youngest common ancestor, years before present.
    public var formed: Int?
    public var tmrca: Int?
    /// Mutations of the branches below that it lacks.
    public var notIn: [String]
    /// How the tree was walked: 6 settles a tie of two branches by the rarer mutation, not by their order in the file; 5 goes through a one-mutation branch read ancestral when 3 carried mutations lie below it (X000001's
    /// H1j sample reads 16223T, under N-a's T16223C); 4 counts a recurrent (!) mutation read ancestral once, not twice; 3 enters a branch whose one mutation a deeper one reverses (2 stopped at R* above H27),
    /// 2 judges each path whole (1 went one step at a time, and a tie at R sent T1a1b to P*).
    /// A call of an older walk is placed again from its variants.
    public var walk: Int? = nil
    public static let currentWalk = 6
    public var isCurrentWalk: Bool { walk == Self.currentWalk }
}

/// Where YFull's MTree lives (beside the YTree data), and where it comes from.
public extension YFullData {
    var mtreeURL: URL { folder.appending(path: "current_mtree.json") }
    var mtreeVersionURL: URL { folder.appending(path: "mtree_version.txt") }
    var mtreeVersion: String? {
        (try? String(contentsOf: mtreeVersionURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var hasMTree: Bool { FileManager.default.fileExists(atPath: mtreeURL.path) && mtreeVersion != nil }

    /// About 5 MB.
    static let mtreeSources: [(name: String, url: URL)] = [
        ("current_mtree.json", URL(string: "https://raw.githubusercontent.com/YFullTeam/MTree/master/mtree/current_mtree.json")!),
        ("mtree_version.txt", URL(string: "https://raw.githubusercontent.com/YFullTeam/MTree/master/current_version.txt")!),
    ]

    /// After the downloads: checks the tree reads, then keeps it and its version.
    func prepareMTree(downloads: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Data(contentsOf: downloads.appending(path: "current_mtree.json"))
        let tree = try YFullMTree.parse(data)
        guard tree.nodes.count > 1000 else { throw HaplogroupFinder.Failure.tool("YFull’s MTree holds only \(tree.nodes.count) branches.") }
        try? fm.removeItem(at: mtreeURL)
        try data.write(to: mtreeURL)
        let version = (try? String(contentsOf: downloads.appending(path: "mtree_version.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        try version.write(to: mtreeVersionURL, atomically: true, encoding: .utf8)
        return tree.nodes.count
    }
}
