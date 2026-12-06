import Foundation
import Testing
@testable import GenACGTKit

@Suite("Genome progress")
struct GenomeProgressTests {
    let contigs = [Contig(name: "chr1", length: 45_000_000), Contig(name: "chr2", length: 30_000_000),
                   Contig(name: "chrM", length: 16_569), Contig(name: "chrUn_KI270302v1", length: 2_274)]

    @Test func piecesDoneAndBeingReadFallOnTheirChromosomes() {
        let regions = Pipelines.genomeRegions(contigs)
        // chr1: 3 pieces, chr2: 2, chrM: 1. Two ended, three read side by side.
        let map = GenomeProgress.pieces(regions, contigs: contigs, finished: 2, parallel: 3, assembly: "GRCh38")
        #expect(map.chromosomes.map(\.name) == ["1", "2", "MT"])
        #expect(map.chromosomes[0].done == [1...20_000_000, 20_000_001...40_000_000])
        #expect(map.chromosomes[0].running == [40_000_001...45_000_000])
        #expect(map.chromosomes[1].running == [1...20_000_000, 20_000_001...30_000_000])
        #expect(map.chromosomes[2].done.isEmpty && map.chromosomes[2].running.isEmpty)
        #expect(map.current == ["1", "2"])
        #expect(map.currentText == "chr1, chr2")
        #expect(abs(map.chromosomes[0].fraction - 40.0 / 45.0) < 1e-9)
    }

    @Test func everyPieceEndedLeavesNothingBeingRead() {
        let regions = Pipelines.genomeRegions(contigs)
        let map = GenomeProgress.pieces(regions, contigs: contigs, finished: regions.count, parallel: 8)
        #expect(map.current.isEmpty && map.currentText == nil)
        #expect(map.chromosomes.allSatisfy { $0.fraction == 1 })
    }

    @Test func piecesOfSitesCoverTheGenomeWithoutGaps() {
        let sites: [[(chrom: String, position: Int)]] = [
            [("chr1", 100), ("chr1", 30_000_000)],
            [("chr1", 41_000_000), ("chr2", 5_000)],
            [("chr2", 9_000_000), ("chrM", 3_000)],
        ]
        let stretches = GenomeProgress.siteStretches(sites, contigs: contigs)
        #expect(stretches[0].map(\.name) == ["1"] && stretches[0][0].bases == 1...30_000_000)
        #expect(stretches[1].map(\.name) == ["1", "2"])
        #expect(stretches[1][0].bases == 30_000_001...45_000_000 && stretches[1][1].bases == 1...5_000)
        #expect(stretches[2].map(\.name) == ["2", "MT"])
        #expect(stretches[2][0].bases == 5_001...30_000_000 && stretches[2][1].bases == 1...16_569)
        let all = GenomeProgress.pieces(stretches: stretches, contigs: contigs, finished: 3, parallel: 2)
        #expect(all.chromosomes.allSatisfy { $0.fraction == 1 })
        let first = GenomeProgress.pieces(stretches: stretches, contigs: contigs, finished: 1, parallel: 1)
        #expect(first.current == ["1", "2"])
    }
}

/// A real sorted BAM with its .bai, when one is named (GENACGT_BAM_CHECK=/path/x.bam tools/test.sh): its chromosomes come from
/// the header, and a byte halfway through the file falls on a chromosome in the middle of the genome.
@Suite("BAM read position")
struct BAMReadPositionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GENACGT_BAM_CHECK"] != nil))
    func aRealBAMIsMappedByItsIndex() throws {
        let bam = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_BAM_CHECK"]!)
        let map = try #require(BAMReadPosition.load(bam))
        #expect(map.contigs.count > 24)
        let size = Int64(try #require(try bam.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let start = try #require(map.locate(size / 100))
        let middle = try #require(map.locate(size / 2))
        print("BAMCHECK 1%:", map.contigs[start.contig].name, start.position, "50%:", map.contigs[middle.contig].name, middle.position)
        #expect(BuildDetector.canonical(map.contigs[start.contig].name) == "1")
        let genome = try #require(map.progress([size / 2 - 1_000_000, size / 2]))
        #expect(genome.chromosomes.first?.fraction == 1)
        #expect(genome.current.count >= 1)
    }
}

/// A sorted BAM with no index, made by the bundled samtools: a byte early in it falls on chr1, one late on chr2, and the
/// strip says chr1 done once the reader is in chr2.
@Suite("Sorted BAM position without an index",
       .enabled(if: FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "BundledResources/bin/samtools").path)))
struct SortedBAMPositionTests {
    @Test func aByteTellsItsChromosome() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let samtools = repo.appending(path: "BundledResources/bin/samtools")
        let folder = FileManager.default.temporaryDirectory.appending(path: "sortedbam-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var sam = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:10000000\n@SQ\tSN:chr2\tLN:10000000\n"
        // Random sequences, so the blocks don't shrink to nothing: several BGZF blocks per chromosome.
        var generator = SystemRandomNumberGenerator()
        let bases = Array("ACGT")
        for chrom in ["chr1", "chr2"] {
            for i in 0..<20_000 {
                let seq = String((0..<100).map { _ in bases[Int(generator.next() % 4)] })
                sam += "r\(chrom)_\(i)\t0\t\(chrom)\t\(1 + i * 400)\t60\t100M\t*\t0\t0\t\(seq)\t\(String(repeating: "I", count: 100))\n"
            }
        }
        let samFile = folder.appending(path: "x.sam"), bam = folder.appending(path: "x.bam")
        try sam.write(to: samFile, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = samtools
        process.arguments = ["view", "-b", "-o", bam.path, samFile.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let map = try #require(SortedBAMPosition.load(bam))
        #expect(map.contigs.map(\.name) == ["chr1", "chr2"])
        let size = Int64(try #require(try bam.resourceValues(forKeys: [.fileSizeKey]).fileSize))
        let early = try #require(map.locate(size / 10))
        let late = try #require(map.locate(size * 8 / 10))
        #expect(early.contig == 0 && early.position > 0)
        #expect(late.contig == 1)
        let genome = try #require(map.progress([size * 8 / 10]))
        #expect(genome.chromosomes.first?.fraction == 1)

        // The sort that writes straight into markdup: once the unsorted BAM is read (no tool has it open), the step goes along
        // the genome as its output is written, read a few blocks before the output's end: in chr2, the second half of the step.
        let probe = Pipelines.sortIntoBAMProbe(unsorted: folder.appending(path: "unsorted.bam"), output: bam, doing: "marking duplicates")
        let progress = try #require(probe([ProcessInfo.processInfo.processIdentifier]))
        let fraction = try #require(progress.fraction), detail = try #require(progress.detail)
        #expect(fraction > 0.75 && fraction <= 0.99, "\(fraction)")
        #expect(progress.genome?.chromosomes.first?.fraction == 1)
        #expect(detail.hasPrefix("marking duplicates:") && detail.contains("chr2"), "\(detail)")
    }
}
