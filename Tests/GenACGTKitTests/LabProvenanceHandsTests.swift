import Foundation
import Testing
@testable import GenACGTKit

/// Every hand that touched the reads says who it was (22 December 2026, the person, on a Wegen kit realigned by WGS Extract).
struct LabProvenanceHandsTests {
    /// The carried lines of the Wegen kit's CRAM as GenACGT wrote them before hands were told (paths shortened).
    static let carried = [
        "@CO\tGenACGT-LabHeader: @RG ID:1 SM:WGSE LB:lb",
        "@CO\tGenACGT-LabHeader: @PG ID:bwa PN:bwa VN:0.7.17-r1188 CL:/opt/local/bin/bwa mem -t 8 -R @RG\\tID:1\\tSM:WGSE\\tLB:lb /Volumes/Disk/WGSExtractv4/reference/genomes/hg38.fa.gz /Volumes/Disk/KIT/x/12345678901234_R1.fastq.gz /Volumes/Disk/KIT/x/12345678901234_R2.fastq.gz",
        "@CO\tGenACGT-LabHeader: @PG ID:samtools PN:samtools PP:bwa VN:1.23.1 CL:/opt/local/bin/samtools fixmate -m -O bam -@ 8 /Volumes/Disk/KIT/x/raw.bam -",
        "@CO\tGenACGT-LabHeader: @PG ID:samtools.3 PN:samtools PP:samtools.2 VN:1.24 CL:/opt/homebrew/bin/samtools view -Ch -o /Volumes/Disk/KIT/x/x.cram",
    ]

    @Test func wgsExtractLinesAreNotTheLabs() {
        let again = LabProvenance.labHeaderLines(fromHeader: Self.carried.joined(separator: "\n"))
        #expect(again.count == 4)
        #expect(again.allSatisfy { $0.hasPrefix("@CO\tGenACGT-Earlier: WGS Extract · ") })
        #expect(LabProvenance.carriedContent(again[0]) == "@RG ID:1 SM:WGSE LB:lb")
        // Written again, they stay as they are.
        #expect(LabProvenance.labHeaderLines(fromHeader: again.joined(separator: "\n")) == again)
    }

    @Test func aLabsOwnHeaderStaysTheLabs() {
        let lab = ["@RG\tID:E200000001.1\tSM:ULMEDCB00001\tPL:DNBSEQ\tCN:tellmeGen",
                   "@PG\tID:bwa\tPN:bwa\tVN:0.7.17\tCL:bwa mem -t 32 gs://bioinformatica-wgs-utils/ref.fa R1.fq.gz R2.fq.gz"]
        let lines = LabProvenance.labHeaderLines(fromHeader: lab.joined(separator: "\n"))
        #expect(lines.allSatisfy { $0.hasPrefix("@CO\tGenACGT-LabHeader: ") })
        #expect(LabProvenance.earlierAligner(lines) == nil)
    }

    @Test func earlierAlignerAndKitID() throws {
        let earlier = try #require(LabProvenance.earlierAligner(Self.carried))
        #expect(earlier.hand == .wgsExtract)
        #expect(earlier.label == "WGS Extract · BWA-MEM 0.7.17-r1188 · hg38.fa.gz")
        #expect(LabProvenance.kitID(fromFASTQNames: earlier.fastq) == "12345678901234")
    }

    @Test func kitIDFromFASTQNames() {
        #expect(LabProvenance.kitID(fromFASTQNames: ["GFX0000001_L01_R1_001.fastq.gz", "GFX0000001_L01_R2_001.fastq.gz"]) == "GFX0000001")
        #expect(LabProvenance.kitID(fromFASTQNames: ["sample_1.fq.gz", "sample_2.fq.gz"]) == nil)   // no digit
        #expect(LabProvenance.kitID(fromFASTQNames: ["A123456_1.fq.gz", "B123456_2.fq.gz"]) == nil) // two names
    }

    @Test func cardTakesTheEarlierHand() {
        var card = KitCard()
        card.add(.kitID, "mykitname", source: "the kit's name", origin: .session)
        card.add(.labAligner, "BWA-MEM 0.7.17-r1188", source: "@PG")
        KitCard.takeEarlierHands(Self.carried, into: &card)
        #expect(card[.kitID] == "12345678901234")
        #expect(card[.labAligner] == nil)
        #expect(card[.realignedBy] == "WGS Extract · BWA-MEM 0.7.17-r1188 · hg38.fa.gz")
    }
}
