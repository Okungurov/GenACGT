import Foundation
import Testing
@testable import GenACGTKit

// The Y markers' behaviour across the kept readings of a kits database (a copy, never the live one): for every reading and
// every YFull marker it read, the reads (A C G T), and what the kit's own YFull branch expects there: derived on its path,
// ancestral off it, unknown below its branch. The ground for a quality score per marker (docs/YQUALITY.md, to come).
//   Y_AUDIT_DB=<copy.sqlite> Y_AUDIT_YFULL=<yfull folder> Y_AUDIT_OUT=<file.tsv> tools/test.sh --filter YMarkerAudit
@Suite("Y marker audit", .enabled(if: ProcessInfo.processInfo.environment["Y_AUDIT_DB"] != nil))
struct YMarkerAudit {
    @Test func dump() throws {
        let env = ProcessInfo.processInfo.environment
        let vault = try SessionVault(url: URL(fileURLWithPath: env["Y_AUDIT_DB"]!))
        let yfull = YFullData(folder: URL(fileURLWithPath: env["Y_AUDIT_YFULL"]!, isDirectory: true))
        let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/haplogroups", directoryHint: .isDirectory)
        let tree = try YFullTree.load(yfull.treeURL)
        let hg38 = try #require(YFullMarkers.read(yfull.markersURL))
        let toT2T = try #require(ChainFile.load(data.appending(path: "grch38-chm13v2.chain.gz"), only: ["Y"]))
        let toHg19 = try #require(ChainFile.load(yfull.hg19ChainURL, only: ["Y"]))
        let byBuild: [String: [Int: [YFullMarker]]] = [
            GenomeBuild.grch38.rawValue: Dictionary(grouping: hg38, by: \.position),
            GenomeBuild.t2t.rawValue: Dictionary(grouping: hg38.lifted(with: toT2T), by: \.position),
            GenomeBuild.grch37.rawValue: Dictionary(grouping: hg38.lifted(with: toHg19), by: \.position),
        ]
        var index: [String: Int] = [:]
        for (i, node) in tree.nodes.enumerated() { index[node.id] = i }

        var out = "file\tref\tbuild\tbranch\tposition\tmarker\tnode\tancestral\tderived\tA\tC\tG\tT\tdepth\texpect\n"
        var seen = Set<String>()
        for row in try vault.fileResults(kind: "haplogroups", under: "/") {
            guard let record = try? JSONDecoder().decode(HaplogroupResults.self, from: row.data),
                  let ref = record.pileupRef, seen.insert(ref).inserted,
                  let pileup = record.keptPileup(in: vault), let markers = byBuild[pileup.build] else { continue }
            let call = record.yfull
            let onPath = Set(call?.path ?? [])
            let terminal = call.flatMap { index[$0.branch] }
            for (position, read) in pileup.calls {
                for marker in markers[position] ?? [] {
                    var expect = "ancestral"
                    if call == nil { expect = "unknown" }
                    else if onPath.contains(tree.nodes[marker.node].id) { expect = "derived" }
                    else if let terminal {
                        var up = tree.nodes[marker.node].parent
                        while let p = up { if p == terminal { expect = "below"; break }; up = tree.nodes[p].parent }
                    }
                    out += "\(row.path)\t\(ref)\t\(pileup.build)\t\(call?.branch ?? "")\t\(position)\t\(marker.name)\t\(tree.nodes[marker.node].id)\t"
                        + "\(marker.ancestral)\t\(marker.derived)\t\(read.counts.map(String.init).joined(separator: "\t"))\t\(read.depth)\t\(expect)\n"
                }
            }
        }
        try out.write(to: URL(fileURLWithPath: env["Y_AUDIT_OUT"]!), atomically: true, encoding: .utf8)
    }

    /// Every kept reading placed by the rules before `YMarkerQuality` and by its rules: where the call moved, and why.
    ///   Y_AUDIT_DB=… Y_AUDIT_YFULL=… Y_AUDIT_COMPARE=<file.tsv> tools/test.sh --filter YMarkerAudit/compare
    @Test func compare() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let target = env["Y_AUDIT_COMPARE"] else { return }
        let vault = try SessionVault(url: URL(fileURLWithPath: env["Y_AUDIT_DB"]!))
        let yfull = YFullData(folder: URL(fileURLWithPath: env["Y_AUDIT_YFULL"]!, isDirectory: true))
        let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/haplogroups", directoryHint: .isDirectory)
        var out = "file\tbuild\tbefore\tafter\tmove\tagreement_before\tagreement_after\tderived_before\tderived_after\tnote\n"
        var seen = Set<String>()
        for row in try vault.fileResults(kind: "haplogroups", under: "/") {
            guard let record = try? JSONDecoder().decode(HaplogroupResults.self, from: row.data),
                  let ref = record.pileupRef, seen.insert(ref).inserted, let pileup = record.keptPileup(in: vault) else { continue }
            let before = try await YMarkerQuality.$isOff.withValue(true) { try await HaplogroupFinder.replayY(pileup, data: data, yfull: yfull) }.yfull
            let after = try await HaplogroupFinder.replayY(pileup, data: data, yfull: yfull).yfull
            let b = before?.branch ?? "", a = after?.branch ?? ""
            let move = b == a ? "same"
                : (after?.path.contains(b) ?? false) ? "deeper"
                : (before?.path.contains(a) ?? false) ? "higher" : "other line"
            func f(_ x: Double?) -> String { x.map { String(format: "%.3f", $0) } ?? "" }
            out += "\(row.path)\t\(pileup.build)\t\(b)\t\(a)\t\(move)\t\(f(before?.pathAgreement))\t\(f(after?.pathAgreement))\t"
                + "\(before?.derived ?? 0)\t\(after?.derived ?? 0)\t\(after?.qualityNote ?? "")\n"
        }
        try out.write(to: URL(fileURLWithPath: target), atomically: true, encoding: .utf8)
    }
}
