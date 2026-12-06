import Testing
@testable import GenACGTKit

@Suite struct LabProvenanceTests {
    /// The lab's header goes word for word into GenACGT's: @RG, @PG, @CO (not GenACGT's own card).
    @Test func theLabsHeaderIsCarriedWordForWord() {
        let lab = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chrY\tLN:62460029\n@RG\tID:1\tSM:WGSE\tLB:lb\n@PG\tID:bwa\tPN:bwa\tVN:0.7.17\n@CO\tGenACGT-KitCard:{}\n"
        let lines = LabProvenance.labHeaderLines(fromHeader: lab)
        #expect(lines == ["@CO\tGenACGT-LabHeader: @RG ID:1 SM:WGSE LB:lb", "@CO\tGenACGT-LabHeader: @PG ID:bwa PN:bwa VN:0.7.17"])
        // A build of a build keeps the lab's lines, not GenACGT's read group.
        let made = "@RG\tID:kit.GRCh38\tSM:kit\n" + lines.joined(separator: "\n") + "\n"
        #expect(LabProvenance.labHeaderLines(fromHeader: made) == lines)
    }

    /// Each fact says whose it is: the lab's file, found by GenACGT, or entered by the person.
    @Test func eachFactSaysWhoseItIs() {
        var card = KitCard()
        card.add(.lab, "MyHeritage", source: "typed")
        card.add(.sample, "WGSE", source: "@RG SM")
        card.add(.instrument, "Ultima UG 100", source: "read names (Ultima's run_part-number form)")
        card.add(.sex, "Male", source: "a Y lineage in a Y and MT cut: 454 derived Y markers, R-L277.1", origin: .haplogroup)
        let lines = LabProvenance.factLines(card)
        #expect(lines.contains("@CO\tGenACGT-Fact: lab = MyHeritage · entered by the person"))
        #expect(lines.contains("@CO\tGenACGT-Fact: sample = WGSE · from the lab's file (@RG SM)"))
        #expect(lines.contains { $0.contains("sex = Male · found by GenACGT") })
        var guessed = KitCard()
        guessed.add(.lab, "MyHeritage", source: "a guess from Ultima's read names: MyHeritage sells the Ultima genomes")
        #expect(guessed.fact(.lab)?.origin == .inferred)
        #expect(LabProvenance.factLines(guessed).first?.contains("found by GenACGT") == true)
    }

    /// @RG takes CN, PM, DT from the card; fields the read group has stay; the placeholder lab is no CN.
    @Test func theReadGroupTakesTheLab() {
        var card = KitCard()
        card.add(.lab, "MyHeritage", source: "typed")
        card.add(.instrument, "Ultima UG 100", source: "read names")
        card.add(.testDate, "2025-08-28", source: "@RG DT")
        let fields = LabProvenance.readGroupFields(card)
        #expect(fields == ["CN:MyHeritage", "PM:Ultima UG 100", "PL:ULTIMA", "DT:2025-08-28"])
        #expect(LabProvenance.adding(fields, to: "@RG\\tID:a\\tSM:k\\tPL:ILLUMINA\\tPM:NovaSeq 6000") == "@RG\\tID:a\\tSM:k\\tPL:ILLUMINA\\tPM:NovaSeq 6000\\tCN:MyHeritage\\tDT:2025-08-28")
        #expect(LabProvenance.setting(["CN:MyHeritage", "PL:ULTIMA"], in: "@RG\tID:a\tPL:ILLUMINA\tCN:Lab") == "@RG\tID:a\tCN:MyHeritage\tPL:ULTIMA")
        var dated = KitCard()
        dated.add(.testDate, "2026-11-25", source: "file date (may be the download date)")
        dated.add(.instrument, "Ultima UG 100", source: "read names (Ultima's run_part-number form)")
        #expect(dated.facts.allSatisfy { $0.origin == .inferred })
        var placeholder = KitCard()
        placeholder.add(.lab, KitCard.placeholderLab, source: "session")
        #expect(LabProvenance.readGroupFields(placeholder).isEmpty)
    }

    /// DT is the day the lab's own files give, whichever file: its BAM, its lane files, the sequencer's run table, its
    /// file names, an Illumina run folder. A file's date (the download's) or a date the person typed is no DT.
    @Test func theLabsOwnDayIsTheReadGroupsDate() {
        let lab = ["@RG DT", "the lab’s lane file E250041223_L01.txt", "the sequencer's run table (L01)",
                   "the lab’s date in the file name", "run folder name"]
        for source in lab {
            var card = KitCard()
            card.add(.testDate, "2026-07-11", source: source)
            #expect(LabProvenance.readGroupFields(card) == ["DT:2026-07-11"], "\(source)")
        }
        for source in ["file date (may be the download date)", "typed", "date in a name"] {
            var card = KitCard()
            card.add(.testDate, "2026-07-11", source: source)
            #expect(LabProvenance.readGroupFields(card).isEmpty, "\(source)")
        }
    }

    /// A build merged from lanes or parts carried each lane's copy of the card and the lab's lines: one is kept.
    @Test func eachLabLineOnce() {
        let twice = "@RG\tID:k.GRCh38\n@CO\tGenACGT-LabHeader: @PG ID:DRAGEN\n@CO\tGenACGT-Fact: lab = Dante\n"
            + "@CO\tGenACGT-LabHeader: @PG ID:DRAGEN\n@CO\tGenACGT-Fact: lab = Dante\n"
        #expect(LabProvenance.labHeaderLines(fromHeader: twice) == ["@CO\tGenACGT-LabHeader: @PG ID:DRAGEN"])
        let lines = twice.split(separator: "\n").map(String.init)
        #expect(LabProvenance.uniqueComments(lines) == ["@RG\tID:k.GRCh38", "@CO\tGenACGT-LabHeader: @PG ID:DRAGEN", "@CO\tGenACGT-Fact: lab = Dante"])
        #expect(LabProvenance.keptLines("@CO\tGenACGT-LabHeader: @PG ID:DRAGEN\nnoise\n@CO\tGenACGT-LabHeader: @PG ID:DRAGEN") == ["@CO\tGenACGT-LabHeader: @PG ID:DRAGEN"])
        #expect(LabProvenance.keptLines(nil).isEmpty)
    }

    /// A build this app aligned under its old name is not the lab's file (6 December 2026, PersonC's kit): its own @RG and @PG,
    /// and lines kept from it, give no lab header. A lab's file stays the lab's when the app only wrote its card into it or
    /// packed it as a CRAM.
    @Test func theAppsOwnBuildIsNeverTheLabsHeader() {
        let oldBuild = """
        @HD\tVN:1.6\tSO:coordinate
        @RG\tID:ML150000001.1\tSM:SQWN0001\tLB:SQWN0001\tPL:DNBSEQ
        @PG\tID:minibwa\tPN:minibwa\tVN:0.7-r421\tCL:minibwa map -t 17 -Y -H /Volumes/Disk/temp/oldname-014AF91C/header.txt ref.fa r1.fq.gz r2.fq.gz
        @PG\tID:samtools\tPN:samtools\tPP:minibwa\tCL:/Users/x/Applications/OldName.app/Contents/Resources/BundledResources/bin/samtools fixmate -m -u - -
        @CO\tOldName-KitCard:{"facts":[]}
        """
        #expect(LabProvenance.isAppBuild(oldBuild.split(separator: "\n")))
        #expect(LabProvenance.labHeaderLines(fromHeader: oldBuild).isEmpty)
        // Lines kept from that build (the database's lab.header, or carried in a later build) are dropped too.
        let kept = "@CO\tGenACGT-LabHeader: @RG ID:ML150000001.1 SM:SQWN0001\n"
            + "@CO\tGenACGT-LabHeader: @PG ID:minibwa PN:minibwa CL:minibwa map -t 17 -Y -H /Volumes/Disk/temp/oldname-014AF91C/header.txt ref.fa"
        #expect(LabProvenance.keptLines(kept).isEmpty)
        #expect(LabProvenance.labHeaderLines(fromHeader: "@RG\tID:k.GRCh38\n" + kept + "\n").isEmpty)

        // A lab's BAM with GenACGT's card written into it (no @PG added), and a CRAM GenACGT packed it as: still the lab's.
        let lab = """
        @HD\tVN:1.6\tSO:coordinate
        @RG\tID:1\tSM:GFX0000001\tPL:ILLUMINA
        @PG\tID:bwa\tPN:bwa\tVN:0.7.17\tCL:bwa mem -t 32 /data/ref/hs37d5.fa r1.fq r2.fq
        @PG\tID:samtools\tPN:samtools\tCL:/Users/x/Applications/GenACGT.app/Contents/Resources/BundledResources/bin/samtools view -C -T ref.fa in.bam
        @CO\tGenACGT-KitCard:{"facts":[]}
        """
        #expect(!LabProvenance.isAppBuild(lab.split(separator: "\n")))
        #expect(LabProvenance.labHeaderLines(fromHeader: lab).count == 3)
        #expect(!LabProvenance.keptLines("@CO\tGenACGT-LabHeader: @PG ID:bwa PN:bwa CL:bwa mem -t 32 /data/ref/hs37d5.fa").isEmpty)
    }
}
