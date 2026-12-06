import Foundation

/// The haplogroups themselves, as data a person can sort and compare: every call kept for every kit (the Y on YFull's tree,
/// ISOGG's name by yleaf, the mitochondrion on YFull's MTree and on PhyloTree, from the genome and from a chip), the branches
/// kits share, and for each pair of kits the deepest branch they have in common. Made from what the database already holds
/// (`HaplogroupResults` kept per file), so a new tree or new rules show here as soon as the calls are placed again.
public enum HaplogroupTable {
    public struct Call: Sendable, Equatable {
        public var kit: String
        /// "Y" or "mtDNA".
        public var line: String
        /// "genome" or "chip".
        public var method: String
        /// YFull's branch, and the path from the root to it.
        public var branch: String
        public var path: [String]
        public var derived: Int?
        public var ancestral: Int?
        public var agreement: Double?
        public var formed: Int?
        public var tmrca: Int?
        public var tree: String?
        /// The other tree's name: ISOGG's by yleaf for the Y, PhyloTree's by haplogrep for the mitochondrion.
        public var otherName: String?
        public var file: String
        public var build: String?
        public var found: Date
        /// The call that stands for the kit in the branches and relatives (a genome before a chip, T2T before others, the deeper path).
        public var used = false
    }

    // MARK: Gathering

    /// Every call kept for a kit's files, under its Source folder and its results.
    public static func calls(vault: SessionVault, sessions: [WGSSession], labels: [UUID: String]) throws -> [Call] {
        var result: [Call] = []
        for session in sessions {
            guard let label = labels[session.id] else { continue }
            let folders = Set([session.folders[.input]?.url.path, session.kitResultsFolder?.path].compactMap { $0 })
            var seen = Set<String>(), mine: [Call] = []
            for folder in folders.sorted() {
                for (path, savedAt, data) in try vault.fileResults(kind: "haplogroups", under: folder) where seen.insert(path).inserted {
                    guard let kept = try? JSONDecoder().decode(HaplogroupResults.self, from: data) else { continue }
                    mine += calls(from: kept, kit: label, file: URL(fileURLWithPath: path).lastPathComponent, found: savedAt)
                }
            }
            // One call stands for each line of the kit: its genome's, T2T first, the deeper path, the newest.
            for line in ["Y", "mtDNA"] {
                let candidates = mine.indices.filter { mine[$0].line == line }
                let best = candidates.max { a, b in rank(mine[a]) < rank(mine[b]) }
                if let best { mine[best].used = true }
            }
            result += mine
        }
        return result
    }

    static func rank(_ call: Call) -> Double {
        (call.method == "genome" ? 1e12 : 0) + (call.build?.hasPrefix("T2T") == true ? 1e11 : 0) + Double(call.path.count) * 1e8
            + Double(min(call.derived ?? 0, 9999)) * 1e4 + call.found.timeIntervalSince1970 / 1e6
    }

    static func calls(from kept: HaplogroupResults, kit: String, file: String, found: Date) -> [Call] {
        var calls: [Call] = []
        func y(_ yfull: YFullHaplogroup?, _ isogg: YHaplogroup?, method: String) {
            if let yfull {
                calls.append(Call(kit: kit, line: "Y", method: method, branch: yfull.branch, path: yfull.path, derived: yfull.derived, ancestral: yfull.ancestral,
                                  agreement: yfull.pathAgreement, formed: yfull.formed, tmrca: yfull.tmrca, tree: "YTree " + yfull.treeVersion, otherName: isogg?.short,
                                  file: file, build: kept.build, found: found))
            } else if let isogg {
                // No YFull tree downloaded then: yleaf's ISOGG name alone.
                calls.append(Call(kit: kit, line: "Y", method: method, branch: isogg.short, path: [], derived: isogg.derivedMarkers, ancestral: nil, agreement: isogg.quality,
                                  formed: nil, tmrca: nil, tree: "ISOGG (yleaf)", otherName: nil, file: file, build: kept.build, found: found))
            }
        }
        y(kept.yfull, kept.y, method: "genome")
        y(kept.yfullChip, kept.yChip, method: "chip")
        if let mtYFull = kept.mtYFull {
            calls.append(Call(kit: kit, line: "mtDNA", method: "genome", branch: mtYFull.branch, path: mtYFull.path, derived: mtYFull.derived, ancestral: mtYFull.ancestral,
                              agreement: mtYFull.agreement, formed: mtYFull.formed, tmrca: mtYFull.tmrca, tree: "MTree " + mtYFull.treeVersion,
                              otherName: kept.mt.flatMap { $0.isClassified ? $0.haplogroup : nil }, file: file, build: kept.build, found: found))
        } else if let mt = kept.mt, mt.isClassified {
            calls.append(Call(kit: kit, line: "mtDNA", method: "genome", branch: mt.haplogroup, path: [], derived: mt.variants, ancestral: nil, agreement: mt.quality,
                              formed: nil, tmrca: nil, tree: "PhyloTree (haplogrep)", otherName: nil, file: file, build: kept.build, found: found))
        }
        if let mtChip = kept.mtChip, mtChip.isClassified {
            calls.append(Call(kit: kit, line: "mtDNA", method: "chip", branch: mtChip.haplogroup, path: [], derived: mtChip.variants, ancestral: nil, agreement: mtChip.quality,
                              formed: nil, tmrca: nil, tree: "PhyloTree (haplogrep)", otherName: nil, file: file, build: kept.build, found: found))
        }
        return calls
    }

    // MARK: The sheets

    public static func sheets(calls: [Call]) -> [XLSXWriter.Sheet] {
        func text(_ v: String?) -> XLSXWriter.Cell { v.flatMap { $0.isEmpty ? nil : $0 }.map { .text($0) } ?? .empty }
        func num(_ v: Double?) -> XLSXWriter.Cell { v.map { .number($0) } ?? .empty }
        let ordered = calls.sorted { ($0.kit, $0.line, $0.method, $0.file) < ($1.kit, $1.line, $1.method, $1.file) }
        let all = ordered.map { call -> [XLSXWriter.Cell] in
            [text(call.kit), text(call.line), text(call.method), text(call.branch), text(call.otherName), num(call.path.isEmpty ? nil : Double(call.path.count)),
             text(call.path.suffix(6).joined(separator: " > ")), num(call.derived.map(Double.init)), num(call.ancestral.map(Double.init)),
             num(call.agreement.map { ($0 * 1000).rounded() / 1000 }), num(call.formed.map(Double.init)), num(call.tmrca.map(Double.init)), text(call.tree), text(call.file),
             text(call.build), text(KitsTable.stamp(call.found)), call.used ? .text("yes") : .empty]
        }
        let calls = Sheet.calls(all)
        // The calls that stand for a kit, with a path: what the branches and relatives are made of.
        let used = calls_used(ordered)
        return [calls, branches(used), relatives(used)]
    }

    private enum Sheet {
        static func calls(_ rows: [[XLSXWriter.Cell]]) -> XLSXWriter.Sheet {
            XLSXWriter.Sheet(name: "Haplogroups", header: ["Kit", "Line", "Method", "Branch", "Other tree's name", "Depth", "Path (last six)", "Derived", "Ancestral", "Agreement",
                                                          "Formed (years ago)", "TMRCA (years ago)", "Tree", "File", "Build", "Found", "Stands for the kit"], rows: rows)
        }
    }

    private static func calls_used(_ calls: [Call]) -> [Call] { calls.filter { $0.used && !$0.path.isEmpty } }

    /// Branches more than one kit is on (every node of the paths), and each kit's own branch: which kits belong together.
    static func branches(_ used: [Call]) -> XLSXWriter.Sheet {
        struct Node: Hashable { var line: String; var branch: String }
        var members: [Node: Set<String>] = [:], depth: [Node: Int] = [:], terminal: [Node: Call] = [:]
        for call in used {
            for (index, branch) in call.path.enumerated() {
                let node = Node(line: call.line, branch: branch)
                members[node, default: []].insert(call.kit)
                depth[node] = max(depth[node] ?? 0, index + 1)
            }
            terminal[Node(line: call.line, branch: call.branch)] = call
        }
        let rows = members.filter { $0.value.count > 1 || terminal[$0.key] != nil }
            .sorted { ($1.value.count, depth[$1.key] ?? 0, $1.key.branch) < ($0.value.count, depth[$0.key] ?? 0, $0.key.branch) }
            .map { node, kits -> [XLSXWriter.Cell] in
                let end = terminal[node]
                return [.text(node.line), .text(node.branch), .number(Double(depth[node] ?? 0)), .number(Double(kits.count)), .text(kits.sorted().joined(separator: ", ")),
                        end?.formed.map { .number(Double($0)) } ?? .empty, end?.tmrca.map { .number(Double($0)) } ?? .empty, end == nil ? .empty : .text("a kit's own branch")]
            }
        return XLSXWriter.Sheet(name: "Branches", header: ["Line", "Branch", "Depth", "Kits", "Which", "Formed (years ago)", "TMRCA (years ago)", "Note"], rows: rows)
    }

    /// For every pair of kits on a line, the deepest branch their paths share.
    static func relatives(_ used: [Call]) -> XLSXWriter.Sheet {
        var rows: [(depth: Int, row: [XLSXWriter.Cell])] = []
        for line in ["Y", "mtDNA"] {
            let kits = used.filter { $0.line == line }.sorted { $0.kit < $1.kit }
            for i in kits.indices {
                for j in kits.indices where j > i {
                    var shared = 0
                    while shared < min(kits[i].path.count, kits[j].path.count), kits[i].path[shared] == kits[j].path[shared] { shared += 1 }
                    guard shared > 0 else { continue }
                    let branch = kits[i].path[shared - 1]
                    let same = kits[i].branch == kits[j].branch
                    // The age of the shared branch is known only when it is one of the kits' own.
                    let age = kits[i].branch == branch ? kits[i].tmrca : kits[j].branch == branch ? kits[j].tmrca : nil
                    rows.append((shared, [.text(line), .text(kits[i].kit), .text(kits[j].kit), .text(branch), .number(Double(shared)), .text(kits[i].branch), .text(kits[j].branch),
                                          same ? .text("same branch") : .empty, age.map { .number(Double($0)) } ?? .empty]))
                }
            }
        }
        return XLSXWriter.Sheet(name: "Relatives", header: ["Line", "Kit A", "Kit B", "Deepest shared branch", "Depth", "A's branch", "B's branch", "Note", "TMRCA of the shared branch"],
                                rows: rows.sorted { $0.depth > $1.depth }.map(\.row))
    }
}
