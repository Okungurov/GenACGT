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

    /// Every record's Y called again from what the database keeps, no file read: the same branch as the record's, or not. A
    /// picture that holds the reference's own bases (read before 23 December 2026 with no genome) is slimmed as the app does it.
    ///   Y_AUDIT_DB=… Y_AUDIT_YFULL=… Y_AUDIT_REFS=<folder of the references> Y_AUDIT_KEPT=<file.tsv> tools/test.sh --filter YMarkerAudit/kept
    @Test func kept() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let target = env["Y_AUDIT_KEPT"], let refs = env["Y_AUDIT_REFS"] else { return }
        let vault = try SessionVault(url: URL(fileURLWithPath: env["Y_AUDIT_DB"]!))
        let yfull = YFullData(folder: URL(fileURLWithPath: env["Y_AUDIT_YFULL"]!, isDirectory: true))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources", directoryHint: .isDirectory)
        let data = resources.appending(path: "haplogroups", directoryHint: .isDirectory)
        let genomes = ReferenceGuardian.fastaFiles(in: URL(fileURLWithPath: refs, isDirectory: true)).map { ReferenceGuardian.inspect(fasta: $0) }
        var chrY: [String: YReferenceBases] = [:]
        var out = "file\tbuild\trecord\tkept\tmove\tfilled\tpicture\tslimmed\tpicture_kb\tslimmed_kb\n"
        var seen = Set<String>()
        for row in try vault.fileResults(kind: "haplogroups", under: "/") {
            guard let record = try? JSONDecoder().decode(HaplogroupResults.self, from: row.data),
                  let ref = record.pileupRef, seen.insert(ref + (record.yFillRef ?? "")).inserted else { continue }
            guard let pileup = record.keptPileup(in: vault) else { out += "\(row.path)\t\t\(record.yfull?.branch ?? "")\t\treads gone\n"; continue }
            if chrY[pileup.build] == nil, let build = GenomeBuild(rawValue: pileup.build), let genome = ReferenceGuardian.reference(for: build, among: genomes) {
                chrY[pileup.build] = YReferenceBases.load(fasta: genome.fasta, samtools: resources.appending(path: "bin/samtools"), environment: env)
            }
            let bases = chrY[pileup.build]
            let picture = record.keptPicture(in: vault)
            let slim = picture.flatMap { big in big.holdsReference ? bases.flatMap { big.slimmed(by: $0) } : nil }
            let calls: HaplogroupFinder.YCalls
            var filled = "no"
            if let fillRef = record.yFillRef {
                var other = record
                other.pileupRef = fillRef
                if let grch38 = other.keptPileup(in: vault) {
                    filled = "yes"
                    calls = try await HaplogroupFinder.mergedY(t2t: pileup, grch38: grch38, data: data, yfull: yfull)
                } else {
                    filled = "gone"
                    calls = try await HaplogroupFinder.replayY(pileup, data: data, yfull: yfull)
                }
            } else {
                let lookup: (@Sendable (Int) -> Character?)? = bases.map { b in { @Sendable position in b.base(at: position) } }
                calls = try await HaplogroupFinder.replayY(pileup, picture: slim ?? picture, reference: lookup, data: data, yfull: yfull)
            }
            let b = record.yfull?.branch ?? "", a = calls.yfull?.branch ?? ""
            let move = b == a ? "same"
                : (calls.yfull?.path.contains(b) ?? false) ? "deeper"
                : (record.yfull?.path.contains(a) ?? false) ? "higher" : "other line"
            func kb(_ x: YPicture?) -> String { x.map { String($0.packed.count / 1024) } ?? "" }
            out += "\(row.path)\t\(pileup.build)\t\(b)\t\(a)\t\(move)\t\(filled)\t\(picture == nil ? "none" : "kept")\t"
                + "\(picture?.holdsReference == true ? slim == nil ? "not slimmed" : "slimmed" : "")\t\(kb(picture))\t\(kb(slim))\n"
        }
        try out.write(to: URL(fileURLWithPath: target), atomically: true, encoding: .utf8)
    }

    /// Every kept Y placed again by today's reader, beside the call its record holds; and chips' raw data.
    ///   Y_AUDIT_DB=… Y_AUDIT_YFULL=… Y_AUDIT_OWN=<file.tsv> [Y_AUDIT_CHIPS=<list of chip files>] [Y_AUDIT_ONLY=<rows>] tools/test.sh --filter YMarkerAudit/own
    /// Y_AUDIT_ONLY: these rows of an earlier table alone, each with the markers where the two walks part.
    @Test func own() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let target = env["Y_AUDIT_OWN"] else { return }
        let vault = try SessionVault(url: URL(fileURLWithPath: env["Y_AUDIT_DB"]!))
        let yfull = YFullData(folder: URL(fileURLWithPath: env["Y_AUDIT_YFULL"]!, isDirectory: true))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources", directoryHint: .isDirectory)
        let data = resources.appending(path: "haplogroups", directoryHint: .isDirectory)
        let chip = ChipPanel(file: resources.appending(path: "manifests/23andMe_v5_GRCh37.tsv.gz"), name: "23andMe v5")
        func move(_ before: YFullHaplogroup?, _ after: YFullHaplogroup?) -> String {
            let b = before?.branch ?? "", a = after?.branch ?? ""
            return b == a ? "same" : (after?.path.contains(b) ?? false) ? "deeper" : (before?.path.contains(a) ?? false) ? "higher" : "other line"
        }
        func f(_ call: YFullHaplogroup?) -> String {
            guard let call else { return "\t\t\t" }
            return "\(call.branch)\t\(call.derived)/\(call.ancestral)\t" + String(format: "%.3f", call.pathAgreement) + "\t\(call.pathDerived ?? 0)"
        }
        let only = env["Y_AUDIT_ONLY"].map { Set($0.split(separator: ",").compactMap { Int($0) }) }
        var number = 0
        func why(_ was: YFullHaplogroup?, _ now: YFullHaplogroup?, _ pileup: YPileup) throws -> String {
            let ground = try HaplogroupFinder.yGround(build: GenomeBuild(rawValue: pileup.build)!, data: data, yfull: yfull)
            let index = Dictionary(ground.tree.nodes.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { x, _ in x })
            let byNode = Dictionary(grouping: ground.markers, by: \.node), calls = pileup.calls
            let shared = Array(zip(was?.path ?? [], now?.path ?? []).prefix { $0 == $1 }.map(\.0))
            func branch(_ id: String) -> String {
                guard let n = index[id] else { return "  \(id): not on the tree\n" }
                let read = (byNode[n] ?? []).compactMap { m -> String? in
                    guard let c = calls[m.position], let (base, share) = c.called else { return nil }
                    let state = share < 0.9 ? "?" : base == m.derived ? "D" : base == m.ancestral ? "A" : "x"
                    return "\(m.name)@\(m.position) \(m.ancestral)>\(m.derived) \(state)\(c.counts)/\(c.depth)"
                }
                return "  \(id): \(byNode[n]?.count ?? 0) markers, \(read.count) read: \(read.prefix(14).joined(separator: "; "))\n"
            }
            return "shared to \(shared.last ?? "root")\n was:\n" + (was?.path.dropFirst(shared.count) ?? []).prefix(8).map(branch).joined()
                + " now:\n" + (now?.path.dropFirst(shared.count) ?? []).prefix(8).map(branch).joined()
        }
        var out = "kind\tfile\tbuild\trecord\trecord_chip\tnow\tnow_da\tnow_agreement\tpath_derived\tmove\tnow_chip\tnow_chip_walk\n"
        var seen = Set<String>()
        for row in try vault.fileResults(kind: "haplogroups", under: "/") {
            guard let record = try? JSONDecoder().decode(HaplogroupResults.self, from: row.data),
                  let ref = record.pileupRef, seen.insert(ref).inserted, let pileup = record.keptPileup(in: vault) else { continue }
            number += 1
            if let only, !only.contains(number) { continue }
            let now = try await HaplogroupFinder.replayY(pileup, data: data, yfull: yfull, chip: chip)
            if only != nil { print("ROW", number, pileup.build, try why(record.yfull, now.yfull, pileup)) }
            out += "genome\t\(row.path)\t\(pileup.build)\t\(record.yfull?.branch ?? "")\t\(record.yChip?.branch ?? "")\t\(f(now.yfull))\t\(move(record.yfull, now.yfull))"
                + "\t\(now.chip?.branch ?? "")\t\(now.yfullChip?.branch ?? "")\n"
        }
        let placeY = HaplogroupFinder.chipY(data: data, yfull: yfull)
        for path in (env["Y_AUDIT_CHIPS"].flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "").split(whereSeparator: \.isNewline) {
            guard let file = ChipTest.detect(URL(fileURLWithPath: String(path))), let now = ChipTest.read(file, data: data, placeY: placeY), now.sex == .male else { continue }
            number += 1
            if let only, !only.contains(number) { continue }
            out += "chip\t\(path)\tGRCh37\t\t\t\(f(now.y))\t\t\t\(now.y?.path.suffix(4).joined(separator: ">") ?? "")\n"
        }
        try out.write(to: URL(fileURLWithPath: target), atomically: true, encoding: .utf8)
    }
}

// One man's Y from several alignments of the same reads (T2T): the branch each gives, and the markers on its path that one of
// them reads and another does not. The first file is the measure. At the app's cut (MAPQ 1) and at 20.
//   Y_ALIGNMENTS=<name>=<bam>,<name>=<bam>… Y_ALIGNMENTS_REF=<fasta> SAMTOOLS=<samtools> tools/test.sh --filter YAlignments
@Suite("Y by alignment", .enabled(if: ProcessInfo.processInfo.environment["Y_ALIGNMENTS"] != nil))
struct YAlignments {
    @Test func samePlace() throws {
        let env = ProcessInfo.processInfo.environment
        let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/haplogroups", directoryHint: .isDirectory)
        let files = env["Y_ALIGNMENTS"]!.split(separator: ",").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        let samtools = URL(fileURLWithPath: try #require(env["SAMTOOLS"])), reference = try #require(env["Y_ALIGNMENTS_REF"])
        let ground = try HaplogroupFinder.yGround(build: .t2t, data: data, yfull: nil)
        let list = FileManager.default.temporaryDirectory.appending(path: "genacgt-ypos-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        try Set(ground.markers.map(\.position)).sorted().map { "chrY\t\($0)" }.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        for cut in [1, 20] {
            var measure: (branch: String?, states: [String: String])?
            for file in files {
                var pileup: [Int: PileupCall] = [:]
                let status = ForensicsReader.forEachLine(samtools, ["mpileup", "-A", "-q", String(cut), "-Q", "20", "-r", "chrY", "-l", list.path, "-f", reference, file[1]],
                                                         environment: [:], bytes: 1 << 30) {
                    if let entry = YPicture.parse($0) { pileup[entry.position] = entry.call }
                }
                #expect(status == 0)
                let call = try #require(try HaplogroupFinder.callY(build: .t2t, data: data, yfull: nil, chip: nil) { _ in pileup }.yfull)
                let path = Set(call.path)
                // What each marker on the path reads: derived, ancestral, both ways, or under 4 reads.
                var states: [String: String] = [:], tally: [String: Int] = [:]
                for marker in ground.markers where path.contains(ground.tree.nodes[marker.node].id) {
                    let read = pileup[marker.position]
                    let state = if (read?.informative ?? 0) < 4 { "thin" } else if let (base, share) = read?.called, share >= 0.9 {
                        base == marker.derived ? "derived" : base == marker.ancestral ? "ancestral" : "other"
                    } else { "unclear" }
                    states["\(marker.name)@\(marker.position)"] = state
                    tally[state, default: 0] += 1
                }
                print("Y", "MAPQ", cut, file[0], call.branch, "\(call.derived)/\(call.ancestral)", String(format: "%.4f", call.pathAgreement),
                      "path:", tally.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
                if let measure {
                    let moved = measure.states.filter { states[$0.key] != $0.value }.map { "\($0.key) \($0.value)→\(states[$0.key] ?? "off the path")" }.sorted()
                    print("   against", files[0][0], call.branch == measure.branch ? "same branch" : "ANOTHER BRANCH", moved.count, "markers of the path read otherwise:", moved.prefix(30).joined(separator: "; "))
                    #expect(call.branch == measure.branch)
                } else { measure = (call.branch, states) }
            }
        }
    }
}
