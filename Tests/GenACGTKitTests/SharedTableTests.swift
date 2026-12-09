import Foundation
import Testing
@testable import GenACGTKit

@Suite("23andMe v5 and GEDmatch are one table with their own name")
struct SharedTableTests {
    @Test("Naming the 23andMe table as GEDmatch gives GEDmatch's table, byte for byte")
    func namedTableEqualsRendered() {
        let manifest = MicroarrayManifest.parse("# build=GRCh37\n1\t100\t101\trs1\n1\t200\t201\trs2\n", fileName: "p.bed")
        let calls = ["1:100": "AG", "1:200": "--"]
        let date = Date(timeIntervalSince1970: 0)
        let a = MicroarrayExport.render(manifest: manifest, calls: calls, sex: .male, format: .twentyThreeAndMeV5, source: "s", date: date)
        let g = MicroarrayExport.render(manifest: manifest, calls: calls, sex: .male, format: .gedmatch, source: "s", date: date)
        #expect(MicroarrayExport.named(a.text, .gedmatch) == g.text)
        #expect(MicroarrayExport.named(a.text, .twentyThreeAndMeV5) == a.text)
        #expect(a.summary.called == g.summary.called)
    }
}
