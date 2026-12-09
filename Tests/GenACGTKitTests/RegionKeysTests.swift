import Foundation
import Testing
@testable import GenACGTKit

@Suite("The panel step's positions kept as integers")
struct RegionKeysTests {
    @Test("Keys give regions(for:)'s positions and chunks(_:count:)'s cuts, with the extra sites added", arguments: [1, 2, 3])
    func sameAsRegions(seed: Int) {
        var random = SeededRandom(seed: UInt64(seed))
        let contigs = [Contig(name: "chr1", length: 1_000_000), Contig(name: "chr2", length: 800_000), Contig(name: "chrX", length: 500_000),
                       Contig(name: "chrY", length: 400_000), Contig(name: "chrM", length: 16_569), Contig(name: "chrUn_x", length: 10_000)]
        let names = ["1", "chr2", "X", "Y", "MT", "chrM", "7", "Un_x"]
        var sites: [ManifestSite] = []
        for i in 0..<4_000 {
            let chrom = names[random.next(names.count)]
            let position = 1 + random.next(300_000)
            sites.append(ManifestSite(rsid: "rs\(i)", chrom: chrom, position: position, outputChrom: chrom, outputPosition: position))
        }
        let manifest = MicroarrayManifest(sites: sites, build: nil, outputBuild: nil, hasOutputPositions: false, skippedLines: 0)
        let extra: [(chrom: String, position: Int)] = (0..<1_500).map { _ in ("Y", 1 + random.next(300_000)) } + (1...200).map { ("MT", $0) }
        var joined = manifest
        joined.sites += extra.map { ManifestSite(rsid: ".", chrom: $0.chrom, position: $0.position, outputChrom: $0.chrom, outputPosition: $0.position) }
        let old = MicroarrayExport.regions(for: joined, contigs: contigs)
        let keys = MicroarrayExport.regionKeys(manifest: manifest, extra: extra, contigs: contigs)
        let regions = keys.map { MicroarrayExport.region($0, contigs: contigs) }
        #expect(regions.map(\.contig) == old.map(\.contig))
        #expect(regions.map(\.position) == old.map(\.position))
        for count in [1, 7, 36] {
            let oldChunks = MicroarrayExport.chunks(old, count: count)
            let ranges = MicroarrayExport.chunkRanges(keys.count, count: count)
            #expect(ranges.map(\.count) == oldChunks.map(\.count))
            #expect(MicroarrayExport.chunkRanges(0, count: count).isEmpty)
        }
    }

    @Test("The extra Y sites from positions alone are the markers' ones, lifted to GRCh37 too")
    func extraSitesFromPositions() {
        let yleaf = [YMarker(name: "M1", haplogroup: "A", position: 2_781_404, ancestral: "G", derived: "C"),
                     YMarker(name: "M2", haplogroup: "B", position: 0, ancestral: "A", derived: "G")]
        let yfull = [YFullMarker(node: 1, name: "Y1", position: 2_781_442, ancestral: "C", derived: "T"),
                     YFullMarker(node: 2, name: "Y2", position: 2_781_404, ancestral: "G", derived: "C"),
                     YFullMarker(node: 3, name: "Y3", position: 9_000_000, ancestral: "A", derived: "T")]
        let chain = ChainFile(text: "chain 100 chrY 57227415 + 2000000 3000000 chrY 59373566 + 2100000 3100000 1\n1000000\n")
        for build in [GenomeBuild.grch38, .grch37, .t2t] {
            let old = VCFPanel.extraSites(build: build, mitochondrionLength: 16_569, yleaf: yleaf, yfull: yfull,
                                          chainHg38ToHg19: build == .grch37 ? chain : nil)
            let new = VCFPanel.extraSites(build: build, mitochondrionLength: 16_569, yleafPositions: yleaf.map(\.position),
                                          yfullPositions: yfull.map(\.position), chainHg38ToHg19: build == .grch37 ? chain : nil)
            #expect(new.map(\.chrom) == old.map(\.chrom))
            #expect(new.map(\.position) == old.map(\.position))
        }
    }
}
