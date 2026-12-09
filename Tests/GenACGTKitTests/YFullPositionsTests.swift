import Foundation
import Testing
@testable import GenACGTKit

/// A new YFull tree never waits for YBrowse: without its list (or with a cut one) the tree is placed with the positions
/// known before, the version says so, and YBrowse's list asked again later puts every SNP back.
@Suite("YFull's tree without YBrowse")
struct YFullPositionsTests {
    /// A flat tree of `count` branches, B1…, each defined by one SNP S1…
    private func tree(_ count: Int) -> Data {
        let children = (1...count).map { #"{"id":"B\#($0)","snps":"S\#($0)"}"# }.joined(separator: ",")
        return Data(#"{"id":"","snps":"","children":[\#(children)]}"#.utf8)
    }

    /// YBrowse's list, gzipped as it is served: S<i> at 1,000,000 + i, A ancestral, G derived.
    private func ybrowse(_ snps: ClosedRange<Int>, into folder: URL) throws {
        let text = "##fileformat=VCFv4.2\n" + snps.map { "chrY\t\(1_000_000 + $0)\tS\($0)\tA\tG\t0\tPASS\tAA=A" }.joined(separator: "\n") + "\n"
        let plain = folder.appending(path: "snps_hg38.vcf")
        try text.write(to: plain, atomically: true, encoding: .utf8)
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-f", plain.path]
        try gzip.run()
        gzip.waitUntilExit()
    }

    /// A downloads folder holding what came this time.
    private func downloads(tree count: Int?, version: String?, ybrowse snps: ClosedRange<Int>?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-yfull-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let count { try tree(count).write(to: dir.appending(path: "current_tree.json")) }
        if let version { try version.write(to: dir.appending(path: "current_version.txt"), atomically: true, encoding: .utf8) }
        if let snps { try ybrowse(snps, into: dir) }
        return dir
    }

    @Test func theTreeIsReadFromItsCompactCopyOnceMade() throws {
        let dir = try downloads(tree: nil, version: nil, ybrowse: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = dir.appending(path: "current_tree.json")
        let text = #"{"id":"","snps":"","children":[{"id":"A0","snps":"V148, L1/PF2","formed":"-","tmrca":12,"children":[{"id":"A0*","snps":""},{"id":"A1","snps":"P305","formed":-5,"tmrca":"n/a"}]},{"id":"B","snps":"M60"}]}"#
        try Data(text.utf8).write(to: json)
        func same(_ a: YFullTree, _ b: YFullTree) -> Bool {
            a.nodes.count == b.nodes.count && zip(a.nodes, b.nodes).allSatisfy {
                $0.id == $1.id && $0.groups == $1.groups && $0.children == $1.children && $0.parent == $1.parent && $0.formed == $1.formed && $0.tmrca == $1.tmrca
            }
        }
        let parsed = try YFullTree.parse(Data(contentsOf: json))
        let copy = dir.appending(path: "current_tree.genacgt")
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(same(try YFullTree.load(json), parsed) && FileManager.default.fileExists(atPath: copy.path))
        // From the copy: the same nodes, ages and none alike.
        let loaded = try YFullTree.load(json)
        #expect(same(loaded, parsed) && loaded.nodes[1].tmrca == 12 && loaded.nodes[1].formed == nil && loaded.nodes[3].formed == -5)
        // A copy of another file, or a broken one, is never read: the JSON is, and the copy made again.
        try Data(#"{"id":"","snps":"","children":[{"id":"C","snps":"M130"}]}"#.utf8).write(to: json)
        #expect(try YFullTree.load(json).nodes.map(\.id) == ["", "C"])
        try Data("GENACGT-YTREE-1\nbroken".utf8).write(to: copy)
        #expect(try YFullTree.load(json).nodes.map(\.id) == ["", "C"])
        #expect(try YFullTree.load(json).nodes.map(\.id) == ["", "C"])
    }

    @Test func markersReadFromTheirFileAreTheParsedOnes() throws {
        let dir = try downloads(tree: nil, version: nil, ybrowse: nil)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "markers_hg38.tsv")
        let text = "12600\tY655186\t2781404\tG\tC\n40858\tBY209211\t2781442\tC\tT\r\nbad\tX\t1\tA\tG\n7\tS7\t99\tA\tG"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let read = try #require(YFullMarkers.read(file))
        #expect(read == YFullMarkers.parse(tsv: text) && read.count == 3 && read[1].derived == "T" && read[2].name == "S7")
        // The export's Y sites take the positions alone, by the same rule.
        #expect(YFullMarkers.positions(file) == read.map(\.position))
        #expect(YFullMarkers.positions(dir.appending(path: "none.tsv")) == nil)
        #expect(YFullMarkers.read(dir.appending(path: "none.tsv")) == nil)
    }

    @Test func aNewTreeIsPlacedWithTheKnownPositionsAndTakesYBrowsesListLater() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-yfull-data-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        var made: [URL] = [folder]
        defer { made.forEach { try? FileManager.default.removeItem(at: $0) } }
        let data = YFullData(folder: folder)
        func prepare(tree count: Int?, version: String?, ybrowse snps: ClosedRange<Int>?, now: Date = .now) throws -> YFullData.Prepared {
            let dir = try downloads(tree: count, version: version, ybrowse: snps)
            made.append(dir)
            return try data.prepare(downloads: dir, now: now)
        }

        // The first time, with nothing kept: YBrowse's list is needed.
        #expect(throws: (any Error).self) { try prepare(tree: 1200, version: "1", ybrowse: nil) }
        #expect(try prepare(tree: 1200, version: "1", ybrowse: 1...1200) == .init(markers: 1200, keptPositions: false, placedByYBrowse: 1200))
        #expect(data.version == "1" && !data.positionsAreKept)

        // A new tree, YBrowse not reached: the 1,200 SNPs known stand, the 50 new ones wait; the version is marked.
        let failed = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(try prepare(tree: 1250, version: "2", ybrowse: nil, now: failed) == .init(markers: 1200, keptPositions: true, placedByYBrowse: nil))
        #expect(data.treeVersion == "2" && data.version == "2" + YFullData.keptMark && data.positionsAreKept)
        let s5 = YFullMarkers.parse(tsv: try String(contentsOf: data.markersURL, encoding: .utf8)).first { $0.name == "S5" }
        #expect(s5?.position == 1_000_005 && s5?.ancestral == "A" && s5?.derived == "G")

        // Asked again later, still no answer: kept since the first failure.
        #expect(try prepare(tree: nil, version: nil, ybrowse: nil).keptPositions)
        #expect(data.keptSince.map { abs($0.timeIntervalSince(failed)) < 1 } == true)

        // YBrowse answers (its list alone): the kept tree takes every SNP, and the version is the tree's again.
        #expect(try prepare(tree: nil, version: nil, ybrowse: 1...1250) == .init(markers: 1250, keptPositions: false, placedByYBrowse: 1250))
        #expect(data.version == "2" && !data.positionsAreKept && data.keptSince == nil)

        // A cut or changed list (500 of 1,250 known): taken for broken, the known positions stand.
        #expect(try prepare(tree: 1300, version: "3", ybrowse: 1...500) == .init(markers: 1250, keptPositions: true, placedByYBrowse: 500))
        #expect(data.version == "3" + YFullData.keptMark)
    }
}
