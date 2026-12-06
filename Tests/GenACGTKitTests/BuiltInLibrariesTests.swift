import Foundation
import Testing
@testable import GenACGTKit

@Suite struct BuiltInLibrariesTests {
    private let samtoolsVersion = """
    samtools 1.25
    Using htslib 1.25
    Copyright (C) 2025 Genome Research Ltd.
    HTSlib compilation details:
        Features:       build=configure libcurl=no S3=no GCS=no libdeflate=yes lzma=yes bzip2=yes plugins=no htscodecs=1.6.7
    """

    @Test func samtoolsSaysWhichHTSlibItCarries() {
        let report = BuiltInLibrary.HTSlibReport(samtoolsVersionOutput: samtoolsVersion)
        #expect(report.htslib == "1.25")
        #expect(report.htscodecs == "1.6.7")
        #expect(report.hasLibdeflate)
    }

    @Test func listsEveryLibraryWithItsReleasePage() {
        let list = BuiltInLibrary.list(report: BuiltInLibrary.HTSlibReport(samtoolsVersionOutput: samtoolsVersion))
        #expect(list.map(\.name) == ["libdeflate", "htslib", "htscodecs"])
        #expect(list[0].inside == "samtools, bcftools, GenACGT")
        #expect(list[1].upstream.absoluteString == "https://github.com/samtools/htslib/releases/tag/1.25")
        #expect(list[2].upstream.absoluteString == "https://github.com/samtools/htscodecs/releases/tag/v1.6.7")
        // Before samtools has been asked, only GenACGT's own libdeflate is known.
        #expect(BuiltInLibrary.list(report: nil).map(\.inside) == ["GenACGT"])
    }

    /// The pins written once in tools/versions.json agree with what the code carries: GenACGT's libdeflate, PharmCAT, its
    /// Java, and Cyrius. A change of one without the other fails here.
    @Test func versionsFileAgreesWithTheCode() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "tools/versions.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let approved = try #require(json["approved"] as? [String: [String: Any]])
        #expect(approved["libdeflate"]?["version"] as? String == BuiltInLibrary.appLibdeflate)
        #expect(approved["pharmcat"]?["version"] as? String == PharmCAT.version)
        #expect(approved["temurin"]?["version"] as? String == PrivateJava.version)
        #expect(approved["cyrius"]?["version"] as? String == Cyrius.version)
    }
}
