import Foundation
import Testing
@testable import GenACGTKit

/// The qualities a build counts as its reads pass (`genacgt-bins split --quals`).
@Suite struct BaseQualityTests {
    @Test func theToolsFileIsRead() throws {
        let q = try #require(BaseQuality("reads\t3\nmissing\t0\n12\t50\n30\t100\n40\t250\n"))
        #expect(q.reads == 3 && q.total == 400)
        #expect(q.share() == 0.875)                 // 30 itself counts
        #expect(q.share(atLeast: 40) == 0.625)
    }

    @Test func thePartsAreAdded() throws {
        let a = try #require(BaseQuality("reads\t1\nmissing\t0\n30\t100\n"))
        let b = try #require(BaseQuality("reads\t2\nmissing\t150\n12\t100\n30\t200\n"))
        #expect(a + b == BaseQuality(reads: 3, missing: 150, bases: [12: 100, 30: 300]))
        #expect((a + b).share() == 0.75)
    }

    @Test func readsWithNoQualitiesHaveNoShare() throws {
        let q = try #require(BaseQuality("reads\t2\nmissing\t300\n"))
        #expect(q.share() == nil)
    }

    @Test(arguments: ["", "reads\t3\n", "reads\t3\nmissing\n", "reads\t3\nmissing\t0\n300\t1\n", "reads\t3\nmissing\t0\n30\t-1\n",
                      "reads\t3\nmissing\t0\n30\t1\n30\t1\n", "genacgt-bins: out of memory"])
    func anythingElseIsNot(_ text: String) { #expect(BaseQuality(text) == nil) }
}
