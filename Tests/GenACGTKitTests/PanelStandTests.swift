import Foundation
import Testing
@testable import GenACGTKit

/// The stand for the panel step's memory (6 December 2026): the 23andMe v5 panel's real positions, the Y and MT sites of a
/// 30x export, synthetic calls, and the step's parts one after another, with the process footprint after each. Off unless
/// GENACGT_PANEL_STAND names the file to write the table to (the step's real run costs 12 minutes; this costs seconds).
@Suite("The panel step's memory, part by part", .enabled(if: ProcessInfo.processInfo.environment["GENACGT_PANEL_STAND"] != nil))
struct PanelStandTests {
    @Test("Footprint after each part of the panel step")
    func footprintByPart() throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_PANEL_STAND"] ?? "/dev/null")
        var lines: [String] = []
        func mark(_ part: String) {
            let mb = (MemoryPeak.footprintBytes(of: getpid()) ?? 0) >> 20
            lines.append("\(part.padding(toLength: 44, withPad: " ", startingAt: 0)) \(mb) MB")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "panelstand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        mark("0 start")
        let panelURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "BundledResources/manifests/23andMe_v5_GRCh37.tsv.gz")
        let panelText = try #require(Gzip.text(of: panelURL))
        mark("1 panel text read (gunzipped)")
        // The panel's lines are rsid, chromosome, position: the BED lines the app reads (chrom, start, start + 1, rsID).
        let bed = "# build=GRCh37\n" + panelText.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.map { line -> String in
            let f = line.split(separator: "\t")
            return "\(f[1])\t\(Int(f[2])! - 1)\t\(f[2])\t\(f[0])"
        }.joined(separator: "\n")
        var manifest = MicroarrayManifest.parse(bed, fileName: "23andMe_v5_GRCh37.bed")
        mark("2 manifest parsed (\(manifest.sites.count) sites)")

        // The Y and MT sites a 30x export adds (synthetic positions spread over chrY and chrM at the same count as the real list:
        // about 430,000 sites in the real run, 1,068,523 in all).
        let extra = (0..<430_000).map { i -> ManifestSite in
            let chrom = i % 5 == 0 ? "MT" : "Y"
            let position = i % 5 == 0 ? (i % 16_569) + 1 : 2_781_480 + i * 7
            return ManifestSite(rsid: ".", chrom: chrom, position: position, outputChrom: chrom, outputPosition: position)
        }
        manifest.sites += extra
        mark("3 panel plus Y and MT (\(manifest.sites.count) sites)")

        let contigs = (1...22).map { Contig(name: "chr\($0)", length: 250_000_000) }
            + [Contig(name: "chrX", length: 155_000_000), Contig(name: "chrY", length: 57_000_000), Contig(name: "chrM", length: 16_569)]
        let regions = MicroarrayExport.regions(for: manifest, contigs: contigs)
        let chunks = MicroarrayExport.chunks(regions, count: 36)
        mark("4 regions sorted and cut into \(chunks.count) chunks")

        var callFiles: [URL] = []
        for (index, chunk) in chunks.enumerated() {
            let url = folder.appending(path: String(format: "calls_%03d.tsv", index))
            var text = ""
            text.reserveCapacity(chunk.count * 40)
            for site in chunk {
                let depth = (site.position % 37) + 1
                text += "\(site.contig)\t\(site.position)\tA\tG\t\(depth % 3 == 0 ? "0/1" : "0/0")\t\(depth)\n"
            }
            try text.write(to: url, atomically: true, encoding: .utf8)
            callFiles.append(url)
        }
        mark("5 chunk files written by the step's calls")

        let read = PanelCalls.read(callFiles, anchorIndels: false, manifest: manifest, minDepth: MicroarrayExport.minDepth)
        mark("6 calls and panel records read (\(read.calls.count) calls, \(read.records.count) records)")

        let table = MicroarrayExport.render(manifest: manifest, calls: read.calls, sex: .male, format: .twentyThreeAndMeV5,
                                            source: "stand")
        mark("7 23andMe table rendered (\(table.text.utf8.count >> 20) MB text)")

        let vcf = folder.appending(path: "panel.vcf")
        let contigsHeader = VCFExport.mainContigs(contigs)
        let header = VCFExport.header(sample: "S", build: "GRCh37", contigs: contigsHeader, source: "stand", kind: "panel VCF")
        try VCFExport.write(header: header, records: read.records, order: contigsHeader.map(\.name), to: vcf)
        mark("8 panel VCF written")

        // Memory is not returned unless asked for: this is what the process keeps once the parts are done.
        malloc_zone_pressure_relief(nil, 0)
        mark("9 after the parts, pressure relief")
        try lines.joined(separator: "\n").appending("\n").write(to: out, atomically: true, encoding: .utf8)
        _ = table
    }
}
