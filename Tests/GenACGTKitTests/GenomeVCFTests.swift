import Foundation
import Testing
@testable import GenACGTKit

/// A lab's genome VCF read for haplogroups before its BAM or CRAM is built (22 December 2026).
@Suite("Genome VCF") struct GenomeVCFTests {
    private func vcf(_ lines: [String]) -> GenomeVCF {
        var v = GenomeVCF()
        for line in lines { v.add(Substring(line.replacingOccurrences(of: " ", with: "\t"))) }
        return v
    }

    @Test func aPlainVCFCountsOnlyItsLines() {
        let v = vcf(["chrY 100 . G A 50 PASS . GT:AD:DP 1/1:0,20:20", "chrY 200 . C T 50 PASS . GT 1",
                     "chrY 300 . C T 50 LowQual . GT:AD 1/1:0,9", "chrY 400 . CA C 50 PASS . GT:AD 1/1:0,9", "chr2 100 . G A 50 PASS . GT 1/1"])
        let calls = v.pileup(at: [100, 150, 200, 300, 400]) { _ in "G" }
        #expect(v.yBlocks.isEmpty && v.mtBlocks.isEmpty && Set(calls.keys) == [100, 200])
        #expect(calls[100]?.counts == [20, 0, 0, 0] && calls[200]?.called?.base == "T")
    }

    @Test func aGVCFsBlocksReadAsTheReference() {
        let v = vcf(["chrY 100 . G <NON_REF> . . END=199 GT:DP:GQ:MIN_DP 0/0:30:60:12", "chrY 200 . G A,<NON_REF> 50 PASS . GT:AD:DP 1/1:1,20,0:21",
                     "chrY 201 . C <NON_REF> . . END=300 GT:DP:GQ:MIN_DP 0/0:2:3:1", "chrY 301 . C <NON_REF> . . END=400 GT:DP 0/0:0",
                     "chrY 500 . T . . . END=600;MIN_DP=9 GT:DP 0:9"])
        let calls = v.pileup(at: [150, 200, 250, 350, 550]) { _ in "C" }
        #expect(calls[150] == PileupCall(depth: 12, counts: [0, 12, 0, 0]))
        #expect(calls[200]?.called?.base == "A" && calls[550]?.depth == 9)
        // A block the caller doubts, and one with no reads, are not read. Without the genome no block is.
        #expect(calls[250] == nil && calls[350] == nil)
        #expect(Set(v.pileup(at: [150, 200]) { _ in nil }.keys) == [200])
    }

    @Test func xTellsTheSex() {
        func x(_ het: Int, _ hom: Int) -> ChromosomalSex? {
            vcf((0..<het).map { "X \(20_000_000 + $0) . G A 50 PASS . GT 0/1" } + (0..<hom).map { "X \(21_000_000 + $0) . G A 50 PASS . GT 1/1" }).sex
        }
        #expect(x(10, 300) == .male && x(300, 200) == .female && x(5, 20) == nil)
    }

    @Test func theMitochondrionTakesItsAlleles() {
        let ref = "ACGTACGTAC"
        // A SNP, an insertion, and a deletion.
        #expect(vcf(["chrM 2 . C T 50 PASS . GT 1/1", "chrM 4 . T TT 50 . . GT 1", "chrM 6 . CG C 50 PASS . GT:AD 1/1:0,30"]).mitochondrion(on: ref) == "ATGTTACTAC")
        // Two alleles without reads to choose by, and a failed filter with few reads, can't tell; with many it counts.
        #expect(vcf(["MT 2 . C T 50 PASS . GT 0/1", "MT 3 . G A 50 bad . GT:AD 1/1:0,5", "MT 5 . A G 50 bad . GT:AD 1/1:2,300"]).mitochondrion(on: ref) == "ANNTGCGTAC")
        // A gVCF: what no block covers is unread.
        #expect(vcf(["chrM 3 . G <NON_REF> . . END=8 GT:DP 0/0:300"]).mitochondrion(on: ref) == "NNGTACGTNN")
        // Another chrM than the one given.
        #expect(vcf(["chrM 2 . G T 50 PASS . GT 1/1"]).mitochondrion(on: ref) == nil)
    }

    /// A real VCF by hand: GENACGT_GENOME_VCF, GENACGT_GENOME_FASTA (for a gVCF's blocks), GENACGT_YFULL_PREPARED.
    @Test func realVCF() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["GENACGT_GENOME_VCF"] else { return }
        let url = URL(fileURLWithPath: path), fasta = env["GENACGT_GENOME_FASTA"].map { URL(fileURLWithPath: $0) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../BundledResources").standardizedFileURL
        let bin = root.appending(path: "bin"), data = root.appending(path: "haplogroups")
        let build = BuildDetector.identify(LabGenomeVCF.parseContigs(ForensicsReader.head(of: url, bytes: 1 << 20))).build ?? .grch38
        let yfull = env["GENACGT_YFULL_PREPARED"].map { YFullData(folder: URL(fileURLWithPath: $0)) }
        let start = Date()
        do {
            let y = try await HaplogroupFinder.findY(genomeVCF: url, build: build, reference: fasta, samtools: bin.appending(path: "samtools"),
                                                     bcftools: bin.appending(path: "bcftools"), environment: [:], data: data, yfull: yfull)
            print("VCF Y:", build, y.sex?.title ?? "sex unknown", y.calls.yfull?.branch ?? "none", y.calls.problem ?? "")
        } catch { print("VCF Y:", error is HaplogroupFinder.FemaleVCF ? "female" : error.localizedDescription) }
        do {
            let mt = try await HaplogroupFinder.findMT(genomeVCF: url, reference: fasta, samtools: bin.appending(path: "samtools"),
                                                       bcftools: bin.appending(path: "bcftools"), environment: [:], data: data)
            print("VCF mt:", mt.polymorphisms.joined(separator: " "), "unread", mt.unread?.count ?? 0)
        } catch { print("VCF mt:", error.localizedDescription) }
        print("in", Int(Date().timeIntervalSince(start)), "s")
    }
}
