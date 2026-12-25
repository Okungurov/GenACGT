import Foundation
import Testing
@testable import GenACGTKit

/// A lab's BAM is recognised however its chromosomes are named and whichever of them it holds (25 December 2026).
struct BuildRecognitionTests {
    private func contigs(_ build: GenomeBuild, _ name: (String) -> String) -> [Contig] {
        BuildDetector.primaryOrder.compactMap { c in GenomeBuild.signatures[build]?[c].map { Contig(name: name(c), length: $0) } }
    }
    private func number(_ c: String) -> Int { BuildDetector.primaryOrder.firstIndex(of: c)! + 1 }

    @Test func aChromosomeLengthIsOneBuilds() {
        let all = GenomeBuild.signatures.values.flatMap(\.values)
        #expect(all.count == 96 && Set(all).count == 96)
    }

    @Test func ncbiAccessionsAreChromosomes() {
        let refSeq = contigs(.grch38) { String(format: "NC_%06d.11", number($0)) }
        let genBank = contigs(.grch37) { String(format: "CM%06d.1", 662 + number($0)) }
        let t2tRefSeq = contigs(.t2t) { String(format: "NC_%06d.1", 60_924 + number($0)) }
        let t2tGenBank = contigs(.t2t) { $0 == "X" ? "CP068255.2" : $0 == "Y" ? "CP086569.2" : "CP\(String(format: "%06d", 68_278 - number($0))).2" }
        let old = contigs(.grch37) { String(format: "gi|224589800|ref|NC_%06d.10|", number($0)) }
        for (list, build) in [(refSeq, GenomeBuild.grch38), (genBank, .grch37), (t2tRefSeq, .t2t), (t2tGenBank, .t2t), (old, .grch37)] {
            #expect(list.map { BuildDetector.canonical($0.name) } == Array(BuildDetector.primaryOrder.prefix(24)))
            let identity = BuildDetector.identify(list)
            #expect(identity.build == build && identity.naming == .unknown && identity.primaryContigs == 24)
        }
        for name in ["NC_012920.1", "J01415.2", "CP068254.1", "chrMT", "ChrM"] { #expect(BuildDetector.canonical(name) == "MT") }
        for name in ["NC_007605", "NC_007605.1", "chrEBV", "GL000191.1", "chrUn_KI270302v1", "hs37d5", "CM000700.1", "NC_000025.1", "chr1_KI270706v1_random"] {
            #expect(!BuildDetector.primary.contains(BuildDetector.canonical(name)))
        }
    }

    @Test func capitalsAndOneChromosomeAreEnough() {
        let capitals = BuildDetector.identify(contigs(.grch38) { "Chr" + $0 })
        #expect(capitals.build == .grch38 && capitals.naming == .unknown)
        for build in GenomeBuild.allCases {
            #expect(BuildDetector.identify([Contig(name: "chr20", length: GenomeBuild.signatures[build]!["20"]!)]).build == build)
        }
        #expect(BuildDetector.identify(contigs(.grch38) { "chr" + $0 }).naming == .ucsc)
        #expect(BuildDetector.identify(contigs(.grch37) { $0 }).naming == .ensembl)
    }
}
