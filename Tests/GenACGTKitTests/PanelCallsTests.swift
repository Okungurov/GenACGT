import Foundation
import Testing
@testable import GenACGTKit

@Suite("The panel's calls read chunk by chunk, the same as the joined text")
struct PanelCallsTests {
    /// bcftools query lines with what the rules turn on: repeated positions, indels at a SNP, low depth, no call, other
    /// alleles, chr names, a short line, and a missing depth.
    static func query(seed: UInt64, lines: Int) -> String {
        var random = SeededRandom(seed: seed)
        let chroms = ["chr1", "1", "chr2", "chrX", "chrY", "chrM", "MT", "chr22"]
        let alleles = ["A", "C", "G", "T"]
        var out = ""
        var position = 10_000
        for _ in 0..<lines {
            let chrom = chroms[random.next(chroms.count)]
            if random.next(5) != 0 { position += 1 + random.next(400) }
            let ref = random.next(12) == 0 ? "AT" : alleles[random.next(4)]
            let alt: String = switch random.next(8) {
            case 0: "."
            case 1: "A,<*>"
            case 2: "ATT"
            default: alleles[random.next(4)]
            }
            let gt = ["0/0", "0/1", "1/1", "./.", "1", "0|1", "2/2"][random.next(7)]
            let depth = random.next(10) == 0 ? "." : String(random.next(30))
            if random.next(50) == 0 { out += "\(chrom)\t\(position)\n"; continue }
            out += random.next(30) == 0 ? "\(chrom)\t\(position)\t\(ref)\t\(alt)\t\(gt)\n" : "\(chrom)\t\(position)\t\(ref)\t\(alt)\t\(gt)\t\(depth)\n"
        }
        return out
    }

    static func manifest(from text: String) -> MicroarrayManifest {
        var sites: [ManifestSite] = []
        for (i, line) in text.split(separator: "\n").enumerated() where i % 3 == 0 {
            let f = line.split(separator: "\t")
            guard f.count >= 2, let position = Int(f[1]) else { continue }
            sites.append(ManifestSite(rsid: i % 9 == 0 ? "." : "rs\(i)", chrom: String(f[0]), position: position,
                                      outputChrom: String(f[0]), outputPosition: position))
        }
        return MicroarrayManifest(sites: sites, build: nil, outputBuild: nil, hasOutputPositions: false, skippedLines: 0)
    }

    /// The text cut into files at arbitrary bytes (mid-line too), and one missing file.
    static func files(_ text: String, cuts: Int, in folder: URL) throws -> [URL] {
        let bytes = Array(text.utf8)
        var offsets = [0]
        for k in 1..<cuts { offsets.append(bytes.count * k / cuts + k) }
        offsets = offsets.map { min($0, bytes.count) } + [bytes.count]
        var urls: [URL] = []
        for k in 0..<(offsets.count - 1) {
            let url = folder.appending(path: String(format: "calls_%03d.tsv", k))
            try Data(bytes[offsets[k]..<offsets[k + 1]]).write(to: url)
            urls.append(url)
        }
        urls.insert(folder.appending(path: "calls_missing.tsv"), at: urls.count / 2)
        return urls
    }

    @Test("Calls and records as from the joined text, with and without anchoring", arguments: [1, 2, 3])
    func sameAsJoined(seed: Int) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "panelcalls-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = Self.query(seed: UInt64(seed), lines: 4_000)
        let manifest = Self.manifest(from: text)
        let files = try Self.files(text, cuts: 7, in: folder)
        for anchor in [false, true] {
            let joined = anchor ? MicroarrayExport.anchorIndels(text) : text
            let read = PanelCalls.read(files, anchorIndels: anchor, manifest: manifest, minDepth: MicroarrayExport.minDepth)
            #expect(read.calls == MicroarrayExport.parseCalls(joined))
            #expect(read.records == VCFExport.panelRecords(query: joined, manifest: manifest, minDepth: MicroarrayExport.minDepth))
            #expect(!read.records.isEmpty)
            let tablesOnly = PanelCalls.read(files, anchorIndels: anchor, manifest: nil, minDepth: MicroarrayExport.minDepth)
            #expect(tablesOnly.calls == read.calls)
            #expect(tablesOnly.records.isEmpty)
        }
    }

    @Test("The panel VCF written in pieces is header and body byte for byte")
    func writtenFileIsTheSame() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "panelvcf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = Self.query(seed: 7, lines: 8_000)
        let records = VCFExport.panelRecords(query: text, manifest: Self.manifest(from: text), minDepth: MicroarrayExport.minDepth)
        let order = ["1", "2", "X", "Y", "MT"]
        let header = VCFExport.header(sample: "S", build: "GRCh38", contigs: order.map { ($0, 1000) }, source: "x", kind: "panel VCF")
        let url = folder.appending(path: "panel.vcf")
        try "old".write(to: url, atomically: true, encoding: .utf8)
        try VCFExport.write(header: header, records: records, order: order, to: url)
        #expect(try Data(contentsOf: url) == Data((header + VCFExport.body(records, order: order)).utf8))
        let empty = folder.appending(path: "empty.vcf")
        try VCFExport.write(header: header, records: [], order: order, to: empty)
        #expect(try String(contentsOf: empty, encoding: .utf8) == header)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["empty.vcf", "panel.vcf"])
    }
}

/// A fixed sequence, so a failure can be run again.
struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }
}

@Suite("The panel VCF streamed while the chunks are read")
struct PanelVCFStreamTests {
    @Test("Sorted chunks stream to the same file the records write; unsorted chunks say so")
    func sameAsRecords() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "panelstream-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let order = ["1", "2", "22", "X", "Y", "MT"]
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let raw = PanelCallsTests.query(seed: 11, lines: 6_000)
        let sortedText = raw.split(separator: "\n").sorted { a, b in
            let fa = a.split(separator: "\t"), fb = b.split(separator: "\t")
            let ra = rank[BuildDetector.canonical(String(fa[0]))] ?? Int.max, rb = rank[BuildDetector.canonical(String(fb[0]))] ?? Int.max
            return ra != rb ? ra < rb : (Int(fa[1]) ?? 0) < (Int(fb[1]) ?? 0)
        }.map { $0 + "\n" }.joined()
        let manifest = PanelCallsTests.manifest(from: raw)
        let files = try PanelCallsTests.files(sortedText, cuts: 5, in: folder)
        let header = "##test\n#CHROM\n"
        let target = folder.appending(path: "streamed.vcf")
        let streamed = try PanelVCFStream.write(header: header, files: files, manifest: manifest, minDepth: MicroarrayExport.minDepth,
                                                order: order, to: target)
        let records = VCFExport.panelRecords(query: sortedText, manifest: manifest, minDepth: MicroarrayExport.minDepth)
        let expected = folder.appending(path: "expected.vcf")
        try VCFExport.write(header: header, records: records, order: order, to: expected)
        #expect(streamed.outOfOrder == nil)
        #expect(streamed.sites == records.count)
        #expect(streamed.called == records.filter { $0.genotype != nil }.count)
        #expect(try Data(contentsOf: target) == Data(contentsOf: expected))

        let unsortedTarget = folder.appending(path: "unsorted.vcf")
        let unsorted = try PanelVCFStream.write(header: header, files: try PanelCallsTests.files(raw, cuts: 5, in: folder),
                                                manifest: manifest, minDepth: MicroarrayExport.minDepth, order: order, to: unsortedTarget)
        #expect(unsorted.outOfOrder != nil)
        #expect(!FileManager.default.fileExists(atPath: unsortedTarget.path))
    }

    @Test("Lines on a contig the header does not declare are left out, and the stream stays sorted")
    func undeclaredContigs() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "panelstream-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // As PersonC's GRCh38 export had them: chip positions lifted onto unplaced contigs, after chrM in the header's order.
        let text = """
        chr1\t100\tA\tG\t0/1\t20
        chr1\t200\tC\t.\t0/0\t18
        chrM\t73\tA\tG\t1/1\t900
        chr1_KI270706v1_random\t126672\tG\tA\t0/1\t12
        chr4_GL000008v2_random\t540\tT\t.\t0/0\t9
        """ + "\n"
        let manifest = PanelCallsTests.manifest(from: text)
        let files = try PanelCallsTests.files(text, cuts: 2, in: folder)
        let order = ["1", "MT"]
        let target = folder.appending(path: "streamed.vcf")
        let streamed = try PanelVCFStream.write(header: "#h\n", files: files, manifest: manifest, minDepth: MicroarrayExport.minDepth,
                                                order: order, to: target)
        #expect(streamed.outOfOrder == nil)
        #expect(streamed.sites == 3)
        let body = try String(contentsOf: target, encoding: .utf8)
        #expect(!body.contains("random"))
        let records = VCFExport.panelRecords(query: text, manifest: manifest, minDepth: MicroarrayExport.minDepth)
        #expect("#h\n" + VCFExport.body(records, order: order) == body)
    }
}

