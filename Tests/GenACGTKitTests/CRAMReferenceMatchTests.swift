import Testing
import Foundation
@testable import GenACGTKit

/// A CRAM made by GenACGT names its FASTA in every @SQ line (UR) and carries an MD5 for each contig (M5). The FASTA beside it
/// has the same contigs in its .fai. The match must find it, or the CRAM waits for a genome it already has (30 November 2026).
@Suite("CRAM matches the FASTA its header names")
struct CRAMReferenceMatchTests {
    private let fasta = URL(fileURLWithPath: "/Reference/GRCh38.d1.vd1.fa")
    private let lengths = [("chr1", 248_956_422), ("chr2", 242_193_529), ("chrM", 16_569)]
    private let md5 = ["chr1": "6aef897c3d6ff0c78aff06ac189178dd", "chr2": "f98db672eb0993dcfdabafe2a882905c", "chrM": "c68f52674c9fb33aef52dcf399755519"]

    /// A CRAM header as samtools writes it for that FASTA, with M5 and UR on every @SQ.
    private func cramForensics(withMD5 withSums: Bool = true) -> BAMForensics {
        var header = "@HD\tVN:1.6\tSO:coordinate\n"
        for (name, length) in lengths {
            header += "@SQ\tSN:\(name)\tLN:\(length)" + (withSums ? "\tM5:\(md5[name] ?? "")" : "") + "\tUR:\(fasta.path)\n"
        }
        var forensics = SAMHeaderParser.forensics(header: header)
        forensics.isCRAM = true
        return forensics
    }

    /// The reference as ReferenceGuardian reads it: its contigs from the .fai.
    private func reference(contigs: [(String, Int)]) -> ReferenceStatus {
        ReferenceStatus(fasta: fasta, compression: .none, contigs: contigs.map { Contig(name: $0.0, length: $0.1) },
                        identity: nil, hasFAI: true, hasBWAIndex: false, bwaIndexBytes: 0, hasDict: false)
    }

    @Test("The FASTA the header names is the match")
    func namedFastaMatches() {
        let found = ReferenceGuardian.reference(matching: cramForensics(), among: [reference(contigs: lengths)])
        #expect(found?.fasta == fasta)
    }

    @Test("Without the MD5 tags the same contigs still match")
    func sameContigsWithoutSums() {
        let found = ReferenceGuardian.reference(matching: cramForensics(withMD5: false), among: [reference(contigs: lengths)])
        #expect(found?.fasta == fasta)
    }

    @Test("A FASTA with other contigs is not the match")
    func otherContigsDoNot() {
        let other = reference(contigs: [("chr1", 248_956_422)])
        #expect(ReferenceGuardian.reference(matching: cramForensics(), among: [other]) == nil)
    }

    @Test("The FASTA the header names, but of another sequence (its chrM's MD5 differs), is not the match")
    func namedFastaOfAnotherSequenceDoesNot() {
        var other = reference(contigs: lengths)
        other.contigMD5 = ["chrM": "00000000000000000000000000000000"]
        #expect(ReferenceGuardian.reference(matching: cramForensics(), among: [other]) == nil)
    }
}

@Suite("A build takes GenACGT's own genome of its build")
struct BuildReferenceChoiceTests {
    private let contigs = [Contig(name: "chr1", length: 248_956_422), Contig(name: "chr2", length: 242_193_529)]

    private func reference(_ name: String, indexed: Bool = false) -> ReferenceStatus {
        ReferenceStatus(fasta: URL(fileURLWithPath: "/Reference/\(name)"), compression: .none, contigs: contigs,
                        identity: BuildDetector.identify(contigs), hasFAI: true, hasBWAIndex: indexed, bwaIndexBytes: 0, hasDict: false)
    }

    @Test("GRCh38's analysis set is built on, not a larger GRCh38 with decoys beside it")
    func ownGenomeFirst() {
        // Largest first, as the folder lists them: the GDC's set comes before the analysis set.
        let gdc = reference("GRCh38.d1.vd1.fa", indexed: true)
        let main = reference("GCA_000001405.15_GRCh38_no_alt_analysis_set.fna")
        let picked = ReferenceGuardian.reference(for: .grch38, among: [gdc, main], engine: .bwaMem)
        #expect(picked?.fasta.lastPathComponent == "GCA_000001405.15_GRCh38_no_alt_analysis_set.fna")
    }

    @Test("With only another GRCh38 in the folder, that one is built on")
    func otherWhenAlone() {
        let gdc = reference("GRCh38.d1.vd1.fa")
        #expect(ReferenceGuardian.reference(for: .grch38, among: [gdc])?.fasta.lastPathComponent == "GRCh38.d1.vd1.fa")
    }
}

@Suite("Read-group placeholders say nothing of the kit")
struct ReadGroupPlaceholderTests {
    @Test("DRAGEN's PL0, LB0 and PU0 are no platform, library, or flow cell")
    func dragenPlaceholders() {
        let header = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:1\tLN:249250621\n@RG\tID:1\tSM:GFX0000002\tLB:LB0\tPL:PL0\tPU:PU0\n"
        let card = KitCard.fromBAM(SAMHeaderParser.forensics(header: header),
                                   input: SequencingInput(kind: .bam, files: [URL(fileURLWithPath: "/nonexistent/x.bam")], name: "x", size: 0))
        #expect(card[.library] == nil && card[.platform] == nil && card[.flowcells] == nil)
        #expect(card[.sample] == "GFX0000002")
    }

    @Test("Real values stay")
    func realValuesStay() {
        #expect(!KitCard.isPlaceholder("ILLUMINA", tag: "PL") && !KitCard.isPlaceholder("HKAAADSX7.1", tag: "PU") && !KitCard.isPlaceholder("LB-12", tag: "LB"))
        #expect(KitCard.isPlaceholder("PL0", tag: "PL") && KitCard.isPlaceholder("lb", tag: "LB") && KitCard.isPlaceholder("PU12", tag: "PU"))
    }

    @Test("A stored card drops them")
    func storedCardDropsThem() {
        var card = KitCard()
        card.add(.library, "LB0", source: "@RG LB")
        card.add(.platform, "ILLUMINA", source: "@RG PL")
        #expect(card.withoutPlaceholders[.library] == nil && card.withoutPlaceholders[.platform] == "ILLUMINA")
    }
}


@Suite("The lab's kit ID before the kit's name a file carried")
struct LabKitIDTests {
    @Test("A known lab's kit ID in SM takes the place of the echoed name")
    func echoReplaced() {
        var card = KitCard()
        card.add(.kitID, "personu", source: "session")
        card.add(.sample, "GFX0000001", source: "@RG SM")
        #expect(card.preferringLabKitID()[.kitID] == "GFX0000001")
    }

    @Test("A typed kit ID, or a sample no lab is known by, stays as it is")
    func othersStay() {
        var typed = KitCard()
        typed.add(.kitID, "MY-KIT", source: "typed")
        typed.add(.sample, "GFX0000001", source: "@RG SM")
        #expect(typed.preferringLabKitID()[.kitID] == "MY-KIT")
        var unknown = KitCard()
        unknown.add(.kitID, "personu", source: "session")
        unknown.add(.sample, "S1", source: "@RG SM")
        #expect(unknown.preferringLabKitID()[.kitID] == "personu")
    }
}

@Suite("A made file's read group takes the kit ID")
struct MadeReadGroupTests {
    @Test("SM, LB, and PU's sample part become the kit ID; ID stays")
    func sampleFieldsSet() {
        let line = "@RG\tID:HKAAADSX7.1\tSM:personu\tLB:personu\tPL:ILLUMINA\tPU:HKAAADSX7.1.personu\tCN:Dante"
        let fields = LabProvenance.sampleFields("GFX0000001", in: line)
        #expect(fields == ["SM:GFX0000001", "LB:GFX0000001", "PU:HKAAADSX7.1.GFX0000001"])
        let set = LabProvenance.setting(fields, in: line)
        #expect(set.hasPrefix("@RG\tID:HKAAADSX7.1\t") && set.contains("SM:GFX0000001") && !set.contains("personu"))
    }

    @Test("A PU that does not end in the sample is left alone")
    func otherUnitStays() {
        let fields = LabProvenance.sampleFields("GFX0000001", in: "@RG\tID:1\tSM:personu\tPU:E150023941_L01")
        #expect(fields == ["SM:GFX0000001", "LB:GFX0000001"])
    }
}

@Suite("A run's log ends with its steps' times")
struct StepTimeSummaryTests {
    @Test("Each step says how long it took")
    func summaryLines() {
        let text = SpeedRun.summary([SpeedRun.StepTime(title: "Align", weight: 1, seconds: 8011),
                                     SpeedRun.StepTime(title: "Mark duplicates", weight: 1, seconds: 787),
                                     SpeedRun.StepTime(title: "Index", weight: 1, seconds: 47)])
        #expect(text == "# Step times\n#   Align: 2h 13m 31s\n#   Mark duplicates: 13m 7s\n#   Index: 47s\n")
        #expect(SpeedRun.summary([]) == "")
    }
}

@Suite("A failed index message keeps whole lines")
struct IndexFailureMessageTests {
    @Test("The message ends with the tool's last whole line, never a cut mid-word")
    func lastWholeLine() {
        let text = "[E::bgzf_read] Read block operation failed with error 4 after 0 of 4 bytes\nsamtools index: failed to create index for \"x.bam\"\n"
        let last = text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        #expect(last == "samtools index: failed to create index for \"x.bam\"")
        #expect(!last.hasPrefix("]") && !last.contains("error 4 after 0 of 4"))
    }
}

@Suite("A gone file's results by its name")
struct GoneFileResultsTests {
    @Test("A report kept for a file stays readable by name, and is replaced by name, once the file is gone")
    func byNameWhenGone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = try SessionVault(url: folder.appending(path: "vault.sqlite"))
        let file = folder.appending(path: "Dante_GFX0000002_GRCh38_30x.cram")
        try Data(repeating: 1, count: 100).write(to: file)
        try vault.setFileResult("health", Data("old".utf8), for: file)
        try FileManager.default.removeItem(at: file)
        #expect(try vault.fileResult("health", for: file) == nil)
        #expect(try vault.fileResult("health", named: file.lastPathComponent) == Data("old".utf8))
        try vault.replaceFileResult("health", Data("new".utf8), named: file.lastPathComponent)
        #expect(try vault.fileResult("health", named: file.lastPathComponent) == Data("new".utf8))
        try vault.replaceFileResult("healthreads", Data("reads".utf8), named: "Never_seen.cram")
        #expect(try vault.fileResult("healthreads", named: "Never_seen.cram") == Data("reads".utf8))
    }
}
