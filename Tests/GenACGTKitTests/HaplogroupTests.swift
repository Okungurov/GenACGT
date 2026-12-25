import Foundation
import SQLite3
import Testing
import PDFKit
@testable import GenACGTKit

@Suite("Haplogroups")
struct HaplogroupTests {
    @Test func pileupCountsSkipIndelsAndMarks() {
        // Reference A: ". , ^]. $" are A; "+2CC" is an insertion; "-1T" a deletion; "*" a deleted base.
        let read = YPicture.parse("chrY\t100\tA\t7\t.,^].$G+2CCg-1T*\tIIIIIII")
        #expect(read?.position == 100 && read?.call.counts == [3, 0, 2, 0] && read?.call.depth == 7)
    }

    @Test func onlyClearAncestralOrDerivedReadsCount() {
        let markers = [YFullMarker(node: 0, name: "M1", position: 1, ancestral: "A", derived: "G"),
                       YFullMarker(node: 1, name: "M2", position: 2, ancestral: "C", derived: "T"),
                       YFullMarker(node: 2, name: "M3", position: 3, ancestral: "C", derived: "T"),
                       YFullMarker(node: 3, name: "M4", position: 4, ancestral: "C", derived: "T"),
                       YFullMarker(node: 4, name: "M5", position: 5, ancestral: "C", derived: "T")]
        let pileup = [1: PileupCall(depth: 3, counts: [0, 0, 3, 0]),     // derived
                      2: PileupCall(depth: 10, counts: [0, 5, 0, 5]),    // no majority
                      3: PileupCall(depth: 3, counts: [3, 0, 0, 0]),     // neither allele
                      4: PileupCall(depth: 2, counts: [0, 0, 0, 2]),     // too few reads
                      5: PileupCall(depth: 9, counts: [0, 9, 0, 0])]     // ancestral
        let states = YFullPredictor.states(markers, pileup: pileup, minReads: 3)
        #expect(states.keys.sorted() == [0, 4])
        #expect(states[0]?.d == 1 && states[0]?.a == 0 && states[4]?.d == 0 && states[4]?.a == 1)
    }

    private static func node(_ id: String, _ children: [Int], _ parent: Int?) -> YFullTree.Node {
        YFullTree.Node(id: id, groups: [[id]], children: children, parent: parent, formed: nil, tmrca: nil)
    }

    /// One probe of a chip can read wrong: ancestral on N-L550's path, with two SNPs below it derived. A genome's marker is read by
    /// many reads, so there an ancestral one weighs as two.
    @Test func aChipsOneBadProbeDoesNotStopTheWalk() {
        let tree = YFullTree(nodes: [Self.node("A0-T", [1], nil), Self.node("N", [2], 0), Self.node("N-CTS1678", [3], 1), Self.node("N-L392", [4], 2),
                                     Self.node("N-L550", [], 3)])
        let counts: [Int: (d: Int, a: Int)] = [1: (8, 0), 2: (1, 0), 3: (0, 1), 4: (2, 0)]
        #expect(YFullPredictor.predict(tree: tree, counts: counts, version: "t")?.branch == "N-CTS1678")
        #expect(YFullPredictor.predict(tree: tree, counts: counts, version: "t", against: HaplogroupFinder.chipAgainst)?.branch == "N-L550")
        #expect(YFullPredictor.predict(tree: tree, counts: counts, version: "t")?.pathDerived == 9)
    }

    /// Below the call a branch reads half its SNPs both ways: two men's reads, not a branch split since this tree.
    @Test func aMixedSampleIsNotReadAsASplitBranch() {
        let tree = YFullTree(nodes: [Self.node("A0-T", [1], nil), Self.node("N", [], 0)])
        let markers = (1...6).map { YFullMarker(node: 1, name: "M\($0)", position: $0, ancestral: "C", derived: "T") }
        let call = YFullHaplogroup(branch: "A0-T", path: ["A0-T"], derived: 3, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "t")
        func reads(_ unclear: Int) -> [Int: PileupCall] {
            Dictionary(uniqueKeysWithValues: (1...6).map { i in
                (i, i <= unclear ? PileupCall(depth: 20, counts: [0, 9, 0, 11]) : PileupCall(depth: 20, counts: i == 6 ? [0, 20, 0, 0] : [0, 0, 0, 20]))
            })
        }
        #expect(YFullPredictor.splitBelow(call, tree: tree, markers: markers, pileup: reads(4)) == nil)
        #expect(YFullPredictor.splitBelow(call, tree: tree, markers: markers, pileup: reads(0)) != nil)
    }

    @Test func chipPanelTakesYAndMTOfGRCh37Panels() {
        let panel = SNPPanel.parse("# build=GRCh37\nrs1\t1\t100\nrs2\tY\t2887824\ni1\tY\t9644653\ni2\tMT\t263\n", name: "chip")
        let chip = ChipPanel(panel: panel)
        #expect(chip?.y == [2887824, 9644653])
        // The chip's own tree: older SNP series only.
        #expect(["Z92", "L1029", "CTS3402", "M417"].allSatisfy(YChipLevel.isOfChipDays))
        #expect(!["YP569", "FGC10329", "Y2915", "BY30715", "FT104228"].contains(where: YChipLevel.isOfChipDays))
        #expect(chip?.mt == [263])
        #expect(ChipPanel(panel: SNPPanel.parse("# build=GRCh38\ni1\tY\t2887824\n", name: "x")) == nil)
    }

    @Test func chipPanelReadFromItsFileIsThePanelsYAndMT() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-chippanel-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // chr names, M for MT, a line with no position, CRLF, no newline at the end.
        let text = "# GenACGT SNP panel: x\n# build=GRCh37\nrs1\t1\t100\nrs2\tchrY\t2887824\r\ni1\tY\t9644653\nbad\tY\tx\ni2\tchrM\t263\ni3\tMT\t16519"
        let file = folder.appending(path: "panel.tsv")
        try text.write(to: file, atomically: true, encoding: .utf8)
        let read = try #require(ChipPanel(file: file, name: "chip"))
        #expect(read.y == [2887824, 9644653] && read.mt == [263, 16519] && read.name == "chip")
        let grch38 = folder.appending(path: "grch38.tsv")
        try "# build=GRCh38\ni1\tY\t2887824\n".write(to: grch38, atomically: true, encoding: .utf8)
        #expect(ChipPanel(file: grch38, name: "x") == nil)
        // The bundled 23andMe v5 panel, when it is there: the same positions as parsing all of it.
        let manifest = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../BundledResources/manifests/23andMe_v5_GRCh37.tsv.gz").standardizedFileURL
        guard let whole = Gzip.text(of: manifest).flatMap({ ChipPanel(panel: SNPPanel.parse($0, name: "23andMe v5")) }) else { return }
        let streamed = try #require(ChipPanel(file: manifest, name: "23andMe v5"))
        #expect(streamed.y == whole.y && streamed.mt == whole.mt && !streamed.y.isEmpty)
    }

    @Test func t2tYReadsLeadAndGRCh38FillsTheMarkersT2TDidNotRead() {
        // chrY 1–1000 of GRCh38 on T2T: 1–500 forward, 100 further on; 501–1000 on the other strand of a 1000-base target.
        let chain = ChainFile(text: """
        chain 100 chrY 1000 + 0 500 chrY 2000 + 100 600 1
        500

        chain 90 chrY 1000 + 500 1000 chrY 1000 - 0 500 2
        500

        """, only: ["Y"])
        let t2t: [Int: PileupCall] = [110: PileupCall(depth: 5, counts: [0, 5, 0, 0])]
        let grch38: [Int: PileupCall] = [
            10: PileupCall(depth: 8, counts: [8, 0, 0, 0]),    // → 110, which T2T read: T2T's stays
            20: PileupCall(depth: 3, counts: [0, 0, 3, 0]),    // → 120, not read on T2T: GRCh38's
            501: PileupCall(depth: 4, counts: [4, 0, 0, 1]),   // → 1000 on the other strand: A and T turned over
            30: PileupCall(depth: 0, counts: [0, 0, 0, 0]),    // no read: nothing to give
        ]
        let (merged, filled) = HaplogroupFinder.mergeY(main: t2t, fill: grch38, chain: chain)
        #expect(filled == 2)
        #expect(merged[110]?.counts == [0, 5, 0, 0])
        #expect(merged[120]?.counts == [0, 0, 3, 0])
        #expect(merged[1000]?.counts == [1, 0, 0, 4])
        #expect(merged[130] == nil)
    }

    @Test func anRCRSMitochondrionNeedsNoGenome() {
        // By M5 when the header has it, whatever the build.
        #expect(HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: "C68F52674C9FB33AEF52DCF399755519", build: nil))
        #expect(!HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: "0" + String(repeating: "1", count: 31), build: .grch38))
        // Else by length on GRCh37 or GRCh38: hs37d5's MT, GRCh38's chrM.
        #expect(HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: nil, build: .grch37))
        #expect(HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: nil, build: .grch38))
        // hg19's Yoruba chrM, T2T's CHM13 chrM, an unknown build: their own genome.
        #expect(!HaplogroupFinder.mitochondrionIsRCRS(length: 16_571, md5: nil, build: .grch37))
        #expect(!HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: nil, build: .t2t))
        #expect(!HaplogroupFinder.mitochondrionIsRCRS(length: 16_569, md5: nil, build: nil))
    }

    @Test func alignsARotatedMitochondrionToRCRS() {
        // A made-up "rCRS": random but fixed. The sample: rotated by 577, one substitution, one insertion, one deletion.
        var seed: UInt64 = 42
        func next() -> UInt8 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Array("ACGT".utf8)[Int(seed >> 62)] }
        let rcrs = (0..<16569).map { _ in next() }
        var sample = rcrs
        sample[262] = sample[262] == UInt8(ascii: "G") ? UInt8(ascii: "A") : UInt8(ascii: "G")   // 263
        let substituted = Character(UnicodeScalar(sample[262]))
        sample.remove(at: 8000)                                    // 8001d
        sample.insert(UInt8(ascii: "C"), at: 315)                  // 315.1C (after rCRS 315)
        let rotated = Array(sample[577...] + sample[..<577])
        let variants = MTAlignment.variants(sample: String(decoding: rotated, as: UTF8.self), rcrs: String(decoding: rcrs, as: UTF8.self))
        #expect(variants?.contains("263\(substituted)") == true)
        #expect(variants?.contains("315.1C") == true || variants?.contains("316.1C") == true || variants?.contains { $0.hasSuffix(".1C") } == true)
        #expect(variants?.contains { $0.hasSuffix("d") } == true)
        #expect((variants?.count ?? 0) <= 4, "\(variants ?? [])")
        // Masked positions (N: too thin to read) are no variant and are named as unread, in rCRS's numbers.
        var masked = rcrs
        for i in 5000..<5010 { masked[i] = UInt8(ascii: "N") }
        let thin = MTAlignment.aligned(sample: String(decoding: masked, as: UTF8.self), rcrs: String(decoding: rcrs, as: UTF8.self))
        #expect(thin?.variants.isEmpty == true && thin?.unread == Array(5001...5010))
        var call = MTHaplogroup(haplogroup: "", quality: 0, variants: 0)
        call.unread = thin?.unread
        #expect(call.covered?.contains(5001) == false && call.covered?.contains(263) == true)
    }

    @Test func thinChrMPositionsAreMasked() {
        // Positions 1–3 read by 20, 4 by 2, 5 not at all: 4 and 5 are masked (the minimum is 10 with so few sites).
        let rows = (1...4).map { "MT\t\($0)\t.\tA\t<*>\t0\t.\tDP=20\tPL:AD\t0,0,0:\($0 == 4 ? 2 : 20),0" }
        #expect(MTAlignment.thinRegions(pileup: rows.joined(separator: "\n"), contig: "MT", length: 5) == "MT\t3\t5\n")
    }
}

@Suite("YFull tree")
struct YFullTreeTests {
    @Test func walksToTheDeepestDerivedBranch() throws {
        let json = """
        {"id":"","snps":"","children":[{"id":"E","snps":"M96, P29/PF1458","children":[
          {"id":"E-V13","snps":"L542/PF2220, CTS1408/Z1045","children":[{"id":"E-V13*","snps":""},{"id":"E-BY6550","snps":"BY6550","children":[{"id":"E-Y1","snps":"Y1"}]},{"id":"E-Z1057","snps":"Z1057"}]},
          {"id":"E-V22","snps":"V22"}]}]}
        """
        let tree = try YFullTree.parse(Data(json.utf8))
        #expect(tree.nodes.map(\.id) == ["", "E", "E-V13", "E-V13*", "E-BY6550", "E-Y1", "E-Z1057", "E-V22"])
        #expect(tree.nodes[1].groups == [["M96"], ["P29", "PF1458"]])
        // E derived, V13 derived, BY6550 unread, Y1 derived (so BY6550 too), Z1057 ancestral, V22 ancestral.
        let counts: [Int: (d: Int, a: Int)] = [1: (2, 0), 2: (2, 0), 5: (1, 0), 6: (0, 1), 7: (0, 1)]
        let r = YFullPredictor.predict(tree: tree, counts: counts, version: "t")
        #expect(r?.branch == "E-Y1")
        #expect(r?.path == ["E", "E-V13", "E-BY6550", "E-Y1"])
        // Without Y1 the call stops at V13, with Z1057 ruled out and BY6550 unread.
        let stop = YFullPredictor.predict(tree: tree, counts: [1: (2, 0), 2: (2, 0), 6: (0, 1)], version: "t")
        #expect(stop?.branch == "E-V13")
        #expect(stop?.notIn == ["E-Z1057"])
        #expect(stop?.unread == 1)
    }

    @Test func joinsYBrowsePositions() throws {
        let tree = try YFullTree.parse(Data(#"{"id":"","snps":"","children":[{"id":"E-V13","snps":"L542/PF2220, CTS1408"}]}"#.utf8))
        let vcf = ["#CHROM\tPOS\tID", "chrY\t12110849\tPF2220\tC\tG\t0\tPASS\tDP=1;AA=C;HG=\"E\"", "chrY\t7521485\tCTS1408\tA\tC\t0\tPASS\tAA=C"]
        let markers = YFullMarkers.join(tree: tree) { body in vcf.forEach { body(Substring($0)) } }
        #expect(markers.count == 2)
        #expect(markers.first { $0.name == "CTS1408" }?.derived == "A")   // AA is ALT here: derived is REF
        #expect(markers.first { $0.name == "PF2220" }?.derived == "G")
    }

    @Test func aYBrowseSNPWithSeveralNamesIsPlacedByAnyOfThem() throws {
        // YBrowse writes one SNP as "FGC10176,Y2915" (the tree names Y2915): it must still be placed.
        let tree = try YFullTree.parse(Data(#"{"id":"","snps":"","children":[{"id":"R-Y2915","snps":"Y2915/FGC10176"}]}"#.utf8))
        let vcf = ["chrY\t8312819\tFGC10176,Y2915\tC\tT\t0\tPASS\tDP=100;AA=C;HG=\"R\""]
        let markers = YFullMarkers.join(tree: tree) { body in vcf.forEach { body(Substring($0)) } }
        #expect(markers.count == 1 && ["FGC10176", "Y2915"].contains(markers[0].name) && markers[0].derived == "T")
    }
}

@Suite("Disk space")
struct DiskSpaceTests {
    @Test func aFolderNotMadeYetIsMeasuredOnItsDisk() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "genacgt-not-yet-\(UUID().uuidString)/results")
        let disk = DiskSpace.of(missing)
        #expect(disk != nil)
        #expect((disk?.free ?? 0) > 0 && (disk?.total ?? 0) >= (disk?.free ?? 0))
    }
}

/// A real file, read only: GENACGT_HAPLO_FILE=<bam/cram> GENACGT_HAPLO_REF=<fasta> GENACGT_HAPLO_BUILD=T2T-CHM13 GENACGT_BIN_DIR=<bin>,
/// and GENACGT_YFULL_DOWNLOADS=<folder with YFullData.sources> for YFull's tree.
@Suite("Haplogroups on a real file")
struct HaplogroupRealFile {
    @Test func realFile() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["GENACGT_HAPLO_FILE"], let bin = env["GENACGT_BIN_DIR"] else { return }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../BundledResources").standardizedFileURL
        let data = resources.appending(path: "haplogroups")
        let file = URL(fileURLWithPath: path), reference = env["GENACGT_HAPLO_REF"].map { URL(fileURLWithPath: $0) }
        let build = GenomeBuild(rawValue: env["GENACGT_HAPLO_BUILD"] ?? "T2T-CHM13") ?? .t2t
        let chip = Gzip.text(of: resources.appending(path: "manifests/23andMe_v5_GRCh37.tsv.gz")).flatMap { ChipPanel(panel: SNPPanel.parse($0, name: "23andMe v5")) }
        var yfull: YFullData? = env["GENACGT_YFULL_PREPARED"].map { YFullData(folder: URL(fileURLWithPath: $0)) }
        if let downloads = env["GENACGT_YFULL_DOWNLOADS"] {
            let prepared = YFullData(folder: URL(fileURLWithPath: downloads).appending(path: "prepared"))
            if !prepared.isReady { _ = try prepared.prepare(downloads: URL(fileURLWithPath: downloads)) }
            yfull = prepared
        }
        var start = Date()
        let y = try await HaplogroupFinder.findY(file, build: build, reference: reference, samtools: URL(fileURLWithPath: bin + "/samtools"),
                                                 environment: [:], data: data, yfull: yfull, chip: chip)
        print("Y:", y.yfull?.branch ?? "none", "chip's level:", y.chip?.branch ?? "none", "chip's SNPs:", y.yfullChip?.branch ?? "none", y.problem ?? "", "in", Int(Date().timeIntervalSince(start)), "s")
        start = Date()
        guard env["GENACGT_HAPLO_Y_ONLY"] == nil else { return }
        let mt = try await HaplogroupFinder.findMT(file, reference: reference, samtools: URL(fileURLWithPath: bin + "/samtools"),
                                                   bcftools: URL(fileURLWithPath: bin + "/bcftools"), environment: [:], data: data)
        print("MT:", mt.variants, "variants:", mt.polymorphisms.joined(separator: " "), "in", Int(Date().timeIntervalSince(start)), "s")
    }
}

/// The mitochondrion of real BAMs read with their genome and with the bundled rCRS alone, both placed on YFull's MTree,
/// and the Y on YFull's YTree. Read only: GENACGT_MT_FILES=<file|genome|build per line>, GENACGT_BIN_DIR,
/// GENACGT_YFULL_PREPARED=<folder with current_tree.json, markers_hg38.tsv, current_mtree.json>.
@Suite("mtDNA without a genome on real files")
struct MTWithoutGenomeRealFiles {
    @Test func sameCallWithAndWithoutTheGenome() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["GENACGT_MT_FILES"], let bin = env["GENACGT_BIN_DIR"], let prepared = env["GENACGT_YFULL_PREPARED"] else { return }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../BundledResources").standardizedFileURL
        let data = resources.appending(path: "haplogroups")
        let samtools = URL(fileURLWithPath: bin + "/samtools"), bcftools = URL(fileURLWithPath: bin + "/bcftools")
        let folder = URL(fileURLWithPath: prepared)
        let rcrs = MTAlignment.sequence(fasta: try String(contentsOf: data.appending(path: "rCRS.fa"), encoding: .utf8))
        let mtree = try YFullMTree.parse(Data(contentsOf: folder.appending(path: "current_mtree.json")))
        let mtVersion = (try? String(contentsOf: folder.appending(path: "mtree_version.txt"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        let yfull = YFullData(folder: folder)
        for line in list.split(separator: "\n") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let file = URL(fileURLWithPath: parts[0]), genome = parts.count > 1 && !parts[1].isEmpty ? URL(fileURLWithPath: parts[1]) : nil
            let build = GenomeBuild(rawValue: parts.count > 2 ? parts[2] : "GRCh38") ?? .grch38
            func place(_ mt: MTHaplogroup?) -> String { mt.flatMap { mtree.classify($0.polymorphisms, rCRS: rcrs, version: mtVersion)?.branch } ?? "none" }
            var withGenome: MTHaplogroup?
            if let genome { withGenome = try? await HaplogroupFinder.findMT(file, reference: genome, samtools: samtools, bcftools: bcftools, environment: [:], data: data) }
            let start = Date()
            let alone = try? await HaplogroupFinder.findMT(file, reference: nil, samtools: samtools, bcftools: bcftools, environment: [:], data: data)
            let seconds = Int(Date().timeIntervalSince(start))
            var yError = ""
            let y: HaplogroupFinder.YCalls?
            do { y = try await HaplogroupFinder.findY(file, build: build, reference: genome, samtools: samtools, environment: [:], data: data, yfull: yfull, chip: nil) }
            catch { y = nil; yError = " (\(error.localizedDescription) \(ToolLog.shared.snapshot().done.first.map { $0.command + " → " + ($0.message ?? "") } ?? ""))" }
            let same = withGenome.map { $0.polymorphisms == alone?.polymorphisms } 
            print("RESULT \(file.lastPathComponent) | mt genome: \(place(withGenome)) (\(withGenome?.variants ?? -1)) | mt rCRS: \(place(alone)) (\(alone?.variants ?? -1), \(seconds) s) | same variants: \(same.map(String.init) ?? "-") | Y: \(y?.yfull?.branch ?? "none")\(yError) \(y?.problem ?? "")")
            if let same { #expect(same) }
        }
    }
}

/// A kit's T2T and GRCh38 files read on their own, then merged (T2T main, GRCh38 filling): GENACGT_Y_MERGE=<t2t|grch38 per
/// line>, GENACGT_BIN_DIR, GENACGT_YFULL_PREPARED. Read only.
@Suite("Merged Y on real files")
struct MergedYRealFiles {
    @Test func t2tWithGRCh38FillIn() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["GENACGT_Y_MERGE"], let bin = env["GENACGT_BIN_DIR"], let prepared = env["GENACGT_YFULL_PREPARED"] else { return }
        let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../BundledResources/haplogroups").standardizedFileURL
        let samtools = URL(fileURLWithPath: bin + "/samtools"), yfull = YFullData(folder: URL(fileURLWithPath: prepared))
        let chain = try #require(ChainFile.load(data.appending(path: "grch38-chm13v2.chain.gz"), only: ["Y"]))
        for line in list.split(separator: "\n") {
            let files = line.split(separator: "|").map { URL(fileURLWithPath: String($0)) }
            let t2t = try await HaplogroupFinder.findY(files[0], build: .t2t, reference: nil, samtools: samtools, environment: [:], data: data, yfull: yfull)
            let g38 = try await HaplogroupFinder.findY(files[1], build: .grch38, reference: nil, samtools: samtools, environment: [:], data: data, yfull: yfull)
            guard let a = t2t.pileup, let b = g38.pileup else { continue }
            let filled = HaplogroupFinder.mergeY(main: a.calls, fill: b.calls, chain: chain).filled
            let merged = try await HaplogroupFinder.mergedY(t2t: a, grch38: b, data: data, yfull: yfull)
            func y(_ c: HaplogroupFinder.YCalls) -> String { "\(c.yfull?.branch ?? "none") (d \(c.yfull?.derived ?? 0), a \(c.yfull?.ancestral ?? 0))" }
            print("MERGE \(files[0].lastPathComponent): T2T \(y(t2t)) | GRCh38 \(y(g38)) | merged \(y(merged)), \(filled) markers from GRCh38 of \(b.calls.count)")
        }
    }
}

/// FTDNA's Big Y VCF: its lines read as reads at the markers. A real one, read only: GENACGT_BIGY_VCF=<variants.vcf>,
/// GENACGT_YFULL_PREPARED=<folder with current_tree.json and markers_hg38.tsv>.
@Suite("Big Y VCF")
struct BigYVCFTests {
    @Test func linesBecomeReads() {
        let head = "##fileformat=VCFv4.1\n##reference=ucsc.hg38.fasta\n##source=aengine\n"
        #expect(BigYVCF.isBigY(head: head) && !BigYVCF.isBigY(head: "##fileformat=VCFv4.2\n##source=bcftools\n"))
        let text = head + "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tS\n"
            + "chrY\t2781435\t.\tA\tT\t12\tPASS\t.\tGT:AD:DP\t1/1:0,2:2\n"
            + "chrY\t2781500\t.\tC\tA\t10\tPASS\t.\tGT:AD:DP\t0/0:7,1:8\n"
            + "chrY\t2781600\t.\tCA\tC\t10\tPASS\t.\tGT:AD:DP\t1/1:0,5:5\n"
            + "chrY_KI270740v1_random\t10\t.\tA\tG\t10\tPASS\t.\tGT:AD:DP\t1/1:0,5:5\n"
        let calls = BigYVCF.pileup(text)
        #expect(calls.count == 2)
        #expect(calls[2781435] == PileupCall(depth: 2, counts: [0, 0, 0, 2]))
        #expect(calls[2781500] == PileupCall(depth: 8, counts: [1, 7, 0, 0]))
        #expect(BigYVCF.regionBases("chrY\t100\t150\nchrY\t200\t210\n") == 60)
        // No AD: one allele is counted per DP read; 0/1 says neither, and is left out. Y without chr reads too.
        let noAD = BigYVCF.pileup("Y\t100\t.\tG\tA\t10\tPASS\t.\tGT:DP\t1/1:6\nchrY\t200\t.\tG\tA\t10\tPASS\t.\tGT:DP\t0/1:6\n")
        #expect(noAD.count == 1 && noAD[100] == PileupCall(depth: 6, counts: [6, 0, 0, 0]))
        // regions.bed keeps only the lines inside its stretches (0-based starts).
        let kept = BigYVCF.inside(calls, BigYVCF.passed("chrY\t2781434\t2781435\nchrY\t2781600\t2781700\n"))
        #expect(Set(kept.keys) == [2781435])
        // A line that failed FTDNA's standards names the test in FILTER: no reading.
        #expect(BigYVCF.pileup("chrY\t500\t.\tA\tG\t16\tQUAL=16.571722\t.\tGT:AD:DP\t0/0:3,0:3\n").isEmpty)
    }

    @Test func realVCF() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["GENACGT_BIGY_VCF"] else { return }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../BundledResources").standardizedFileURL
        let yfull = env["GENACGT_YFULL_PREPARED"].map { YFullData(folder: URL(fileURLWithPath: $0)) }
        let start = Date()
        let y = try await HaplogroupFinder.findY(bigYVCF: URL(fileURLWithPath: path), data: resources.appending(path: "haplogroups"), yfull: yfull)
        print("Big Y VCF:", y.yfull?.branch ?? "none", y.problem ?? "",
              "in", Int(Date().timeIntervalSince(start)), "s")
        #expect(y.yfull != nil)
    }
}

@Suite("Index cache", .enabled(if: FileManager.default.isExecutableFile(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "BundledResources/bin/samtools").path)))
struct IndexCacheTests {
    @Test func aBAMWithoutIndexGetsOneInTheCache() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let samtools = repo.appending(path: "BundledResources/bin/samtools")
        let folder = FileManager.default.temporaryDirectory.appending(path: "idx-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sam = folder.appending(path: "y.sam"), bam = folder.appending(path: "y.bam")
        try "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chrY\tLN:1000\nr1\t0\tchrY\t10\t60\t4M\t*\t0\t0\tACGT\tFFFF\n".write(to: sam, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = samtools; p.arguments = ["view", "-b", "-o", bam.path, sam.path]
        try p.run(); p.waitUntilExit()
        #expect(!HaplogroupFinder.hasIndex(bam))
        let path = try HaplogroupFinder.indexedPath(bam, samtools: samtools, environment: [:])
        #expect(path.hasPrefix(bam.path + "##idx##") && path.hasSuffix(".bai"))
        #expect(!FileManager.default.fileExists(atPath: bam.path + ".bai"))
        #expect(try HaplogroupFinder.indexedPath(bam, samtools: samtools, environment: [:]) == path)
        let out = Pipe(); let q = Process(); q.executableURL = samtools; q.arguments = ["view", "-c", path, "chrY"]; q.standardOutput = out
        try q.run(); q.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "1")
        try? FileManager.default.removeItem(atPath: String(path.split(separator: "#").last!))
    }
}

@Test func aYAndMTCutDoesNotCoverTheGenome() {
    let cut = AlignmentStats.parse(idxstats: "chr1\t248387328\t0\t0\nchr2\t242696752\t0\t0\nchrY\t62460029\t6364022\t0\nchrM\t16569\t188773\t0\n")
    #expect(!AlignmentStats(contigs: cut.contigs).coversGenome)
    let genome = AlignmentStats.parse(idxstats: "chr1\t248387328\t40000000\t0\nchr2\t242696752\t39000000\t0\nchrY\t62460029\t1000000\t0\n")
    #expect(AlignmentStats(contigs: genome.contigs).coversGenome)
    // The cut keeps the mitochondrion; a Big Y holds none, so no mtDNA search runs on it.
    #expect(AlignmentStats(contigs: cut.contigs).hasMitochondrion)
    let bigY = AlignmentStats.parse(idxstats: "chrY\t57227415\t9000000\t0\nchrM\t16569\t0\t0\n")
    #expect(!AlignmentStats(contigs: bigY.contigs).hasMitochondrion)
    // A Y capture with only stray reads on chrM (Strelka00: 1,062 reads) has no mitochondrion to call.
    let strelka = AlignmentStats.parse(idxstats: "chrY\t57227415\t13465186\t0\nchrM\t16569\t1062\t0\n")
    #expect(!AlignmentStats(contigs: strelka.contigs).hasMitochondrion)
}

@Test func theToolLogTellsWhatRunsAndHowItEnded() {
    let log = ToolLog()
    let coverage = log.start(URL(fileURLWithPath: "/b/samtools"), ["coverage", "--reference", "/r/chm13.fa", "/k/My Kit.cram##idx##/c/x.crai"], pid: 1, purpose: "Full statistics")
    let haplogrep = log.start(URL(fileURLWithPath: "/usr/bin/java"), ["-jar", "/d/haplogrep.jar", "classify", "--in", "/t/mt.hsd"], pid: 2)
    #expect(log.snapshot().running.map(\.title) == ["samtools coverage", "haplogrep classify"])
    let entry = log.snapshot().running[0]
    #expect(entry.file?.path == "/k/My Kit.cram" && entry.purpose == "Full statistics")
    #expect(entry.command.contains("'/k/My Kit.cram##idx##/c/x.crai'"))
    log.end(haplogrep, status: 1, message: "line 1\nError: no Java")
    log.end(haplogrep, status: 0)   // once only
    #expect(log.snapshot().done.first?.status == 1 && log.snapshot().done.first?.message?.hasSuffix("no Java") == true)
    log.end(coverage, status: 0, message: "warnings are kept only for failures")
    #expect(log.snapshot().running.isEmpty && log.snapshot().done.first?.message == nil)
    log.clearFinished()
    #expect(log.snapshot().done.isEmpty)
}

@Test func anMTDNACallWalksYFullsMTreeBelowPhyloTree() throws {
    // A slice of MTree 1.02: D4e4 holds YFull's D4e4-a (A1935G) beside PhyloTree's D4e4a (A8683G).
    let json = """
    {"id":"L","snps":"!G15649A","children":[
      {"id":"D4e4","snps":"G14905A","formed":20000,"tmrca":15300,"children":[
        {"id":"D4e4*"},
        {"id":"D4e4a","snps":"A8683G","children":[{"id":"D4e4a1","snps":"T453A, T310C, T16189C!"}]},
        {"id":"D4e4-a","snps":"A1935G","children":[
          {"id":"D4e4-a1","snps":"T10667C","children":[{"id":"D4e4-a1a","snps":"C2789A","formed":5700,"tmrca":1950}]}]}]}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    // rCRS's bases at the positions the slice reads: 14905 G, 8683 A, 453 T, 310 T, 16189 T, 1935 A, 10667 T, 2789 C.
    var rCRS = Array(repeating: Character("A"), count: 16569)
    for (p, b) in [(14905, "G"), (8683, "A"), (453, "T"), (310, "T"), (16189, "T"), (1935, "A"), (10667, "T"), (2789, "C")] { rCRS[p - 1] = Character(b) }
    let variants = ["310C", "1935G", "2789A", "10667C", "14905A", "310.1C"]
    let call = try #require(tree.classify(variants, rCRS: String(rCRS), version: "1.02.24043"))
    #expect(call.branch == "D4e4-a1a" && call.path == ["D4e4", "D4e4-a", "D4e4-a1", "D4e4-a1a"])
    #expect(call.derived == 4 && call.ancestral == 0 && call.formed == 5700 && call.treeVersion == "1.02.24043")
    // In none of D4e4's sub-branches: YFull's paragroup, D4e4*.
    #expect(try #require(tree.classify(["14905A"], rCRS: String(rCRS), version: "v")).branch == "D4e4*")
    // Without 2789A it stops at D4e4-a1, and says what it lacks.
    let higher = try #require(tree.classify(["1935G", "10667C", "14905A"], rCRS: String(rCRS), version: "v"))
    #expect(higher.branch == "D4e4-a1" && higher.notIn == ["C2789A"])
    #expect(YFullMTree.mutation("T16189C!")?.to == "C" && YFullMTree.mutation("8281-8289d") == nil)
    // Read off the bytes as the Regex did: a base, 1 to 5 digits, a base, on rCRS's 16,569 positions.
    #expect(YFullMTree.mutation("(T152C)") == YFullMTree.Mutation(position: 152, from: "T", to: "C"))
    #expect(YFullMTree.mutation("!G15649A")?.recurrent == true && YFullMTree.mutation("A1C")?.position == 1)
    #expect(["G16570A", "C0A", "C123456T", "c123T", "A12", "AT", "", "A12N"].allSatisfy { YFullMTree.mutation(Substring($0)) == nil })
}

@Test func anMTDNACallEntersABranchWhoseOneMutationADeeperOneReverses() throws {
    // R0's A11719G is reversed by H27's G11719A (PersonC's sample: 11719A). R0 ties 1 to 1 and holds the path to H27.
    let json = """
    {"id":"L","children":[{"id":"R0","snps":"A11719G, G73A","children":[
      {"id":"H","snps":"T7028C, G2706A","children":[{"id":"H27","snps":"G11719A, A16316G"}]}]}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    var rCRS = Array(repeating: Character("A"), count: 16569)
    for (p, b) in [(73, "G"), (11719, "G"), (7028, "T"), (2706, "G"), (16316, "A")] { rCRS[p - 1] = Character(b) }
    let call = try #require(tree.classify(["73A", "11719A", "2706A", "7028C", "16316G"], rCRS: String(rCRS), version: "v"))
    #expect(call.path == ["R0", "H", "H27"] && call.branch == "H27")
}

@Test func theMitochondrionTakesTheAlleleMostReadsCarry() {
    // bcftools view of a pileup with AD: 3010A on 63% of the reads (a second mitochondrion in the sample), an insertion
    // on 10%, rCRS's N at 3107, and a site too thin to say.
    let pileup = [
        "MT\t310\t.\tT\tC,<*>\t0\t.\tDP=900\tPL:AD\t0,0,0:270,630,0",
        "MT\t310\t.\tTCCCCC\tTCCCCCC,<*>\t0\t.\tINDEL\tPL:AD\t0,0,0:810,90,0",
        "MT\t574\t.\tA\tC,<*>\t0\t.\tDP=4\tPL:AD\t0,0,0:0,4,0",   // T2T's clipped chrM end: no call
        "MT\t3010\t.\tG\tA,<*>\t0\t.\tDP=2227\tPL:AD\t0,0,0:816,1411,0",
        "MT\t3107\t.\tN\tT,<*>\t0\t.\tDP=100\tPL:AD\t0,0,0:0,71,0",
        "MT\t4769\t.\tA\tG,<*>\t0\t.\tDP=2\tPL:AD\t0,0,0:0,2,0",
        "MT\t9000\t.\tC\tT,<*>\t0\t.\tDP=1000\tPL:AD\t0,0,0:600,400,0",
    ].joined(separator: "\n")
    let vcf = MTAlignment.majorityVCF(pileup: pileup, contig: "MT", length: 16569)
    let sites = vcf.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t").prefix(5).joined(separator: " ") }
    #expect(sites == ["MT 310 . T C", "MT 3010 . G A"])
    #expect(vcf.contains("##contig=<ID=MT,length=16569>"))
}

@Test func aBAMSaysWhetherItIsSortedAndIndexed() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-status-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let bam = folder.appending(path: "kit.bam")
    try Data("x".utf8).write(to: bam)
    #expect(AlignmentFileStatus.of(bam, sortOrder: "coordinate").text == "sorted · no index")
    #expect(AlignmentFileStatus.of(bam, sortOrder: "queryname").text == "sorted by read name, not position")
    let bai = folder.appending(path: "kit.bam.bai")
    try Data("i".utf8).write(to: bai)
    let ready = AlignmentFileStatus.of(bam, sortOrder: "coordinate")
    #expect(ready.isSorted && ready.text == "sorted · indexed")
    // The file changed an hour after it was indexed.
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: bai.path)
    let stale = AlignmentFileStatus.of(bam, sortOrder: "coordinate")
    #expect(stale.text == "sorted · index older than the file")
    // An index older than its file that reaches the file's end is this file's (a download fetched it first).
    let cram = folder.appending(path: "kit.cram")
    try Data(count: 2_000).write(to: cram)
    let crai = folder.appending(path: "kit.cram.crai")
    let lines = "0\t1\t100\t26\t0\t900\n0\t101\t100\t926\t0\t1036\n"
    try (Data(lines.utf8) as NSData).write(to: crai)   // gzip below
    let gz = Process(); gz.executableURL = URL(fileURLWithPath: "/usr/bin/gzip"); gz.arguments = ["-f", "-k", crai.path]; try gz.run(); gz.waitUntilExit()
    try FileManager.default.moveItem(at: folder.appending(path: "kit.cram.crai.gz"), to: folder.appending(path: "kit.crai.tmp"))
    try FileManager.default.removeItem(at: crai)
    try FileManager.default.moveItem(at: folder.appending(path: "kit.crai.tmp"), to: crai)
    #expect(AlignmentFileStatus.fits(crai, file: cram) == true)
    try Data(count: 1_000).write(to: cram)   // shorter than the index says: another file's index
    #expect(AlignmentFileStatus.fits(crai, file: URL(fileURLWithPath: cram.path)) == false)
    let report = KitQuality.report(AlignmentStats(contigs: []), file: stale)
    #expect(report.checks.first { $0.id == "sorted" }?.verdict == .good && report.checks.first { $0.id == "indexed" }?.verdict == .fair)
}

/// bcftools writes an indel with its repeat (CTTT > CTT), ClinVar the shortest (CT > C): one variant.
@Test func aGenomesIndelMeetsClinVarsShortestForm() {
    let deletion = ClinVarSite(chrom: "7", position: 117559590, ref: "ATCT", alt: "A", condition: "Cystic fibrosis", significance: "Pathogenic", stars: 3, variation: "7105")
    let repeatDeletion = ClinVarSite(chrom: "1", position: 100, ref: "CT", alt: "C", condition: "x", significance: "Pathogenic", stars: 1, variation: "1")
    let insertion = ClinVarSite(chrom: "2", position: 50, ref: "G", alt: "GA", condition: "y", significance: "Pathogenic", stars: 1, variation: "2")
    let calls = """
    chr7\t117559590\t.\tATCTT\tAT\t50\t.\tINDEL\tGT:AD\t0/1:20,18
    chr1\t100\t.\tCTTTT\tCTTT,CTT\t50\t.\tINDEL\tGT:AD\t1/2:2,15,14
    chr2\t50\t.\tGAAA\tGAAAA\t50\t.\tINDEL\tGT:AD\t1/1:0,30
    """
    let found = ClinVar.findings(calls: calls, sites: [deletion, repeatDeletion, insertion]).findings
    #expect(Set(found.map(\.site.variation)) == ["7105", "1", "2"])
    #expect(found.first { $0.site.variation == "1" }?.copies == 1 && found.first { $0.site.variation == "2" }?.copies == 2)
    #expect(MinimalVariant(position: 10, ref: "CAGG", alt: "CTGG") == MinimalVariant(position: 11, ref: "A", alt: "T"))
    // A genome's report kept before the rule is made again from its kept reads; a new one, or a chip's, is not.
    let new = HealthReport(clinvar: "2026-11-02", build: "GRCh38", checked: 3, read: 3, findings: [], fromChip: false)
    var data = try! JSONEncoder().encode(new)
    var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    json["rule"] = nil
    data = try! JSONSerialization.data(withJSONObject: json)
    let old = try! JSONDecoder().decode(HealthReport.self, from: data)
    #expect(old.isOlderRule && !new.isOlderRule)
    var chip = old
    chip.fromChip = true
    #expect(!chip.isOlderRule)
}

@Test func clinVarKeepsGermlinePathogenicVariantsAndFindsThemInAGenomeAndAChip() throws {
    let brca = "17\t43057062\t55601\tT\tG\t.\t.\tALLELEID=70421;CLNDN=Hereditary_breast_ovarian_cancer_syndrome|Breast-ovarian_cancer,_familial_1;CLNREVSTAT=reviewed_by_expert_panel;CLNSIG=Pathogenic;GENEINFO=BRCA1:672;ORIGIN=1;RS=80357382"
    let benign = "1\t69134\t2205837\tA\tG\t.\t.\tCLNREVSTAT=criteria_provided,_single_submitter;CLNSIG=Likely_benign;GENEINFO=OR4F5:79501"
    let noStars = "2\t100\t9\tC\tT\t.\t.\tCLNREVSTAT=no_assertion_criteria_provided;CLNSIG=Pathogenic"
    let somatic = "3\t200\t8\tG\tA\t.\t.\tCLNREVSTAT=criteria_provided,_single_submitter;CLNSIG=Pathogenic;ORIGIN=2"
    let site = try #require(ClinVar.site(Substring(brca)))
    #expect(site.gene == "BRCA1" && site.stars == 3 && site.rsid == "rs80357382" && site.condition.hasPrefix("Hereditary breast ovarian cancer syndrome; "))
    #expect(ClinVar.site(Substring(benign)) == nil && ClinVar.site(Substring(noStars)) == nil && ClinVar.site(Substring(somatic)) == nil)
    // A genome: one copy over 40 reads; a site read without the variant counts as read.
    #expect(ClinVar.regions([site], contigs: ["chr1", "chr17"]) == "chr17\t43057062\n")
    let calls = "chr17\t43057062\t.\tT\tG\t50\t.\tDP=40\tGT:PL:AD\t0/1:50,0,60:22,18\nchr1\t5\t.\tA\t.\t0\t.\tDP=30\tGT:AD\t0/0:30"
    let genome = ClinVar.findings(calls: calls, sites: [site, ClinVarSite(chrom: "1", position: 5, ref: "A", alt: "C", condition: "x", significance: "Pathogenic", stars: 1, variation: "1")])
    #expect(genome.read == 2 && genome.findings.count == 1 && genome.findings[0].copies == 1 && genome.findings[0].altReads == 18)
    // The reads are kept with the file and give the same findings again (a new release is applied to them, no file read).
    let kept = try #require(HealthReads.unpack(HealthReads.pack(HealthReads.parse(calls))))
    #expect(kept.reads == HealthReads.parse(calls) && kept.reads.count == 2)
    let again = ClinVar.findings(reads: kept.reads, sites: [site, ClinVarSite(chrom: "1", position: 5, ref: "A", alt: "C", condition: "x", significance: "Pathogenic", stars: 1, variation: "1")])
    #expect(again.read == genome.read && again.findings == genome.findings)
    // A chip: two copies of the base at its position.
    let chip = ClinVar.findings(genotypes: ["17:43057062": ["G", "G"]], sites: [site])
    #expect(chip.read == 1 && chip.findings.first?.copies == 2 && chip.findings.first?.fromChip == true)
    // Rare (no frequency in ClinVar) on a chip: doubtful. A/T on a raw-data text file: left out (TT was AA on the other strand).
    #expect(chip.findings.first?.doubt != nil)
    let msh2 = ClinVarSite(chrom: "2", position: 47641560, ref: "A", alt: "T", condition: "Lynch syndrome", significance: "Pathogenic", stars: 3, variation: "2")
    #expect(ClinVar.findings(genotypes: ["2:47641560": ["T", "T"]], sites: [msh2]).findings.isEmpty)
    #expect(ClinVar.findings(genotypes: ["2:47641560": ["T", "T"]], sites: [msh2], isVCF: true).findings.count == 1)
    // A genome's one copy on 8 of 40 reads: doubtful (another person's DNA, or a misread).
    let thin = HealthFinding(site: site, copies: 1, depth: 40, altReads: 8, fromChip: false)
    #expect(thin.doubt?.contains("8 of 40") == true)
    // A low-pass kit's one read of one, called two copies: too few reads to say anything.
    let lowPass = HealthFinding(site: site, copies: 2, depth: 1, altReads: 1, fromChip: false)
    #expect(lowPass.doubt?.contains("only 1 read at this site") == true && lowPass.section == .uncertain)
    #expect(HealthFinding(site: site, copies: 1, depth: 40, altReads: 19, fromChip: false).section == .discuss)
}

@Test func aReferenceCopyTakesTheOtherChromosomeNames() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "genacgt-rename-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appending(path: "hs37d5.fa"), output = folder.appending(path: "hs37d5.chr.fa")
    // hs37d5's ambiguity codes (chr3's M R R) become N, as in the GRCh37 a chr-named CRAM was written against.
    let fasta = ">1 dna:chromosome\nACGT\nAMRc\n>MT\nGATC\n>GL000192.1\nNNNN\n>X\nTTyT\n"
    try fasta.write(to: source, atomically: true, encoding: .utf8)
    try FastaRenamer.copy(source, to: output, naming: .ucsc)
    #expect(try String(contentsOf: output, encoding: .utf8) == ">chr1 dna:chromosome\nACGT\nANNc\n>chrM\nGATC\n>GL000192.1\nNNNN\n>chrX\nTTnT\n")
    #expect(FastaRenamer.renamed("chr7", to: .ensembl) == "7" && FastaRenamer.renamed("chrM", to: .ensembl) == "MT")
}

@Test func theMTreeWalkJudgesAPathWholeNotOneStep() throws {
    // At R, P and R2'JT tie on one mutation each; P's A15607G is also on T's path (recurrent). A T sample goes to T.
    let json = """
    {"id":"L","children":[{"id":"R","snps":"T12705C","children":[
      {"id":"P","snps":"A15607G","children":[{"id":"P1","snps":"C100T"}]},
      {"id":"R2'JT","snps":"A200G","children":[{"id":"JT","snps":"A11251G, C15452A","children":[
        {"id":"T","snps":"A15607G, A4917G, G13368A","children":[{"id":"T*"}]}]}]}]}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    var rCRS = Array(repeating: Character("A"), count: 16569)
    for (p, b) in [(12705, "T"), (15607, "A"), (100, "C"), (200, "A"), (11251, "A"), (15452, "C"), (4917, "A"), (13368, "G")] { rCRS[p - 1] = Character(b) }
    let call = try #require(tree.classify(["12705C", "15607G", "200G", "11251G", "15452A", "4917G", "13368A"], rCRS: String(rCRS), version: "v"))
    #expect(call.path == ["R", "R2'JT", "JT", "T"] && call.branch == "T*" && call.isCurrentWalk)
}

@Test func aTieOfTwoMTreeBranchesGoesToTheRarerMutationInAnyOrder() throws {
    // H2a1c and H2a1ah, both carried: G3834A stands on other branches too, C10655T only here.
    let c = #"{"id":"H2a1c","snps":"G3834A"}"#, ah = #"{"id":"H2a1ah","snps":"C10655T"}"#
    var rCRS = Array(repeating: Character("A"), count: 16569)
    for (p, b) in [(951, "G"), (3834, "G"), (10655, "C"), (1000, "C")] { rCRS[p - 1] = Character(b) }
    for pair in [[c, ah], [ah, c]] {
        let json = #"{"id":"L","children":[{"id":"H2a1","snps":"G951A","children":["# + pair.joined(separator: ",")
            + #"]},{"id":"Y1","snps":"C1000T, G3834A"}]}"#
        let tree = try YFullMTree.parse(Data(json.utf8))
        #expect(tree.classify(["951A", "3834A", "10655T"], rCRS: String(rCRS), version: "v")?.branch == "H2a1ah")
    }
}

@Test func aKeptChipNameGoesWithItsOwnCall() {
    func card(_ mt: String, _ file: String, chip: String?, chipFile: String) -> KitCard {
        var card = KitCard()
        card.replace(.mtHaplogroup, mt, source: "", origin: .haplogroup, file: file)
        if let chip { card.replace(.mtChip, chip, source: "", origin: .haplogroup, file: chipFile) }
        return card
    }
    // The call moved to another file and its chip name is off the path: the old file's name does not come back.
    var moved = card("H2a1ah", "new.bam", chip: nil, chipFile: "")
    moved.merge(card("H2a1ah", "new.bam", chip: "H2a1c", chipFile: "old.cram"))
    #expect(moved[.mtChip] == nil)
    // The same call of the same file keeps its name; so does a card with no call of its own.
    var same = card("T2b4-a*", "a.cram", chip: nil, chipFile: "")
    same.merge(card("T2b4-a*", "a.cram", chip: "T2b4", chipFile: "a.cram"))
    #expect(same[.mtChip] == "T2b4" && same.haplogroupShown(.mtHaplogroup) == "T2b4-a*")
    var empty = KitCard()
    empty.merge(card("T2b4-a*", "a.cram", chip: "T2b4", chipFile: "a.cram"))
    #expect(empty[.mtChip] == "T2b4")
}

@Test func aVCFKeepsEachCallsAllelesAndDepth() {
    let calls = """
    Y\t2781404\tG\tC\t1\t14
    Y\t2781442\tC\tT\t0/0\t9
    chr1\t100\tA\tG\t0/1\t30
    chrM\t73\tA\tG\t.\t0
    """
    let records = VCFExport.parseQuery(calls)
    #expect(records.count == 4 && records[0].genotype == "1" && records[1].genotype == "0/0" && records[2].genotype == "0/1")
    #expect(records[3].genotype == nil)
    // Names are canonical ("1", "Y", "MT"), as the rest of the kit reads them.
    let body = VCFExport.body(records, order: ["1", "Y", "MT"])
    let lines = body.split(separator: "\n")
    #expect(lines[0].hasPrefix("1\t100\t.\tA\tG\t.\tPASS\t.\tGT:DP\t0/1:30"))
    #expect(lines[1].hasPrefix("Y\t2781404\t.\tG\tC\t.\tPASS\t.\tGT:DP\t1:14"))
    #expect(lines.last?.hasSuffix("./.:0") == true)
    let head = VCFExport.header(sample: "KIT", build: "GRCh37", contigs: [("1", 249250621)], source: "test", kind: "panel")
    #expect(head.hasPrefix("##fileformat=VCFv4.2") && head.contains("##contig=<ID=1,length=249250621>")
            && head.hasSuffix("#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tKIT\n"))
}

@Test func aBranchReadOnlyInPartGoesOntoItsSplitPart() throws {
    // PersonE on YTree 14.06: R-L1029, then R-YP4647 with YP4649 derived and the other four ancestral.
    let json = #"{"id":"","snps":"","children":[{"id":"R-L1029","snps":"L1029","children":[{"id":"R-YP4647","snps":"YP4647, YP4655, YP4649, YP4650, YP4652"},{"id":"R-YP263","snps":"YP263"}]}]}"#
    let tree = try YFullTree.parse(Data(json.utf8))
    let node = { (id: String) in tree.nodes.firstIndex { $0.id == id }! }
    let markers = [("L1029", 100, "L1029"), ("R-YP4647", 200, "YP4647"), ("R-YP4647", 300, "YP4649"), ("R-YP4647", 400, "YP4650"),
                   ("R-YP4647", 500, "YP4652"), ("R-YP4647", 600, "YP4655"), ("R-YP263", 700, "YP263")].map { n, p, name in
        YFullMarker(node: node(n == "L1029" ? "R-L1029" : n), name: name, position: p, ancestral: "C", derived: "T")
    }
    func read(_ base: Int, _ n: Int) -> PileupCall { var c = [0, 0, 0, 0]; c[base] = n; return PileupCall(depth: n, counts: c) }
    // A C G T: T = 3 derived, C = 1 ancestral.
    let pileup = [100: read(3, 20), 200: read(1, 20), 300: read(3, 25), 400: read(1, 23), 500: read(1, 19), 600: read(1, 24), 700: read(1, 12)]
    let counts = YFullPredictor.states(markers, pileup: pileup)
    let call = try #require(YFullPredictor.predict(tree: tree, counts: counts, version: "14.06.0"))
    #expect(call.branch == "R-L1029")
    let split = try #require(YFullPredictor.splitBelow(call, tree: tree, markers: markers, pileup: pileup))
    #expect(split.branch == "R-YP4649" && split.splitOf == "R-YP4647" && split.path.suffix(2) == ["R-L1029", "R-YP4649"])
    // Thin reads say nothing.
    #expect(YFullPredictor.splitBelow(call, tree: tree, markers: markers, pileup: pileup.mapValues { read($0.called!.base == "T" ? 3 : 1, 3) }) == nil)
}

@Test func aManWithASNPFromBelowIsNotSplitOffTheBranch() throws {
    // A capture on T2T (24 December 2026): of N-Y23741 one SNP derived and one ancestral, and N-Z19795's below it derived. The
    // ancestral one changed back in the man's line: he stands in the whole branch, on the one below it.
    let json = #"{"id":"","snps":"","children":[{"id":"N-F1154","snps":"F1154","children":[{"id":"N-Y23741","snps":"BY177502, CTS3882","children":[{"id":"N-Z19795","snps":"Y24206"}]}]}]}"#
    let tree = try YFullTree.parse(Data(json.utf8))
    let markers = [("N-F1154", 100, "F1154"), ("N-Y23741", 200, "BY177502"), ("N-Y23741", 300, "CTS3882"), ("N-Z19795", 400, "Y24206")].map { n, p, name in
        YFullMarker(node: tree.nodes.firstIndex { $0.id == n }!, name: name, position: p, ancestral: "C", derived: "T")
    }
    func read(_ base: Int, _ n: Int) -> PileupCall { var c = [0, 0, 0, 0]; c[base] = n; return PileupCall(depth: n, counts: c) }
    func placed(_ below: PileupCall) throws -> YFullHaplogroup? {
        let pileup = [100: read(3, 29), 200: read(1, 15), 300: read(3, 19), 400: below]
        let counts = YFullPredictor.states(markers, pileup: pileup, minReads: 3)
        let call = try #require(YFullPredictor.predict(tree: tree, counts: counts, version: "t"))
        #expect(call.branch == "N-F1154")
        return YFullPredictor.splitBelow(call, tree: tree, markers: markers, pileup: pileup, counts: counts)
    }
    let whole = try placed(read(3, 3))
    #expect(whole?.branch == "N-Z19795" && whole?.splitOf == nil && whole?.path == ["N-F1154", "N-Y23741", "N-Z19795"])
    // Nothing derived below it: the branch is split, as before.
    #expect(try placed(read(1, 3))?.branch == "N-CTS3882")
}

@Test func theKeptYReadsComeBackAsTheyWere() throws {
    let calls: [Int: PileupCall] = [2_781_404: PileupCall(depth: 25, counts: [0, 25, 0, 0]), 9_644_653: PileupCall(depth: 300, counts: [1, 290, 0, 9]),
                                    10: PileupCall(depth: 1, counts: [0, 0, 1, 0]), 77: PileupCall(depth: 0, counts: [0, 0, 0, 0]),
                                    90: PileupCall(depth: 40, counts: [12, 12, 0, 12]), 91: PileupCall(depth: 5, counts: [0, 0, 0, 3])]
    let kept = YPileup(build: "GRCh37", calls: calls)
    #expect(kept.calls == calls && kept.build == "GRCh37")
    // In the database: a row of its own over the build's shared list; the same reads are the same row.
    let url = FileManager.default.temporaryDirectory.appending(path: "pileup-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let vault = try SessionVault(url: url)
    let name = try kept.store(in: vault)
    #expect(try kept.store(in: vault) == name)
    #expect(YPileup.load(name, in: vault)?.calls == calls)
    // Another file's reads add their new positions to the list and keep the first reading right.
    var more = calls
    more[500] = PileupCall(depth: 8, counts: [8, 0, 0, 0])
    more[10] = PileupCall(depth: 2, counts: [0, 0, 2, 0])
    let second = try YPileup(build: "GRCh37", calls: more).store(in: vault)
    #expect(second != name)
    #expect(YPileup.load(name, in: vault)?.calls == calls)
    #expect(YPileup.load(second, in: vault)?.calls == more)
    // A record names the row and holds no reads of its own.
    var results = HaplogroupResults()
    results.yPileup = kept
    results.yStates = ["R": [3, 1]]
    let data = try #require(results.stored(in: vault))
    let decoded = try JSONDecoder().decode(HaplogroupResults.self, from: data)
    #expect(decoded.yPileup == nil && decoded.pileupRef == name && decoded.yStates == nil && decoded.hasPileup)
    #expect(decoded.keptPileup(in: vault)?.calls == calls)
    #expect(data.count < 400)
    // Readings no record names go (the last hour's stay); the one a record keeps stays.
    let file = FileManager.default.temporaryDirectory.appending(path: "x-\(UUID().uuidString).bam")
    try Data("bam".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try vault.setFileResult("haplogroups", data, for: file)
    #expect(try vault.collectPileups() == 0)
    #expect(try vault.collectPileups(grace: 0) == 1)
    #expect(YPileup.load(name, in: vault) != nil && YPileup.load(second, in: vault) == nil)
}

/// The kit's folder holds no file any more: the reads the database kept are enough to find its Y again.
@Test func theKeptReadsAreSearchedWhenNoFileIsHere() throws {
    var kept = HaplogroupResults()
    kept.pileupRef = "row"
    // Never called, or asked again by hand: the file when it is here, else the kept reads, else nothing to read.
    #expect(kept.yReading(treeVersion: "v2", fileReadable: true) == .file)
    #expect(kept.yReading(treeVersion: "v2", fileReadable: false) == .kept)
    #expect(kept.yReading(treeVersion: "v2", fileReadable: false, force: true) == .kept)
    #expect(kept.yReading(treeVersion: "v2", fileReadable: true, force: true) == .file)
    #expect(HaplogroupResults().yReading(treeVersion: "v2", fileReadable: false, force: true) == nil)
    // Called on an older tree: placed again with no file; on the newest one it needs nothing, unless asked.
    let call = #"{"branch":"E-V13","path":["A1","E-V13"],"derived":9,"ancestral":0,"pathAgreement":1,"notIn":[],"unread":0,"treeVersion":"v1"}"#
    kept.yfull = try JSONDecoder().decode(YFullHaplogroup.self, from: Data(call.utf8))
    #expect(kept.yReading(treeVersion: "v2", fileReadable: false) == .kept)
    #expect(kept.yReading(treeVersion: "v2", fileReadable: false, force: true) == .kept)
}

/// A gone file's results are read and kept back by its name and path, never in the row of a living file of the same name.
@Test func aGoneFilesResultsStayApartFromALivingNamesake() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "namesake-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = ["gone", "here"].map { folder.appending(path: $0).appending(path: "sample.bam") }
    let vault: SessionVault
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        vault = try SessionVault(url: folder.appending(path: "db.sqlite"))
    }
    for (index, file) in files.enumerated() {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100 + index).write(to: file)
        var results = HaplogroupResults()
        results.build = file.deletingLastPathComponent().lastPathComponent
        results.version = HaplogroupResults.currentVersion
        try vault.setFileResult("haplogroups", try #require(results.stored(in: vault)), for: file)
    }
    try FileManager.default.removeItem(at: files[0])
    // The living file's row is the newer one; the gone file's is the one found.
    var record = try #require(HaplogroupResults.kept(named: "sample.bam", path: files[0].path, in: vault))
    #expect(record.build == "gone")
    record.build = "placed again"
    record.save(named: "sample.bam", path: files[0].path, in: vault)
    #expect(HaplogroupResults.kept(named: "sample.bam", path: files[0].path, in: vault)?.build == "placed again")
    #expect(HaplogroupResults.kept(named: "sample.bam", path: nil, in: vault)?.build == "placed again")
    let living = try #require(try vault.fileResult("haplogroups", for: files[1]))
    #expect(HaplogroupResults.usable(living)?.build == "here")
}

/// A record kept before schema 13 (a keepsake's copy) holds its reads inside as base64: it is read as it was.
@Test func recordsKeptBeforeAreReadWithTheirReads() throws {
    let calls: [Int: PileupCall] = [100: PileupCall(depth: 20, counts: [0, 0, 20, 0]), 250: PileupCall(depth: 31, counts: [1, 30, 0, 0])]
    // The earlier packing: delta, depth, four counts, varints, zlib.
    var bytes: [UInt8] = [], last = 0
    for position in calls.keys.sorted() {
        let call = calls[position]!
        for value in [position - last, call.depth] + call.counts { Varint.write(value, to: &bytes) }
        last = position
    }
    let earlier = #"{"yStates":{"R":[2,1]},"yPileup":{"build":"GRCh38","packed":"\#(Packing.deflate(bytes).base64EncodedString())"},"version":4,"y":null}"#
    let decoded = try JSONDecoder().decode(HaplogroupResults.self, from: Data(earlier.utf8))
    #expect(decoded.yPileup?.calls == calls && decoded.pileupRef == nil)
}

@Test func theChipsLevelIsReadOffTheDeepestPath() throws {
    let json = #"{"id":"","snps":"","children":[{"id":"R-Z145","snps":"Z145/S1688","children":[{"id":"R-BY1823","snps":"BY1823/PF6584","children":[{"id":"R-FTA13294","snps":"FTA13294"}]}]}]}"#
    let tree = try YFullTree.parse(Data(json.utf8))
    let path = ["R-Z145", "R-BY1823", "R-FTA13294"]
    #expect(YChipLevel.onPath(path, tree: tree, probed: ["Z145", "PF6584", "FTA13294"])?.branch == "R-BY1823")
    #expect(YChipLevel.onPath(path, tree: tree, probed: ["Z145"])?.branch == "R-Z145")
    // Two names of one SNP: the probe is there and PF6584 is of the chips' days.
    #expect(YChipLevel.onPath(path, tree: tree, probed: ["BY1823"])?.branch == "R-BY1823")
    #expect(YChipLevel.onPath(path, tree: tree, probed: ["FTA13294"]) == nil && YChipLevel.onPath(path, tree: tree, probed: []) == nil)
}

/// Records and chip summaries written while yleaf read the Y: YFull's call stays, a chip's level keeps its name, and a call
/// yleaf alone had is shown until the Y is read again.
@Test func recordsOfTheTimeOfTwoReadersAreStillRead() throws {
    let yleaf = #"{"haplogroup":"E1b1b1a1b1a","short":"E-V13","notBelow":["L17"],"quality":0.99,"deepest":"E1b1b1a1b1a","calledMarkers":64161,"derivedMarkers":1262}"#
    let both = #"{"version":4,"chipRule":7,"y":\#(yleaf),"yChip":\#(yleaf),"yAnchor":"E-V13","yfull":{"branch":"E-Y328283","path":["E-V13","E-Y328283"],"derived":36,"ancestral":0,"pathAgreement":1,"notIn":[],"unread":0,"treeVersion":"14.06.0"}}"#
    let kept = try JSONDecoder().decode(HaplogroupResults.self, from: Data(both.utf8))
    #expect(kept.yfull?.branch == "E-Y328283" && kept.yChip?.branch == "E-V13" && kept.chipIsStale)
    let again = try JSONDecoder().decode(HaplogroupResults.self, from: JSONEncoder().encode(kept))
    #expect(again.yfull == kept.yfull && again.yChip == kept.yChip)
    let alone = try JSONDecoder().decode(HaplogroupResults.self, from: Data(#"{"version":4,"y":\#(yleaf)}"#.utf8))
    #expect(alone.yfull?.branch == "E-V13" && alone.yIsOnOlderTree("14.06.0"))
    let chip = ChipTest.Summary(snps: 10, called: 9, yCalled: 5, ySites: 5, xCalled: 3, xHeterozygous: 0, mtVariants: [])
    var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(chip)) as? [String: Any])
    fields["y"] = try JSONSerialization.jsonObject(with: Data(yleaf.utf8))
    fields["version"] = 4
    let summary = try JSONDecoder().decode(ChipTest.Summary.self, from: JSONSerialization.data(withJSONObject: fields))
    #expect(summary.y?.branch == "E-V13" && !summary.isCurrent(yTree: nil))
}

@Test func aGenomeWithYAndMTCutOutSaysSo() {
    // @PersonK's MyHeritage CRAM: 4.8x on the autosomes and X, not one read on Y or MT.
    let cut = AlignmentStats(contigs: AlignmentStats.parse(idxstats: "1\t249250621\t4852530\t0\n2\t243199373\t5212810\t0\nX\t155270560\t1659624\t0\nY\t59373566\t0\t0\nMT\t16569\t0\t0\n").contigs)
    #expect(cut.cutOut == ["Y", "MT"])
    #expect(cut.sex?.sex == .male)   // one X
    var card = KitCard()
    card.add(.cutOut, KitCard.cutOutText(cut.cutOut), source: "test")
    #expect(card.yIsCutOut && card.mtIsCutOut)
    // A whole genome keeps both; a Y and MT cut for YFull is no genome to have them cut out of.
    let genome = AlignmentStats(contigs: AlignmentStats.parse(idxstats: "chr1\t248387328\t40000000\t0\nchrY\t62460029\t1000000\t0\nchrM\t16569\t90000\t0\n").contigs)
    #expect(genome.cutOut.isEmpty)
    let yfull = AlignmentStats(contigs: AlignmentStats.parse(idxstats: "chr1\t248387328\t0\t0\nchrY\t62460029\t6364022\t0\nchrM\t16569\t0\t0\n").contigs)
    #expect(yfull.cutOut.isEmpty)
}

/// The Health Report's PDF: every finding with its sources as links, the methods and validation, a password when asked.
@Test func healthReportPDFCarriesItsSources() throws {
    let gjb2 = ClinVarSite(chrom: "13", position: 20763686, ref: "CG", alt: "C", rsid: "rs80338939", gene: "GJB2",
                           condition: "not provided; Autosomal recessive nonsyndromic hearing loss 1A", significance: "Pathogenic", stars: 3,
                           variation: "17004", frequency: 0.006)
    let hbb = ClinVarSite(chrom: "11", position: 5227002, ref: "T", alt: "A", rsid: "rs334", gene: "HBB", condition: "Hb SS disease",
                          significance: "Pathogenic", stars: 2, variation: "15333")
    let report = HealthReport(clinvar: "2026-11-01", build: "GRCh38", checked: 325_399, read: 284_733, findings: [
        HealthFinding(site: gjb2, copies: 1, depth: 38, altReads: 19, fromChip: false),
        HealthFinding(site: hbb, copies: 2, depth: 1, altReads: 1, fromChip: false)], fromChip: false)
    let document = HealthReportDocument(person: "A. Test", lab: "Nebula", kitID: "NG00000002", test: "Whole genome · 35.2x", coverage: 35.2,
                                        file: "Test_Nebula_NG00000002_GRCh38_35.2x.bam", report: report, quality: "Good · 14 good",
                                        aligner: "minibwa 0.7-r421", caller: "bcftools mpileup -q 20 -Q 20 | call -m", appVersion: "1.0")
    // One finding to discuss, the low-pass call uncertain; the condition without ClinVar's placeholder.
    #expect(document.sections.map(\.section) == [.discuss, .uncertain])
    #expect(document.summary == "1 to discuss with a doctor · 1 uncertain finding")
    #expect(report.findings[0].conditionText == "Autosomal recessive nonsyndromic hearing loss 1A")
    #expect(!document.fileName.contains("GJB2") && document.fileName.hasSuffix(".pdf"))

    let data = HealthReportPDF.render(document)
    let pdf = try #require(PDFDocument(data: data))
    #expect(pdf.pageCount >= 2)
    let text = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
    #expect(text.contains("Variation 17004") && text.contains("19 of 38 reads carry it") && text.contains("rs80338939"))
    #expect(text.contains("99.43%") && text.contains("Not a diagnosis") && text.contains("page 1 of \(pdf.pageCount)"))
    #expect(text.contains("only 1 read at this site"))
    let links = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.compactMap { $0.url?.absoluteString }
    #expect(links.contains("https://www.ncbi.nlm.nih.gov/clinvar/variation/17004/") && links.contains("https://www.ncbi.nlm.nih.gov/snp/rs80338939"))

    let locked = try #require(PDFDocument(data: HealthReportPDF.render(document, password: "kit-1234")))
    #expect(locked.isEncrypted && locked.isLocked && locked.unlock(withPassword: "kit-1234"))
}

/// Every PharmCAT file downloaded has a SHA-256 to be checked against: the jar is run.
@Test func pharmcatFilesHaveSums() {
    #expect(PharmCAT.files.allSatisfy { PharmCAT.sha256[$0]?.count == 64 })
}

/// PharmCAT's input and report: its own ALT where nothing was found, alleles for call -C, and the guidelines' advice.
@Test func pharmcatInputAndReport() throws {
    let positions = "##fileformat=VCFv4.2\n#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tPharmCAT\n"
        + "chr13\t48037782\trs746071566\tAGGAGTC\tA\t.\tPASS\tPX=NUDT15\tGT\t0/0\nchr10\t94781859\trs4244285\tG\tA\t.\tPASS\tPX=CYP2C19\tGT\t0/0\n"
    #expect(PharmCAT.alleles(fromPositions: positions) == "chr13\t48037782\tAGGAGTC,A\nchr10\t94781859\tG,A\n")
    let calls = "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tS\nchr13\t48037782\t.\tAGGAGTC\t.\t60\tPASS\tDP=30\tGT:AD\t0/0:30\nchr10\t94781859\t.\tG\tA\t99\tPASS\tDP=31\tGT:AD\t0/1:15,16"
    let fixed = PharmCAT.keepingPositionsALT(calls: calls, positions: positions)
    #expect(fixed.contains("chr13\t48037782\t.\tAGGAGTC\tA\t60") && fixed.contains("chr10\t94781859\t.\tG\tA\t99"))

    let report = """
    {"pharmcatVersion":"3.4.0","dataVersion":"2026-07-13","genes":{
     "SLCO1B1":{"callSource":"MATCHER","uncalledHaplotypes":[],"sourceDiplotypes":[{"label":"*15/*37","phenotypes":["Decreased Function"]}]},
     "TPMT":{"callSource":"MATCHER","uncalledHaplotypes":[],"sourceDiplotypes":[{"label":"*1/*1","phenotypes":["Normal Metabolizer"]}]},
     "CYP2D6":{"callSource":"NONE","uncalledHaplotypes":[],"sourceDiplotypes":[{"label":"Unknown/Unknown","phenotypes":["No Result"]}]}},
     "drugs":{"CPIC Guideline Annotation":{"simvastatin":{"name":"simvastatin","citations":[{"pmid":"24918167","year":2014},{"pmid":"35152405","year":2022}],
       "guidelines":[{"url":"https://www.clinpgx.org/guidelineAnnotation/PA166105005","annotations":[{"classification":"Strong","population":"general",
       "drugRecommendation":"Prescribe an alternative statin. If simvastatin therapy is warranted, limit dose to &lt;20mg/day.",
       "implications":["SLCO1B1: increased risk of myopathy"],"lookupKey":[{"SLCO1B1":"Decreased Function"}]}]}]}},
      "FDA Label Annotation":{"x":{"name":"x","guidelines":[]}}}}
    """
    let medicines = try #require(MedicinesReport.parse(Data(report.utf8)))
    #expect(medicines.notable.map(\.gene) == ["SLCO1B1"] && medicines.usual.map(\.gene) == ["TPMT"] && medicines.notCalled.map(\.gene) == ["CYP2D6"])
    let advice = try #require(medicines.advice(for: "SLCO1B1").first)
    #expect(advice.drug == "simvastatin" && advice.source == "CPIC" && advice.classification == "Strong")
    #expect(advice.recommendation.contains("<20mg/day") && advice.pmids.first == "35152405" && advice.population == nil)
}

/// Carrier Status: one copy in a gene whose every disease is recessive; dominant genes, a man's X, and two copies stay.
@Test func carrierStatusFollowsInheritance() throws {
    let inheritance = HealthInheritance.parse("# Orphanet 2026-06-23 (www.orpha.net), CC BY 4.0\nCFTR\tAR\nHBB\tAR,AD\nBTK\tXLR\n")
    #expect(inheritance.release == "Orphanet 2026-06-23")
    func finding(_ gene: String, _ chrom: String, copies: Int) -> HealthFinding {
        HealthFinding(site: ClinVarSite(chrom: chrom, position: 1, ref: "A", alt: "G", gene: gene, condition: "x", significance: "Pathogenic", stars: 3, variation: "1"),
                      copies: copies, depth: 40, altReads: copies == 2 ? 40 : 20, fromChip: false)
    }
    #expect(finding("CFTR", "7", copies: 1).section(inheritance: inheritance, male: true) == .carrier)
    #expect(finding("CFTR", "7", copies: 2).section(inheritance: inheritance, male: true) == .discuss)
    #expect(finding("HBB", "11", copies: 1).section(inheritance: inheritance, male: true) == .discuss)
    #expect(finding("BTK", "X", copies: 1).section(inheritance: inheritance, male: false) == .carrier)
    #expect(finding("BTK", "X", copies: 2).section(inheritance: inheritance, male: true) == .discuss)
    #expect(finding("GJB2", "13", copies: 1).section(inheritance: inheritance, male: true) == .discuss)
    #expect(finding("CFTR", "7", copies: 1).meaning(inheritance: inheritance, male: true).contains("need two changed copies"))
    // Two one-copy findings in one recessive gene may be one on each copy: for a doctor, not Carrier Status.
    var second = finding("CFTR", "7", copies: 1)
    second.site.position = 2
    let pair = HealthReport(clinvar: "x", build: "GRCh38", checked: 2, read: 2, findings: [finding("CFTR", "7", copies: 1), second], fromChip: false)
    let document = HealthReportDocument(person: "A", lab: nil, kitID: nil, test: "Whole genome", coverage: 30, file: "f", report: pair,
                                        quality: nil, aligner: nil, caller: "x", appVersion: "x", inheritance: inheritance, male: true)
    #expect(pair.findings.allSatisfy { document.section(of: $0) == .discuss && document.meaning(of: $0).contains("different copies") })
    let single = HealthReportDocument(person: "A", lab: nil, kitID: nil, test: "Whole genome", coverage: 30, file: "f",
                                      report: HealthReport(clinvar: "x", build: "GRCh38", checked: 1, read: 1, findings: [second], fromChip: false),
                                      quality: nil, aligner: nil, caller: "x", appVersion: "x", inheritance: inheritance, male: true)
    #expect(single.section(of: second) == .carrier)
    // The table as GenACGT made it from Orphanet's release of 23 June 2026 (shipped until 2 December 2026) reads, and names
    // CFTR as recessive.
    let shipped = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/orphanet_inheritance.tsv")
    let table = try #require(HealthInheritance.load(shipped))
    #expect(table.modes("CFTR") == ["AR"] && table.genes.count > 4000)
}

/// DPWG's HTML advice reads as text, and advice that changes nothing is left out of a gene's list.
@Test func medicinesAdviceReadsAsText() {
    let html = "<ol>\n<li>Choose an alternative.</li>\n<li>If an alternative is not an option:\n<ol>\n<li>Avoid doses over 40 mg/day.</li>\n</ol>\n</li>\n</ol> See <a href=\"/x\">Excel files</a>"
    #expect(MedicinesReport.plainText(html) == "• Choose an alternative.\n• If an alternative is not an option:\n   • Avoid doses over 40 mg/day.\nSee Excel files")
    let none = MedicinesReport.Advice(drug: "citalopram", source: "DPWG", genes: ["CYP2C19": "Ultrarapid Metabolizer"], recommendation: "No action is needed for this gene-drug interaction.",
                                      classification: "", implications: [], population: nil, url: nil, pmids: [])
    let change = MedicinesReport.Advice(drug: "escitalopram", source: "DPWG", genes: ["CYP2C19": "Ultrarapid Metabolizer"], recommendation: "Avoid escitalopram.",
                                        classification: "", implications: [], population: nil, url: nil, pmids: [])
    let report = MedicinesReport(pharmcatVersion: "3.4.0", dataVersion: "x", genes: [
        .init(gene: "CYP2C19", diplotype: "*17/*17", phenotypes: ["Ultrarapid Metabolizer"], called: true, uncalledPositions: 0),
        .init(gene: "CYP3A5", diplotype: "*3/*3", phenotypes: ["Poor Metabolizer"], called: true, uncalledPositions: 0)], advice: [none, change])
    #expect(!none.changesPrescribing && change.changesPrescribing)
    #expect(report.advice(for: "CYP2C19").map(\.drug) == ["escitalopram"])
    // A result whose guidelines change nothing counts with the usual ones.
    #expect(report.notable.map(\.gene) == ["CYP2C19"] && report.usual.map(\.gene) == ["CYP3A5"])
}

/// AlphaMissense: the person's variants as keys, its matched rows as hits, and only clear, high, unclassified ones shown.
@Test func alphaMissensePredictionsAreChosen() {
    let vcf = "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tS\nchr7\t100\t.\tG\tT\t99\t.\tDP=30\tGT:PL:DP:AD\t0/1:9,0,9:30:15,15\nchr7\t200\t.\tA\tC\t99\t.\tDP=6\tGT:PL:DP:AD\t0/1:9,0,9:6:3,3"
    #expect(AlphaMissense.variantKeys(vcf: vcf) == "chr7:100:G:T\t1\t30\t15\nchr7:200:A:C\t1\t6\t3\n")
    let matches = "chr7\t100\tG\tT\thg38\tP01130\tENST1.1\tC988F\t0.9986\tlikely_pathogenic\t1\t30\t15\n"
        + "chr7\t200\tA\tC\thg38\tP01130\tENST1.1\tD10E\t0.95\tlikely_pathogenic\t1\t6\t3\n"
        + "chr7\t300\tA\tC\thg38\tP01130\tENST1.1\tE11K\t0.3\tlikely_benign\t1\t30\t15\n"
    let hits = AlphaMissense.hits(fromMatches: matches)
    #expect(hits.map(\.protein) == ["C988F", "D10E"])
    let report = HealthReport(clinvar: "x", build: "GRCh38", checked: 1, read: 1, findings: [], fromChip: false)
    let document = HealthReportDocument(person: "A", lab: nil, kitID: nil, test: "Whole genome", coverage: 30, file: "f", report: report,
                                        quality: nil, aligner: nil, caller: "bcftools", appVersion: "1",
                                        inheritance: HealthInheritance(genes: ["LDLR": ["AD"]], release: "Orphanet x"), male: true,
                                        predictions: PredictionsReport(source: AlphaMissense.source, hits: hits), proteinGenes: ProteinGenes(genes: ["P01130": "LDLR"]))
    // The six-read call is left out; the clear one shows, with its dominant gene said.
    #expect(document.shownPredictions.map(\.hit.protein) == ["C988F"])
    #expect(document.meaning(of: hits[0], gene: "LDLR").contains("only one changed copy") && document.summary.contains("1 AI prediction"))
}

/// Cyrius's TSV: a passing call goes to PharmCAT; two possible genotypes are no confident call.
@Test func cyriusCallsAreRead() {
    let pass = Cyrius.call(tsv: "Sample\tGenotype\tFilter\nNG1\t*1/*2\tPASS\n")
    #expect(pass?.genotype == "*1/*2" && pass?.isConfident == true && pass?.text.contains("passed") == true)
    let unsure = Cyrius.call(tsv: "Sample\tGenotype\tFilter\nNG1\t*1/*46;*43/*45\tMore_than_one_possible_genotype\n")
    #expect(unsure?.isConfident == false && unsure?.text.contains("More than one possible genotype") == true)
    #expect(Cyrius.call(tsv: "Sample\tGenotype\tFilter\n") == nil)
}

@Test func aMitochondrionIsNamedWithoutJavaWhenTheMTreePlacesIt() {
    // No Java, so no haplogrep: the variants are read all the same, and YFull's MTree names them.
    let unnamed = MTHaplogroup(haplogroup: "", quality: 0, variants: 31, polymorphisms: ["73G", "263G"])
    #expect(!unnamed.isClassified && unnamed.isSure)
    #expect(MTHaplogroup(haplogroup: "U4d1b", quality: 0.95, variants: 31).isSure && !MTHaplogroup(haplogroup: "U4", quality: 0.6, variants: 4).isSure)
    var results = HaplogroupResults()
    results.mt = unnamed
    results.mtYFull = YFullMTHaplogroup(branch: "U4d", treeVersion: "1.02", derived: 53, ancestral: 0, path: ["U", "U4", "U4d"], formed: nil, tmrca: nil, notIn: [])
    var card = KitCard()
    card.takeHaplogroups(results, file: "kit.bam", build: "GRCh37", split: nil)
    #expect(card[.mtHaplogroup] == "U4d" && card.fact(.mtHaplogroup)?.source.contains("31 variants") == true)
    // Off the MTree as well there is no name: the card keeps what it had.
    results.mtYFull = nil
    var bare = KitCard()
    bare.takeHaplogroups(results, file: "kit.bam", build: "GRCh37", split: nil)
    #expect(bare[.mtHaplogroup] == nil)
}

@Test func aChipsFewPositionsStillReachTheirBranch() throws {
    // A chip reads a few thousand positions. Here it reads D4e4-a1's (10667) and D4e4-a1a's (2789), not D4e4's (14905)
    // nor D4e4-a's (1935): the unread branches are passed through to the ones it carries.
    let json = """
    {"id":"L","snps":"!G15649A","children":[
      {"id":"D4e4","snps":"G14905A","children":[
        {"id":"D4e4a","snps":"A8683G"},
        {"id":"D4e4-a","snps":"A1935G","children":[
          {"id":"D4e4-a1","snps":"T10667C","children":[{"id":"D4e4-a1a","snps":"C2789A"}]}]}]}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    var bases = [Character](repeating: "N", count: 16_569)
    for (position, base) in [(14905, "G"), (8683, "A"), (1935, "A"), (10667, "T"), (2789, "C"), (15649, "G")] as [(Int, Character)] { bases[position - 1] = base }
    let rCRS = String(bases)
    let chip: Set<Int> = [10667, 2789, 8683]
    let placed = try #require(tree.classify(["10667C", "2789A"], rCRS: rCRS, version: "v", covered: chip))
    #expect(placed.branch == "D4e4-a1a" && placed.derived == 2 && placed.ancestral == 0 && placed.agreement == 1)
    // Read as a whole mitochondrion, the same two variants go nowhere: D4e4's own mutation reads ancestral.
    #expect(tree.classify(["10667C", "2789A"], rCRS: rCRS, version: "v") == nil)
    // An unread branch with nothing carried below it is not a call; nor is a chip that read none of the tree's positions.
    #expect(tree.classify([], rCRS: rCRS, version: "v", covered: chip) == nil)
    #expect(tree.classify(["10667C"], rCRS: rCRS, version: "v", covered: [5]) == nil)
    let namer = MTNamer(tree: tree, version: "v", rCRS: rCRS)
    #expect(namer.name(["10667C", "2789A"], covered: chip)?.haplogroup == "D4e4-a1a" && namer.name(["10667C", "2789A"], covered: chip)?.quality == 1)
}

@Test func theChipsMitochondrionKeptFromHaplogrepShowsBeforeTheCall() throws {
    // A call of before November 2026: the genome's variants, haplogrep's chip name (PhyloTree 17), and the MTree's call.
    var results = HaplogroupResults(mt: MTHaplogroup(haplogroup: "K1c1e", quality: 0.97, variants: 40))
    results.mtChip = MTHaplogroup(haplogroup: "K1c1", quality: 0.99, variants: 22)
    results.chip = "23andMe v5"
    results.mtYFull = YFullMTHaplogroup(branch: "K1c1e2*", treeVersion: "1.02", derived: 40, ancestral: 1,
                                        path: ["U", "U8", "K", "K1", "K1c", "K1c1", "K1c1e", "K1c1e2"], formed: nil, tmrca: nil, notIn: [])
    #expect(results.mtChipOnPath == "K1c1")
    var card = KitCard()
    card.takeHaplogroups(results, file: "kit.bam", build: "GRCh38", split: nil)
    #expect(card[.mtChip] == "K1c1" && card.haplogroupShown(.mtHaplogroup) == "K1c1e2*")
    #expect(card.fact(.mtChip)?.source.contains("PhyloTree 17") == true && !KitCard.isFromFiles(card.fact(.mtChip)!))
    // A new reading keeps it: the record goes through JSON as the database keeps it.
    let kept = try JSONDecoder().decode(HaplogroupResults.self, from: JSONEncoder().encode(results))
    #expect(kept.mtChip == results.mtChip)
    // Off the MTree call's path (PhyloTree's U4d1 where YFull places the genome at U4d*), unsure, or with no MTree call: not shown.
    var off = results
    off.mtChip = MTHaplogroup(haplogroup: "U4d1", quality: 0.94, variants: 20)
    off.mtYFull?.branch = "U4d*"
    off.mtYFull?.path = ["U", "U4", "U4d"]
    #expect(off.mtChipOnPath == nil)
    card.takeHaplogroups(off, file: "kit.bam", build: "GRCh38", split: nil)
    #expect(card[.mtChip] == nil && card.haplogroupShown(.mtHaplogroup) == "U4d*")
    var unsure = results
    unsure.mtChip?.quality = 0.5
    #expect(unsure.mtChipOnPath == nil)
    var bare = results
    bare.mtYFull = nil
    #expect(bare.mtChipOnPath == nil)
    // The same level as the call, unsure or its paragroup: the call alone.
    #expect(KitCard.chipAndDeepest(chip: "H26a1", deepest: "H26a1*") == "H26a1*" && KitCard.chipAndDeepest(chip: "H26a1", deepest: "H26a1?") == "H26a1?")
    #expect(KitCard.chipAndDeepest(chip: nil, deepest: "H1") == "H1" && KitCard.chipAndDeepest(chip: "E-V13", deepest: "E-Y328283") == "E-V13>E-Y328283")
}

@Test func aRecurrentMutationReadAncestralDoesNotKeepACarriedBranchOut() throws {
    // T2j1 as a chip read it: G14040A carried, G11914A! (recurrent) read ancestral, the rest not on the chip.
    let json = """
    {"id":"T2","snps":"A11812G","children":[{"id":"T2j","snps":"C16260T","children":[
      {"id":"T2j1","snps":"T4695C, G14040A, T6620C, G11914A!"}]}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    var bases = [Character](repeating: "N", count: 16_569)
    for (position, base) in [(11812, "A"), (14040, "G"), (11914, "G")] as [(Int, Character)] { bases[position - 1] = base }
    let rCRS = String(bases)
    let placed = try #require(tree.classify(["11812G", "14040A"], rCRS: rCRS, version: "v", covered: [11812, 14040, 11914]))
    #expect(placed.branch == "T2j1" || placed.path.last == "T2j1")
}

@Test func aThinMitochondrionNeedsFewerThan10ReadsPerSite() {
    // An ancient capture library: about 20 reads a site, a few sites under 10 (X000001's 263G read 7 times).
    var rows = (1...2000).map { "MT\t\($0 + 20000)\t.\tA\tC,<*>\t0\t.\tDP=20\tPL:AD\t0,0,0:20,0,0" }
    rows.append("MT\t263\t.\tA\tG,<*>\t0\t.\tDP=7\tPL:AD\t0,0,0:0,7,0")
    rows.append("MT\t300\t.\tA\tG,<*>\t0\t.\tDP=2\tPL:AD\t0,0,0:0,2,0")
    let vcf = MTAlignment.majorityVCF(pileup: rows.joined(separator: "\n"), contig: "MT", length: 16569)
    let sites = vcf.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t")[1] }
    #expect(sites == ["263"] || sites.contains("263"))
    #expect(!sites.contains("300"))
}

@Test func aOneMutationBranchReadAncestralIsADoorToACarriedPath() throws {
    // N-a's T16223C read ancestral (T) on a sample whose H1j path below carries 4 mutations: it still reaches H1j.
    let json = """
    {"id":"N","snps":"A100G","children":[{"id":"N-a","snps":"T16223C","children":[
      {"id":"H","snps":"A1G, A2G","children":[{"id":"H1j","snps":"A3G, A4G"}]}]},
      {"id":"X","snps":"A200G"}]}
    """
    let tree = try YFullMTree.parse(Data(json.utf8))
    var bases = [Character](repeating: "N", count: 16_569)
    for (position, base) in [(100, "A"), (16223, "C"), (1, "A"), (2, "A"), (3, "A"), (4, "A"), (200, "A")] as [(Int, Character)] { bases[position - 1] = base }
    // The sample: 100G, 16223T (rCRS has C, so a polymorphism), and H1j's four.
    let placed = try #require(tree.classify(["100G", "16223T", "1G", "2G", "3G", "4G"], rCRS: String(bases), version: "v"))
    #expect(placed.branch == "H1j")
}

/// WGS Extract's chrYM cut of a 2x Ultima genome: Y at 0.5x is still a Y and MT cut, and its read names tell Ultima.
@Test func aThinYAndMTCutIsACutAndItsReadsAreUltimas() {
    let cut = AlignmentStats.parse(idxstats: "chr1\t248387328\t0\t0\nchrY\t62460029\t159313\t0\nchrM\t16569\t20740\t0\n")
    #expect(AlignmentStats(contigs: cut.contigs).isYMTCut)
    let genome = AlignmentStats.parse(idxstats: "chr1\t248387328\t4000000\t0\nchrY\t62460029\t100000\t0\nchrM\t16569\t20000\t0\n")
    #expect(!AlignmentStats(contigs: genome.contigs).isYMTCut)
    let read = InstrumentDetector.detect(readName: "608473_1-0135324775")
    #expect(read?.vendor == "Ultima")
    #expect(read?.runNumber == "608473")
    #expect(Pipelines.platformTag(read?.vendor) == "ULTIMA")
    #expect(Pipelines.platformTag("MGI") == "DNBSEQ")
    #expect(Pipelines.platformTag(nil) == "ILLUMINA")
    #expect(InstrumentDetector.detect(readName: "A00123:8:HXX:1:1101:1000:1000")?.vendor == "Illumina")
}

@Test func aChipsMitochondrionIsNamedOnPhyloTreeByItsPositions() throws {
    // rCRS-oriented, as haplogrep keeps PhyloTree: the root is rCRS's own group; a change back to rCRS's base removes one.
    let xml = """
    <phylotree><haplogroup name="H2a2a1"><details></details>
      <haplogroup name="H2a2a"><details><poly>263G</poly></details>
        <haplogroup name="K1"><details><poly>1189C</poly><poly>10398G</poly></details>
          <haplogroup name="K1c1"><details><poly>497T</poly></details>
            <haplogroup name="K1c1e"><details><poly>5000C</poly></details></haplogroup></haplogroup></haplogroup>
        <haplogroup name="T1"><details><poly>709A</poly><poly>263A</poly></details></haplogroup></haplogroup></haplogroup></phylotree>
    """
    var bases = [Character](repeating: "A", count: 16_569)
    for (position, base) in [(1189, "T"), (10398, "A"), (497, "C"), (5000, "T"), (709, "G")] as [(Int, Character)] { bases[position - 1] = base }
    let tree = try #require(PhyloTree.parse(xml: Data(xml.utf8), weights: "1189C\t2.0\n", rCRS: String(bases)))
    #expect(tree.groups.map(\.name) == ["H2a2a1", "H2a2a", "K1", "K1c1", "K1c1e", "T1"])
    // T1 went back to rCRS's A at 263: its own 709A is all it carries.
    #expect(tree.groups.first { $0.name == "T1" }?.expected == [709: "A"])
    #expect(tree.groups.first { $0.name == "K1c1e" }?.expected == [263: "G", 1189: "C", 10398: "G", 497: "T", 5000: "C"])
    // A K1c1e genome: read whole it is K1c1e; a chip without 5000 stops at K1c1, one with neither 497 nor 5000 at K1.
    let genome = ["263G", "1189C", "10398G", "497T", "5000C", "315.1C", "8281d"]
    #expect(tree.chipName(genome, covered: [263, 1189, 10398, 497, 5000])?.haplogroup == "K1c1e")
    let chip = try #require(tree.chipName(genome, covered: [263, 1189, 10398, 497]))
    #expect(chip.haplogroup == "K1c1" && chip.quality == 1 && chip.variants == 4)
    #expect(tree.chipName(genome, covered: [263, 1189, 10398])?.haplogroup == "K1")
    // Nothing of the sample's on the chip: no name.
    #expect(tree.chipName(genome, covered: [42]) == nil)
}

/// A lab's VCF: filtered records are no reading, a record with DP and no AD is read with its depth, and a call whose
/// shortest form starts one base on (REF CA, ALT C,CG) meets ClinVar's site there.
@Test func labVCFRecordsAndShiftedCallsMeetTheirSites() {
    let calls = "#CHROM\tPOS\tID\tREF\tALT\tQUAL\tFILTER\tINFO\tFORMAT\tS\n"
        + "1\t100\t.\tA\tG\t50\tLowGQ\t.\tGT:AD\t0/1:5,5\n"
        + "1\t200\t.\tC\tT\t50\tPASS\t.\tGT:DP\t0/1:12\n"
        + "1\t300\t.\tCA\tC,CG\t50\tPASS\t.\tGT:AD\t0/2:10,0,9\n"
    let reads = HealthReads.parse(calls)
    #expect(reads.map(\.position) == [200, 300] && reads[0].depth == 12)
    let sites = [ClinVarSite(chrom: "1", position: 200, ref: "C", alt: "T", gene: "G1", condition: "x", significance: "Pathogenic", stars: 2, variation: "1"),
                 ClinVarSite(chrom: "1", position: 301, ref: "A", alt: "G", gene: "G2", condition: "x", significance: "Pathogenic", stars: 2, variation: "2")]
    let found = ClinVar.findings(reads: reads, sites: sites)
    #expect(found.findings.map(\.site.variation).sorted() == ["1", "2"])
    #expect(found.findings.first { $0.site.variation == "1" }?.altReads == nil)
}

/// ClinVar's low-penetrance pathogenic records are kept (said in their significance); a risk factor is not. Its benign
/// single-base changes with a star, and common ones, go into the list AlphaMissense's predictions leave out.
@Test func clinVarLowPenetranceAndBenign() {
    func line(_ sig: String, rev: String = "criteria_provided,_single_submitter", info: String = "") -> Substring {
        Substring("1\t100\t42\tA\tG\t.\t.\tCLNSIG=\(sig);CLNREVSTAT=\(rev);GENEINFO=HFE:1\(info)")
    }
    #expect(ClinVar.site(line("Pathogenic,_low_penetrance"))?.significance == "Pathogenic, low penetrance")
    #expect(ClinVar.site(line("Pathogenic,_risk_factor")) == nil)
    #expect(ClinVarBenign.key(line("Benign")) != nil && ClinVarBenign.key(line("Benign", rev: "no_assertion_criteria_provided")) == nil)
    #expect(ClinVarBenign.key(line("Uncertain_significance", info: ";AF_EXAC=0.05")) != nil)
    #expect(ClinVarBenign.key(line("Uncertain_significance")) == nil)
    let table = ClinVarBenign(keys: [ClinVarBenign.key(line("Likely_benign"))!])
    #expect(table.contains(chrom: "chr1", position: 100, ref: "A", alt: "G") && !table.contains(chrom: "1", position: 100, ref: "A", alt: "T"))
}
