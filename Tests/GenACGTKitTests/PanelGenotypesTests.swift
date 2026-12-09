import Foundation
import Testing
@testable import GenACGTKit

@Suite("The chip's genotypes kept small, and its tables written a line at a time")
struct PanelGenotypesTests {
    /// bcftools query lines with one name per chromosome, as one BAM's output has them.
    static func singleNaming(_ text: String) -> String {
        text.split(separator: "\n").map { line -> String in
            var f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            f[0] = BuildDetector.canonical(f[0])
            return f.joined(separator: "\t")
        }.joined(separator: "\n") + "\n"
    }

    /// The same lines in the genome's order (by chromosome, then position), as the chunks come.
    static func sorted(_ text: String) -> String {
        text.split(separator: "\n").sorted { a, b in
            let fa = a.split(separator: "\t"), fb = b.split(separator: "\t")
            return fa[0] != fb[0] ? fa[0] < fb[0] : (Int(fa[1]) ?? 0) < (Int(fb[1]) ?? 0)
        }.joined(separator: "\n") + "\n"
    }

    @Test("Every position reads as PanelCalls' dictionary does, sorted or not, anchored or not", arguments: [1, 2, 3])
    func sameAsDictionary(seed: Int) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genotypes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = Self.singleNaming(PanelCallsTests.query(seed: UInt64(seed), lines: 5_000))
        for text in [raw, Self.sorted(raw)] {
            let files = try PanelCallsTests.files(text, cuts: 6, in: folder)
            for anchor in [false, true] {
                let old = PanelCalls.read(files, anchorIndels: anchor, manifest: nil, minDepth: MicroarrayExport.minDepth).calls
                let new = try #require(PanelGenotypes.read(files, anchorIndels: anchor))
                #expect(new.count == old.count)
                for (key, genotype) in old {
                    let parts = key.split(separator: ":")
                    #expect(new.genotype(String(parts[0]), Int(parts[1])!) == genotype, "\(key) anchor \(anchor)")
                }
                #expect(new.anyCalled == old.values.contains { $0 != "--" })
                #expect(new.genotype("1", 999_999_999) == nil)
            }
        }
    }

    @Test("A chromosome under two names is left to the dictionary")
    func twoNames() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genotypes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try PanelCallsTests.files("chr1\t100\tA\tG\t0/1\t20\n1\t200\tC\t.\t0/0\t20\n", cuts: 1, in: folder)
        #expect(PanelGenotypes.read(files, anchorIndels: false) == nil)
    }

    @Test("The streamed table and its GEDmatch copy are render's text byte for byte")
    func streamedTable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "table-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = Self.singleNaming(PanelCallsTests.query(seed: 5, lines: 6_000))
        var manifest = PanelCallsTests.manifest(from: text)
        // Some on the other strand, some with no input chromosome, Y for the woman's case, and two at one output position.
        for i in manifest.sites.indices where i % 7 == 0 { manifest.sites[i].reverseStrand = true }
        if manifest.sites.count > 20 {
            manifest.sites[3].chrom = ""
            manifest.sites[5].outputPosition = manifest.sites[4].outputPosition
            manifest.sites[5].outputChrom = manifest.sites[4].outputChrom
        }
        let calls = MicroarrayExport.parseCalls(text)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        for sex in [ChromosomalSex.male, .female] {
            let rendered = MicroarrayExport.render(manifest: manifest, calls: calls, sex: sex, format: .twentyThreeAndMeV5, source: "s", date: date)
            let url = folder.appending(path: "table-\(sex).txt")
            let written = try MicroarrayExport.writeTable(manifest: manifest, sex: sex, format: .twentyThreeAndMeV5, source: "s", date: date,
                                                          to: url) { calls["\($0):\($1)"] }
            #expect(try String(contentsOf: url, encoding: .utf8) == rendered.text)
            #expect(written.summary == rendered.summary)
            let ged = folder.appending(path: "ged-\(sex).txt")
            try MicroarrayExport.copyTable(url, header: written.header, as: .gedmatch, to: ged)
            #expect(try String(contentsOf: ged, encoding: .utf8) == MicroarrayExport.named(rendered.text, .gedmatch))
            let same = folder.appending(path: "23-\(sex).txt")
            try MicroarrayExport.copyTable(url, header: written.header, as: .twentyThreeAndMeV5, to: same)
            #expect(try Data(contentsOf: same) == Data(contentsOf: url))
        }
    }
}
