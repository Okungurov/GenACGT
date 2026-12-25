import Foundation
import os
import Testing
@testable import GenACGTKit

private func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "GenACGT-M2-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func contigs(_ build: [String: Int], chr: Bool) -> [Contig] {
    build.map { Contig(name: chr ? ($0.key == "MT" ? "chrM" : "chr\($0.key)") : $0.key, length: $0.value) }
}

// MARK: S-011 S-013 Build detection

@Suite("Genome builds")
struct BuildTests {
    @Test("Builds from contig lengths", arguments: [
        (GenomeBuild.grch37, ["1": 249_250_621, "X": 155_270_560, "Y": 59_373_566, "MT": 16_569]),
        (.grch38, ["1": 248_956_422, "X": 156_040_895, "Y": 57_227_415, "MT": 16_569]),
        (.t2t, ["1": 248_387_328, "X": 154_259_566, "Y": 62_460_029, "MT": 16_569]),
        (.ncbi36, ["1": 247_249_719, "X": 154_913_754]),
    ])
    func detects(build: GenomeBuild, lengths: [String: Int]) {
        let ensembl = BuildDetector.identify(contigs(lengths, chr: false))
        #expect(ensembl.build == build)
        #expect(ensembl.naming == .ensembl)
        #expect(BuildDetector.identify(contigs(lengths, chr: true)).naming == .ucsc)
    }

    @Test func tellsHg19FromGRCh37() {
        var hg19 = contigs(["1": 249_250_621, "X": 155_270_560], chr: true)
        hg19.append(Contig(name: "chrM", length: 16_571))
        #expect(BuildDetector.identify(hg19).isHg19)
        var b37 = contigs(["1": 249_250_621, "X": 155_270_560, "MT": 16_569], chr: false)
        b37.append(Contig(name: "hs37d5", length: 35_477_943))
        let identity = BuildDetector.identify(b37)
        #expect(!identity.isHg19)
        #expect(identity.extras.contains("hs37d5 decoy"))
    }

    @Test func namesExtras() {
        let list = contigs(["1": 248_956_422], chr: true) + [Contig(name: "chr1_KI270706v1_random", length: 1),
            Contig(name: "chr6_GL000250v2_alt", length: 1), Contig(name: "HLA-A*01:01:01:01", length: 1), Contig(name: "chrEBV", length: 1)]
        let identity = BuildDetector.identify(list)
        #expect(identity.extras == ["ALT contigs", "HLA contigs", "EBV"])
        #expect(identity.summary.hasPrefix("GRCh38 (hg38) · chr1 names"))
    }
}

// MARK: S-011 S-012 Forensics

@Suite("Header forensics")
struct ForensicsTests {
    let header = """
        @HD\tVN:1.6\tSO:coordinate
        @SQ\tSN:chr1\tLN:248956422\tM5:6aef897c3d6ff0c78aff06ac189178dd\tUR:file:/data/GRCh38_full_analysis_set_plus_decoy_hla.fa
        @SQ\tSN:chrX\tLN:156040895
        @SQ\tSN:chrY\tLN:57227415
        @SQ\tSN:chr6_GL000250v2_alt\tLN:4672374
        @RG\tID:HFLWCDSXX.1\tSM:NA12878\tLB:lib1\tPL:ILLUMINA\tPU:HFLWCDSXX.1.NA12878\tCN:BGI
        @RG\tID:HFLWCDSXX.2\tSM:NA12878\tLB:lib1\tPL:ILLUMINA
        @PG\tID:bwa\tPN:bwa\tVN:0.7.17-r1188\tCL:bwa mem -t 32 -K 100000000 -Y /ref/GRCh38.fa r1.fq.gz r2.fq.gz
        @PG\tID:samtools\tPN:samtools\tPP:MarkDuplicates\tVN:1.21\tCL:samtools view -b
        @PG\tID:MarkDuplicates\tPN:MarkDuplicates\tPP:bwa\tVN:2.27.4\tCL:MarkDuplicates INPUT=x.bam
        @CO\tAligned for the 1000 Genomes high-coverage set
        """

    @Test func readsTheHeader() {
        let f = SAMHeaderParser.forensics(header: header)
        #expect(f.sortOrder == "coordinate")
        #expect(f.isCoordinateSorted)
        #expect(f.identity.build == .grch38)
        #expect(f.identity.extras.contains("ALT contigs"))
        #expect(f.samples == ["NA12878"])
        #expect(f.readGroups.count == 2)
        #expect(f.readGroups[0].center == "BGI")
        #expect(f.hasMD5)
        #expect(f.referencePath == "/data/GRCh38_full_analysis_set_plus_decoy_hla.fa")
        #expect(f.comments == ["Aligned for the 1000 Genomes high-coverage set"])
    }

    @Test func ordersAndClassifiesPrograms() {
        let f = SAMHeaderParser.forensics(header: header)
        #expect(f.programs.map(\.id) == ["bwa", "MarkDuplicates", "samtools"])
        #expect(f.aligner?.label == "BWA-MEM 0.7.17-r1188")
        #expect(f.duplicatesMarked)
        #expect(f.programs[1].label == "Picard MarkDuplicates 2.27.4")
    }

    @Test func referenceFromCommandLineWhenNoUR() {
        let text = "@HD\tVN:1.6\tSO:unsorted\n@SQ\tSN:1\tLN:249250621\n@PG\tID:minimap2\tPN:minimap2\tVN:2.26\tCL:minimap2 -ax sr /refs/hs37d5.fa.gz a.fq b.fq"
        let f = SAMHeaderParser.forensics(header: text)
        #expect(f.referencePath == "/refs/hs37d5.fa.gz")
        #expect(f.aligner?.label == "minimap2 2.26")
        #expect(!f.isCoordinateSorted)
        #expect(f.identity.build == .grch37)
    }

    @Test("Instruments from read names", arguments: [
        ("A00123:8:HFLWCDSXX:1:1101:10000:1000 1:N:0:ACGT", "Illumina", "NovaSeq 6000", "HFLWCDSXX", "1"),
        ("LH00456:12:22ABCDLT3:4:1101:1:1", "Illumina", "NovaSeq X", "22ABCDLT3", "4"),
        ("E00512:301:HGYJLCCXY:7:2207:9:9", "Illumina", "HiSeq X", "HGYJLCCXY", "7"),
        ("NB501234:55:HXXXXBGXB:2:11101:1:1", "Illumina", "NextSeq 500/550", "HXXXXBGXB", "2"),
        ("V300012345L2C001R0010000123/1", "MGI", "DNBSEQ-G400", "V300012345", "2"),
        ("E100001234L1C001R0010000001", "MGI", "DNBSEQ-T7", "E100001234", "1"),
        // GeneMind SURFSeq (Genopoisk), as sequenced and as a pipeline renamed it (the flow cell first).
        ("AE01000000001:9:4P261111001US200001S2:L00:R005C024:0121:4416", "GeneMind", "SURFSeq 5000", "4P261111001US200001S2", "00"),
        ("4P261111002US200002D2:9:strelka:L00:R018C035:0233:2328", "GeneMind", "SURFSeq 5000", "4P261111002US200002D2", "00"),
        ("AE01-000000002:9:4P261111003US200003A2:L03:R001C003:0000:0132 1:N:0:TAACCTGC+AGTGGTAG", "GeneMind", "SURFSeq 5000", "4P261111003US200003A2", "03"),
    ])
    func instruments(name: String, vendor: String, model: String, flowcell: String, lane: String) {
        let instrument = InstrumentDetector.detect(readName: name)
        #expect(instrument?.vendor == vendor)
        #expect(instrument?.model == model)
        #expect(instrument?.flowcell == flowcell)
        #expect(instrument?.lane == lane)
    }

    @Test func surfSeqMachineAndPlatform() {
        #expect(InstrumentDetector.detect(readName: "AE01000000001:9:4P261111001US200001S2:L00:R005C024:0121:4416")?.instrumentID == "AE01000000001")
        #expect(InstrumentDetector.detect(readName: "4P261111002US200002D2:9:strelka:L00:R018C035:0233:2328")?.instrumentID == nil)
        // The SAM specification has no PL for GeneMind: none is written, never ILLUMINA.
        #expect(Pipelines.platformTag("GeneMind") == "")
        #expect(KitCard.lab(forKitID: "GS123456") == "Genopoisk")
        // Strelka is a Y capture, like Big Y-700: never a low-pass genome.
        #expect(KitCard.yCaptureTest(lab: "Genopoisk") == "Y capture · Strelka")
        #expect(KitCard.yCaptureTest(lab: "Nebula") == "Y capture")
        var card = KitCard()
        card.add(.testType, KitCard.yCaptureTest(lab: "Genopoisk"), source: "test")
        #expect(card.isYCapture && card.isYTest && !card.isCapture)
    }

    @Test func sraNames() {
        #expect(InstrumentDetector.detect(readName: "SRR622461.1 HWI-ST1234:8:1101:1:1 length=101")?.vendor == "SRA archive")
    }

    @Test func fastqHeaders() throws {
        let text = """
            @A00123:8:HFLWCDSXX:2:1101:10000:1000 1:N:0:ATCACGTT+GCTAGCAA
            ACGTACGTAC
            +
            FFFFF:FF,F
            @A00123:8:HFLWCDSXX:3:1101:10001:1000 1:N:0:ATCACGTT+GCTAGCAA
            ACGTACGTACGT
            +
            FFFFFFFFFFFF
            """
        let f = try #require(FASTQParser.forensics(text))
        #expect(f.quality == .phred33)
        #expect(f.indexSequence == "ATCACGTT+GCTAGCAA")
        #expect(f.mate == 1)
        #expect(f.lanes == ["2", "3"])
        #expect(f.reads.lengthText == "10–12 bp")
        #expect(f.reads.instrument?.model == "NovaSeq 6000")
        #expect(f.problems.isEmpty)
    }

    @Test func phred64AndOldNames() throws {
        let text = "@HWUSI-EAS100R:6:73:941:1973#0/1\nACGT\n+\nhhhb\n"
        let f = try #require(FASTQParser.forensics(text))
        #expect(f.quality == .phred64)
        #expect(f.mate == 1)
        #expect(f.reads.instrument?.vendor == "Illumina")
    }

    @Test func binnedNovaSeqQualitiesArePhred33() throws {
        #expect(try #require(FASTQParser.forensics("@r 1:N:0:A\nACGT\n+\nFFFF\n")).quality == .phred33)
    }

    @Test func notFASTQ() {
        #expect(FASTQParser.forensics(">chr1\nACGT\n") == nil)
    }
}

// MARK: S-010 Inputs

@Suite("Input scanner")
struct InputTests {
    @Test func pairsByName() {
        let files = [
            "/r/HG002_L001_R1_001.fastq.gz", "/r/HG002_L001_R2_001.fastq.gz",
            "/r/HG002_L002_R1_001.fastq.gz", "/r/HG002_L002_R2_001.fastq.gz",
            "/r/SRR1_1.fq.gz", "/r/SRR1_2.fq.gz", "/r/x.1.fastq", "/r/x.2.fastq",
            "/r/lonely.fastq.gz", "/r/sample.bam", "/r/sample.bam.bai", "/r/old.cram", "/r/new.fastq.ora",
        ].map { URL(fileURLWithPath: $0) }
        let inputs = InputScanner.classify(files)
        let pairs = inputs.filter { $0.kind == .fastqPair }
        #expect(pairs.map(\.name) == ["HG002_L001_001", "HG002_L002_001", "SRR1", "x"])
        #expect(pairs[0].lane == "1")
        #expect(pairs[0].files[0].lastPathComponent == "HG002_L001_R1_001.fastq.gz")
        #expect(inputs.filter { $0.kind == .fastqSingle }.map(\.name) == ["lonely.fastq.gz"])
        #expect(inputs.filter { $0.kind == .bam }.count == 1)
        #expect(inputs.contains { $0.kind == .cram })
        #expect(inputs.contains { $0.kind == .ora })
    }
}

// MARK: S-013 S-014 Reference Guardian

@Suite("Reference Guardian")
struct GuardianTests {
    func reference(_ build: [String: Int], chr: Bool, fai: Bool = true, bwa: Bool = true) -> ReferenceStatus {
        let list = contigs(build, chr: chr)
        return ReferenceStatus(fasta: URL(fileURLWithPath: "/ref/genome.fa"), compression: .none, contigs: list,
                               identity: BuildDetector.identify(list), hasFAI: fai, hasMem4Index: bwa, hasDict: false)
    }

    func bam(_ build: [String: Int], chr: Bool) -> BAMForensics {
        let lines = ["@HD\tVN:1.6\tSO:coordinate"] + contigs(build, chr: chr).map { "@SQ\tSN:\($0.name)\tLN:\($0.length)" }
        return SAMHeaderParser.forensics(header: lines.joined(separator: "\n"))
    }

    let b37 = ["1": 249_250_621, "X": 155_270_560, "Y": 59_373_566]
    let b38 = ["1": 248_956_422, "X": 156_040_895, "Y": 57_227_415]

    @Test func blocksDifferentBuilds() {
        let findings = ReferenceGuardian.compare(input: bam(b37, chr: false), reference: reference(b38, chr: false), for: .export)
        #expect(ReferenceGuardian.worst(findings) == .blocking)
        let block = findings.first { $0.level == .blocking }
        #expect(block?.title == "Different genome builds")
        #expect(block?.detail.contains("GRCh37") == true && block?.detail.contains("GRCh38") == true)
    }

    @Test func namingBlocksExportButNotPrepare() {
        let export = ReferenceGuardian.compare(input: bam(b38, chr: true), reference: reference(b38, chr: false), for: .export)
        #expect(export.contains { $0.title == "Contig names differ" && $0.level == .blocking })
        let prepare = ReferenceGuardian.compare(input: bam(b38, chr: true), reference: reference(b38, chr: false), for: .prepare)
        #expect(ReferenceGuardian.worst(prepare) < .blocking)
    }

    @Test func matchingPasses() {
        let findings = ReferenceGuardian.compare(input: bam(b38, chr: true), reference: reference(b38, chr: true), for: .export)
        #expect(ReferenceGuardian.worst(findings) == .ok)
    }

    /// A full GRCh38 with ALT contigs beside the no-ALT set: bigger, listed first, but minibwa can't take it.
    @Test func picksTheReferenceTheAlignerCanUse() throws {
        let folder = temporaryFolder()
        func status(_ name: String, alt: Bool, bwa: Bool = false) -> ReferenceStatus {
            let list = contigs(b38, chr: true) + (alt ? [Contig(name: "chr1_KI270762v1_alt", length: 354_444)] : [])
            return ReferenceStatus(fasta: folder.appending(path: name), compression: .none, contigs: list,
                                   identity: BuildDetector.identify(list), hasFAI: true, hasMem4Index: bwa, hasDict: false)
        }
        let full = status("GRCh38_full_analysis_set.fa", alt: true, bwa: true)
        let noALT = status("GCA_000001405.15_GRCh38_no_alt_analysis_set.fna", alt: false)
        #expect(ReferenceGuardian.reference(for: .grch38, among: [full, noALT])?.fasta == noALT.fasta)
        #expect(ReferenceGuardian.reference(for: .grch38, among: [full, noALT], engine: .minibwa)?.fasta == noALT.fasta)
        // GenACGT's own GRCh38 before another with its index ready (30 November 2026: one reference for a kit's BAM and its
        // CRAM); its index is downloaded or built. bwa-mem4 too, though it could take the ALT set.
        #expect(ReferenceGuardian.reference(for: .grch38, among: [noALT, full], engine: .bwaMem)?.fasta == noALT.fasta)
        let copy = status("hg38.fa", alt: false)
        for suffix in [".mbw", ".l2b"] { try Data().write(to: URL(fileURLWithPath: copy.fasta.path + suffix)) }
        #expect(ReferenceGuardian.reference(for: .grch38, among: [noALT, copy])?.fasta == noALT.fasta)
        // Without GenACGT's own: minibwa's index ready on one of two other copies wins, though it is listed second.
        let plain = status("GRCh38.fa", alt: false)
        #expect(ReferenceGuardian.reference(for: .grch38, among: [plain, copy])?.fasta == copy.fasta)
        // Equals keep the folder's order (largest first).
        #expect(ReferenceGuardian.reference(for: .grch38, among: [noALT, status("other.fa", alt: false)])?.fasta == noALT.fasta)
    }

    @Test func missingIndexesAreFixable() {
        let findings = ReferenceGuardian.check(reference: reference(b38, chr: true, fai: false, bwa: false), for: .align)
        #expect(findings.filter { $0.level == .fixable }.map(\.title) == ["No FASTA index (.fai)", "No minibwa index"])
        #expect(ReferenceGuardian.check(reference: nil, for: .align).first?.level == .blocking)
        #expect(ReferenceGuardian.check(reference: nil, for: .prepare).isEmpty)
    }

    @Test func detectsGzipAndBgzip() throws {
        let folder = temporaryFolder()
        let plain = folder.appending(path: "a.fa")
        try ">chr1\nACGT\n".write(to: plain, atomically: true, encoding: .utf8)
        #expect(ReferenceGuardian.compression(of: plain) == .none)
        let gz = folder.appending(path: "a.fa.gz")
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-k", plain.path]
        try gzip.run()
        gzip.waitUntilExit()
        #expect(ReferenceGuardian.compression(of: gz) == .gzip)
        #expect(ReferenceGuardian.check(reference: ReferenceGuardian.inspect(fasta: gz), for: .export).first?.level == .blocking)
        // A bgzip header: 1f 8b 08 04 … with "BC" extra subfield.
        let bgzf = folder.appending(path: "b.fa.gz")
        try Data([0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0, 0xFF, 6, 0, 0x42, 0x43, 2, 0, 0, 0]).write(to: bgzf)
        #expect(ReferenceGuardian.compression(of: bgzf) == .bgzip)
        // Headers read without an index.
        let status = ReferenceGuardian.inspect(fasta: plain)
        #expect(status.contigs == [Contig(name: "chr1", length: 4)])
        #expect(!status.hasFAI)
    }

    @Test func manifestBuildCheck() {
        let identity = BuildDetector.identify(contigs(b38, chr: true))
        #expect(ReferenceGuardian.worst(ReferenceGuardian.compare(manifestBuild: .grch37, input: identity)) == .blocking)
        #expect(ReferenceGuardian.worst(ReferenceGuardian.compare(manifestBuild: .grch38, input: identity)) == .ok)
        #expect(ReferenceGuardian.worst(ReferenceGuardian.compare(manifestBuild: nil, input: identity)) == .note)
    }
}

// MARK: S-019 Microarray export

@Suite("Microarray export")
struct ExportTests {
    @Test func parsesManifests() {
        let text = """
            # build=GRCh38
            # output_build=GRCh37
            track name=snps
            chr1\t69868\t69869\trs548049170\t1\t69869
            chrX\t2781479\t2781480\trs1\tX\t2699520
            chr1\t100\t105\tnot_a_snp
            chrM\t72\t73\ti4000757
            """
        let manifest = MicroarrayManifest.parse(text)
        #expect(manifest.build == .grch38)
        #expect(manifest.outputBuild == .grch37)
        #expect(manifest.hasOutputPositions)
        #expect(manifest.skippedLines == 1)
        #expect(manifest.sites.count == 3)
        #expect(manifest.sites[1].position == 2_781_480)
        #expect(manifest.sites[1].outputPosition == 2_699_520)
        #expect(manifest.sites[2].outputChrom == "MT")
        #expect(MicroarrayManifest.parse("1\t0\t1\trs1", fileName: "gsa_hg19.bed").build == .grch37)
    }

    @Test("Genotypes", arguments: [
        ("A", "G", "0/1", 30, "AG"), ("G", "A", "0/1", 30, "AG"), ("C", ".", "0/0", 30, "CC"),
        ("C", "T", "1/1", 30, "TT"), ("C", "T", "1", 10, "T"), ("C", "T", "0", 10, "C"),
        ("A", "G", "./.", 30, "--"), ("A", "AT", "0/1", 30, "--"), ("A", "G", "0/1", 3, "--"),
        ("A", "G,T", "1|2", 20, "GT"),
    ])
    func genotypes(ref: String, alt: String, gt: String, depth: Int, expected: String) {
        #expect(MicroarrayExport.genotype(ref: ref, alt: alt, gt: gt, depth: depth) == expected)
    }

    @Test func estimatesSex() throws {
        let male = "chr1\t1000000\t300000\t0\nchr2\t1000000\t300000\t0\nchrX\t1000000\t150000\t0\nchrY\t500000\t40000\t0\n"
        let estimate = try #require(SexEstimate.estimate(idxstats: male))
        #expect(estimate.sex == .male)
        #expect(abs(estimate.xRatio - 0.5) < 0.01)
        let female = "1\t1000000\t300000\t0\nX\t1000000\t300000\t0\nY\t500000\t1000\t0\n"
        #expect(SexEstimate.estimate(idxstats: female)?.sex == .female)
        #expect(SexEstimate.estimate(idxstats: "chr1\t10\t0\t0\n") == nil)
        // A woman on GRCh38 whose Y reads 0.09 of the autosomes (mismapped reads): two X's tell.
        let woman38 = "chr1\t1000000\t300000\t0\nchrX\t1000000\t300000\t0\nchrY\t1000000\t27000\t0\n"
        #expect(SexEstimate.estimate(idxstats: woman38)?.sex == .female)
        // Y cut out (not one read): X alone tells, two X's a woman, one a man, in between nothing.
        #expect(SexEstimate.estimate(idxstats: "1\t1000000\t300000\t0\nX\t1000000\t306000\t0\nY\t59373566\t0\t0\n")?.sex == .female)
        #expect(SexEstimate.estimate(idxstats: "1\t1000000\t300000\t0\nX\t1000000\t159000\t0\nY\t59373566\t0\t0\n")?.sex == .male)
        #expect(SexEstimate.estimate(idxstats: "1\t1000000\t300000\t0\nX\t1000000\t220000\t0\nY\t59373566\t0\t0\n") == nil)
        // Between a man and a woman: Y at 0.1 (a woman's mismapped reads, or a weak man's) with X at 0.72. Neither is said.
        let between = "1\t1000000\t300000\t0\nX\t1000000\t216000\t0\nY\t1000000\t30000\t0\n"
        #expect(SexEstimate.estimate(idxstats: between) == nil)
        #expect(SexEstimate.isUnclear(idxstats: between))
        // A man's X (0.5) with the same weak Y is a man; the woman on GRCh38 above (X 1.0) a woman: neither is unclear.
        #expect(SexEstimate.estimate(idxstats: "1\t1000000\t300000\t0\nX\t1000000\t150000\t0\nY\t1000000\t30000\t0\n")?.sex == .male)
        #expect(!SexEstimate.isUnclear(idxstats: woman38) && !SexEstimate.isUnclear(idxstats: male))
    }

    /// A file's statistics give the sex from their counts (no idxstats text written and parsed again at every redraw of the
    /// kit's page): the same as idxstats' lines, and the chromosomes in karyotype order.
    @Test func statisticsGiveTheSexTheirIdxstatsGives() {
        for text in ["chr2\t1000000\t300000\t0\nchr1\t1000000\t300000\t0\nchrY\t500000\t40000\t0\nchrX\t1000000\t150000\t0\nchrUn_x\t5000\t10\t0\n",
                     "1\t1000000\t300000\t0\nX\t1000000\t216000\t0\nY\t1000000\t30000\t0\nMT\t16569\t9000\t0\n",
                     "1\t1000000\t300000\t0\nX\t1000000\t306000\t0\nY\t59373566\t0\t0\n"] {
            let stats = AlignmentStats(contigs: AlignmentStats.parse(idxstats: text).contigs)
            #expect(stats.sex == SexEstimate.estimate(idxstats: text))
            #expect(stats.sexIsUnclear == (stats.coversGenome && SexEstimate.isUnclear(idxstats: text)))
        }
        let stats = AlignmentStats(contigs: AlignmentStats.parse(idxstats: "chrM\t16569\t1\t0\nchrY\t1\t1\t0\nchr10\t1\t1\t0\nchr2\t1\t1\t0\nchrUn\t1\t1\t0\nchrX\t1\t1\t0\n").contigs)
        #expect(stats.primary.map(\.name) == ["chr2", "chr10", "chrX", "chrY", "chrM"])
    }

    @Test func ploidyFollowsNamesAndBuild() {
        let named = [Contig(name: "chrX", length: 156_040_895), Contig(name: "chrY", length: 57_227_415), Contig(name: "chrM", length: 16_569)]
        let text = MicroarrayExport.ploidyFile(build: .grch38, contigs: named)
        #expect(text.contains("chrX\t2781480\t155701381\tM\t1"))
        #expect(text.contains("chrY\t1\t57227415\tF\t0"))
        #expect(text.contains("chrM\t1\t16569\tF\t1"))
        #expect(text.hasSuffix("*\t*\t*\tF\t2\n"))
    }

    @Test func regionsRenameSortAndChunk() {
        let manifest = MicroarrayManifest.parse("2\t9\t10\trsB\n1\t19\t20\trsA2\n1\t9\t10\trsA1\nMT\t4\t5\trsM\n22\t0\t1\trsGone\n")
        let bamContigs = [Contig(name: "chr1", length: 100), Contig(name: "chr2", length: 100), Contig(name: "chrM", length: 100)]
        let regions = MicroarrayExport.regions(for: manifest, contigs: bamContigs)
        #expect(regions.map { "\($0.contig):\($0.position)" } == ["chr1:10", "chr1:20", "chr2:10", "chrM:5"])
        #expect(MicroarrayExport.chunks(regions, count: 3).map(\.count) == [2, 2])
    }

    @Test func rendersTwentyThreeAndMe() {
        let manifest = MicroarrayManifest.parse("# build=GRCh37\nX\t9\t10\trsX\n1\t19\t20\trsB\n1\t9\t10\trsA\nY\t4\t5\trsY\n")
        let calls = ["1:10": "AG", "X:10": "T", "Y:5": "C"]
        let (text, summary) = MicroarrayExport.render(manifest: manifest, calls: calls, sex: .female, format: .twentyThreeAndMeV5, source: "test")
        let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") }
        #expect(rows == ["rsA\t1\t10\tAG", "rsB\t1\t20\t--", "rsX\tX\t10\tT", "rsY\tY\t5\t--"])
        #expect(text.contains("# rsid\tchromosome\tposition\tgenotype"))
        #expect(text.contains("build 37"))
        #expect(summary.called == 2)
        #expect(summary.heterozygous == 1)
    }
}

// MARK: Vault v2

@Suite("Run history")
struct RunHistoryTests {
    @Test func storesRunsAndMarksInterrupted() throws {
        let vault = try SessionVault(url: temporaryFolder().appending(path: "v.sqlite"))
        let session = try vault.createSession(name: "S")
        let run = RunRecord(sessionID: session.id, kind: .align, title: "Align S", outputs: ["/r/S.bam"], logPath: "/r/logs/a.log")
        try vault.addRun(run)
        let done = RunRecord(sessionID: session.id, kind: .export, title: "Export", startedAt: .now.addingTimeInterval(10))
        try vault.addRun(done)
        try vault.finishRun(done.id, status: .succeeded, message: "ok")
        #expect(try vault.markInterruptedRuns() == 1)
        let runs = try vault.runs(for: session.id)
        #expect(runs.map(\.status) == [.succeeded, .interrupted])
        #expect(runs[1].outputs == ["/r/S.bam"])
        #expect(runs[0].finishedAt != nil)
        try vault.delete(session.id)
        #expect(try vault.runs(for: session.id).isEmpty)
    }
}

// MARK: S-015 S-016 S-017 S-019 End to end with the bundled tools

/// The repo's BundledResources (filled by scripts/bundle_binaries.sh), or nil.
private func bundledTools() -> ToolSet? {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let folder = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
    let tools = BinaryCatalog.scan(folder)
    return try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools)).get()
}

@Suite struct FailureWordsTests {
    /// A CRAM read with its genome in the Trash: the reader says why, the next tool in the pipe only that it got nothing.
    /// The run's message says the reader's line, which `RunFailure` explains (M1, 25 November 2026).
    @Test func theLineThatSaysWhyWins() async throws {
        let folder = temporaryFolder()
        let sh = URL(fileURLWithPath: "/bin/sh")
        let reader = ToolCommand(sh, ["-c", "echo '[E::refs_load_fai] Failed to open reference file /ref/chm13v2.0.fa' >&2; exit 1"])
        let next = ToolCommand(sh, ["-c", "cat > /dev/null; echo 'Failed to read header for \"-\"' >&2; exit 1"])
        let plan = PipelinePlan(kind: .prepare, title: "fastq", steps: [.run("pipe", reader, next)],
                                outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        guard case .failed(let message) = await PipelineRunner(plan: plan).run() else { Issue.record("expected failure"); return }
        #expect(message.contains("Failed to open reference file"))
        #expect(RunFailure.explain(message)?.what.contains("reference genome") == true)
    }

    /// The run's folder deleted under it (the M1's kit folder, 27 November 2026): the next tool is not started in a folder
    /// that is gone, and the run ends as stopped, saying so, not as a tool that "could not start" (which said Reinstall).
    @Test func aRunWhoseFolderWentStopsSayingSo() async throws {
        let folder = temporaryFolder().appending(path: "kit", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = temporaryFolder().appending(path: "log.txt")
        let plan = PipelinePlan(kind: .prepare, title: "gone", steps: [
            PipelineStep("Delete the kit's folder", .task { _ in try FileManager.default.removeItem(at: folder) }, weight: 0),
            .run("echo", ToolCommand(URL(fileURLWithPath: "/bin/echo"), ["never"])),
        ], outputs: [], environment: [:], workingDirectory: folder, logURL: log)
        guard case .stopped(let message) = await PipelineRunner(plan: plan).run() else { Issue.record("expected stopped"); return }
        #expect(message.contains("run's folder is gone") && message.contains(folder.path))
        #expect(RunFailure.explain(message)?.what.contains("folder this run worked in is gone") == true)
        #expect(!message.contains("Reinstall"))
    }

    /// GenACGT stopping a run for a reason of its own (`stop(because:)`, the watchdog of its folders) ends a long tool at once,
    /// and the run says the reason, not "Cancelled".
    @Test func aRunStoppedForAReasonSaysIt() async throws {
        let folder = temporaryFolder()
        let plan = PipelinePlan(kind: .prepare, title: "slow", steps: [.run("sleep", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["30"]))],
                                outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        let runner = PipelineRunner(plan: plan)
        let started = Date.now
        async let outcome = runner.run()
        try await Task.sleep(for: .milliseconds(300))
        await runner.stop(because: "The run's folder is gone: /Volumes/X/kit.")
        #expect(await outcome == .stopped("The run's folder is gone: /Volumes/X/kit."))
        // Well before the tool's own 30 s; beside the whole suite on an M1 the stop itself took over 10 (23 December 2026).
        #expect(Date.now.timeIntervalSince(started) < 25)
    }
}

/// The engine on macOS's own tools (echo, sort, sleep, cat, false): they need no BundledResources, so these run on
/// GitHub's macOS image too, where the suite below skips itself.
@Suite("Pipeline engine")
struct PipelineEngineTests {
    @Test func engineRunsPipesPausesAndCancels() async throws {
        let folder = temporaryFolder()
        let out = folder.appending(path: "out.txt")
        let plan = PipelinePlan(kind: .prepare, title: "pipes", steps: [
            .run("pipe", ToolCommand(URL(fileURLWithPath: "/bin/echo"), ["b\na\nc"]), ToolCommand(URL(fileURLWithPath: "/usr/bin/sort"), []), stdout: out),
        ], outputs: [], environment: ProcessInfo.processInfo.environment, workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        #expect(await PipelineRunner(plan: plan).run() == .succeeded)
        #expect(try String(contentsOf: out, encoding: .utf8) == "a\nb\nc\n")

        let failing = PipelinePlan(kind: .prepare, title: "fail", steps: [.run("false", ToolCommand(URL(fileURLWithPath: "/usr/bin/false"), []))],
                                   outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log2.txt"))
        if case .failed(let message) = await PipelineRunner(plan: failing).run() {
            #expect(message.contains("false stopped with code 1"))
        } else {
            Issue.record("expected failure")
        }

        let slow = PipelinePlan(kind: .prepare, title: "slow", steps: [.run("sleep", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["30"]))],
                                outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log3.txt"))
        let runner = PipelineRunner(plan: slow)
        let started = Date.now
        async let outcome = runner.run()
        try await Task.sleep(for: .milliseconds(300))
        await runner.pause()
        #expect(await runner.paused)
        await runner.resume()
        await runner.cancel()
        #expect(await outcome == .cancelled)
        #expect(Date.now.timeIntervalSince(started) < 10)
    }

    /// Pieces side by side: the next starts as soon as any one ends, not when the oldest does (a slow first piece once held
    /// every finished core behind it idle).
    @Test func aSlowFirstPieceDoesNotHoldTheOthersBack() async throws {
        let folder = temporaryFolder()
        let sleep = URL(fileURLWithPath: "/bin/sleep")
        let chains = [CommandChain([ToolCommand(sleep, ["4"])])] + (0..<8).map { _ in CommandChain([ToolCommand(sleep, ["0.3"])]) }
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        let plan = PipelinePlan(kind: .prepare, title: "pieces", steps: [
            PipelineStep("pieces", .task { context in
                try await context.run(chains, parallel: 2, onPieces: { pieces in
                    order.withLock { $0 += pieces.done.subtracting($0).sorted() }
                    #expect(pieces.running.count <= 2 && pieces.running.isDisjoint(with: pieces.done))
                })
            }),
        ], outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        let started = Date.now
        #expect(await PipelineRunner(plan: plan).run() == .succeeded)
        // In order: 4 s, then the short ones one after another (6.4 s). Any order: the eight (2.4 s) beside the slow one (4 s).
        // The order below says it exactly (in order, the slow piece would end first); the time only has to be under the
        // in-order time, since starting nine processes while the other tests load every core took 1.5 s more (6 December 2026).
        // 13 December 2026: under the new engine tests' load nine processes took longer still; the order is the check, the
        // time only catches a runner that waits for good.
        #expect(Date.now.timeIntervalSince(started) < 10)
        let ended = order.withLock { $0 }
        #expect(ended.count == 9 && ended.last == 0)
    }

    /// A tool ended by a signal GenACGT did not send (Activity Monitor's Quit, `kill`) stops the run; it has not failed.
    @Test func aSignalFromOutsideStopsTheRunWithoutAFailure() async throws {
        let folder = temporaryFolder()
        let plan = PipelinePlan(kind: .prepare, title: "killed", steps: [
            .run("sleep | cat", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["30"]), ToolCommand(URL(fileURLWithPath: "/bin/cat"), [])),
        ], outputs: [], environment: [:], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        let runner = PipelineRunner(plan: plan)
        async let outcome = runner.run()
        // Both tools started (under the other tests' load that can take more than 400 ms), then signalled.
        var pids: [Int32] = []
        let start = ContinuousClock.now
        repeat {
            try await Task.sleep(for: .milliseconds(100))
            pids = await runner.runningPIDs
        } while pids.count < 2 && ContinuousClock.now - start < .seconds(10)
        for pid in pids { kill(pid, SIGTERM) }
        if case .stopped(let message) = await outcome {
            #expect(message.contains("signal 15") && message.contains("Nothing failed"))
        } else {
            Issue.record("expected a stop, got \(await outcome)")
        }
    }
}

@Suite("Pipelines end to end", .enabled(if: bundledTools() != nil, "Run scripts/bundle_binaries.sh first"))
struct EndToEndTests {
    /// A gzipped pair whose R2 is shuffled: Fix Pair writes a pair in step with every read kept.
    @Test func fixesAPairOutOfStep() async throws {
        let tools = try #require(bundledTools())
        let folder = temporaryFolder()
        let reads = folder.appending(path: "reads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reads, withIntermediateDirectories: true)
        func record(_ n: Int, _ mate: Int) -> String {
            let seq = String((0..<20).map { i in Array("ACGT")[(n * 7 + i * (mate + 1)) % 4] })
            return "@A00910:286:HL22FDSX7:4:1:\(n):1/\(mate)\n\(seq)\n+\n\(String(repeating: "F", count: 20))\n"
        }
        let order = Array(0..<200)
        let r1 = order.map { record($0, 1) }.joined(), r2 = order.shuffled().map { record($0, 2) }.joined()
        for (name, text) in [("K-R1.fastq", r1), ("K-R2.fastq", r2)] {
            let url = reads.appending(path: name)
            try text.write(to: url, atomically: true, encoding: .utf8)
            _ = try runTool(URL(fileURLWithPath: "/usr/bin/gzip"), [url.path], environment: [:])
        }
        let pair = try #require(InputScanner.scan(reads).first)
        #expect(pair.kind == .fastqPair)
        #expect(FASTQPairCheck.problems(r1: pair.files[0], r2: pair.files[1], r1Text: r1, r2Text: r2).first?.contains(FASTQPairCheck.outOfStep) == true)
        let folders = RunFolders(results: folder.appending(path: "results", directoryHint: .isDirectory), scratch: folder.appending(path: "scratch", directoryHint: .isDirectory))
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = Pipelines.repairPair(pair, card: KitCard(), kit: KitIdentity(lab: "Dante", kitID: "GFX0000001"), coverage: nil,
                                        folders: folders, plan: ResourcePlanner.plan(profile: profile), tools: tools)
        #expect(await PipelineRunner(plan: plan).run() == .succeeded, "log: \(plan.logURL.path)")
        let made = try #require(ProducedArtifact.read(log: plan.logURL).first)
        #expect(made.stage == .fastq)
        let new1 = URL(fileURLWithPath: made.path), new2 = URL(fileURLWithPath: made.companions[0])
        let t1 = ForensicsReader.head(of: new1, bytes: 1 << 20), t2 = ForensicsReader.head(of: new2, bytes: 1 << 20)
        #expect(FASTQPairCheck.problems(r1: new1, r2: new2, r1Text: t1, r2Text: t2).isEmpty)
        #expect(t1.split(separator: "\n").count == 800 && t2.split(separator: "\n").count == 800)
    }

    /// The lab's pair packed into an unaligned CRAM 3.1: kept only when each file unpacks to the same text (MD5).
    @Test func packsAFASTQPairWithoutLoss() async throws {
        let tools = try #require(bundledTools())
        let folder = temporaryFolder()
        func record(_ n: Int, _ mate: Int) -> String {
            let seq = String((0..<30).map { i in Array("ACGTN")[(n * 7 + i * (mate + 2)) % 5] })
            let qual = String((0..<30).map { i in Character(UnicodeScalar(35 + (n + i * mate) % 40)!) })
            return "@E250210018L1C001R00300\(String(format: "%06d", n))/\(mate)\n\(seq)\n+\n\(qual)\n"
        }
        let r1 = folder.appending(path: "K_1.fq"), r2 = folder.appending(path: "K_2.fq")
        try (0..<500).map { record($0, 1) }.joined().write(to: r1, atomically: true, encoding: .utf8)
        try (0..<500).map { record($0, 2) }.joined().write(to: r2, atomically: true, encoding: .utf8)
        for url in [r1, r2] { _ = try runTool(URL(fileURLWithPath: "/usr/bin/gzip"), [url.path], environment: [:]) }
        let gz1 = URL(fileURLWithPath: r1.path + ".gz"), gz2 = URL(fileURLWithPath: r2.path + ".gz")
        let folders = RunFolders(results: folder.appending(path: "results", directoryHint: .isDirectory), scratch: folder.appending(path: "scratch", directoryHint: .isDirectory))
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = Pipelines.packFASTQ(r1: gz1, r2: gz2, folders: folders, plan: ResourcePlanner.plan(profile: profile), tools: tools,
                                       discard: { try FileManager.default.removeItem(at: $0) })
        #expect(await PipelineRunner(plan: plan).run() == .succeeded, "log: \(plan.logURL.path)")
        let cram = folder.appending(path: "K_fastq.cram")
        #expect(FileManager.default.fileExists(atPath: cram.path))
        #expect(!FileManager.default.fileExists(atPath: gz1.path) && !FileManager.default.fileExists(atPath: gz2.path))
        let packed = try #require(Pipelines.packedFASTQ(cram))
        #expect(packed.r1 == "K_1.fq.gz" && packed.r2 == "K_2.fq.gz" && packed.r1MD5.count == 32)
        #expect(Pipelines.commonStem("ULMEDCB00001_1.fq.gz", "ULMEDCB00001_2.fq.gz") == "ULMEDCB00001")
        #expect(Pipelines.commonStem("GFX0000002_SA_L001_R1_001.fastq.gz", "GFX0000002_SA_L001_R2_001.fastq.gz") == "GFX0000002_SA_L001")
    }

    /// The lab's gVCF of the whole genome: its records at ClinVar's sites, through bcftools view -T, give the findings.
    @Test func readsClinVarSitesFromALabsGenomeVCF() async throws {
        let tools = try #require(bundledTools())
        let folder = temporaryFolder()
        let vcf = folder.appending(path: "K.snp-indel.genome.vcf")
        let header = "##fileformat=VCFv4.2\n##reference=GRCh38.p13\n##contig=<ID=1,length=248956422>\n##contig=<ID=2,length=242193529>\n"
            + "##FORMAT=<ID=GT,Number=1,Type=String,Description=\"Genotype\">\n##FORMAT=<ID=AD,Number=R,Type=Integer,Description=\"Depths\">\n"
            + "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tK\n"
        let body = "1\t100\t.\tA\t.\t50\tPASS\tEND=199\tGT:AD\t0/0:30\n1\t200\trs1\tG\tT\t60\tPASS\t.\tGT:AD\t0/1:14,16\n2\t47641560\t.\tA\tT\t60\tPASS\t.\tGT:AD\t1/1:0,31\n"
        try (header + body).write(to: vcf, atomically: true, encoding: .utf8)
        #expect(LabGenomeVCF.parseContigs(header).map(\.name) == ["1", "2"])
        let sites = [ClinVarSite(chrom: "1", position: 200, ref: "G", alt: "T", condition: "x", significance: "Pathogenic", stars: 2, variation: "1"),
                     ClinVarSite(chrom: "2", position: 47641560, ref: "A", alt: "T", condition: "Lynch syndrome", significance: "Pathogenic", stars: 3, variation: "2"),
                     ClinVarSite(chrom: "1", position: 150, ref: "C", alt: "A", condition: "y", significance: "Pathogenic", stars: 1, variation: "3")]
        let folders = RunFolders(results: folder.appending(path: "results", directoryHint: .isDirectory), scratch: folder.appending(path: "scratch", directoryHint: .isDirectory))
        let made = try Pipelines.healthReport(vcf: vcf, sites: sites, contigs: ["1", "2"], folders: folders, tools: tools)
        #expect(await PipelineRunner(plan: made.plan).run() == .succeeded, "log: \(made.plan.logURL.path)")
        let found = ClinVar.findings(calls: try String(contentsOf: made.calls, encoding: .utf8), sites: sites)
        #expect(found.findings.count == 2)
        #expect(found.findings.first { $0.site.variation == "2" }?.copies == 2)
        #expect(found.findings.first { $0.site.variation == "1" }?.copies == 1)
    }

    @Test(arguments: [ChromosomalSex.male, .female])
    func fullChain(sex: ChromosomalSex) async throws {
        let tools = try #require(bundledTools())
        let folder = temporaryFolder()
        let genome = try SyntheticGenome.write(to: folder, sex: sex)
        let results = folder.appending(path: "results", directoryHint: .isDirectory)
        let folders = RunFolders(results: results, scratch: folder.appending(path: "scratch", directoryHint: .isDirectory))
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let kit = KitIdentity(lab: "Dante Labs", kitID: "DN000001-\(sex.rawValue)")

        // FASTQ -> BAM-37 with bwa mem
        let inputs = InputScanner.scan(folder.appending(path: "reads"))
        #expect(inputs.map(\.kind) == [.fastqPair])
        let head = try String(contentsOf: genome.reads[0], encoding: .utf8).prefix(4000)
        let estimate = inputs[0].files.compactMap(FASTQSizer.estimateRecords).reduce(0, +)
        let lane = FASTQLane(input: inputs[0], forensics: FASTQParser.forensics(String(head)), estimatedReads: estimate)
        let reference = ReferenceGuardian.inspect(fasta: genome.reference)
        var card = KitCard.fromFASTQ([(inputs[0], lane.forensics, estimate)])
        card.add(.lab, kit.lab, source: "session")
        card.add(.kitID, kit.kitID, source: "session")
        let headerLines = [try #require(card.headerLine)]
        // Fast build: minibwa into an unsorted BAM (the aligning never sorts), then sort | markdup in one pipe, which writes the index.
        #expect(tools.minibwa != nil)
        let align = Pipelines.align(.init(source: .fastq([lane]), reference: reference, engine: .minibwa, markDuplicates: true,
                                          stage: .bam37, assembly: "GRCh37", kit: kit, headerLines: headerLines),
                                    folders: folders, plan: plan, sortPlan: plan, tools: tools)
        #expect(tools.bins != nil, "genacgt-bins is built beside the tests (swift test builds every target)")
        // Sorted in bins (`SortBins`) when genacgt-bins is built beside the tests; else the unsorted BAM.
        #expect(align.steps.contains { $0.title.hasSuffix("(unsorted BAM)") } == (tools.bins == nil))
        #expect(align.steps.contains { $0.title == "Sort and mark duplicates" })
        #expect(!align.steps.contains { $0.title == "Sort by position" || $0.title == "Mark duplicates" || $0.title == "Index" })
        #expect(align.steps.contains { $0.title.hasPrefix("Build the minibwa index") && $0.allowsSwap })
        #expect(await PipelineRunner(plan: align).run() == .succeeded, "log: \(align.logURL.path)")
        let made = ProducedArtifact.read(log: align.logURL)
        let bam37 = try #require(made.first)
        // The sort in bins and the sort before give the same records, flags and duplicates byte for byte.
        var unbinned = tools
        unbinned.bins = nil
        if tools.bins != nil {
            let before = Pipelines.align(.init(source: .fastq([lane]), reference: reference, engine: .minibwa, markDuplicates: true,
                                               stage: .bam37, assembly: "GRCh37", kit: kit, headerLines: headerLines),
                                         folders: RunFolders(results: folder.appending(path: "unbinned", directoryHint: .isDirectory), scratch: folders.scratch),
                                         plan: plan, sortPlan: plan, tools: unbinned)
            #expect(before.steps.contains { $0.title.hasSuffix("(unsorted BAM)") })
            #expect(await PipelineRunner(plan: before).run() == .succeeded, "log: \(before.logURL.path)")
            let beforeBAM = try #require(ProducedArtifact.read(log: before.logURL).first)
            let records = { (path: String) throws -> String in try runTool(tools.samtools, ["view", path], environment: tools.environment) }
            let binned = try records(bam37.path), plain = try records(beforeBAM.path)
            #expect(!binned.isEmpty && binned == plain, "the binned BAM's records are the unbinned one's")
        }
        #expect(bam37.stage == .bam37)
        let name = URL(fileURLWithPath: bam37.path).lastPathComponent
        #expect(name.hasPrefix("Dante-Labs_DN000001-\(sex.rawValue)_GRCh37_") && name.hasSuffix("x.bam"), "\(name)")
        #expect((25...40).contains(bam37.coverage ?? 0), "coverage \(bam37.coverage ?? 0)")
        #expect(bam37.companions.contains { $0.hasSuffix(".bam.bai") })
        #expect(!bam37.companions.contains { $0.hasSuffix(".flagstat.txt") || $0.hasSuffix(".markdup.txt") })
        let bam = URL(fileURLWithPath: bam37.path)
        let header = try runTool(tools.samtools, ["view", "-H", bam.path], environment: tools.environment)
        let forensics = SAMHeaderParser.forensics(header: header)
        #expect(forensics.isCoordinateSorted && forensics.duplicatesMarked)
        #expect(forensics.readGroups.first?.id == "HSYNTHXX.1")
        #expect(forensics.aligner?.label.hasPrefix("minibwa") == true, "\(forensics.aligner?.label ?? "none")")
        // The kit card travels in the BAM header.
        let carried = try #require(KitCard.fromHeader(comments: forensics.comments))
        #expect(carried[.lab] == "Dante Labs" && carried[.instrument] == "Illumina NovaSeq 6000" && carried[.flowcells] == "HSYNTHXX")
        #expect(KitCard.fromBAM(forensics, input: SequencingInput(kind: .bam, files: [bam37.url], name: "x", size: 0))[.kitID] == kit.kitID)

        // Known disease variants, read in pieces side by side: every planted variant on an autosome comes back with its copies.
        let planted = genome.sites.filter { Int($0.contig.replacingOccurrences(of: "chr", with: "")) != nil }
        let clinvarSites = planted.enumerated().map { i, site in
            ClinVarSite(chrom: site.contig.replacingOccurrences(of: "chr", with: ""), position: site.position, ref: String(site.ref), alt: String(site.alt),
                        condition: "c\(i)", significance: "Pathogenic", stars: 2, variation: "\(i)")
        }
        let health = try Pipelines.healthReport(bam, reference: genome.reference, sites: clinvarSites, contigs: forensics.contigs.map(\.name),
                                                folders: folders, tools: tools, threads: 4)
        #expect(await PipelineRunner(plan: health.plan).run() == .succeeded, "log: \(health.plan.logURL.path)")
        let found = ClinVar.findings(calls: try String(contentsOf: health.calls, encoding: .utf8), sites: clinvarSites)
        #expect(found.read == Set(clinvarSites.map { "\($0.chrom):\($0.position)" }).count)
        // bcftools' own calls, packed as the database keeps them, give the same findings.
        let keptReads = try #require(HealthReads.unpack(HealthReads.pack(HealthReads.parse(try String(contentsOf: health.calls, encoding: .utf8)))))
        let fromKept = ClinVar.findings(reads: keptReads.reads, sites: clinvarSites)
        #expect(fromKept.read == found.read && fromKept.findings == found.findings)
        for (i, site) in planted.enumerated() where site.altCopies > 0 {
            #expect(found.findings.first { $0.site.variation == "\(i)" }?.copies == site.altCopies, "\(site.contig):\(site.position)")
        }
        #expect(found.findings.count == planted.filter { $0.altCopies > 0 }.count)
        try? FileManager.default.removeItem(at: health.work)

        // The whole-genome VCF's pieces (`genomeRegions`, mpileup -r each): cut right before and right after every planted
        // variant, their calls concatenated are the calls of the contig read whole, none lost or doubled at a cut.
        let contig = try #require(planted.first?.contig)
        let length = try #require(forensics.contigs.first { $0.name == contig }?.length)
        func calls(_ regions: [String]) throws -> [String] {
            try regions.flatMap { region -> [String] in
                let vcf = folder.appending(path: "piece-\(UUID().uuidString.prefix(6)).bcf")
                defer { try? FileManager.default.removeItem(at: vcf) }
                _ = try runTool(tools.bcftools, ["mpileup", "-f", genome.reference.path, "-r", region, "-q", "20", "-Q", "20", "-d", "500",
                                                 "-a", "FORMAT/AD,FORMAT/DP", "-Ob", "-o", vcf.path, bam.path], environment: tools.environment)
                return try runTool(tools.bcftools, ["call", "-mv", vcf.path], environment: tools.environment)
                    .split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t").prefix(5).joined(separator: "\t") + "\t" + ($0.split(separator: "\t").last.map(String.init) ?? "") }
            }
        }
        var cuts = Set<Int>()
        for site in planted where site.contig == contig { cuts.insert(site.position - 1); cuts.insert(site.position) }
        var pieces: [String] = [], start = 1
        for cut in cuts.sorted() where cut >= start && cut < length { pieces.append("\(contig):\(start)-\(cut)"); start = cut + 1 }
        pieces.append("\(contig):\(start)-\(length)")
        let whole = try calls(["\(contig):1-\(length)"]), pieced = try calls(pieces)
        #expect(!whole.isEmpty && whole == pieced, "\(pieces.count) pieces")

        // bwa mem without duplicate marking: the one unsorted BAM sorted straight into the result, its index written by the sort.
        let plain = RunFolders(results: folder.appending(path: "nodup", directoryHint: .isDirectory), scratch: folders.scratch)
        let nodup = Pipelines.align(.init(source: .fastq([lane]), reference: reference, engine: .bwaMem, markDuplicates: false,
                                          stage: .bam37, assembly: "GRCh37", kit: kit), folders: plain, plan: plan, tools: tools)
        #expect(nodup.steps.filter { $0.title == "Sort by position" }.count == 1 && !nodup.steps.contains { $0.title == "Index" })
        #expect(await PipelineRunner(plan: nodup).run() == .succeeded, "log: \(nodup.logURL.path)")
        let nodupBAM = try #require(ProducedArtifact.read(log: nodup.logURL).first)
        #expect(nodupBAM.companions.contains { $0.hasSuffix(".bam.bai") })

        // The YFull candidates sort in the aligner's pipe (the person's rule), then markdup writes the result and its index.
        var candidatesRequest = Pipelines.AlignRequest(source: .fastq([lane]), reference: reference, engine: .bwaMem, markDuplicates: true,
                                                       stage: .bamT2T, assembly: "T2T" + AssemblyPart.candidates, kit: kit)
        candidatesRequest.sortsInAlignerPipe = true
        let candidates = Pipelines.align(candidatesRequest, folders: RunFolders(results: folder.appending(path: "candidates", directoryHint: .isDirectory),
                                                                                scratch: folders.scratch), plan: plan, tools: tools)
        #expect(!candidates.steps.contains { $0.title.hasSuffix("(unsorted BAM)") || $0.title.contains("Sort") || $0.title == "Index" })
        #expect(candidates.steps.contains { $0.title == "Mark duplicates" })
        #expect(await PipelineRunner(plan: candidates).run() == .succeeded, "log: \(candidates.logURL.path)")
        let candidatesBAM = try #require(ProducedArtifact.read(log: candidates.logURL).first)
        #expect(candidatesBAM.companions.contains { $0.hasSuffix(".bam.bai") })
        let candidatesHeader = SAMHeaderParser.forensics(header: try runTool(tools.samtools, ["view", "-H", candidatesBAM.path], environment: tools.environment))
        #expect(candidatesHeader.duplicatesMarked)
        let nodupHeader = SAMHeaderParser.forensics(header: try runTool(tools.samtools, ["view", "-H", nodupBAM.path], environment: tools.environment))
        #expect(nodupHeader.aligner?.label.hasPrefix("BWA-MEM") == true)
        #expect(!nodupHeader.duplicatesMarked)

        // BAM-Lab -> BAM-37 by realigning a BAM (collate | fastq | bwa mem -p).
        let realignFolders = RunFolders(results: folder.appending(path: "realign", directoryHint: .isDirectory), scratch: folders.scratch)
        let realign = Pipelines.align(.init(source: .bam(nodupBAM.url, size: InputScanner.size(nodupBAM.url)), reference: reference, engine: .bwaMem,
                                            markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: kit),
                                      folders: realignFolders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: realign).run() == .succeeded, "log: \(realign.logURL.path)")
        let realigned = try #require(ProducedArtifact.read(log: realign.logURL).first)
        #expect(abs((realigned.coverage ?? 0) - (bam37.coverage ?? 0)) < 2)

        // The same realign with the reads unpacked in four parts side by side: every read comes back, once.
        let partsFolders = RunFolders(results: folder.appending(path: "realign-parts", directoryHint: .isDirectory), scratch: folders.scratch)
        var partsRequest = Pipelines.AlignRequest(source: .bam(nodupBAM.url, size: InputScanner.size(nodupBAM.url)), reference: reference, engine: .bwaMem,
                                                  markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: kit)
        partsRequest.unpackParts = 4
        partsRequest.streamsParts = false  // the parts on disk on every Mac; streamed ones are StreamPartsTests'
        // What the lab sent goes in once: the card, its facts, the lab's header, one read group with CN and DT.
        var dated = card
        dated.replace(.testDate, "2026-07-11", source: "the lab’s lane file E250041223_L01.txt")
        partsRequest.headerLines = headerLines + LabProvenance.factLines(dated)
        partsRequest.readGroupFields = LabProvenance.readGroupFields(dated)
        partsRequest.labHeaderSource = nodupBAM.url
        let inParts = Pipelines.align(partsRequest, folders: partsFolders, plan: plan, tools: tools)
        #expect(inParts.steps.contains { $0.title.hasPrefix("Unpack the reads of") })
        #expect(await PipelineRunner(plan: inParts).run() == .succeeded, "log: \(inParts.logURL.path)")
        let partsBAM = try #require(ProducedArtifact.read(log: inParts.logURL).first)
        let partsHeader = try runTool(tools.samtools, ["view", "-H", partsBAM.path], environment: tools.environment).split(separator: "\n").map(String.init)
        let groups = partsHeader.filter { $0.hasPrefix("@RG\t") }
        #expect(groups.count == 1, "one read group for the parts of one file: \(groups)")
        #expect(groups.first?.contains("\tCN:Dante Labs") == true && groups.first?.contains("\tDT:2026-07-11") == true, "\(groups)")
        let comments = partsHeader.filter { $0.hasPrefix("@CO\t") }
        #expect(comments.count == Set(comments).count, "each @CO line once: \(comments.count) lines, \(Set(comments).count) different")
        #expect(!comments.contains { $0.hasPrefix("@CO\tGenACGT-Earlier:") || $0.hasPrefix("@CO\tGenACGT-LabHeader:") }, "the source is GenACGT's own build: its header is no lab's")
        #expect(comments.contains { $0.hasPrefix("@CO\tGenACGT-Fact: testDate = 2026-07-11") })
        // No lab file to read: the lines the database kept for the kit are carried instead.
        partsRequest.labHeaderSource = nil
        partsRequest.labHeaderLines = ["@CO\tGenACGT-LabHeader: @PG ID:DRAGEN PN:DRAGEN VN:05.021.604"]
        // With efficiency cores each part is sorted alone after its alignment: the same reads come out.
        partsRequest.sortBesideAligner = false
        let aloneFolders = RunFolders(results: folder.appending(path: "realign-parts-alone", directoryHint: .isDirectory), scratch: folders.scratch)
        let sortedAlone = Pipelines.align(partsRequest, folders: aloneFolders, plan: plan, tools: unbinned)
        #expect(sortedAlone.steps.contains { $0.title == "Sort part 1 by position" } && !sortedAlone.steps.contains { $0.title.contains("beside it") })
        #expect(await PipelineRunner(plan: sortedAlone).run() == .succeeded, "log: \(sortedAlone.logURL.path)")
        let aloneBAM = try #require(ProducedArtifact.read(log: sortedAlone.logURL).first)
        let aloneComments = try runTool(tools.samtools, ["view", "-H", aloneBAM.path], environment: tools.environment)
            .split(separator: "\n").filter { $0.hasPrefix("@CO\tGenACGT-LabHeader:") }
        #expect(aloneComments == ["@CO\tGenACGT-LabHeader: @PG ID:DRAGEN PN:DRAGEN VN:05.021.604"], "kept lines carried once: \(aloneComments)")
        let primary = { (bam: String) in try runTool(tools.samtools, ["view", "-c", "-F", "0x900", bam], environment: tools.environment) }
        #expect(try primary(partsBAM.path) == primary(realigned.path), "reads in parts \(partsBAM.path) against one pipe \(realigned.path)")
        #expect(try primary(aloneBAM.path) == primary(realigned.path), "parts sorted alone")

        // BAM back to FASTQ in four parts side by side: the same pairs as one pipe, R1 and R2 in step.
        var pairNames: [[String]] = []
        for parts in [1, 4] {
            let unalignFolders = RunFolders(results: folder.appending(path: "unalign-\(parts)", directoryHint: .isDirectory), scratch: folders.scratch)
            // An earlier FASTQ of the same name (the second time): replaced, not appended to or kept.
            let outputs = Pipelines.fastqOutputs(kit: kit, coverage: nil, folders: unalignFolders)
            if parts == 4 {
                try FileManager.default.createDirectory(at: outputs[0].deletingLastPathComponent(), withIntermediateDirectories: true)
                try "old".write(to: outputs[0], atomically: true, encoding: .utf8)
            }
            let earlier = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
            #expect(parts == 4 ? earlier.count == 1 : earlier.isEmpty)
            let toFASTQ = Pipelines.bamToFASTQ(nodupBAM.url, size: InputScanner.size(nodupBAM.url), reference: nil, card: card, kit: kit, coverage: nil,
                                               folders: unalignFolders, plan: plan, tools: tools, parts: parts, replacing: earlier)
            #expect(toFASTQ.steps.contains { $0.title == "Remove the earlier FASTQ" } == !earlier.isEmpty)
            #expect(await PipelineRunner(plan: toFASTQ).run() == .succeeded, "log: \(toFASTQ.logURL.path)")
            let made = try #require(ProducedArtifact.read(log: toFASTQ.logURL).first)
            let r2 = try #require(made.companions.first { $0.hasSuffix(".R2.fastq.gz") })
            let names = { (url: URL) in (Gzip.text(of: url) ?? "").split(separator: "\n").enumerated().filter { $0.offset % 4 == 0 }.map { String($0.element.split(separator: "/").first ?? "") }.sorted() }
            let first = names(made.url), second = names(URL(fileURLWithPath: r2))
            #expect(!first.isEmpty && first == second, "R1 and R2 hold the same pairs (\(parts) parts)")
            pairNames.append(first)
        }
        #expect(pairNames[0] == pairNames[1], "four parts give the pairs one pipe gives")

        // A BAM whose mate fields disagree (edited without fixmate): every read 1 says its mate is at 1, so its pair falls in two parts.
        // The lone reads found in two parts are read again by name: the same pairs come out.
        let broken = folder.appending(path: "broken-mates.bam")
        let sam = try runTool(tools.samtools, ["view", "-h", nodupBAM.path], environment: tools.environment)
        let edited = sam.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 8, !line.hasPrefix("@"), let flag = Int(fields[1]), flag & 0x40 != 0, fields[7] != "0" else { return String(line) }
            fields[7] = "1"
            return fields.joined(separator: "\t")
        }.joined(separator: "\n")
        let brokenSAM = folder.appending(path: "broken-mates.sam")
        try edited.write(to: brokenSAM, atomically: true, encoding: .utf8)
        _ = try runTool(tools.samtools, ["view", "-b", "-o", broken.path, brokenSAM.path], environment: tools.environment)
        let brokenFolders = RunFolders(results: folder.appending(path: "unalign-broken", directoryHint: .isDirectory), scratch: folders.scratch)
        let fromBroken = Pipelines.bamToFASTQ(broken, size: InputScanner.size(broken), reference: nil, card: card, kit: kit, coverage: nil,
                                              folders: brokenFolders, plan: plan, tools: tools, parts: 4)
        #expect(await PipelineRunner(plan: fromBroken).run() == .succeeded, "log: \(fromBroken.logURL.path)")
        let brokenMade = try #require(ProducedArtifact.read(log: fromBroken.logURL).first)
        let rejoined = (Gzip.text(of: brokenMade.url) ?? "").split(separator: "\n").enumerated().filter { $0.offset % 4 == 0 }
            .map { String($0.element.split(separator: "/").first ?? "") }.sorted()
        #expect(rejoined == pairNames[0], "split pairs are rejoined: \(rejoined.count) of \(pairNames[0].count)")
        #expect((try? String(contentsOf: fromBroken.logURL, encoding: .utf8))?.contains("were split between the parts") == true)

        // Single-end reads (Ultima's, MyHeritage's CRAM): R1 alone as a BAM, back to one FASTQ, realigned whole.
        let singleFolders = RunFolders(results: folder.appending(path: "single", directoryHint: .isDirectory), scratch: folders.scratch)
        let singleLane = FASTQLane(input: SequencingInput(kind: .fastqSingle, files: [genome.reads[0]], name: "S1 R1",
                                                          size: InputScanner.size(genome.reads[0])), forensics: nil)
        let singleBuild = Pipelines.align(.init(source: .fastq([singleLane]), reference: reference, engine: .minibwa, markDuplicates: false,
                                                stage: .bam37, assembly: "GRCh37", kit: kit), folders: singleFolders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: singleBuild).run() == .succeeded, "log: \(singleBuild.logURL.path)")
        let singleBAM = try #require(ProducedArtifact.read(log: singleBuild.logURL).first)
        let readsInR1 = try String(contentsOf: genome.reads[0], encoding: .utf8).split(separator: "\n").count / 4
        let unpack = Pipelines.bamToFASTQ(singleBAM.url, size: InputScanner.size(singleBAM.url), reference: nil, card: card, kit: kit, coverage: nil,
                                          folders: singleFolders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: unpack).run() == .succeeded, "log: \(unpack.logURL.path)")
        let unpacked = try #require(ProducedArtifact.read(log: unpack.logURL).first)
        #expect(unpacked.path.hasSuffix("_FASTQ_NAx.fastq.gz") && !FileManager.default.fileExists(atPath: unpacked.path.replacingOccurrences(of: ".fastq.gz", with: ".R1.fastq.gz")),
                "\(unpacked.path)")
        #expect((Gzip.text(of: unpacked.url) ?? "").split(separator: "\n").count / 4 == readsInR1)
        let record = ArtifactRecord(sessionID: UUID(), stage: .fastq, assembly: "FASTQ", path: unpacked.path, companions: unpacked.companions)
        #expect(record.mateFile == nil && record.fastqLane(name: "x").input.kind == .fastqSingle)
        let realignSingle = Pipelines.align(.init(source: .bam(singleBAM.url, size: InputScanner.size(singleBAM.url)), reference: reference, engine: .minibwa,
                                                  markDuplicates: false, stage: .bam37, assembly: "GRCh37-again", kit: kit),
                                            folders: singleFolders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: realignSingle).run() == .succeeded, "log: \(realignSingle.logURL.path)")
        let again = try #require(ProducedArtifact.read(log: realignSingle.logURL).first)
        let count = { (bam: String) in try runTool(tools.samtools, ["view", "-c", "-F", "0x900", bam], environment: tools.environment) }
        #expect(try count(again.path) == count(singleBAM.path))
        let pairRecord = ArtifactRecord(sessionID: UUID(), stage: .fastq, assembly: "FASTQ", path: "/x/K_FASTQ_30.0x.R1.fastq.gz",
                                        companions: ["/x/K_FASTQ_30.0x.R2.fastq.gz", "/x/K_FASTQ_30.0x.singles.fastq.gz"])
        #expect(pairRecord.mateFile?.lastPathComponent == "K_FASTQ_30.0x.R2.fastq.gz")

        // Two lanes -> one FASTQ pair with the kit card alongside.
        let lanesFolder = folder.appending(path: "lanes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lanesFolder, withIntermediateDirectories: true)
        for (index, file) in genome.reads.enumerated() {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            let records = (lines.count - 1) / 4, half = records / 2 * 4
            try lines[..<half].joined(separator: "\n").appending("\n").write(to: lanesFolder.appending(path: "DN1_L001_R\(index + 1)_001.fastq"), atomically: true, encoding: .utf8)
            try lines[half..<(records * 4)].joined(separator: "\n").appending("\n").write(to: lanesFolder.appending(path: "DN1_L002_R\(index + 1)_001.fastq"), atomically: true, encoding: .utf8)
        }
        let laneInputs = InputScanner.scan(lanesFolder)
        #expect(laneInputs.map(\.lane) == ["1", "2"])
        let merge = Pipelines.mergeLanes(laneInputs, card: card, kit: kit, coverage: 30, folders: folders)
        #expect(await PipelineRunner(plan: merge).run() == .succeeded, "log: \(merge.logURL.path)")
        let merged = try #require(ProducedArtifact.read(log: merge.logURL).first)
        #expect(merged.stage == .fastq && merged.path.hasSuffix("_FASTQ_30.0x.R1.fastq"))
        #expect(try String(contentsOf: merged.url, encoding: .utf8) == String(contentsOf: genome.reads[0], encoding: .utf8))
        #expect(!merged.companions.contains { $0.hasSuffix("kitcard.json") } && KitCard.kept(with: merged.url)?[.lab] == card.forFiles[.lab])

        // FASTQ-hg -> BAM-T2T (a second reference in the same folder, named like CHM13).
        let t2tFolder = genome.reference.deletingLastPathComponent().appending(path: "t2t", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: t2tFolder, withIntermediateDirectories: true)
        let t2tFASTA = t2tFolder.appending(path: "chm13v2.0.fa")
        try FileManager.default.copyItem(at: genome.reference, to: t2tFASTA)
        let references = ReferenceGuardian.fastaFiles(in: genome.reference.deletingLastPathComponent()).map(ReferenceGuardian.inspect)
        let t2tReference = try #require(ReferenceGuardian.reference(for: .t2t, among: references))
        #expect(t2tReference.fasta.lastPathComponent == "chm13v2.0.fa")
        // Reads -> FASTQ-hg: the pairs minibwa puts on T2T's chrY, chrM (and X-transposed region), as whole pairs.
        let fromFASTQ = Pipelines.extractCandidates(source: .fastq([FASTQLane(input: SequencingInput(kind: .fastqPair, files: genome.reads, name: "S1",
                                                                                                  size: genome.reads.map(InputScanner.size).reduce(0, +)),
                                                                           forensics: nil)]),
                                                    t2t: t2tReference, kit: kit, coverage: 30, folders: folders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: fromFASTQ).run() == .succeeded, "log: \(fromFASTQ.logURL.path)")
        let fastqHG = try #require(ProducedArtifact.read(log: fromFASTQ.logURL).first)
        #expect(fastqHG.stage == .fastqHG && fastqHG.path.hasSuffix("T2T-hg_30.0x.R1.fastq.gz"), "\(fastqHG.path)")
        let r1 = Gzip.text(of: fastqHG.url) ?? ""
        let r2 = Gzip.text(of: URL(fileURLWithPath: fastqHG.companions[0])) ?? ""
        let r1Names = r1.split(separator: "\n").enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        let r2Names = r2.split(separator: "\n").enumerated().filter { $0.offset % 4 == 0 }.map(\.element)
        #expect(r1Names == r2Names)
        #expect(r1Names.count == genome.candidatePairs, "pairs \(r1Names.count), expected \(genome.candidatePairs)")

        // The same pairs from a BAM (realigned by minibwa).
        let fromBAM = Pipelines.extractCandidates(source: .bam(bam, size: InputScanner.size(bam)), t2t: t2tReference, kit: KitIdentity(lab: "B", kitID: "B"),
                                                  coverage: nil, folders: RunFolders(results: folder.appending(path: "frombam", directoryHint: .isDirectory),
                                                                                     scratch: folders.scratch), plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: fromBAM).run() == .succeeded, "log: \(fromBAM.logURL.path)")
        let bamHG = try #require(ProducedArtifact.read(log: fromBAM.logURL).first)
        #expect((Gzip.text(of: bamHG.url) ?? "").split(separator: "\n").count / 4 == genome.candidatePairs)

        #expect(AlignerChoice.yfullEngine == .bwaMem)
        let hgLane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: [fastqHG.url, URL(fileURLWithPath: fastqHG.companions[0])],
                                                      name: "FASTQ-hg", size: InputScanner.size(fastqHG.url)), forensics: nil)
        let t2t = Pipelines.align(.init(source: .fastq([hgLane]), reference: t2tReference, engine: AlignerChoice.yfullEngine,
                                        markDuplicates: true, stage: .bamT2T, assembly: "T2T", kit: kit, headerLines: headerLines),
                                  folders: folders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: t2t).run() == .succeeded, "log: \(t2t.logURL.path)")
        let bamT2T = try #require(ProducedArtifact.read(log: t2t.logURL).first)
        #expect(bamT2T.stage == .bamT2T && URL(fileURLWithPath: bamT2T.path).lastPathComponent.contains("_T2T_"))

        // BAM-37 -> CRAM with the reference embedded.
        let cram = Pipelines.cram(bam: bam, size: InputScanner.size(bam), assembly: "GRCh37", coverage: bam37.coverage, reference: reference,
                                  kit: kit, folders: folders, plan: plan, tools: tools, headerLines: headerLines, labOriginal: true)
        #expect(await PipelineRunner(plan: cram).run() == .succeeded, "log: \(cram.logURL.path)")
        let cramFile = try #require(ProducedArtifact.read(log: cram.logURL).first)
        #expect(cramFile.path.hasSuffix(".cram") && FileManager.default.fileExists(atPath: cramFile.path + ".crai"))
        // Checked against the BAM piece by piece: the BAM keeps the check, the CRAM counts as the lab's original.
        #expect(FileResults.read("cramcheck", for: bam) != nil)
        #expect(Pipelines.isLabCopy(URL(fileURLWithPath: cramFile.path)))
        // Embedded reference: the CRAM decodes without -T.
        let decoded = try runTool(tools.samtools, ["view", "-c", cramFile.path], environment: tools.environment)
        let original = try runTool(tools.samtools, ["view", "-c", bam.path], environment: tools.environment)
        #expect(decoded == original)
        let cramHeader = SAMHeaderParser.forensics(header: try runTool(tools.samtools, ["view", "-H", cramFile.path], environment: tools.environment))
        #expect(KitCard.fromHeader(comments: cramHeader.comments)?[.lab] == "Dante Labs")
        #expect(cramHeader.comments.filter(KitCard.isCardComment).count == 1)

        #expect(ReferenceGuardian.reference(matching: cramHeader, among: [ReferenceGuardian.inspect(fasta: genome.reference)])?.fasta.lastPathComponent == "genome.fa")

        // Export, named [Lab]_[KitID]_GRCh37_[cov].GEDmatch.txt
        let manifest = MicroarrayManifest.parse(try String(contentsOf: genome.manifest, encoding: .utf8))
        let refreshed = ReferenceGuardian.inspect(fasta: genome.reference)
        let request = Pipelines.ExportRequest(bam: bam, contigs: forensics.contigs, build: forensics.identity.build, reference: refreshed,
                                              manifest: manifest, manifestName: "manifest.bed", format: .gedmatch, sex: nil, kit: kit,
                                              coverage: bam37.coverage)
        let export = Pipelines.export(request, folders: folders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: export).run() == .succeeded, "log: \(export.logURL.path)")
        let output = Pipelines.exportOutput(request, .gedmatch, folders: folders)
        // GEDmatch's file is its zip alone, holding the table under its own name (no .txt beside it).
        #expect(output.lastPathComponent.hasSuffix(".GEDmatch.zip"))
        #expect(!FileManager.default.fileExists(atPath: output.deletingPathExtension().appendingPathExtension("txt").path))
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", output.path]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        try unzip.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        unzip.waitUntilExit()
        var got: [String: String] = [:]
        for row in text.split(separator: "\n") where !row.hasPrefix("#") {
            let f = row.split(separator: "\t").map(String.init)
            got[f[0]] = f[3]
        }
        #expect(got == genome.expected)

        // Four outputs in one run: the chip's positions read once for 23andMe, GEDmatch, and the panel VCF; the whole
        // genome in pieces for its VCF.
        let allFolders = RunFolders(results: folder.appending(path: "all-exports", directoryHint: .isDirectory), scratch: folders.scratch)
        let all = Pipelines.ExportRequest(bam: bam, contigs: forensics.contigs, build: forensics.identity.build, reference: refreshed,
                                          manifest: manifest, manifestName: "manifest.bed", outputs: Pipelines.ExportOutput.allCases,
                                          sex: nil, kit: kit, coverage: bam37.coverage)
        let allPlan = Pipelines.export(all, folders: allFolders, plan: plan, tools: tools)
        #expect(allPlan.title == "Export 23andMe v5, GEDmatch, the panel VCF, the whole-genome VCF for health reports, the whole-genome gVCF for the archive")
        #expect(await PipelineRunner(plan: allPlan).run() == .succeeded, "log: \(allPlan.logURL.path)")
        let exported = ProducedArtifact.read(log: allPlan.logURL)
        #expect(Set(exported.map { $0.url.lastPathComponent.components(separatedBy: "x.").last ?? "" })
                == ["23andMe_v5.txt", "GEDmatch.zip", "panel.vcf", "genome.vcf.gz", "genome.g.vcf.gz"])
        #expect(exported.count == 5)
        let table = try String(contentsOf: Pipelines.exportOutput(all, .twentyThreeAndMeV5, folders: allFolders), encoding: .utf8)
        var fromTable: [String: String] = [:]
        for row in table.split(separator: "\n") where !row.hasPrefix("#") {
            let f = row.split(separator: "\t").map(String.init)
            fromTable[f[0]] = f[3]
        }
        #expect(fromTable == genome.expected)
        // The panel VCF: the chip's sites with their rsIDs and calls.
        let panel = try String(contentsOf: Pipelines.exportOutput(all, .panelVCF, folders: allFolders), encoding: .utf8)
        #expect(panel.hasPrefix("##fileformat=VCFv4.2"))
        let panelRows = panel.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t").map(String.init) }
        #expect(panelRows.contains { $0[2] == "rs900001" && $0[9].hasPrefix("0/1") })
        #expect(panelRows.contains { $0[2] == "rs900000" && $0[9].hasPrefix("1/1") })
        // The whole-genome VCF: variants only, bgzipped and indexed; every ALT site of the plan is in it.
        let genomeVCF = Pipelines.exportOutput(all, .genomeVCF, folders: allFolders)
        #expect(FileManager.default.fileExists(atPath: genomeVCF.path + ".tbi"))
        let variants = try runTool(tools.bcftools, ["query", "-f", "%CHROM:%POS\\t[%GT]\\n", genomeVCF.path], environment: tools.environment)
        let called = Set(variants.split(separator: "\n").map { String($0.split(separator: "\t")[0]) })
        let altSites = genome.sites.filter { $0.altCopies > 0 }.map { "\($0.contig):\($0.position)" }
        #expect(altSites.allSatisfy(called.contains), "missing: \(altSites.filter { !called.contains($0) })")
        #expect(!called.contains("chr1:20000"))
        // Both genome files asked: the BAM is read once (the gVCF's pieces) and the variants are taken out of it, `<*>` trimmed.
        #expect(allPlan.steps.filter { $0.title.hasPrefix("Call the whole genome") || $0.title.hasPrefix("Call every base") }.count == 1)
        #expect(allPlan.steps.contains { $0.title == "Take the whole genome's variants out of the gVCF" })
        let altColumn = try runTool(tools.bcftools, ["query", "-f", "%ALT\\n", genomeVCF.path], environment: tools.environment)
        #expect(!altColumn.contains("<*>") && !altColumn.isEmpty)
        // The gVCF: the same variants, and the reference's bases read between them as blocks (ALT ".", END).
        let gvcf = Pipelines.exportOutput(all, .genomeGVCF, folders: allFolders)
        #expect(FileManager.default.fileExists(atPath: gvcf.path + ".tbi"))
        let gLines = try runTool(tools.bcftools, ["query", "-f", "%CHROM:%POS\\t%ALT\\t%INFO/END\\n", gvcf.path], environment: tools.environment)
            .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        #expect(gLines.contains { $0[1] == "." && $0[2] != "." }, "no reference block")
        let gCalled = Set(gLines.filter { $0[1] != "." && $0[1] != "<*>" }.map { $0[0] })
        #expect(altSites.allSatisfy(gCalled.contains), "gVCF missing: \(altSites.filter { !gCalled.contains($0) })")

        // Renaming the kit moves every file and companion.
        let records = ([bam37, fastqHG, cramFile]).map { ArtifactRecord(sessionID: UUID(), stage: $0.stage, assembly: $0.assembly, path: $0.path, companions: $0.companions) }
        let moves = try #require(ArtifactNaming.moves(for: records, to: KitIdentity(lab: "Nebula", kitID: "NB1")))
        #expect(moves.count == records.map(\.allPaths.count).reduce(0, +))
        #expect(moves.allSatisfy { URL(fileURLWithPath: $0.to).lastPathComponent.hasPrefix("Nebula_NB1_") })
    }

    func runTool(_ tool: URL, _ args: [String], environment: [String: String]) throws -> String {
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: M3 Liftover and SNP panels

@Suite("Liftover")
struct LiftoverTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let chainURL = repo.appending(path: "BundledResources/liftover/hg19ToHg38.over.chain.gz")

    @Test func ucscChainLiftsChr1() throws {
        let chain = try #require(ChainFile.load(Self.chainURL))
        #expect(chain.chainCount == 1278)
        // First block of the first chr1 chain maps one to one.
        #expect(chain.lift(chrom: "chr1", position: 100_000) == .init(chrom: "1", position: 100_000, reverse: false))
        // After the first gap (hg19 +50,041, hg38 +80,290).
        #expect(chain.lift(chrom: "1", position: 227_418) == .init(chrom: "1", position: 257_667, reverse: false))
        // Inside the gap: no position.
        #expect(chain.lift(chrom: "1", position: 200_000) == nil)
        #expect(chain.lift(chrom: "MT", position: 100)?.chrom == "MT")
    }

    @Test func reverseChains() {
        let text = "chain 100 chr2 1000 + 100 200 chr7 5000 - 10 110 1\n100\n"
        let chain = ChainFile(text: text)
        // hg19 chr2:101 (0-based 100) -> target strand 10 -> forward 5000-1-10 = 4989 -> 1-based 4990.
        #expect(chain.lift(chrom: "2", position: 101) == .init(chrom: "7", position: 4990, reverse: true))
        #expect(MicroarrayExport.complement("AG") == "CT")
        #expect(MicroarrayExport.complement("T") == "A")
    }

    @Test func rawDataFilesBecomePanels() {
        let twentyThree = """
            # This data file generated by 23andMe at: Mon Jan 01 2024
            # We are using reference human assembly build 37 (also known as Annotation Release 104).
            # rsid\tchromosome\tposition\tgenotype
            rs548049170\t1\t69869\tTT
            i713426\t1\t726912\tAA
            rs9283150\tMT\t16519\tC
            rs548049170\t1\t69869\tTT
            """
        let panel = SNPPanel.fromRawData(twentyThree, name: "v5")
        #expect(panel.build == .grch37)
        #expect(panel.snps.map(\.rsid) == ["rs548049170", "i713426", "rs9283150"])
        #expect(!panel.tsv.contains("TT"))
        let ancestry = "#AncestryDNA\nrsid\tchromosome\tposition\tallele1\tallele2\nrs1\t23\t100\tA\tA\nrs2\t26\t200\tC\tC\nrs3\t25\t300\tG\tG\n"
        #expect(SNPPanel.fromRawData(ancestry, name: "a").snps.map(\.chrom) == ["X", "MT", "X"])
        let csv = "RSID,CHROMOSOME,POSITION,RESULT\n\"rs5\",\"7\",\"1234\",\"AG\"\n"
        #expect(SNPPanel.fromRawData(csv, name: "m").snps == [.init(rsid: "rs5", chrom: "7", position: 1234)])
    }

    @Test func panelLiftsForAGRCh38Input() throws {
        let chain = try #require(ChainFile.load(Self.chainURL))
        let panel = SNPPanel(name: "p", build: .grch37, snps: [.init(rsid: "rsA", chrom: "1", position: 227_418),
                                                               .init(rsid: "rsGap", chrom: "1", position: 200_000)])
        let (manifest, unlifted) = try #require(panel.manifest(for: .grch38, chain: chain))
        #expect(unlifted == 1)
        #expect(manifest.build == .grch38 && manifest.outputBuild == .grch37)
        #expect(manifest.sites[0].position == 257_667 && manifest.sites[0].outputPosition == 227_418)
        // Same build: no liftover.
        #expect(panel.manifest(for: .grch37, chain: nil)?.manifest.sites[0].position == 227_418)
        // Rendering keeps GRCh37 positions; the unlifted SNP is a no-call.
        let (text, _) = MicroarrayExport.render(manifest: manifest, calls: ["1:257667": "AG"], sex: .male, format: .gedmatch, source: "t")
        #expect(text.contains("rsA\t1\t227418\tAG"))
        #expect(text.contains("rsGap\t1\t200000\t--"))
        #expect(text.contains("build 37"))
    }
}

// MARK: M3 naming, ETA

@Suite("Naming and ETA")
struct NamingTests {
    @Test func strictTemplate() {
        let kit = KitIdentity(lab: "Dante Labs", kitID: "DN 104829")
        #expect(ArtifactNaming.fileName(kit: kit, assembly: "GRCh37", coverage: 32.46, ext: "bam") == "Dante-Labs_DN-104829_GRCh37_32.5x.bam")
        #expect(ArtifactNaming.fileName(kit: KitIdentity(lab: "", kitID: ""), assembly: "T2T", coverage: nil, ext: "cram") == "Lab_Kit_T2T_NAx.cram")
    }

    @Test func coverageFromIdxstats() {
        let idx = "chr1\t1000\t300\t0\nchr2\t1000\t300\t0\nchrM\t100\t9999\t0\n*\t0\t0\t5\n"
        #expect(CoverageEstimator.mean(idxstats: idx, readLength: 100) == 30)
    }

    @Test func eta() {
        let estimator = ProgressEstimator(weights: [0, 10, 10, 20])
        // Nothing known yet.
        #expect(estimator.estimate(index: 1, stepElapsed: 0.5, stepFraction: nil, completedSeconds: 0).total == nil)
        // Half of step 1 in 50 s: rate 10 s per unit -> step 50 s left, run 50 + 300 s.
        let half = estimator.estimate(index: 1, stepElapsed: 50, stepFraction: 0.5, completedSeconds: 0)
        #expect(half.step == 50)
        #expect(half.total == 350)
        // Step 1 took 100 s: step 2 expected 100 s, 40 s in -> 60 s left; total 60 + 200.
        let later = estimator.estimate(index: 2, stepElapsed: 40, stepFraction: nil, completedSeconds: 100)
        #expect(later.step == 60)
        #expect(later.total == 260)
        #expect(abs(later.fraction - 0.25) < 0.001)
    }

    @Test func theSortStepSaysWhetherItReadsOrMerges() {
        let reading = SortProgress.describe(readPosition: 50, total: 100, written: 0)
        #expect(reading.fraction == 0.25 && reading.detail?.hasPrefix("sorting:") == true)
        // Nothing open to read any more: the parts are being merged into the output.
        let merging = SortProgress.describe(readPosition: nil, total: 100, written: 50)
        #expect(merging.fraction == 0.75 && merging.detail?.hasPrefix("merging") == true)
        #expect(SortProgress.describe(readPosition: nil, total: 100, written: 500).fraction == 0.99)
    }

    @Test func learnedStepRatesMakeTheEstimateKnownBeforeTheFirstStepEnds() {
        // Learned: step 1 takes 2 s per unit, step 2 3 s, step 3 1 s. No step has finished here, so no run rate.
        let estimator = ProgressEstimator(weights: [0, 10, 10, 20], learned: [nil, 2, 3, 1])
        let e = estimator.estimate(index: 1, stepElapsed: 4, stepFraction: nil, completedSeconds: 0)
        #expect(e.step == 16)          // 2 × 10 − 4
        #expect(e.total == 66)         // 16 + 10 × 3 + 20 × 1
        // A later step with no learned rate and no run rate: the total stays unknown.
        let partial = ProgressEstimator(weights: [0, 10, 10, 20], learned: [nil, 2, nil, nil])
        #expect(partial.estimate(index: 1, stepElapsed: 4, stepFraction: nil, completedSeconds: 0).total == nil)
    }
}

// MARK: Engine rule: minibwa for every build; bwa mem when chosen, and for the T2T of YFull's file

@Suite("Aligner engine")
struct EngineTests {
    func tools(minibwa: Bool = true) -> ToolSet {
        let u = URL(fileURLWithPath: "/x")
        return ToolSet(samtools: u, bcftools: u, mem4: u, minibwa: minibwa ? u : nil, environment: [:])
    }

    @Test func minibwaBuildsEveryGenomeButT2TAndYFullsFile() {
        for build in [GenomeBuild.grch37, .grch38, nil] { #expect(AlignerChoice.pick(for: build, minibwaBundled: tools().has(.minibwa)) == .minibwa) }
        #expect(AlignerChoice.pick(for: .t2t, minibwaBundled: true) == .bwaMem)
        // Without minibwa in the bundle: bwa mem.
        #expect(AlignerChoice.pick(for: .grch38, minibwaBundled: tools(minibwa: false).has(.minibwa)) == .bwaMem)
        #expect(AlignerChoice.yfullEngine == .bwaMem)
    }

    /// The aligner takes the plan's threads, collate up to 8 more.
    @Test func theAligningPipeIsSplit() {
        let realign = Pipelines.pipeThreads(17)
        #expect(realign.aligner == 17 && realign.collate == 8)
        #expect(Pipelines.pipeThreads(1).aligner == 1)
    }

    /// Build BAM's choice: every aligner with why it can't run here; a choice that can't run falls back to GenACGT's pick.
    @Test func aChosenAlignerIsHeldToWhatThisMacCanRun() {
        // Two aligners, GenACGT's pick first.
        let both = AlignerChoice.options(for: .grch38, minibwaBundled: true)
        #expect(both.map(\.engine) == [.minibwa, .bwaMem])
        #expect(both[0].isDefault && both[0].isAvailable && both[1].isAvailable && !both[1].isDefault)
        #expect(AlignerChoice.options(for: .t2t, minibwaBundled: true).map(\.engine) == [.bwaMem, .minibwa])
        let without = AlignerChoice.options(for: .grch38, minibwaBundled: false)
        #expect(without.map(\.engine) == [.bwaMem, .minibwa])
        #expect(without.first { $0.engine == .minibwa }?.unavailable == "minibwa is not bundled with this copy of GenACGT.")
        // A choice that can run is kept; one that can't gives way to GenACGT's pick.
        #expect(AlignerChoice.resolve(.bwaMem, for: .grch38, minibwaBundled: true) == .bwaMem)
        #expect(AlignerChoice.resolve(nil, for: .grch38, minibwaBundled: true) == .minibwa)
        #expect(AlignerChoice.resolve(.minibwa, for: .grch38, minibwaBundled: false) == .bwaMem)
        // An aligner GenACGT no longer knows (bwa-mem2, kept as a choice by an older version) is no choice at all.
        #expect(AlignerEngine(rawValue: "bwaMem2") == nil)
    }
}

/// Writes a bigger synthetic data set for benchmarks: GENACGT_BENCH_DIR=<dir> tools/test.sh --filter benchmarkData
@Test(.enabled(if: ProcessInfo.processInfo.environment["GENACGT_BENCH_DIR"] != nil))
func benchmarkData() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_BENCH_DIR"]!)
    let genome = try SyntheticGenome.write(to: dir, sex: .male, coverage: 600)
    print("BENCH reads \(genome.reads.map(\.path))")
}

// MARK: Kit card and build time

@Suite("Kit card")
struct KitCardTests {
    @Test func runDates() {
        #expect(KitCard.runDate(in: URL(fileURLWithPath: "/data/230512_A00123_0456_BHXXXXDSX5/DN1_R1.fastq.gz"))?.value == "2023-05-12")
        #expect(KitCard.runDate(in: URL(fileURLWithPath: "/data/DN1_2024-02-29_R1.fastq.gz"))?.source == "date in a name")
        #expect(KitCard.runDate(in: URL(fileURLWithPath: "/nonexistent/R1.fastq")) == nil)
    }

    @Test func headerRoundTrip() throws {
        var card = KitCard()
        card.add(.lab, "Dante", source: "typed")
        card.add(.lab, "Other", source: "@RG CN")   // first source wins
        card.add(.testDate, "2023-05-12", source: "run folder name")
        let line = try #require(card.headerLine)
        #expect(line.hasPrefix("@CO\tGenACGT-KitCard:{") && !line.dropFirst(4).contains("\t") && !line.contains("\n"))
        let back = KitCard.fromHeader(comments: [String(line.dropFirst(4))])
        #expect(back == card)
        #expect(back?[.lab] == "Dante")
    }

    @Test func fromReadGroups() {
        let header = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:248956422\n@RG\tID:HXX.1\tSM:DN000001\tCN:Dante Labs\tDT:2021-03-04T00:00:00\tPL:ILLUMINA\tPU:HXX.1.DN000001\tPM:NovaSeq 6000"
        let f = SAMHeaderParser.forensics(header: header)
        let card = KitCard.fromBAM(f, input: SequencingInput(kind: .bam, files: [URL(fileURLWithPath: "/nonexistent/x.bam")], name: "x", size: 0))
        #expect(card[.lab] == "Dante Labs" && card[.kitID] == "DN000001" && card[.testDate] == "2021-03-04")
        #expect(card[.flowcells] == "HXX" && card[.sourceBuild] == "GRCh38" && card[.instrument] == "NovaSeq 6000")
    }

    /// FTDNA's Big Y BAM (2019): no CN, SM its sample sheet's name, the lab only in the reheader step's path.
    @Test func ftdnaBigY() {
        let header = "@HD\tVN:1.4\tSO:coordinate\n@SQ\tSN:chrY\tLN:57227415\tAS:ucsc.hg38\n@RG\tID:GRC999000026_S245_L00\tLB:unknown-library\tSM:GRC999000026_S245_L00\n"
            + "@PG\tID:samtools\tPN:samtools\tVN:1.5\tCL:samtools reheader /mnt/vault01/ftdna_customer_files/temp/GRC999000026/0026-x_header_stripped.sam /mnt/vault01/ftdna_customer_files/temp/GRC999000026/0026-x_original.bam"
        let f = SAMHeaderParser.forensics(header: header)
        let card = KitCard.fromBAM(f, input: SequencingInput(kind: .bam, files: [URL(fileURLWithPath: "/nonexistent/0026-x.bam")], name: "x", size: 0))
        #expect(card[.lab] == "FTDNA" && card[.kitID] == nil && card[.sample] == "GRC999000026_S245_L00")
    }
}

@Suite("MGI headers")
struct MGITests {
    @Test func flowCellsFromUnderscoredPU() {
        var lines = ["@HD\tVN:1.6\tSO:coordinate", "@SQ\tSN:chr1\tLN:248956422\tUR:/ref/genomes/hs38d1c.fa.gz"]
        for fc in ["E150023941", "E150023947", "E150024349"] {
            lines.append("@RG\tID:\(fc)_L01_000001111110_library1\tPL:DNBSEQ\tPU:\(fc)_L01\tSM:000001111110\tLB:library1")
        }
        lines.append("@PG\tID:bwa\tPN:bwa\tVN:0.7.17-r1188\tCL:bwa mem -t 24 -p /reference/GRCh38.d1.vd1.fa /dev/stdin")
        let f = SAMHeaderParser.forensics(header: lines.joined(separator: "\n"))
        let card = KitCard.fromBAM(f, input: SequencingInput(kind: .cram, files: [URL(fileURLWithPath: "/nonexistent/111111.cram")], name: "x", size: 0))
        #expect(card[.flowcells] == "E150023941, E150023947, E150024349")
        #expect(card[.lanes] == "3 read groups on 3 flow cells (L01)")
        #expect(card[.instrument] == "MGI DNBSEQ-T7")
        // Biocampus: the kit inside the padded sample number, which stays as Sample.
        #expect(card[.kitID] == "111111" && card[.lab] == "Biocampus" && card[.sample] == "000001111110")
        #expect(card[.platform] == "DNBSEQ" && card[.sourceFormat] == "CRAM")
        #expect(f.referencePath == "/ref/genomes/hs38d1c.fa.gz")
    }
}

@Suite("Build time")
struct BuildTimeTests {
    let m5 = HardwareProfile(chip: "Apple M5 Pro", model: "Mac",
                             clusters: [.init(name: "Super", cores: 6), .init(name: "Performance", cores: 12)], physicalMemory: 24 << 30)

    func run(_ chip: String = "Apple M5 Pro", engine: AlignerEngine = .minibwa, target: String = "T2T", source: String = "fastq",
             threads: Int = 17, gbp: Double = 100, hours: Double = 5) -> SpeedRun {
        SpeedRun(chip: chip, totalCores: 18, memoryGB: 24, engine: engine, target: target, source: source,
                 threads: threads, gigabases: gbp, seconds: hours * 3600)
    }

    @Test func roughBeforeAnyRun() {
        // 30x human (~100 Gbp): minibwa well under bwa mem, Turbo under Standard.
        let minibwa = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 17, profile: m5, local: [], bundled: [])
        let bwa = SpeedBook.estimate(gigabases: 100, engine: .bwaMem, target: "GRCh37", source: "fastq", threads: 17, profile: m5, local: [], bundled: [])
        let standard = SpeedBook.estimate(gigabases: 100, engine: .bwaMem, target: "GRCh37", source: "fastq", threads: 12, profile: m5, local: [], bundled: [])
        #expect(minibwa.basis == .rough && minibwa.seconds < bwa.seconds && bwa.seconds < standard.seconds)
    }

    @Test func aMeasuredRunIsRecalled() {
        let e = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 17, profile: m5, local: [run()], bundled: [])
        #expect(e.basis == .thisMac(runs: 1) && abs(e.seconds - 5 * 3600) < 1)
        // Half the gigabases, half the time.
        let half = SpeedBook.estimate(gigabases: 50, engine: .minibwa, target: "T2T", source: "fastq", threads: 17, profile: m5, local: [run()], bundled: [])
        #expect(abs(half.seconds - 2.5 * 3600) < 1)
    }

    @Test func theBundledBookServesTheSameChipOnly() {
        let shipped = [run(hours: 4)]
        let friend = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 17, profile: m5, local: [], bundled: shipped)
        #expect(friend.basis == .sameChip(chip: "Apple M5 Pro", runs: 1) && abs(friend.seconds - 4 * 3600) < 1)
        // This Mac's own runs win over the shipped ones.
        let own = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 17, profile: m5, local: [run(hours: 6)], bundled: shipped)
        #expect(own.basis == .thisMac(runs: 1) && abs(own.seconds - 6 * 3600) < 1)
        // Another chip's runs are carried here by its cores' speed: an M1 Pro's 5 h on 10 threads is far less on an M5 Pro's 17.
        let m1Run = SpeedRun(chip: "Apple M1 Pro", totalCores: 10, memoryGB: 16, engine: .minibwa, target: "T2T", source: "fastq",
                             threads: 10, gigabases: 100, seconds: 5 * 3600)
        let other = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 17, profile: m5, local: [], bundled: [m1Run])
        #expect(other.basis == .otherMacs(runs: 1, calibrated: 0))
        #expect(other.seconds < 2.5 * 3600 && other.seconds > 1.5 * 3600)
    }

    let m1 = HardwareProfile(chip: "Apple M1 Pro", model: "Mac",
                             clusters: [.init(name: "Performance", cores: 8), .init(name: "Efficiency", cores: 2)], physicalMemory: 16 << 30)

    @Test func newerChipsAlignFasterPerCore() {
        #expect(ChipSpeed.factor("Apple M1 Pro") == 1 && ChipSpeed.factor("Apple M5 Pro") == ChipSpeed.factor("Apple M5 Max"))
        #expect(ChipSpeed.factor("Apple M2") < ChipSpeed.factor("Apple M3 Ultra") && ChipSpeed.factor("Apple M4 Pro") < ChipSpeed.factor("Apple M5"))
        #expect(ChipSpeed.factor("Apple M7 Pro") > ChipSpeed.factor("Apple M5 Pro"))
    }

    /// A Mac with no run of the kind asked takes other kinds and other Macs' runs, each carried by its aligner, build, and
    /// chip; its own runs of any kind then say how far it runs from that, and every other estimate follows.
    @Test func everyRunHereCorrectsTheEstimatesOfOtherKinds() {
        let m5Minibwa = run(engine: .minibwa, target: "GRCh37", gbp: 100, hours: 1)
        let fresh = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 10, profile: m1, local: [], bundled: [m5Minibwa])
        #expect(fresh.basis == .otherMacs(runs: 1, calibrated: 0))
        // M5 Pro to M1 Pro: about 1.75 times the work per core and 17 threads against 10.
        #expect(fresh.seconds > 2.5 * 3600 && fresh.seconds < 4 * 3600)
        // This M1 ran a GRCh38 build half as fast again as the carry said: its T2T estimate takes the same correction.
        let carriedGRCh = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 10, profile: m1, local: [], bundled: [m5Minibwa])
        let own = SpeedRun(chip: "Apple M1 Pro", totalCores: 10, memoryGB: 16, engine: .minibwa, target: "GRCh37", source: "fastq",
                           threads: 10, gigabases: 100, seconds: carriedGRCh.seconds * 1.5)
        let learned = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "T2T", source: "fastq", threads: 10, profile: m1, local: [own], bundled: [m5Minibwa])
        #expect(learned.basis == .otherMacs(runs: 1, calibrated: 1))
        #expect(abs(learned.seconds / fresh.seconds - 1.5) < 0.01)
        // Its own run of the very kind asked is taken as it is.
        let same = SpeedBook.estimate(gigabases: 100, engine: .minibwa, target: "GRCh37", source: "fastq", threads: 10, profile: m1, local: [own], bundled: [m5Minibwa])
        #expect(same.basis == .thisMac(runs: 1) && abs(same.seconds - own.seconds) < 1)
    }

    /// The shipped book on a Mac it has no run of the kind for: an M1 Pro's T2T with minibwa, from the M5 Pro's builds and
    /// the M1's GRCh38 ones, against the M1's own measured T2T build (96 min for 62.5 Gbp, 26 November 2026).
    @Test func theShippedBookCarriesToAnotherMacWithinAThird() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/speedbook/speedbook.json")
        let shipped = SpeedBook.read(url)
        // The 27 November build on this M1 (its note names it): the M1's own time, kept out of the others it is carried from.
        let truth = try #require(shipped.first { $0.chip == "Apple M1 Pro" && $0.engine == .minibwa && $0.target == "T2T" && $0.facts?.note?.contains("align 3 h 55 min") == true })
        let others = shipped.filter { $0 != truth }
        let e = SpeedBook.estimate(gigabases: truth.gigabases, engine: .minibwa, target: "T2T", source: "fastq", threads: 10, profile: m1, local: [], bundled: others)
        // A fresh M1 Pro's estimate from the other Macs' builds: within a third of the M1's own time (estimate printed in the test log).
        print("PREDICTION M1 T2T minibwa: estimated \(Int(e.seconds)) s against \(Int(truth.seconds)) s, \(e.basis)")
        #expect(abs(e.seconds - truth.seconds) / truth.seconds < 0.34, "estimated \(Int(e.seconds)) s against \(Int(truth.seconds)) s")
    }

    /// The same, with each Mac's speed test in place of the chip table (the scores shipped in calibration.json).
    @Test func theSpeedTestCarriesTheShippedBookToTheM1() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/speedbook", directoryHint: .isDirectory)
        let shipped = SpeedBook.read(folder.appending(path: "speedbook.json"))
        let scores = Calibration.read(folder.appending(path: "calibration.json"))
        let truth = try #require(shipped.first { $0.chip == "Apple M1 Pro" && $0.engine == .minibwa && $0.target == "T2T" && $0.facts?.note?.contains("align 3 h 55 min") == true })
        let others = shipped.filter { $0 != truth }
        let e = ChipSpeed.$scoredHere.withValue(Calibration.factors(scores)) {
            SpeedBook.estimate(gigabases: truth.gigabases, engine: .minibwa, target: "T2T", source: "fastq", threads: 10, profile: m1, local: [], bundled: others)
        }
        let factor = Calibration.factors(scores)
        print("PREDICTION-SCORED M1 T2T minibwa: estimated \(Int(e.seconds)) s against \(Int(truth.seconds)) s; factors \(factor)")
        #expect(abs(e.seconds - truth.seconds) / truth.seconds < 0.34, "estimated \(Int(e.seconds)) s against \(Int(truth.seconds)) s")
    }

    @Test func learnedStepRatesComeFromTheSameTargetAndSource() {
        func timed(_ target: String) -> SpeedRun {
            SpeedRun(chip: "Apple M5 Pro", totalCores: 18, memoryGB: 48, engine: .minibwa, target: target, source: "fastq",
                     threads: 17, gigabases: 100, seconds: 3600,
                     steps: [.init(title: "Sort", weight: 40, seconds: 400), .init(title: "Index", weight: 8, seconds: 50)])
        }
        let titles = ["Sort", "Index", "Flagstat"]
        #expect(SpeedBook.learnedRates([timed("T2T")], titles: titles, target: "T2T", source: "fastq") == [10, 6.25, nil])
        #expect(SpeedBook.learnedRates([timed("T2T")], titles: titles, target: "GRCh37", source: "fastq") == [nil, nil, nil])
        // A book from before step times were kept says nothing per step.
        var old = timed("T2T")
        old.steps = nil
        #expect(SpeedBook.learnedRates([old], titles: titles, target: "T2T", source: "fastq") == [nil, nil, nil])
    }

    @Test func tinyRunsAreNotRecorded() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "speedbook-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        SpeedBook.record(run(gbp: 0.01, hours: 0.001), in: url)
        #expect(SpeedBook.read(url).isEmpty)
        SpeedBook.record(run(), in: url)
        #expect(SpeedBook.read(url).count == 1)
    }
}

@Test func pairsDashR1R2() {
    let files = ["GFX0000001-R1.fastq.gz", "GFX0000001-R2.fastq.gz", "S1_R1_001.fastq.gz", "S1_R2_001.fastq.gz", "x-1.fq.gz", "x-2.fq.gz"]
        .map { URL(fileURLWithPath: "/k/\($0)") }
    let inputs = InputScanner.classify(files)
    #expect(inputs.map(\.kind) == [.fastqPair, .fastqPair, .fastqPair])
    #expect(inputs.map(\.name).sorted() == ["GFX0000001", "S1_001", "x"])
}

@Test func personAndKitFromNames() {
    #expect(KitCard.person(around: "GFX0000001", in: ["GFX0000001_fastqs", "PersonA-GFX0000001"]) == "PersonA")
    #expect(KitCard.person(around: "NG00000001", in: ["PersonI-NG00000001"]) == "PersonI")
    #expect(KitCard.person(around: "NG00000001", in: ["OK_NG00000001-T2T.cram"]) == "OK")
    // A build's half-written file is no person's name, and a card that took one from it drops it.
    #expect(KitCard.person(around: "GFX0000001", in: ["PersonA_GFX0000001_GRCh38_partial.bam"]) == "PersonA")
    #expect(KitCard.isPlaceholder(KitCard.Fact(key: .person, value: "PersonA Dante partial", source: "folder or file name around the kit ID")))
    #expect(KitCard.person(around: "DN000001", in: ["DN000001_L001_R1_001.fastq.gz", "reads"]) == nil)
    #expect(KitCard.lab(forKitID: "NG00000001") == "Nebula")
    for kit in ["GFXC000001", "GFX0000003", "GFX0000004", "TSAD0001", "TSAC0001", "GFXC000002", "GFX0000001", "TSAC0002", "TSBC0001"] {
        #expect(KitCard.lab(forKitID: kit) == "Dante", "\(kit)")
    }
    // A sample name written twice by the lab's pipeline is the kit ID once; "md" (duplicates marked) is no person.
    #expect(KitCard.repeatedOnce("ULMEDCB00001_ULMEDCB00001") == "ULMEDCB00001" && KitCard.repeatedOnce("GFX0000001") == nil)
    #expect(KitCard.lab(forKitID: "ULMEDCB00001") == "tellmeGen")
    let clues = KitCard.labClues(files: ["X1.md.cram"], bam: nil, fastq: [], typedLab: "NewLab")
    #expect(clues.contains("Typed by hand: NewLab.") && clues.contains("  X1.md.cram"))
    #expect(KitCard.isTellmeGenPipeline(["bwa-mem2 mem -R @RG\\tDS:gs://bioinformatica-wgs-utils/hg37/x.fa ./idx a.fq b.fq"]) && !KitCard.isTellmeGenPipeline(["bwa mem ref.fa a.fq"]))
    #expect(KitCard.lab(forKitID: "ULCEDCBG0001") == "tellmeGen" && KitCard.repeatedOnce("ULCEDCBG0001_ULCEDCBG0001") == "ULCEDCBG0001")
    #expect(KitCard.person(around: "ULMEDCB00001", in: ["ULMEDCB00001.md.cram"]) == nil)
    #expect(KitCard.isPlaceholder(.init(key: .person, value: "md", source: "folder or file name around the kit ID")))
    #expect(!KitCard.isPlaceholder(.init(key: .person, value: "PersonI", source: "folder or file name around the kit ID")))
    #expect(KitCard.isPlaceholder(.init(key: .kitID, value: "ULMEDCB00001_ULMEDCB00001", source: "@RG SM")))
    // A chip export named by its maker carries no kit ID: "MyHeritage_raw_dna_data.csv".
    #expect(KitCard.isPlaceholder(.init(key: .kitID, value: "MyHeritage", source: "file name")))
    #expect(!KitCard.isPlaceholder(.init(key: .kitID, value: "ez1234", source: "file name")))
    // Biocampus pads its kit number: zeros, the kit, a 0.
    #expect(KitCard.biocampusKit(sample: "000001234560") == "123456" && KitCard.biocampusKit(sample: "000001111110") == "111111")
    #expect(KitCard.biocampusKit(sample: "12345678901234") == nil && KitCard.biocampusKit(sample: "000001234561") == nil)
    #expect(KitCard.lab(forKitID: "GFX04567") == nil && KitCard.lab(forKitID: "TSAD88") == nil && KitCard.lab(forKitID: "WGSE") == nil)
    // "Lab" is what GenACGT writes when the lab is unknown: no lab, also inside a card it embedded in a BAM.
    #expect(KitCard.isPlaceholder(.init(key: .lab, value: "Lab", source: "@RG CN")))
    #expect(!KitCard.isPlaceholder(.init(key: .lab, value: "Dante", source: "@RG CN")))
    let embedded = KitCard(facts: [.init(key: .lab, value: "Lab", source: "typed"), .init(key: .kitID, value: "HG002", source: "typed")])
    let comment = String(decoding: try! JSONEncoder().encode(embedded), as: UTF8.self)
    #expect(KitCard.fromHeader(comments: [KitCard.headerPrefix + comment]).map { $0[.lab] == nil && $0[.kitID] == "HG002" } == true)
    let pair = SequencingInput(kind: .fastqPair, files: [URL(fileURLWithPath: "/k/GFX0000001-R1.fastq.gz"), URL(fileURLWithPath: "/k/GFX0000001-R2.fastq.gz")],
                               name: "GFX0000001", size: 0)
    #expect(KitCard.fromFASTQ([(pair, nil, nil)])[.kitID] == "GFX0000001")
    let names = ["A00910:286:HL22FDSX7:4:2560:28320:25645/1", "A00910:287:HKAAADSX7:3:2620:28266:3129/1", "A00910:285:HF5TFDSX7:2:2635:9127:24502/2"]
    let sample = InstrumentDetector.sample(names: names, lengths: [151, 151, 151])
    #expect(sample?.runs == ["285", "286", "287"] && sample?.flowcells == ["HF5TFDSX7", "HKAAADSX7", "HL22FDSX7"])
    var card = KitCard()
    card.add(.person, "PersonA", source: "typed")
    card.add(.kitID, "GFX0000001", source: "typed")
    #expect(card.forFiles[.person] == nil && card.headerLine?.contains("PersonA") == false)
}

@Test func fastqPairCheckFindsACopiedR1() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "pair-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func fastq(_ mate: Int, seqs: [String]) -> String {
        seqs.enumerated().map { "@A00910:286:HL22FDSX7:4:1:\($0.offset):1 \(mate):N:0:ACGT\n\($0.element)\n+\n\(String(repeating: "F", count: $0.element.count))\n" }.joined()
    }
    let r1 = fastq(1, seqs: ["ACGTACGT", "TTTTGGGG", "CCCCAAAA"]), r2 = fastq(2, seqs: ["GGGGCCCC", "AAAATTTT", "TTGGCCAA"])
    let a = dir.appending(path: "K-R1.fastq"), b = dir.appending(path: "K-R2.fastq")
    try r1.write(to: a, atomically: true, encoding: .utf8)
    try r1.write(to: b, atomically: true, encoding: .utf8)
    #expect(FASTQPairCheck.problems(r1: a, r2: b, r1Text: r1, r2Text: r1).first?.contains("copy of R1") == true)
    try r2.write(to: b, atomically: true, encoding: .utf8)
    #expect(FASTQPairCheck.problems(r1: a, r2: b, r1Text: r1, r2Text: r2).isEmpty)
    #expect(FASTQPairCheck.problems(r1: a, r2: b, r1Text: r2, r2Text: r1).first?.contains("swapped") == true)
}

@Test func fastqPairCheckFindsMatesOutOfStep() {
    func rec(_ n: Int, _ mate: Int) -> String { "@A:1:F:1:1:\(n):1/\(mate)\nACGT\(n)\n+\nFFFFF\n" }
    let r1 = [1, 2, 3, 4, 5].map { rec($0, 1) }.joined(), r2 = [2, 1, 4, 3, 5].map { rec($0, 2) }.joined()
    let a = URL(fileURLWithPath: "/nonexistent/a_R1.fq"), b = URL(fileURLWithPath: "/nonexistent/a_R2.fq")
    #expect(FASTQPairCheck.problems(r1: a, r2: b, r1Text: r1, r2Text: r2).first?.contains("out of step") == true)
}

@Test func openFilesReadsAnotherProcessOffset() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "offset-\(UUID().uuidString).txt")
    try Data(repeating: 65, count: 100_000).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    _ = try handle.read(upToCount: 4096)
    #expect(OpenFiles.readPosition(of: file.path, in: [getpid()]) == 4096)
    #expect(OpenFiles.readPosition(of: "/nonexistent", in: [getpid()]) == nil)
}

@Test func md5OfAFileAndPastedChecksums() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "md5-\(UUID().uuidString).txt")
    try Data("The quick brown fox jumps over the lazy dog".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(try await Checksum.md5(of: file) == "9e107d9d372bb6826bd81d3542a419d6")
    #expect(Checksum.normalized(" 569CDA5E2835E7D9D7043497362ECC21  GFX0000001.bam\n") == "569cda5e2835e7d9d7043497362ecc21")
    #expect(Checksum.normalized("not a checksum") == nil)
}

@Test func storageAdvisorKeepsOriginalsAndFreesWhatCanBeMadeAgain() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func file(_ name: String, _ bytes: Int) -> URL {
        let url = dir.appending(path: name); FileManager.default.createFile(atPath: url.path, contents: Data(count: bytes)); return url
    }
    let bam = file("K.bam", 5000), r1 = file("K-R1.fastq.gz", 2000), r2 = file("K-R2.fastq.gz", 2000)
    let fixed = file("Dante_K_FASTQ.R1.fastq.gz", 3000), fixed2 = file("Dante_K_FASTQ.R2.fastq.gz", 3000)
    _ = file("Dante_K_GRCh37_partial.bam", 100)   // a leftover of a run cut off: offered to go
    let lab = [StorageAdvisor.LabFile(input: SequencingInput(kind: .bam, files: [bam], name: "K.bam", size: 5000), isOriginal: true, verified: true, wholeGenome: true),
               StorageAdvisor.LabFile(input: SequencingInput(kind: .fastqPair, files: [r1, r2], name: "K", size: 4000), isOriginal: true, verified: false, wholeGenome: false)]
    let made = ArtifactRecord(sessionID: UUID(), stage: .fastq, assembly: "FASTQ", path: fixed.path, companions: [fixed2.path], size: 6000)
    let items = StorageAdvisor.plan(lab: lab, artifacts: [made], leftovers: StorageAdvisor.leftovers(in: [dir]))
    // The lab's BAM stays (it can be made into a CRAM, which is offered, never removed by default).
    #expect(items.first { $0.title == "K.bam" }.map { !$0.canGo && !$0.suggested } == true)
    #expect(items.first { $0.title == "K" }?.kind == .duplicate && items.first { $0.title == "K" }?.suggested == false)
    let pair = try #require(items.first { $0.artifact != nil })
    #expect(pair.kind == .reproducible && pair.suggested && pair.bytes == 6000)
    #expect(items.contains { $0.kind == .leftover && $0.title.contains("_partial") })
}

@Suite struct FASTQOriginTests {
    @Test func sequencerFASTQHasItsComment() throws {
        let lab = "@A00910:285:HKWLYDSXY:1:1101:1000:1000 1:N:0:ATCACGTT+GATCTGCA\nACGT\n+\nFFFF\n"
        let fromBAM = "@A00910:285:HKWLYDSXY:1:1101:1000:1000/1\nACGT\n+\nFFFF\n"
        let mgi = "@V300012345L1C001R0010000001/1\nACGT\n+\nFFFF\n"
        #expect(FASTQParser.forensics(lab)?.unpackedFromAlignment == false)
        #expect(FASTQParser.forensics(fromBAM)?.unpackedFromAlignment == true)
        #expect(FASTQParser.forensics(mgi)?.unpackedFromAlignment == false)
    }
}

@Suite struct KitQualityTests {
    private func stats(depth: Double, duplicates: Double, y: Bool) -> AlignmentStats {
        // GRCh37 lengths; reads × 150 / length gives the depth asked for.
        var contigs: [AlignmentStats.Contig] = []
        for (name, length) in [("1", 249_250_621), ("2", 243_199_373), ("3", 198_022_430), ("4", 191_154_276), ("5", 180_915_260),
                               ("6", 171_115_067), ("7", 159_138_663), ("8", 146_364_022), ("9", 141_213_431), ("10", 135_534_747),
                               ("11", 135_006_516), ("12", 133_851_895), ("13", 115_169_878), ("14", 107_349_540), ("15", 102_531_392),
                               ("16", 90_354_753), ("17", 81_195_210), ("18", 78_077_248), ("19", 59_128_983), ("20", 63_025_520),
                               ("21", 48_129_895), ("22", 51_304_566)] {
            contigs.append(.init(name: name, length: length, mapped: Int(Double(length) * depth / 150), unmapped: 0))
        }
        contigs.append(.init(name: "X", length: 155_270_560, mapped: Int(155_270_560 * depth / 150 * (y ? 0.5 : 1)), unmapped: 0))
        contigs.append(.init(name: "Y", length: 59_373_566, mapped: y ? Int(59_373_566 * depth / 150 * 0.4) : 10, unmapped: 0))
        contigs.append(.init(name: "MT", length: 16_569, mapped: Int(16_569 * 2000 / 150), unmapped: 0))
        let sample = AlignmentStats.Sample(reads: 10_000, meanReadLength: 150, medianInsertSize: 420, pairedShare: 1,
                                           duplicateShare: duplicates, highMappingQualityShare: 0.95)
        return AlignmentStats(contigs: contigs, unplacedUnmapped: 1000, sample: sample)
    }

    @Test func aThirtyXGenomeIsGoodForEverything() {
        let report = KitQuality.report(stats(depth: 30, duplicates: 0.06, y: true), md5Matches: true)
        #expect(report.checks.first { $0.id == "coverage" }?.verdict == .good)
        #expect(report.checks.first { $0.id == "even" }?.verdict == .good)
        #expect(report.checks.first { $0.id == "sex" }?.verdict == .good)
        #expect(report.uses.allSatisfy { $0.verdict == .good })
        // The card keeps it in one line, which outlives the files.
        #expect(report.summary.hasPrefix(report.worst == .good ? "Good · " : "Fair · "))
        #expect(report.summary.hasSuffix("sample only"))
    }

    @Test func aLowPassGenomeSaysWhatItLacks() {
        let report = KitQuality.report(stats(depth: 2, duplicates: 0.3, y: false))
        #expect(report.checks.first { $0.id == "coverage" }?.verdict == .poor)
        #expect(report.checks.first { $0.id == "duplicates" }?.verdict == .poor)
        #expect(report.uses.first { $0.title == "Health reports" }?.verdict == .poor)
        #expect(!report.uses.contains { $0.title == "Haplogroup Data" })
        #expect(report.checks.first { $0.id == "md5" }?.verdict == .unknown)
    }

    @Test func aYCaptureIsJudgedByTheShareOfTheYItRead() {
        // A forum table of YFull reports (docs/BIGY.md): a Strelka capture on T2T at 13.7x read 26% of the Y and gave about
        // a third of a full Y's positive SNPs; a failed one read 3%. Depth said Good for both.
        let t2tY = 62_460_029
        func capture(read: Double) -> AlignmentStats {
            AlignmentStats(contigs: [.init(name: "chrY", length: t2tY, mapped: 5_700_000, unmapped: 0,
                                           coveredBases: Int(Double(t2tY) * read), meanDepth: 13.7)], isFull: true)
        }
        #expect(KitQuality.yRead(capture(read: 0.26), build: .t2t).map { abs($0 - 0.26) < 0.001 } == true)
        #expect(KitQuality.yOnlySummary(13.7, read: 0.26).hasPrefix("Part of the Y read"))
        #expect(KitQuality.yOnlySummary(7.8, read: 0.03).hasPrefix("Little of the Y read"))
        // A Big Y-700 on T2T (43–46%) and any genome read the Y in full: depth decides, as before.
        #expect(KitQuality.yOnlySummary(32, read: 0.45).hasPrefix("Good for YFull"))
        #expect(KitQuality.yOnlySummary(8).hasPrefix("Good for YFull"))
        // GRCh38's Y is counted over its sequence (23.6 Mb), not its 57 Mb with the gaps: a Big Y's 18 Mb is 76%.
        let grch38 = AlignmentStats(contigs: [.init(name: "chrY", length: 57_227_415, mapped: 5_200_000, unmapped: 0,
                                                    coveredBases: 17_986_670, meanDepth: 34.7)], isFull: true)
        #expect(KitQuality.yRead(grch38, build: .grch38).map { abs($0 - 0.761) < 0.001 } == true)
    }
}

@Suite struct CleanupTests {
    @Test func aFailedRunStillRemovesItsTemporaryFiles() async throws {
        let work = FileManager.default.temporaryDirectory.appending(path: "genacgt-cleanup-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: work.appending(path: "collate.0000.bam"))
        struct Stop: Error {}
        let plan = PipelinePlan(kind: .alignT2T, title: "Build", steps: [
            PipelineStep("Collate", .task { _ in throw Stop() }),
            Pipelines.cleanup(work),
        ], outputs: [], environment: [:], workingDirectory: FileManager.default.temporaryDirectory,
           logURL: FileManager.default.temporaryDirectory.appending(path: "cleanup-\(UUID().uuidString.prefix(8)).log"))
        let outcome = await PipelineRunner(plan: plan).run()
        #expect(outcome != .succeeded)
        #expect(!FileManager.default.fileExists(atPath: work.path))
    }
}

@Test func deletionsCountAgainstAYBase() {
    // 9 reads with a deletion over the site and one A: A at 10%, not a call.
    let call = YPicture.parse("chrY\t100\tC\t10\t*********A\tIIIIIIIIII")?.call
    #expect(call?.informative == 1 && call?.called?.share == 0.1)
}

@Suite struct YFullRecurrentTests {
    /// A recurrent SNP on two branches is a marker of each, joined from YBrowse and lifted; two markers at a site both stay.
    @Test func aRecurrentSNPMarksEveryBranchItIsOn() throws {
        let tree = YFullTree(nodes: [YFullTree.Node(id: "A", groups: [["M1"]], children: [1, 2], parent: nil, formed: nil, tmrca: nil),
                                     YFullTree.Node(id: "B", groups: [["Z9"]], children: [], parent: 0, formed: nil, tmrca: nil),
                                     YFullTree.Node(id: "C", groups: [["Z9"]], children: [], parent: 0, formed: nil, tmrca: nil)])
        let vcf = ["chrY\t100\tM1\tA\tG\t.\t.\tAA=A", "chrY\t200\tZ9\tC\tT\t.\t.\tAA=C"]
        let markers = YFullMarkers.join(tree: tree) { each in vcf.forEach { each(Substring($0)) } }
        #expect(markers.filter { $0.name == "Z9" }.map(\.node).sorted() == [1, 2])
        let chainText = "chain 1000 chrY 1000 + 0 1000 chrY 1000 + 0 1000 1\n1000\n"
        let chain = ChainFile(text: chainText)
        #expect(markers.lifted(with: chain).filter { $0.position == 200 }.count == 2)
    }
}

@Suite struct YFullWalkTests {
    /// root > R > (R-YP420, R-Y2902 > R-Y286226): one damaged read on YP420 (X000001, ancient DNA) does not turn the walk from
    /// the branch the reads carry; and the counts kept in the database give the same walk.
    @Test func oneDamagedReadDoesNotTurnTheWalk() {
        func node(_ id: String, _ children: [Int], _ parent: Int?) -> YFullTree.Node {
            YFullTree.Node(id: id, groups: [[id]], children: children, parent: parent, formed: nil, tmrca: nil)
        }
        let tree = YFullTree(nodes: [node("A0-T", [1], nil), node("R", [2, 3], 0), node("R-YP420", [], 1), node("R-Y2902", [4], 1),
                                     node("R-Y286226", [], 3)])
        let counts: [Int: (d: Int, a: Int)] = [1: (30, 0), 2: (1, 0), 3: (12, 0), 4: (2, 0)]
        #expect(YFullPredictor.predict(tree: tree, counts: counts, version: "t")?.branch == "R-Y286226")
        #expect(YFullPredictor.replay(tree: tree, states: ["R": [30, 0], "R-YP420": [1, 0], "R-Y2902": [12, 0], "R-Y286226": [2, 0]],
                                      version: "t")?.branch == "R-Y286226")
        // As many SNPs against a branch as for it: the walk stops above it.
        #expect(YFullPredictor.predict(tree: tree, counts: [1: (30, 0), 3: (2, 2)], version: "t")?.branch == "R")
    }

    /// The help says where GRCh38's reading alone parts from the merged T2T call: higher, deeper, or another line.
    @Test func theHelpSaysWhereTheBuildsPart() {
        func call(_ path: [String]) -> YFullHaplogroup {
            YFullHaplogroup(branch: path.last!, path: path, derived: 1, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "t")
        }
        var r = HaplogroupResults()
        r.yfull = call(["R", "R-Y2902", "R-Y286226"])
        #expect(r.buildsNote == nil)
        r.yFillFile = "x_GRCh38.bam"
        r.yFillCall = call(["R", "R-Y2902", "R-Y286226"])
        #expect(r.buildsNote == nil)
        r.yFillCall = call(["R", "R-Y2902"])
        #expect(r.buildsNote?.contains("stops higher, at R-Y2902") == true)
        r.yFillCall = call(["R", "R-YP420"])
        #expect(r.buildsNote?.contains("another line below R") == true)
        let json = try? JSONDecoder().decode(HaplogroupResults.self, from: JSONEncoder().encode(r))
        #expect(json?.yFillCall?.branch == "R-YP420")
    }
}

@Suite(.serialized) struct LabFileChecksTests {
    /// 300 sites: one person reads its second allele at about half; a mix reads it at a third.
    private func pileup(share: Double) -> String {
        (1...300).map { i in
            let alt = Int(30 * share), ref = 30 - alt
            return "1\t\(i)\tA\t30\t" + String(repeating: ".", count: ref) + String(repeating: "G", count: alt) + "\t" + String(repeating: "I", count: 30)
        }.joined(separator: "\n")
    }

    @Test func aMixOfPeopleIsTold() {
        #expect(AlignmentStats.Mixture.read(pileup: pileup(share: 0.5)).isMixed == false)
        let mixed = AlignmentStats.Mixture.read(pileup: pileup(share: 0.3))
        #expect(mixed.isMixed && mixed.variableSites == 300)
    }

    /// The odd shares follow the depth: at 30 reads 10 or fewer (or 20 or more), as the 35%/65% calibrated on 30x kits; at
    /// 15 reads a clean heterozygote's 5 of 15 is not odd (it was, and a clean 15x kit read about 30% odd).
    @Test func oddSitesFollowTheDepth() {
        typealias C = AlignmentStats.Mixture.Counter
        #expect(C.lowTail(30) == 10 && C.isOdd(alt: 10, of: 30) && !C.isOdd(alt: 11, of: 30) && C.isOdd(alt: 20, of: 30) && !C.isOdd(alt: 19, of: 30))
        #expect(!C.isOdd(alt: 5, of: 15) && C.isOdd(alt: 3, of: 15))
        #expect(C.lowTail(5000) > 2400)
    }

    /// A file whose duplicates were never marked (WGS Extract's CRAM of TSAB0001) is not judged: copied errors look mixed.
    @Test func unmarkedDuplicatesAreNotJudged() {
        var mixed = AlignmentStats.Mixture.read(pileup: pileup(share: 0.3))
        mixed.duplicatesUnmarked = true
        #expect(!mixed.isMixed && !mixed.isDoubtful && !mixed.isJudged)
        let sample = AlignmentStats.Sample(reads: 200_000, meanReadLength: 150, medianInsertSize: 400, pairedShare: 1,
                                           duplicateShare: 0, highMappingQualityShare: 0.9)
        var stats = AlignmentStats(contigs: [], sample: sample)
        stats.mixture = mixed
        #expect(KitQuality.report(stats).checks.first { $0.id == "mixture" }?.verdict == .unknown)
    }

    @Test func r2IsUsuallyALittleBigger() {
        #expect(FASTQPairCheck.sizeNote(r1: 44_523_288_273, r2: 47_099_680_253) == nil)
        #expect(FASTQPairCheck.sizeNote(r1: 1000, r2: 1000)?.contains("same size") == true)
        // Sizes that only differ are no problem: the read names tell (tellmeGen's MGI R1 is 19% bigger, the pair in order).
        #expect(FASTQPairCheck.sizeNote(r1: 1500, r2: 1000) == nil)
    }

    @Test func aProblemStaysWithTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-issue-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try SessionVault(url: folder.appending(path: "vault.sqlite"))
        SharedVault.begin()
        defer { SharedVault.end() }
        FileResults.vault = store
        defer { FileResults.vault = nil }
        let file = folder.appending(path: "GFX0000002.bam")
        try Data("x".utf8).write(to: file)
        FileResults.setIssues([FileIssue(kind: .mixed, note: "Three people")], for: file)
        // Renamed: the problem follows the file.
        let renamed = folder.appending(path: "PersonM.bam")
        try FileManager.default.moveItem(at: file, to: renamed)
        #expect(FileResults.issues(for: renamed).first?.note == "Three people")
    }
}

@Suite struct PersonSplitTests {
    @Test func yReadsGoToTheManWhoseAlleleTheyRead() {
        // A site read 7 C : 3 T, another 1 : 9 (both men differ from the reference the same way: not informative).
        let sites = PersonSplit.ySites(query: "8000000\tC\tT\t7,3\n9000000\tA\tG\t1,9\n4000000\tG\tA\t6,4\n", build: .grch37)
        #expect(sites.count == 1 && sites[8000000]?.major == "C" && sites[8000000]?.minor == "T")   // 4 Mb: X-transposed, left out
        let sam = "r1\t0\tY\t7999990\t60\t20M\t*\t0\t0\tAAAAAAAAAACAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII\n"
            + "r2\t0\tY\t7999990\t60\t20M\t*\t0\t0\tAAAAAAAAAATAAAAAAAAA\tIIIIIIIIIIIIIIIIIIII\n"
        let votes = PersonSplit.votes(sam: sam, sites: sites)
        #expect(votes["r1"]! == (1, 0) && votes["r2"]! == (0, 1))
    }

    @Test func theXTransposedRegionIsLeftOutOnEveryBuild() {
        let query = "8000000\tC\tT\t7,3\n4000000\tG\tA\t6,4\n"
        for build in [GenomeBuild.grch37, .grch38, .t2t] {
            #expect(PersonSplit.ySites(query: query, build: build).keys.sorted() == [8000000])
        }
    }

    @Test func mitochondriaSplitByShare() {
        // Two people, 70:30: their own sites at 0.7 and 0.3, shared ones at 1.
        let sites: [(variant: String, share: Double)] = [("263G", 0.99), ("3010A", 0.7), ("7028T", 0.3), ("11719A", 0.31), ("4216C", 0.7)]
        let profiles = PersonSplit.fitMT(sites)
        #expect(profiles.count == 2)
        #expect(Set(profiles[0].variants) == ["263G", "3010A", "4216C"] && Set(profiles[1].variants) == ["263G", "7028T", "11719A"])
    }
}

@Test func aChipGetsTheChecksAGenomeGets() {
    var s = ChipTest.Summary(snps: 609_346, called: 606_484, yCalled: 1_900, ySites: 2_000, xCalled: 17_000, xHeterozygous: 40,
                             mtVariants: ["73G", "263G"], mt: MTHaplogroup(haplogroup: "H1", quality: 0.9, variants: 2))
    s.chromosomes = [.init(name: "1", snps: 48_000, called: 47_900), .init(name: "19", snps: 14_000, called: 12_880)]
    s.autosomalCalled = 580_000; s.autosomalHeterozygous = 107_300
    s.conflicting = 37; s.unreadable = 0; s.mtSites = 3_000; s.mtCalled = 2_950
    s.buildMatching = 20_000; s.buildCompared = 20_000; s.panelShare = 0.42
    let report = ChipQuality.report(s, lab: "MyHeritage", isVCF: false)
    func verdict(_ id: String) -> KitQuality.Verdict? { report.checks.first { $0.id == id }?.verdict }
    #expect(verdict("called") == .good && verdict("build") == .good && verdict("het") == .good && verdict("sex") == .good)
    // chr19 at 92%: worth a look; 37 odd lines of 609,346: fine.
    #expect(verdict("even") == .fair && verdict("file") == .good)
    #expect(report.checks.first { $0.id == "build" }?.value == "GRCh37")
    // Two people's DNA reads as too many heterozygous SNPs.
    s.autosomalHeterozygous = 220_000
    #expect(ChipQuality.report(s, lab: "MyHeritage", isVCF: false).checks.first { $0.id == "het" }?.verdict == .poor)
}

@Test func anExportReadsAKitInAFolderWithSpacesThroughALink() throws {
    // bcftools' read-group file splits at spaces: "@Folder_A Anna Example/x.cram" matched nothing.
    let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-space \(UUID().uuidString.prefix(6)) Anna")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cram = folder.appending(path: "ULMEDCB00001.md.cram")
    try Data("cram".utf8).write(to: cram)
    try Data("crai".utf8).write(to: URL(fileURLWithPath: cram.path + ".crai"))
    let runID = UUID()
    let link = try Pipelines.spacelessLink(cram, runID: runID)
    defer { try? FileManager.default.removeItem(at: link.deletingLastPathComponent()) }
    #expect(link != cram && !link.path.contains(where: \.isWhitespace) && link.pathExtension == "cram")
    #expect(try String(contentsOf: link, encoding: .utf8) == "cram")
    #expect(try String(contentsOfFile: link.path + ".crai", encoding: .utf8) == "crai")
    let plain = URL(fileURLWithPath: "/tmp/kit.bam")
    #expect(try Pipelines.spacelessLink(plain, runID: runID) == plain)
}

@Test func theGenomeVCFIsReadInPiecesOfTheMainChromosomes() {
    let contigs = [Contig(name: "chr1", length: 45_000_000), Contig(name: "chrM", length: 16_569), Contig(name: "GL000192.1", length: 547_496)]
    #expect(Pipelines.genomeRegions(contigs) == ["chr1:1-20000000", "chr1:20000001-40000000", "chr1:40000001-45000000", "chrM:1-16569"])
}

@Test func thePanelVCFAddsYAndTheWholeMitochondrion() {
    let marker = [YFullMarker(node: 1, name: "M2014", position: 2_100, ancestral: "A", derived: "G")]
    let chain = ChainFile(text: "chain 100 chrY 57227415 + 2000 3000 chrY 59373566 + 1900 2900 1\n1000\n")
    let sites = VCFPanel.extraSites(build: .grch37, mitochondrionLength: 16_569, yfull: marker, chainHg38ToHg19: chain)
    #expect(sites.first! == (chrom: "Y", position: 2_000) && sites.count == 1 + 16_569)
    #expect(VCFPanel.extraSites(build: .grch37, mitochondrionLength: 16_571, yfull: marker, chainHg38ToHg19: chain).count == 1)
    #expect(VCFPanel.extraSites(build: .t2t, mitochondrionLength: 16_569, yfull: marker, chainHg38ToHg19: chain).isEmpty)
    // Records: the chip's rsID kept, a thin site no call, each site once.
    let manifest = MicroarrayManifest.parse("1\t99\t100\trs1\n")
    let records = VCFExport.panelRecords(query: "1\t100\tA\tG\t0/1\t12\n1\t100\tA\tAT\t0/1\t12\nMT\t5\tC\t.\t0\t2\n", manifest: manifest, minDepth: 4)
    #expect(records.count == 2 && records[0].rsid == "rs1" && records[0].genotype == "0/1" && records[1].genotype == nil)
}

@Test func anIndelStartingAtAChipSNPDoesNotHideIt() {
    // bcftools writes the SNP first, then an indel at the same position; the chip's genotype is the SNP's.
    let calls = MicroarrayExport.parseCalls("20\t100\tA\tG\t0/1\t12\n20\t100\tAT\tA\t0/1\t12\n")
    #expect(calls["20:100"] == "AG")
    // A summary kept before the rule (no "rule") is an older file's; a new one is not.
    let new = ExportSummary(sites: 2, called: 2, noCalls: 0, heterozygous: 1, sex: .male, outputBuild: "GRCh37", output: "x.txt")
    let old = try! JSONDecoder().decode(ExportSummary.self, from: Data(#"{"sites":2,"called":2,"noCalls":0,"heterozygous":1,"sex":"M","outputBuild":"GRCh37","output":"x.txt"}"#.utf8))
    #expect(!new.isOlderRule && old.isOlderRule)
    #expect(try! JSONDecoder().decode(ExportSummary.self, from: JSONEncoder().encode(new)) == new)
}

@Test func aGVCFIndelAtAChipSNPReadsAsItsAnchorBase() {
    // From a gVCF: an indel alone at the position is its first base in each copy (a man's X once); a SNP record there wins,
    // whichever comes first; a missing genotype stays missing.
    let text = "20\t100\tGAAAA\tGAAAAAA\t1/1\t22\n" + "X\t200\tGTTTT\tGTTTTCTTTT\t1\t12\n"
        + "20\t300\tAT\tA\t0/1\t12\n" + "20\t300\tA\tG\t0/1\t12\n" + "20\t400\tCA\tC\t./.\t0\n"
    let calls = MicroarrayExport.parseCalls(MicroarrayExport.anchorIndels(text))
    #expect(calls["20:100"] == "GG" && calls["X:200"] == "G" && calls["20:300"] == "AG" && calls["20:400"] == "--")
    // An MNP changes the first base itself: no call, never the reference's.
    #expect(MicroarrayExport.parseCalls(MicroarrayExport.anchorIndels("20\t500\tAT\tCG\t1/1\t20\n"))["20:500"] == "--")
    // Only a gVCF whose blocks part at the chip's 4 reads serves the chip's files.
    #expect(MicroarrayExport.gvcfServesChip(header: "##fileformat=VCFv4.2\n##bcftools_callCommand=call -m --gvcf 1,4,10 --ploidy-file p.txt\n"))
    #expect(!MicroarrayExport.gvcfServesChip(header: "##bcftools_callCommand=call -m --gvcf 1,10 --ploidy-file p.txt\n"))
    #expect(Pipelines.ExportOutput.genomeGVCF.callArguments == ["--gvcf", "1,4,10"])
}

@Test func aChipExportThatReadNothingFails() {
    // Not one call among a real panel: the run fails and says why; a panel with calls, or a tiny one, passes.
    let bam = URL(fileURLWithPath: "/x/k.bam"), ref = URL(fileURLWithPath: "/r/hs37d5.chr.fa")
    let empty = Dictionary(uniqueKeysWithValues: (0..<500).map { ("20:\($0)", "--") })
    #expect(MicroarrayExport.nothingRead(calls: empty, sites: 500, source: bam, reference: ref)?.contains("hs37d5.chr.fa") == true)
    #expect(MicroarrayExport.nothingRead(calls: empty.merging(["20:1": "AG"]) { $1 }, sites: 500, source: bam, reference: ref) == nil)
    #expect(MicroarrayExport.nothingRead(calls: [:], sites: 10, source: bam, reference: ref) == nil)
}


@Test func theCandidatesArePairsOnTwoTsYMTAndXTransposedRegion() {
    #expect(Pipelines.t2tCandidateRegions == ["chrY", "chrM", "chrX:87000000-92000000"])
    #expect(Pipelines.candidateFilter == #"rname=="chrY" || rname=="chrM" || (rname=="chrX" && endpos>=87000000 && pos<=92000000)"#)
}

@Test func unalignedCRAMIsReadsNotAGenome() {
    // samtools import of a FASTQ pair: no @SQ lines, its @PG ran on this Mac.
    let packed = SAMHeaderParser.forensics(header: "@HD\tVN:1.6\tSO:unsorted\n@PG\tID:samtools\tPN:samtools\tVN:1.23.1\tCL:/Users/x/samtools import -1 p1 -2 p2 -O cram,version=3.1 -o y.cram\n")
    #expect(packed.isUnaligned)
    let aligned = SAMHeaderParser.forensics(header: "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:248956422\n")
    #expect(!aligned.isUnaligned)
}

@Test func storageAdvisorOffersEveryBuildWhenTheLabsGenomeStays() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func file(_ name: String, _ bytes: Int) -> URL {
        let url = dir.appending(path: name); FileManager.default.createFile(atPath: url.path, contents: Data(count: bytes)); return url
    }
    let cram = file("K.md.cram", 6000), t2t = file("A_K_T2T_40.5x.bam", 9000), cut = file("A_K_T2T-YMT_40.5x.bam", 100)
    let vcf = file("A_K_GRCh37_41.1x.genome.vcf.gz", 50)
    _ = file("A_K_T2T_40.5x.bam.bai", 10)
    let lab = [StorageAdvisor.LabFile(input: SequencingInput(kind: .cram, files: [cram], name: "K.md.cram", size: 6000), isOriginal: true, verified: false, wholeGenome: true)]
    let id = UUID()
    let made = [ArtifactRecord(sessionID: id, stage: .bamT2T, assembly: "T2T", path: t2t.path, companions: [t2t.path + ".bai"], size: 9010),
                ArtifactRecord(sessionID: id, stage: .yfull, assembly: "T2T", path: cut.path, size: 100),
                ArtifactRecord(sessionID: id, stage: .export, assembly: "GRCh37", path: vcf.path, size: 50)]
    let items = StorageAdvisor.plan(lab: lab, artifacts: made, leftovers: [])
    let build = try #require(items.first { $0.title == t2t.lastPathComponent })
    #expect(build.canGo && build.suggested && build.kind == .reproducible)
    #expect(items.first { $0.title == cram.lastPathComponent }?.kind == .original)
    #expect(items.first { $0.title == cut.lastPathComponent }.map { !$0.canGo } == true)
    #expect(items.first { $0.title == vcf.lastPathComponent }.map { !$0.canGo } == true)
}

@Test func diskRoomAsksTheNearestFolderThatExists() {
    let tmp = FileManager.default.temporaryDirectory
    let free = DiskRoom.free(at: tmp)
    #expect((free ?? 0) > 0)
    // The same disk: other tests write to it meanwhile, so the two reads agree within a gigabyte.
    #expect(abs((DiskRoom.free(at: tmp.appending(path: "not-made-yet/genacgt-run")) ?? 0) - (free ?? 0)) < 1_000_000_000)
    #expect(DiskRoom.sameDisk(tmp, tmp.appending(path: "not-made-yet")))
    // YSEQ's 162 Gbp: about 291 GB of Temp for a whole build, about 146 GB for minibwa's pick.
    #expect(Int64(162 * DiskRoom.wholeBuildPerGigabase) / 1_000_000_000 == 291)
    // The Dante kit that filled the M1 Pro's 174 GB twice (103.8 Gbp; its unsorted BAM 83.1 GB and sort's parts beside it,
    // about 166 GB at the end of reading) asks for more than both, so its work goes beside Results.
    #expect(103.8 * DiskRoom.wholeBuildPerGigabase > 174e9)
    #expect(103.8 * DiskRoom.wholeBuildPerGigabase > 2 * 83.1e9)
    // PersonC's 154 Gbp from FASTQ (6 December 2026): 168 GB of Temp at its peak; refused at 2.4 with 385 GB free, now passes.
    #expect(154.3 * DiskRoom.wholeBuildPerGigabase > 168e9)
    func atPeak(_ gigabases: Double, _ work: Double, _ output: Double) -> Double {
        Double(DiskRoom.atPeak(work: Int64(gigabases * work), output: Int64(gigabases * output)))
    }
    #expect(atPeak(154.3, DiskRoom.wholeBuildPerGigabase, DiskRoom.builtBAMPerGigabase) < 385e9)
    // Whole builds of 23 December 2026, all on one disk: what the disk lost at its peak, and no more than a quarter over it.
    let both = DiskRoom.builtBAMPerGigabase + DiskRoom.builtCRAMPerGigabase
    for (asked, took) in [(atPeak(126, DiskRoom.binnedBuildPerGigabase, both), 217e9), (atPeak(111, DiskRoom.binnedBuildPerGigabase, both), 185e9),
                          (atPeak(111, DiskRoom.partsBuildPerGigabase, DiskRoom.builtBAMPerGigabase), 182.5e9)] {
        #expect(asked > took && asked < took * 1.25, "\(asked) asked, \(took) taken")
    }
    // With the CRAM alone (23 and 24 December 2026): streamed, by parts on disk, and from FASTQ; no more than three tenths over it.
    for (gigabases, took) in [(126.0, 141e9), (111, 116.3e9), (95, 100e9), (85, 96e9)] {
        let asked = atPeak(gigabases, DiskRoom.binnedBuildPerGigabase, DiskRoom.builtCRAMPerGigabase)
        #expect(asked > took && asked < took * 1.3, "\(asked) asked, \(took) taken")
    }
    // A small work beside a big result still asks for the whole result.
    #expect(DiskRoom.atPeak(work: 10, output: 100) == 100)
}

@Test func aFileNameGivesItsAssembly() {
    #expect(AssemblyPart.assembly(inFileName: "PersonJ_MyHeritage_GRC999000001_T2T-YMT_2.0x.bam") == "T2T-YMT")
    #expect(AssemblyPart.assembly(inFileName: "PersonC_Sequencing_SQWN0001_T2T-YMT_27.5x.bam").map(AssemblyPart.isPart) == true)
    #expect(AssemblyPart.assembly(inFileName: "Sequencing_SQWN0001_GRCh37_27.5x.bam") == "GRCh37")
    #expect(AssemblyPart.assembly(inFileName: "Sequencing_SQWN0001_T2T-hg_1.9x.bam").map(AssemblyPart.isCandidates) == true)
    #expect(AssemblyPart.assembly(inFileName: "00000_bwa-mem_hg38_sorted.bam") == nil)
}

@Test func ultimasReadGroupNamesTheUG100ItsMachineAndRun() {
    let header = """
        @HD\tVN:1.6\tSO:coordinate
        @SQ\tSN:1\tLN:249250621
        @RG\tID:Z0035-TwiP1-1\tPL:ULTIMA\tPU:427049_1.20250828.CTGAATGATCTCGAT-GCCATA\tPM:V145\tSM:GRC999000001_MH-LCG-PILOT-fastqRND_TwiP1-1_TRi250818a-C05_UGp1-C05\tDT:2025-08-28T09:15:25-0500\tLB:GRC999000001
        """
    let forensics = SAMHeaderParser.forensics(header: header)
    let card = KitCard.fromBAM(forensics, input: SequencingInput(kind: .cram, files: [URL(fileURLWithPath: "/x/ML_Full_MyHeritage_full_sequencing.cram")],
                                                                 name: "x", size: 1))
    #expect(card[.instrument] == "Ultima UG 100")
    #expect(card[.instrumentID] == "V145")
    #expect(card[.runNumber] == "427049")
    #expect(card[.flowcells] == nil)
    #expect(card[.lab] == "MyHeritage" && card[.kitID] == "GRC999000001")
    #expect(card[.platform] == "ULTIMA" && card[.testDate] == "2025-08-28")
}

@Test func yseqsFileNamesGiveItsKit() {
    let pipeline = ["bwa mem -M -t 80 /genomes/0/refseq/hg38/hg38.fa fastq/00000_R1.fastq.gz fastq/00000_R2.fastq.gz",
                    "samtools sort -@ 80 -T /usr/local/geospiza/var/tmp/sorted -o 00000_bwa-mem_hg38_sorted.bam 00000_bwa-mem_hg38.bam"]
    #expect(KitCard.yseqKit(fileName: "00000_bwa-mem_hg38_sorted.bam", commandLines: pipeline) == "WGS00000")
    #expect(KitCard.yseqKit(fileName: "00000_bwa-mem_hg38_chrY.bam", commandLines: []) == "WGS00000")
    #expect(KitCard.yseqKit(fileName: "00000_sorted.bam", commandLines: []) == nil)
    #expect(KitCard.yseqKit(fileName: "GFX0000001_bwa-mem.bam", commandLines: pipeline) == nil)
    #expect(KitCard.lab(forKitID: "WGS00000") == "YSEQ")
    #expect(KitCard.lab(forKitID: "WGSE") == nil)
    // A folder or file named WGS2026 is no YSEQ kit: YSEQ never writes WGS + its number in a name.
    #expect(KitCard.lab(forKitID: "WGS2026", inName: true) == nil)
    #expect(KitCard.folderKit(of: URL(fileURLWithPath: "/kits/WGS2026/sample_R1.fq.gz")) == nil)
    #expect(KitCard.person(around: "00000", in: ["00000_bwa-mem_hg38_sorted.bam"]) == nil)
}

@Test func sequencingComFileNamesGiveKitLabAndPerson() {
    let name = "sqwn0001sqwn0001-SQWN0001-30x-WGS-Sequencing_com-11-07-26.1.fq.gz"
    #expect(KitCard.sequencingComKit(fileName: name) == "SQWN0001")
    #expect(KitCard.sequencingComKit(fileName: "GFX0000001_R1.fastq.gz") == nil)
    #expect(KitCard.lab(forKitID: "SQWN0001") == "Sequencing")
    for kit in ["SQNA0001", "SQ0002LV", "SQX000B7", "SQ000N6H", "SQCL0002"] { #expect(KitCard.lab(forKitID: kit) == "Sequencing") }
    #expect(KitCard.lab(forKitID: "SQUIRREL") == nil)
    // MyHeritage's kit alone in SM (its tag only in LB): the kit ID names the lab.
    for kit in ["GRC999000001", "GRC999000002", "GRC999000003"] { #expect(KitCard.lab(forKitID: kit) == "MyHeritage") }
    #expect(KitCard.lab(forKitID: "GRCh37") == nil && KitCard.lab(forKitID: "GRC2603") == nil)
    #expect(KitCard.sequencingComKit(fileName: "sq0002lvsq0002lv-SQ0002LV-30x-WGS-Sequencing_com-01-02-25.1.fq.gz") == "SQ0002LV")
    #expect(KitCard.sequencingComDate(fileName: name) == "2026-11-07")
    #expect(KitCard.person(around: "SQWN0001", in: [name, "PersonC-sqwn0001"]) == "PersonC")
    let read = InstrumentDetector.detect(readName: "ML150000001L1C001R01000000257/1")
    #expect(read?.vendor == "MGI" && read?.flowcell == "ML150000001")
}


@Test func theProcessorsTemperatureIsItsHottestDieSensor() {
    let sensors = [(name: "PMU tdie1", celsius: 60.4), (name: "PMU tdie3", celsius: 64.8), (name: "NAND CH0 temp", celsius: 70.0),
                   (name: "gas gauge battery", celsius: 28.0)]
    #expect(Thermals.hottestProcessor(sensors) == 64.8)
    // Older chips name their CPU clusters instead.
    #expect(Thermals.hottestProcessor([(name: "pACC MTR Temp Sensor2", celsius: 51), (name: "NAND CH0 temp", celsius: 40)]) == 51)
    #expect(Thermals.hottestProcessor([(name: "gas gauge battery", celsius: 28)]) == nil)
    // This Mac's own sensors read without root, in a sane range.
    for sensor in Thermals.sensors() { #expect((-40...150).contains(sensor.celsius)) }
    for ssd in Thermals.ssds() { #expect((0...120).contains(ssd.celsius), "\(ssd.name)") }
}

@Test func myHeritagesSampleNameHoldsTheKitBeforeItsTags() {
    let sample = "GRC999000001_MH-LCG-PILOT-fastqRND_TwiP1-1_TRi250818a-C05_UGp1-C05"
    #expect(KitCard.sampleKit(sample: sample, library: "GRC999000001") == "GRC999000001")
    #expect(KitCard.sampleKit(sample: sample, library: nil) == "GRC999000001")
    #expect(KitCard.lab(forSample: sample) == "MyHeritage")
    // Other names stay as they are.
    #expect(KitCard.sampleKit(sample: "GFX0000001", library: "GFX0000001") == nil)
    #expect(KitCard.sampleKit(sample: "ULMEDCB00001_ULMEDCB00001", library: nil) == nil || KitCard.repeatedOnce("ULMEDCB00001_ULMEDCB00001") == "ULMEDCB00001")
    #expect(KitCard.isPlaceholder(KitCard.Fact(key: .kitID, value: sample, source: "@RG SM")))
}

@Test func factsOfTheFilesFollowTheFilesHaplogroupsStay() {
    #expect(KitCard.isFromFiles(KitCard.Fact(key: .kitID, value: "GRC999000001", source: "@RG SM")))
    #expect(KitCard.isFromFiles(KitCard.Fact(key: .coverage, value: "2.0x", source: "Full Statistics (samtools coverage)")))
    #expect(KitCard.isFromFiles(KitCard.Fact(key: .sourceFormat, value: "CRAM", source: "file")))
    #expect(!KitCard.isFromFiles(KitCard.Fact(key: .yHaplogroup, value: "R-YP4649", source: "YFull tree v14.06.0 on x.bam")))
    #expect(!KitCard.isFromFiles(KitCard.Fact(key: .person, value: "x", source: "typed")))
}

@Test func aFactKnowsItsOriginFileAndTree() throws {
    // Written before origins were kept: read from the words of the source.
    let old = #"{"facts":[{"key":"yHaplogroup","value":"N-FT269439","source":"Man 1 of a mixed sample, split from GFX0000002.bam"},"#
        + #"{"key":"mtHaplogroup","value":"H1*","source":"YFull MTree v1.02.24043_2026-09-22, 46 mutations on the path; haplogrep (PhyloTree) H1 on GFX0000002.bam: quality 0.95, 9 variants"},"#
        + #"{"key":"kitID","value":"GFX0000002","source":"@RG SM"},{"key":"person","value":"x","source":"typed"},"#
        + #"{"key":"yChip","value":"R-Z92","source":"yleaf on 23andMe v5’s Y SNPs only"}]}"#
    let card = try JSONDecoder().decode(KitCard.self, from: Data(old.utf8))
    #expect(card.origin(.yHaplogroup) == .split && card.fact(.yHaplogroup)?.file == "GFX0000002.bam")
    #expect(card.origin(.mtHaplogroup) == .haplogroup && card.fact(.mtHaplogroup)?.tree == "1.02.24043_2026-09-22")
    #expect(card.origin(.kitID) == .file && card.origin(.person) == .typed && card.origin(.yChip) == .haplogroup)
    // Kept through a round trip.
    let again = try JSONDecoder().decode(KitCard.self, from: JSONEncoder().encode(card))
    #expect(again == card)
    // A chip's own calls are the chip's.
    #expect(KitCard.Origin(source: "haplogrep on ez1234.vcf (chip, 30 mtDNA variants): quality 0.90") == .chip)
}

@Test func oneWriterPutsAKitsHaplogroupsOnItsCard() {
    var results = HaplogroupResults()
    results.yfull = YFullHaplogroup(branch: "N-L708", path: ["N", "N-L708"], derived: 9, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "14.06.0")
    var card = KitCard()
    card.takeHaplogroups(results, file: "GFX0000002.bam", build: "GRCh37", split: nil)
    #expect(card[.yHaplogroup] == "N-L708" && card.fact(.yHaplogroup)?.tree == "14.06.0" && card.origin(.yHaplogroup) == .haplogroup)
    // Taken apart: man 1's, whatever the whole file read.
    let man = PersonSplit.Man(label: "Man 1", mt: "H1", share: 0.75, file: "/x/man1.bam",
                              yfull: YFullHaplogroup(branch: "N-FT269439", path: [], derived: 5, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "14.06.0"))
    let split = PersonSplit.Result(men: [man], mt: [], ySites: 0, pairs: [], ties: 0, madeAt: .now)
    card.takeHaplogroups(results, file: "GFX0000002.bam", build: "GRCh37", split: split)
    #expect(card[.yHaplogroup] == "N-FT269439" && card.origin(.yHaplogroup) == .split && card[.mtHaplogroup] == "H1?" && card[.yChip] == nil)
}

@Test func aMovedKitIsFoundByItsFilesNotItsArchive() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "reloc-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? fm.removeItem(at: root) }
    let disk = root.appending(path: "KIT", directoryHint: .isDirectory)
    let moved = disk.appending(path: "@kit", directoryHint: .isDirectory)
    let archive = disk.appending(path: "archive", directoryHint: .isDirectory)
    for folder in [moved, archive] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    let big = Data(count: Int(KitRelocation.bigFile) + 1)
    try big.write(to: moved.appending(path: "lab.cram"))
    try big.write(to: archive.appending(path: "lab.cram"))
    let missing = root.appending(path: "old/@kit", directoryHint: .isDirectory)
    let files = ["lab.cram": Int64(big.count), "lab.cram.crai": 10]
    #expect(KitRelocation.find(missing: missing, files: files, roots: [disk]).map(KitRelocation.real) == KitRelocation.real(moved))
    #expect(KitRelocation.find(missing: missing, files: files, roots: [disk], excluding: [moved.path]).map(KitRelocation.real) == KitRelocation.real(archive))
    #expect(KitRelocation.find(missing: missing, files: files, roots: [disk], excluding: [moved.path, archive.path]) == nil)
    #expect(KitRelocation.find(missing: missing, files: ["lab.cram.crai": 10], roots: [disk]) == nil)
}

@Test func aBiocampusFASTQKitIsRecognizedByItsSampleNumber() throws {
    // @person-b's kit (15 November 2026): 000006543210-E250000001_L01_UDB-401_1.fq.gz, the lab's lane file beside its folder.
    let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-biocampus-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    func lane(_ flowcell: String, day: String) throws -> SequencingInput {
        let folder = root.appending(path: "6543210/\(flowcell)_L01", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("R2100000000001\t\(flowcell)\tL01\t000006543210\tNULL\tNULL\tPE\t\(day)_01:30:10\tNoMapping\n".utf8)
            .write(to: root.appending(path: "6543210/\(flowcell)_L01.txt"))
        let r1 = folder.appending(path: "000006543210-\(flowcell)_L01_UDB-401_1.fq.gz"), r2 = folder.appending(path: "000006543210-\(flowcell)_L01_UDB-401_2.fq.gz")
        try Data("x".utf8).write(to: r1)
        try Data("x".utf8).write(to: r2)
        return SequencingInput(kind: .fastqPair, files: [r1, r2], name: "\(flowcell)_L01", lane: "1", size: 2)
    }
    let first = try lane("E250000001", day: "2024-11-13"), top = try lane("E250000002", day: "2026-04-19")
    let card = KitCard.fromFASTQ([(first, nil, nil), (top, nil, nil)])
    #expect(card[.kitID] == "654321" && card[.lab] == "Biocampus" && card[.sample] == "000006543210")
    #expect(card.fact(.kitID)?.source.contains("000006543210") == true)
    // The library barcode (UDB-401) is no person; the day is the lab's own, the earliest of the two runs, not the download's.
    #expect(KitCard.person(around: "654321", in: [first.files[0].lastPathComponent, "6543210"]) == nil)
    #expect(card[.testDate] == "2024-11-13" && card.fact(.testDate)?.source.contains("earliest of 2 days") == true)
    // A one-lane kit says no more than the lane; a lane with no file beside it falls back to the other rules.
    #expect(KitCard.fromFASTQ([(first, nil, nil)]).fact(.testDate)?.source == "the lab’s lane file E250000001_L01.txt")
    #expect(KitCard.laneFileDate(for: root.appending(path: "none/x.fq.gz")) == nil)
    // Names that are no Biocampus's, and the kit as the padded number itself.
    #expect(KitCard.biocampusSample(fileName: "GFX0000001-R1.fastq.gz") == nil && KitCard.biocampusSample(fileName: "123456789012-E1_L01_x_1.fq.gz") == nil)
    #expect(KitCard.lab(forKitID: "000006543210") == "Biocampus" && KitCard.lab(forKitID: "654321") == nil)
    // A card stored by the earlier rules (the padded sample and the flow cell as the kit, the barcode as the person) is cleaned.
    let stale = KitCard.Fact(key: .kitID, value: "000006543210-E250000001", source: "file name", origin: nil, file: nil, tree: nil)
    let barcode = KitCard.Fact(key: .person, value: "UDB", source: "folder or file name around the kit ID", origin: nil, file: nil, tree: nil)
    #expect(KitCard.isPlaceholder(stale) && KitCard.isPlaceholder(barcode))
    #expect(!KitCard.isPlaceholder(KitCard.Fact(key: .kitID, value: "654321", source: "file name", origin: nil, file: nil, tree: nil)))
}

@Test func aCardCarriedByAFileLosesWhatEarlierRulesGotWrong() {
    // The joined FASTQ of @person-b kept the card the earlier rules made: the sample and flow cell as the kit ID, the barcode as the
    // person, the download day as the day sequenced. Read back, none of them stands in the way of what the lab's files say now.
    var card = KitCard()
    card.add(.kitID, "000006543210-E250000001", source: "file name")
    card.add(.person, "UDB", source: "folder or file name around the kit ID")
    card.add(.testDate, "2026-11-15", source: "file date (may be the download date)")
    card.add(.instrument, "MGI DNBSEQ-T7", source: "read names")
    let carried = card.carried
    #expect(carried[.kitID] == nil && carried[.person] == nil && carried[.testDate] == nil && carried[.instrument] == "MGI DNBSEQ-T7")
    // A date the lab wrote stays.
    var dated = KitCard()
    dated.add(.testDate, "2024-11-13", source: "the lab’s lane file E250000001_L01.txt")
    #expect(dated.carried[.testDate] == "2024-11-13")
}

struct UnpackPartsTests {
    @Test func collateFilesGrowWithTheBAM() {
        #expect(Pipelines.collateFiles(forGigabytes: 10) == 64 && Pipelines.collateFiles(forGigabytes: 46) == 64)
        #expect(Pipelines.collateFiles(forGigabytes: 92) == 128 && Pipelines.collateFiles(forGigabytes: 500) == 192)
    }

    @Test func everyPairIsInExactlyOnePartAndThePartsAreEven() {
        // The pair key's 100 values (the smaller of a read's position and its mate's, mod 100) cut by the edges, as samtools reads them.
        func part(_ key: Int, _ edges: [Int]) -> [Int] { (0..<(edges.count - 1)).filter { key >= edges[$0] && key < edges[$0 + 1] } }
        for parts in [2, 3, 4, 6, 8, 9] {
            for unplaced in [0.0, 0.084, 0.3] {
                let edges = Pipelines.unpackEdges(parts, unplacedShare: unplaced)
                #expect(edges.first == 0 && edges.last == 100 && edges.count == parts + 1 && zip(edges, edges.dropFirst()).allSatisfy { $0 < $1 })
                #expect(Pipelines.unpackExpressions(parts, unplacedShare: unplaced).count == parts)
                var share = [Double](repeating: 0, count: parts)
                for key in 0..<100 {
                    let hits = part(key, edges)
                    #expect(hits.count == 1, "key \(key) is in parts \(hits) of \(parts)")
                    share[hits[0]] += (1 - unplaced) / 100
                }
                share[0] += unplaced  // the pairs with no position: key 0
                // Each part near the fair share, but part 1 when the unplaced reads alone pass it.
                for (i, s) in share.enumerated() where !(i == 0 && unplaced > 1 / Double(parts)) {
                    #expect(abs(s - 1 / Double(parts)) < 0.02 + 1 / Double(parts) * 0.12, "\(parts) parts, \(unplaced) unplaced: \(share)")
                }
            }
        }
        #expect(Pipelines.unpackExpressions(1).isEmpty)
        #expect(Pipelines.unpackExpressions(2) == ["\(Pipelines.pairKey) < 50", "\(Pipelines.pairKey) >= 50"])
    }
}

@Test func aDNKNasledieKitIsRecognizedByItsOrderNumberInTheFolder() throws {
    // Two kits of 21 November 2026: the order X000001 and its second sample X000001-2; the files say only brg3 / brg2.
    #expect(KitCard.lab(forKitID: "X000001") == "DNK-Nasledie" && KitCard.lab(forKitID: "X000001-2") == "DNK-Nasledie")
    #expect(KitCard.lab(forKitID: "X00000") == nil && KitCard.lab(forKitID: "X0000011") == nil && KitCard.lab(forKitID: "SQX000B7") == "Sequencing")
    #expect(KitCard.knownLabs.contains("DNK-Nasledie"))
    func lane(_ path: String) -> SequencingInput {
        let r1 = URL(fileURLWithPath: "/tmp/\(path)/brg3_L00_R1.fq.gz"), r2 = URL(fileURLWithPath: "/tmp/\(path)/brg3_L00_R2.fq.gz")
        return SequencingInput(kind: .fastqPair, files: [r1, r2], name: "brg3", lane: "0", size: 2)
    }
    // The kit's folder, with a forum handle's @ in front of the outer one, or the folder above it.
    for path in ["@X000001/X000001", "X000001", "@X000001/brg3-lane"] {
        let card = KitCard.fromFASTQ([(lane(path), nil, nil)])
        #expect(card[.kitID] == "X000001" && card[.lab] == "DNK-Nasledie" && card[.sample] == "brg3", "\(path)")
    }
    // Nothing in the folders: the file name's sample stays the kit, with no lab, as before.
    let plain = KitCard.fromFASTQ([(lane("kits/somebody"), nil, nil)])
    #expect(plain[.kitID] == "brg3" && plain[.lab] == nil)
    // A name whose own kit has a lab is left alone.
    let own = SequencingInput(kind: .fastqPair, files: [URL(fileURLWithPath: "/tmp/X000001/GFX0000001_R1.fastq.gz"), URL(fileURLWithPath: "/tmp/X000001/GFX0000001_R2.fastq.gz")], name: "x", lane: nil, size: 2)
    #expect(KitCard.fromFASTQ([(own, nil, nil)])[.lab] == "Dante")
}

@Test func aToolRepeatingItselfDoesNotFillTheLog() throws {
    // bcftools wrote one error per position (5 GB in five minutes): a line is written 20 times, then counted.
    let url = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-log-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: url) }
    let (_, continuation) = AsyncStream<RunEvent>.makeStream()
    let sink = LogSink(url: url, continuation: continuation)
    let flood = String(repeating: "[E::faidx_adjust_position] The sequence \"20\" was not found\n", count: 1_000)
    sink.append(Data(flood.utf8), from: "bcftools", stream: "a")
    sink.append(Data("[M::process] Processed 1 reads\n[M::process] Processed 2 reads\n".utf8), from: "bcftools", stream: "b")
    sink.close()
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(text.split(separator: "\n").filter { $0 == "[bcftools] [E::faidx_adjust_position] The sequence \"20\" was not found" }.count == LogSink.repeatLimit)
    // An aligner's line per batch: one a minute in the log, the rest counted.
    #expect(text.contains("Processed 1 reads") && !text.contains("Processed 2 reads"))
    #expect(text.contains("# 1 of the aligner's lines, one per batch, were not written"), "\(text.suffix(300))")
    #expect(text.contains("980 lines of the tools' output were not written"), "\(text.suffix(300))")
    // Two processes of one tool writing at once keep their lines whole.
    let url2 = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-log-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: url2) }
    let sink2 = LogSink(url: url2, continuation: continuation)
    sink2.append(Data("first half of A".utf8), from: "bcftools", stream: "a")
    sink2.append(Data("B whole\n".utf8), from: "bcftools", stream: "b")
    sink2.append(Data(", second half\n".utf8), from: "bcftools", stream: "a")
    sink2.close()
    let lines = try String(contentsOf: url2, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(lines == ["[bcftools] B whole", "[bcftools] first half of A, second half"])
}
