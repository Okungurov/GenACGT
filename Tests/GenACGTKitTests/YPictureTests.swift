import Foundation
import Testing
@testable import GenACGTKit

@Suite struct YPictureTests {
    static let lines = [
        "chrY\t100\tA\t30\t,,,,,,,,,,,,,,,,,,,,,,,,,,,,,,\tFFFF",
        "chrY\t101\tC\t30\t......................GGGGGGGG\tFFFF",
        "chrY\t102\tG\t2\t.^F,+2AC\tFF",
        "chrY\t200\tT\t5\t.....\tFFFFF",
    ]

    @Test func aLineOfAPileupIsCounted() {
        let got = Self.lines.map { YPicture.parse(Substring($0))! }
        #expect(got.map(\.position) == [100, 101, 102, 200])
        #expect(got.map(\.call.depth) == [30, 30, 2, 5])
        #expect(got.map(\.call.counts) == [[30, 0, 0, 0], [0, 22, 8, 0], [0, 0, 2, 0], [0, 0, 0, 5]])
    }

    @Test func keepsDifferencesAndBands() {
        var builder = YPicture.Builder()
        for line in Self.lines { let p = YPicture.parse(Substring(line))!; builder.add(position: p.position, ref: p.ref, depth: p.call.depth, counts: p.call.counts) }
        let picture = builder.finish(build: "T2T")
        let opened = picture.opened()!
        // 101: 8 of 30 differ (27%): kept as read. 100, 102 are the reference's; 102 has depth 2.
        #expect(opened.call(at: 101, reference: "C")?.counts == [0, 22, 8, 0])
        #expect(opened.call(at: 100, reference: "A")?.counts == [30, 0, 0, 0] || opened.call(at: 100, reference: "A")?.counts == [20, 0, 0, 0])
        #expect(opened.call(at: 100, reference: "A")?.depth == 20)   // 30 reads: the 20–39 band's lower bound
        #expect(opened.call(at: 150, reference: "A") == nil)           // not read
        #expect(opened.call(at: 200, reference: "T")?.counts == [0, 0, 0, 4])  // 5 reads: the 4–5 band
        #expect(opened.call(at: 200, reference: nil) == nil)
        #expect(picture.build == "T2T")
    }

    /// A file read with no genome (mpileup's reference base N) keeps every position; with chrY's bases, at the reading or
    /// after it, the picture is the one a genome gives, byte for byte.
    @Test func aFileReadWithNoGenomeKeepsOnlyDifferences() {
        let columns: [(position: Int, ref: UInt8, counts: [Int])] = [
            (1, 65, [12, 0, 0, 0]), (2, 67, [0, 20, 1, 0]), (3, 71, [9, 0, 11, 0]), (4, 84, [0, 0, 0, 2]), (5, 65, [0, 0, 3, 0]), (6, 78, [0, 7, 0, 0]),
        ]
        let bases = YReferenceBases(first: 1, bases: Array("AcGTAN".utf8))
        func picture(_ bases: YReferenceBases?, genome: Bool) -> YPicture {
            var builder = YPicture.Builder(bases: bases)
            for c in columns { builder.add(position: c.position, ref: genome ? c.ref : 78, depth: c.counts.reduce(0, +), counts: c.counts) }
            return builder.finish(build: "GRCh38")
        }
        let right = picture(nil, genome: true), without = picture(nil, genome: false)
        #expect(right.opened()?.variantPositions == [3, 5, 6])
        #expect(without.opened()?.variantPositions == [1, 2, 3, 4, 5, 6])
        #expect(picture(bases, genome: false) == right)
        #expect(without.slimmed(by: bases) == right)
        #expect(right.slimmed(by: bases) == right)
        #expect(!right.holdsReference)
    }

    @Test func storesOnceAndLoads() throws {
        let vault = try SessionVault(url: FileManager.default.temporaryDirectory.appending(path: "ypicture-\(UUID().uuidString).sqlite"))
        var builder = YPicture.Builder()
        builder.add(position: 5, ref: 65, depth: 12, counts: [12, 0, 0, 0])
        let picture = builder.finish(build: "GRCh38")
        let name = try picture.store(in: vault)
        #expect(try picture.store(in: vault) == name)
        #expect(YPicture.load(name, in: vault) == picture)
    }
}

@Suite struct YPictureReplayTests {
    @Test func aNewMarkerIsReadFromThePicture() {
        var builder = YPicture.Builder()
        builder.add(position: 10, ref: 65, depth: 25, counts: [25, 0, 0, 0])
        builder.add(position: 11, ref: 67, depth: 20, counts: [0, 2, 18, 0])
        let opened = builder.finish(build: "T2T").opened()
        let known = [5: PileupCall(depth: 3, counts: [3, 0, 0, 0])]
        let calls = HaplogroupFinder.fillFromPicture(known, positions: [5, 10, 11, 99], picture: opened,
                                                     reference: { $0 == 10 ? "A" : $0 == 11 ? "C" : nil })
        #expect(calls[5] == known[5])                      // the kept reads stay as they were
        #expect(calls[10]?.counts == [20, 0, 0, 0])        // the reference's base over its band
        #expect(calls[11]?.counts == [0, 2, 18, 0])        // a difference, as read
        #expect(calls[99] == nil)                          // never read
        #expect(HaplogroupFinder.fillFromPicture(known, positions: [10], picture: nil, reference: nil) == known)
    }
}

@Suite struct YReferenceBasesTests {
    @Test func readsChrYFromAFasta() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let tools = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
        guard let set = try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools)).get() else { return }
        let fasta = FileManager.default.temporaryDirectory.appending(path: "yref-\(UUID().uuidString).fa")
        try ">chr1\nAAAA\n>chrY\nACgT\nNA\n".write(to: fasta, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: fasta); try? FileManager.default.removeItem(atPath: fasta.path + ".fai") }
        let y = try #require(YReferenceBases.load(fasta: fasta, samtools: set.samtools, environment: set.environment))
        #expect([1, 2, 3, 4, 5, 6, 7].map { y.base(at: $0) } == ["A", "C", "G", "T", nil, "A", nil])
    }
}

@Suite struct StrelkaLibraryTests {
    @Test func theLibraryWordNamesTheLab() {
        #expect(LabCatalog.shared.lab(forYCaptureLibrary: "STRELKA") == "Genopoisk")
        #expect(LabCatalog.shared.lab(forYCaptureLibrary: "strelka") == "Genopoisk")
        #expect(LabCatalog.shared.lab(forYCaptureLibrary: "KAPA") == nil)
        #expect(LabCatalog.shared.lab(forYCaptureLibrary: nil) == nil)
        #expect(KitCard.yCaptureTest(lab: "Genopoisk") == "Y capture · Strelka")
    }
}
