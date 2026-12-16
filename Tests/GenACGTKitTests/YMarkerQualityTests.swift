import Foundation
import Testing
@testable import GenACGTKit

@Suite("Y marker quality")
struct YMarkerQualityTests {
    let list = YMarkerQuality.parse("""
        # comment
        GRCh38\t100\tA\tG\tPF3504\tPOLARITY\tderived in 9 of 9 men off its branch
        GRCh38\t200\tC\tT\tY1\tFEMALE_READS,MULTICOPY\tread in 2 of 2 women
        T2T-CHM13\t100\tA\tG\tPF3504\tPOLARITY\tx
        """)

    func marker(_ position: Int, _ a: Character = "A", _ d: Character = "G", node: Int = 1) -> YFullMarker {
        YFullMarker(node: node, name: "M\(position)", position: position, ancestral: a, derived: d)
    }

    @Test func setsAsideByBuildPositionAndAlleles() {
        #expect(list.reasons(marker(100), build: "GRCh38") == [.polarity])
        #expect(list.reasons(marker(200, "C", "T"), build: "GRCh38") == [.femaleReads, .multicopy])
        // Other alleles at the same place are another marker; another build has its own list.
        #expect(list.reasons(marker(100, "C", "T"), build: "GRCh38").isEmpty)
        #expect(list.reasons(marker(200, "C", "T"), build: "GRCh37").isEmpty)
        let screened = list.screen([marker(100), marker(200, "C", "T"), marker(300)], build: "GRCh38")
        #expect(screened.kept.map(\.position) == [300])
        #expect(screened.setAside == [.polarity: 1, .femaleReads: 1])
    }

    @Test func aSiteNeedsThreeReadsUnlessTheYIsThin() {
        func call(_ reads: Int) -> PileupCall { PileupCall(depth: reads, counts: [0, 0, reads, 0]) }
        let deep = Dictionary(uniqueKeysWithValues: (1...99).map { ($0, call(12)) }).merging([500: call(2)]) { a, _ in a }
        #expect(!YMarkerQuality.isThin(deep))
        #expect(YMarkerQuality.minReads(for: deep) == 3)
        let thin = Dictionary(uniqueKeysWithValues: (1...99).map { ($0, call($0 % 3 + 1)) })
        #expect(YMarkerQuality.isThin(thin))
        #expect(YMarkerQuality.minReads(for: thin) == 1)
        // At depth, a site read by 2 reads is not counted; by 3 it is.
        let markers = [marker(500, "A", "G", node: 4), marker(1, "A", "G", node: 5)]
        let counts = YFullPredictor.states(markers, pileup: deep, minReads: YMarkerQuality.minReads(for: deep))
        #expect(counts[4] == nil)
        #expect(counts[5]?.d == 1)
    }

    @Test func offMeansTheRulesBefore() {
        YMarkerQuality.$isOff.withValue(true) {
            #expect(list.screen([marker(100)], build: "GRCh38").kept.count == 1)
            #expect(YMarkerQuality.minReads(for: [1: PileupCall(depth: 30, counts: [30, 0, 0, 0])]) == 1)
        }
    }

    @Test func theShippedListReads() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = YMarkerQuality.url(besideHaplogroups: repo.appending(path: "BundledResources/haplogroups"))
        let shipped = YMarkerQuality.load(url)
        for build in [GenomeBuild.grch37, .grch38, .t2t] { #expect((shipped.aside[build.rawValue]?.count ?? 0) > 100, "\(build)") }
    }

    @Test func theHelpSaysWhatWasLeftOut() {
        var call = YFullHaplogroup(branch: "R-Y1", path: ["R-Y1"], derived: 3, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "14")
        #expect(call.qualityNote == nil)
        call.setAside = ["POLARITY": 12, "FEMALE_READS": 300]
        call.review = 40
        #expect(call.qualityNote == "312 markers set aside: 12 alleles that do not fit the tree, 300 read in women too; 40 read by 1 or 2 reads, not counted.")
    }
}
