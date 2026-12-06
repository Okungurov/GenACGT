import CryptoKit
import Foundation
import Testing
@testable import GenACGTKit

@Suite struct KnownReferencesTests {
    private func header(_ contigs: [Contig], ur: String? = nil) -> String {
        "@HD\tVN:1.6\tSO:coordinate\n" + contigs.map { "@SQ\tSN:\($0.name)\tLN:\($0.length)" + (ur.map { "\tUR:\($0)" } ?? "") }.joined(separator: "\n") + "\n"
    }

    private func status(_ name: String, _ contigs: [Contig]) -> ReferenceStatus {
        ReferenceStatus(fasta: URL(fileURLWithPath: "/tmp/refs/\(name)"), compression: .none, contigs: contigs,
                        identity: BuildDetector.identify(contigs), hasFAI: true, hasBWAIndex: false, bwaIndexBytes: 0, hasDict: false)
    }

    /// GRCh38's main chromosomes (lengths as every GRCh38 has them), with chr names.
    private let main38: [Contig] = zip((1...22).map { "chr\($0)" } + ["chrX", "chrY", "chrM"],
                                       [248_956_422, 242_193_529, 198_295_559, 190_214_555, 181_538_259, 170_805_979, 159_345_973, 145_138_636,
                                        138_394_717, 133_797_422, 135_086_622, 133_275_309, 114_364_328, 107_043_718, 101_991_189, 90_338_345,
                                        83_257_441, 80_373_285, 58_617_616, 64_444_167, 46_709_983, 50_818_468, 156_040_895, 57_227_415, 16_569])
        .map { Contig(name: $0.0, length: $0.1) }

    @Test func theShippedListKnowsTheLabsReferences() throws {
        let known = KnownReferences.shared
        #expect(known.count >= 11)
        let ids = Set(known.map(\.id))
        #expect(ids.isSuperset(of: ["hs37d5", "b37", "hg19", "grch38-noalt", "hs38DH", "hg38", "grch38-gdc", "chm13v2"]))
        // Each has a signature and a build; every one GenACGT downloads has its address.
        #expect(known.allSatisfy { $0.signature.count == 64 && $0.genomeBuild != nil })
        #expect(known.first { $0.id == "hs38DH" }?.download?.sourcePacking == "plain")
        #expect(known.first { $0.id == "grch38-gdc" }?.download?.sourcePacking == "tar:GRCh38.d1.vd1.fa")
        // Every one in the mirror has the FASTA MD5 its download is checked against: nine (b37 and NCBI's other three are read by
        // hs37d5 and hs38DH, and come from their sources).
        let mirrored = known.filter { $0.mirrorFile != nil }
        // From version 2 of the record (24 November 2026) each is its FASTA in a .tar.xz, unpacked with tar.
        #expect(mirrored.count == 9 && mirrored.allSatisfy { $0.fastaMD5?.count == 32 && $0.mirrorFile == $0.fileName + ".tar.xz" && $0.download != nil })
        #expect(mirrored.allSatisfy { $0.download?.withMirror.mirrorPacking == "tar:" + $0.fileName })
        // The catalog's own downloads take the list's MD5 and mirror (no mirror while the record is unpublished).
        let hs37d5 = ReferenceCatalog.all.first { $0.fileName == "hs37d5.fa" }?.withMirror
        #expect(hs37d5?.fastaMD5 == "12a0bed94078e2d9e8c00da793bbc84e")
    }

    /// T2T-CHM13 and its two Y-masked copies have the same contigs: a header's M5 for chrY and chrM tells them, and a CRAM of
    /// one is not read with another.
    @Test func theYMaskedT2TsAreToldByTheirMD5s() {
        let known = KnownReferences.shared
        guard let plain = known.first(where: { $0.id == "chm13v2" }) else { Issue.record("no chm13v2"); return }
        let contigs = (1...25).map { Contig(name: "c\($0)", length: $0) }  // stands for T2T's contigs: only the signature matters
        var list = known.filter { $0.signature == plain.signature }
        list = list.map { var e = $0; e.signature = KnownReferences.signature(contigs); e.contigs = contigs.count; return e }
        #expect(list.count == 3)
        let masked = list.first { $0.id == "chm13v2-maskedY-rCRS" }!.md5!
        #expect(KnownReferences.identify(contigs, md5: masked, among: list)?.id == "chm13v2-maskedY-rCRS")
        #expect(KnownReferences.identify(contigs, md5: ["chrY": masked["chrY"]!, "chrM": plain.md5!["chrM"]!], among: list)?.id == "chm13v2-maskedY")
        #expect(KnownReferences.identify(contigs, md5: plain.md5!, among: list)?.id == "chm13v2")
        #expect(KnownReferences.conflict(masked, plain.md5!) && !KnownReferences.conflict(masked, masked))
    }

    /// The list's signatures were made outside Swift (from each source's .fai): T2T-CHM13's 25 contigs must give the same.
    @Test func theSignatureIsTheListsOwn() {
        let chm13: [(String, Int)] = [("chr1", 248387328), ("chr2", 242696752), ("chr3", 201105948), ("chr4", 193574945), ("chr5", 182045439),
            ("chr6", 172126628), ("chr7", 160567428), ("chr8", 146259331), ("chr9", 150617247), ("chr10", 134758134), ("chr11", 135127769),
            ("chr12", 133324548), ("chr13", 113566686), ("chr14", 101161492), ("chr15", 99753195), ("chr16", 96330374), ("chr17", 84276897),
            ("chr18", 80542538), ("chr19", 61707364), ("chr20", 66210255), ("chr21", 45090682), ("chr22", 51324926), ("chrX", 154259566),
            ("chrY", 62460029), ("chrM", 16569)]
        #expect(KnownReferences.identify(chm13.map { Contig(name: $0.0, length: $0.1) })?.id == "chm13v2")
    }

    @Test func aHeaderIsToldByItsContigsInAnyOrder() {
        let alt = main38 + [Contig(name: "chr1_KI270706v1_random", length: 175_055), Contig(name: "HLA-A*01:01:01:01", length: 3_503)]
        let entry = KnownReference(id: "test", title: "Test GRCh38", build: "GRCh38", contigs: alt.count,
                                   signature: KnownReferences.signature(alt), fileName: "t.fa", source: "here", note: "")
        #expect(KnownReferences.identify(alt.reversed(), among: [entry])?.id == "test")
        #expect(KnownReferences.identify(main38, among: [entry]) == nil)
        let need = ReferenceNeed(SAMHeaderParser.forensics(header: header(alt, ur: "file:///data/ref/GRCh38_full_analysis_set_plus_decoy_hla.fa")), among: [entry])
        #expect(need.known?.id == "test" && need.labFileName == "GRCh38_full_analysis_set_plus_decoy_hla.fa")
        #expect(need.described.hasPrefix("GRCh38 with HLA contigs, chromosomes named chr1…"))
    }

    @Test func aBiggerFASTAReadsAFileOfTheSameSequenceButNotAcrossUCSCsHg38() {
        let decoy = main38 + [Contig(name: "chrUn_JTFH01000001v1_decoy", length: 25_139)]
        let hg38 = KnownReference(id: "hg38", title: "hg38", build: "GRCh38", contigs: main38.count + 1,
                                  signature: KnownReferences.signature(main38 + [Contig(name: "chr1_KI270706v1_random", length: 175_055)]),
                                  fileName: "hg38.fa", source: "UCSC", note: "")
        #expect(KnownReferences.reads(file: main38, with: decoy, among: []))
        #expect(!KnownReferences.reads(file: decoy, with: main38, among: []))
        // A file made on UCSC's hg38 (the Y's PARs as sequence) is not read by an analysis set that holds its contigs.
        let ucscFile = main38 + [Contig(name: "chr1_KI270706v1_random", length: 175_055)]
        let analysisSet = ucscFile + [Contig(name: "chrEBV", length: 171_823)]
        #expect(!KnownReferences.reads(file: ucscFile, with: analysisSet, among: [hg38]))
        #expect(KnownReferences.reads(file: ucscFile, with: ucscFile, among: [hg38]))
    }

    @Test func aCRAMWaitsForAFASTAWithAllItsContigsABAMTakesItsBuilds() {
        let hla = main38 + [Contig(name: "HLA-A*01:01:01:01", length: 3_503)]
        let noAlt = status("GCA_000001405.15_GRCh38_no_alt_analysis_set.fna", main38)
        var cram = SAMHeaderParser.forensics(header: header(hla))
        cram.isCRAM = true
        #expect(ReferenceGuardian.reference(matching: cram, among: [noAlt]) == nil)
        let bam = SAMHeaderParser.forensics(header: header(hla))
        #expect(ReferenceGuardian.reference(matching: bam, among: [noAlt])?.fasta == noAlt.fasta)
        let full = status("hs38DH.fa", hla + [Contig(name: "chrUn_JTFH01000001v1_decoy", length: 25_139)])
        #expect(ReferenceGuardian.reference(matching: cram, among: [noAlt, full])?.fasta == full.fasta)
    }

    /// The MD5 of a contig as samtools writes it in @SQ M5: capitals, no line breaks, through the .fai.
    @Test func aContigsMD5IsSamtoolsOwn() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-m5-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fasta = folder.appending(path: "t.fa")
        try ">chrM\nacgtN\nACGTA\nC\n>chrY\nGGGG\n".write(to: fasta, atomically: true, encoding: .utf8)
        // name, length, offset, bases per line, bytes per line (as samtools faidx writes them for this file)
        try "chrM\t11\t6\t5\t6\nchrY\t4\t26\t4\t5\n".write(to: URL(fileURLWithPath: fasta.path + ".fai"), atomically: true, encoding: .utf8)
        let sums = ContigMD5.of(["chrM", "chrY"], fasta: fasta)
        func md5(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        #expect(sums["chrM"] == md5("ACGTNACGTAC") && sums["chrY"] == md5("GGGG"))
    }
}
