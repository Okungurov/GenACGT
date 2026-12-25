import Testing
@testable import GenACGTKit

/// The coverage in a build's file name.
struct NamedCoverageTests {
    private func line(_ length: Int, flag: Int = 99) -> String {
        "r\t\(flag)\tchr1\t100\t60\t\(length)M\t=\t300\t350\t\(String(repeating: "A", count: length))\t\(String(repeating: "F", count: length))"
    }

    /// Adapter-trimmed reads, 30 to 150 bases, nearly all of them whole.
    @Test func aFewTrimmedReadsDoNotHalveTheCoverage() throws {
        let reads = [line(30)] + Array(repeating: line(150), count: 39)
        let length = CoverageEstimator.readLength(samLines: reads.joined(separator: "\n"))
        #expect(length == 147)
        let coverage = try #require(CoverageEstimator.mean(idxstats: "chr1\t1000000\t240000\t0\n", readLength: length))
        #expect(ArtifactNaming.coverageText(coverage) == "35.3x")
    }

    /// The hard-clipped piece of a split read is no read of its own.
    @Test func piecesOfSplitReadsDoNotCount() {
        #expect(CoverageEstimator.readLength(samLines: [line(150), line(40, flag: 2147), line(150)].joined(separator: "\n")) == 150)
        #expect(CoverageEstimator.readLength(samLines: "") == 150)
    }
}
