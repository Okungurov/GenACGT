import Foundation
import Testing
@testable import GenACGTKit

@Suite struct ToolManifestTests {
    @Test func upstreamPagesComeFromTheShippedFile() {
        let text = """
        # tool<TAB>version<TAB>upstream page
        samtools\tsamtools 1.25\thttps://github.com/samtools/samtools/releases/tag/1.25
        bwa\tVersion: 0.7.19-r1273\thttps://github.com/lh3/bwa/releases/tag/v0.7.19
        old\t1.0

        bad\t1.0\tnot a web address
        """
        let pages = BinaryCatalog.parseUpstreams(text)
        #expect(pages.count == 2)
        #expect(pages["samtools"] == URL(string: "https://github.com/samtools/samtools/releases/tag/1.25"))
        #expect(pages["bwa"] == URL(string: "https://github.com/lh3/bwa/releases/tag/v0.7.19"))
        #expect(pages["old"] == nil)
        #expect(pages["bad"] == nil)
    }

    @Test func everyBundledAlignerAndSamtoolsHasAPurpose() {
        for tool in ["samtools", "bcftools", "bwa-mem4", "minibwa", SamtoolsRS.folderName] {
            #expect(ToolPurpose.text(for: tool)?.isEmpty == false, "\(tool) has no description")
        }
        #expect(ToolPurpose.text(for: "unknown-tool") == nil)
    }
}
