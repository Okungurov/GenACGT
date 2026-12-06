import Foundation
import Testing
@testable import GenACGTKit

/// Full statistics read the file in pieces side by side (`AlignmentStats.coverageSideBySide`).
struct CoveragePiecesTests {
    private func contig(_ name: String, _ mapped: Int) -> AlignmentStats.Contig {
        .init(name: name, length: 1_000_000, mapped: mapped, unmapped: 0)
    }

    @Test func primaryChromosomesAloneOthersTogetherHeaviestFirst() {
        let pieces = AlignmentStats.coveragePieces([
            contig("chr21", 9_800_000), contig("chr1", 53_700_000), contig("chrY", 300_000), contig("chrM", 90_000),
            contig("chrUn_KI270742v1", 4_000), contig("HLA-A*01:01:01:01", 2_000), contig("chrEBV", 0), contig("chr2", 51_900_000),
        ])
        #expect(pieces.map(\.kind) == [
            .contig("chr1"), .contig("chr2"), .contig("chr21"), .contig("chrY"), .contig("chrM"),
            .others(["chrUn_KI270742v1", "HLA-A*01:01:01:01", "chrEBV"]),
        ])
        #expect(pieces.last?.weight == 6_000)
    }

    @Test func noOthersPieceWhenTheBuildHasNone() {
        let pieces = AlignmentStats.coveragePieces([contig("1", 10), contig("X", 5), contig("MT", 1)])
        #expect(pieces.map(\.kind) == [.contig("1"), .contig("X"), .contig("MT")])
    }

    @Test func contigNamesWithAColonGoInBraces() {
        #expect(AlignmentStats.region("chr1") == "chr1")
        #expect(AlignmentStats.region("HLA-A*01:01:01:01") == "{HLA-A*01:01:01:01}")
    }

    /// The others' pipe prints a row for every contig of the header: the primary chromosomes' own rows must win.
    @Test func ownRowsWinOverTheOthersPipe() {
        let header = "#rname\tstartpos\tendpos\tnumreads\tcovbases\tcoverage\tmeandepth\tmeanbaseq\tmeanmapq"
        let others = [header, "chr1\t1\t1000000\t0\t0\t0\t0\t0\t0", "chrEBV\t1\t1000000\t5\t500\t0.05\t0.1\t30\t20"].joined(separator: "\n")
        let own = [header, "chr1\t1\t1000000\t900\t990000\t99\t18.7\t35\t58"].joined(separator: "\n")
        let merged = AlignmentStats.merge(coverage: others + "\n" + own, into: [contig("chr1", 900), contig("chrEBV", 5)])
        #expect(merged[0].meanDepth == 18.7)
        #expect(merged[0].coveredBases == 990_000)
        #expect(merged[1].coveredBases == 500)
    }
}
