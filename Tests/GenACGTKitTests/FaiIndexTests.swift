import Foundation
import Testing
@testable import GenACGTKit

@Suite struct FaiIndexTests {
    /// A FASTA written with 60 bases a line: its .fai says where it ends, and only a file of that size fits it.
    @Test func aTableFitsOnlyItsFile() throws {
        let fasta = ">chr1\n" + String(repeating: String(repeating: "A", count: 60) + "\n", count: 2) + "ACGT\n" + ">chrM\n" + "ACGTACGT\n"
        // chr1: 124 bases from byte 6; chrM: 8 bases from byte 6 + 61*2 + 5 + 6.
        let fai = "chr1\t124\t6\t60\t61\nchrM\t8\t139\t60\t61\n"
        let size = Int64(fasta.utf8.count)
        #expect(FaiIndex.fileEnd(FaiIndex.parse(fai)!) == size)
        #expect(FaiIndex.fits(fai, fileSize: size))
        #expect(FaiIndex.fits(fai, fileSize: size + 1))
        #expect(!FaiIndex.fits(fai, fileSize: size - 1))
        #expect(!FaiIndex.fits(fai, fileSize: size + 4000))
        #expect(!FaiIndex.fits("not a table", fileSize: size))
    }

    /// The tables shipped with the app end where their FASTAs end (sizes of the files whose MD5 the list has).
    @Test func shippedTablesFitTheirGenomes() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = repo.appending(path: "BundledResources/references/fai")
        let sizes: [String: Int64] = ["hs37d5.fa": 3_189_750_467, "GRCh38.d1.vd1.fa": 3_152_288_848, "chm13v2.0.fa": 3_156_259_703]
        for (name, size) in sizes {
            let text = try String(contentsOf: folder.appending(path: name + ".fai"), encoding: .utf8)
            #expect(FaiIndex.fits(text, fileSize: size), "\(name)")
        }
    }
}
