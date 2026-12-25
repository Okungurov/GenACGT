import Foundation
import Testing
@testable import GenACGTKit

/// MGI's delivery (Biocampus), as @person-b's kit came: lane folders with a Zebra report, fqStat files, and sums, a line per lane
/// beside them, and finished.txt once in the top folder. The files here are small copies of the real ones' fields.
@Suite struct SequencingDeliveryTests {
    private let report = """
    <html><script>var reportType = "fqc"; var platform = "DNBSEQ-T7"; var readType = "SE";
    var summaryTable = [['Category', 'Value'], ['SoftwareVersion', '1.4.20.71_Ubuntu'], ['TotalReads(M)', '42.85'], ['Q30(%)', '93.16']];
    var bioTable = [['Category', 'Value'], ['ISW Version', '1.4.3.842'], ['Machine ID', 'R2100000000001'], ['Sequence Type', 'PE150+10+10'], ['Recipe Version', '4.3.855'], ['Sequence Start Date', '2024-11-11'], ['Sequence Start Time', '11:49:12'], ['Sequencing Cartridge ID', '530-000679-00W0024082901445'], ['Cleaning Cartridge ID', '530-000681-00W0024050401680'], ['Flow Cell ID', 'E250000001'], ['Flow Cell Pos', 'A'], ['Barcode Type', 'UDB385_480'], ['Read1 Dark Reaction', ''], ['Resume Cycles', '']];
    var fqTable = [['Category', 'PhredQual', 'ReadNum', 'BaseNum', 'N%', 'GC%', 'Q10%', 'Q20%', 'Q30%', 'EstErr%'], ['read1', '33', '42847986', '6427197900', '0.00', '41.23', '99.51', '98.06', '91.63', '0.22'], ['read2', '33', '42847986', '6427197900', '0.00', '41.30', '99.58', '98.45', '94.69', '0.19'], ['read total', '33', '42847986', '12854395800', '0.00', '41.27', '99.55', '98.26', '93.16', '0.21']];
    </script></html>
    """
    private let fqStat = "#Name\t/store/x/E250000001_L01_UDB-401_1.fq.gz\n#PhredQual\t33\n#ReadNum\t42847986\n#row_readLen\t150\n#BaseNum\t6427197900\n#N_Count\t33608\t0.000523\n#GC%\t41.23\n#Q30%\t91.63\n#EstErr%\t0.224868\n#Pos\tA\tC\tG\tT\n1\t1\t2\t3\t4\n"

    private func delivery(flowCell: String = "E250000001", report: String? = nil, day: String = "2024-11-11") throws -> (root: URL, r1: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-delivery-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = root.appending(path: "6543210/\(flowCell)_L01", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = "000006543210-\(flowCell)_L01_UDB-401"
        try Data((report ?? self.report).utf8).write(to: folder.appending(path: "\(stem).report.html"))
        for mate in ["1", "2"] {
            try Data("x".utf8).write(to: folder.appending(path: "\(stem)_\(mate).fq.gz"))
            try Data(fqStat.utf8).write(to: folder.appending(path: "\(stem)_\(mate).fq.fqStat.txt"))
            try Data("6f38981c089b287a629e815d9fa0ef7f".utf8).write(to: folder.appending(path: "\(stem)_\(mate).fq.gz.md5.txt"))
        }
        try Data("R2100000000001\t\(flowCell)\tL01\t000006543210\tNULL\tNULL\tPE\t2024-11-13_01:30:10\tNoMapping\n".utf8).write(to: root.appending(path: "6543210/\(flowCell)_L01.txt"))
        try Data("\(flowCell)\tL01\t000006543210\t000006543210\t/DW/Data1/000005/000006543210\tNULL\t2026-04-19_05:14:23\t2026-04-21_21:26:39\t158609162608\n".utf8).write(to: root.appending(path: "6543210/finished.txt"))
        return (root, folder.appending(path: "\(stem)_1.fq.gz"))
    }

    @Test func aLaneIsReadFromTheLabsOwnFiles() throws {
        let (root, r1) = try delivery()
        defer { try? FileManager.default.removeItem(at: root) }
        let lane = try #require(SequencingDelivery.lane(for: r1))
        #expect(lane.id == "E250000001_L01" && lane.sample == "000006543210" && lane.library == "UDB-401")
        // The sequencer's table, not the file's date: it began on the 11th and the lane was written on the 13th.
        #expect(lane.machineID == "R2100000000001" && lane.runStart == "2024-11-11 11:49:12" && lane.runDay == "2024-11-11" && lane.written == "2024-11-13 01:30:10")
        #expect(lane.sequenceType == "PE150+10+10" && lane.recipeVersion == "4.3.855" && lane.softwareVersion == "1.4.3.842" && lane.barcodeSet == "UDB385_480")
        #expect(lane.flowCellPosition == "A" && lane.sequencingCartridge == "530-000679-00W0024082901445" && lane.platform == "DNBSEQ-T7" && lane.readType == "PE")
        #expect(lane.reads == 42_847_986 && lane.readLength == 150 && lane.q30Percent == 93.16 && lane.gcPercent == 41.27 && lane.estimatedErrorPercent == 0.21)
        #expect(lane.deliveryEnd == "2026-04-21 21:26:39" && lane.deliveryBytes == 158_609_162_608 && lane.labPath == "/DW/Data1/000005/000006543210")
        #expect(lane.md5.count == 2 && lane.md5["000006543210-E250000001_L01_UDB-401_1.fq.gz"] == "6f38981c089b287a629e815d9fa0ef7f")
        // The record travels as JSON, into the database.
        #expect(try JSONDecoder().decode(LaneRecord.self, from: JSONEncoder().encode(lane)) == lane)
    }

    @Test func withNoReportTheStatisticsAloneGiveTheCounts() throws {
        let (root, r1) = try delivery()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.removeItem(at: r1.deletingLastPathComponent().appending(path: "000006543210-E250000001_L01_UDB-401.report.html"))
        let lane = try #require(SequencingDelivery.lane(for: r1))
        #expect(lane.reads == 42_847_986 && lane.q30Percent == 91.63 && lane.machineID == "R2100000000001" && lane.runStart == nil)
        // Neither: not a delivery of this kind; a name of another shape: none.
        for file in try FileManager.default.contentsOfDirectory(at: r1.deletingLastPathComponent(), includingPropertiesForKeys: nil) where file.lastPathComponent.contains("fqStat") {
            try FileManager.default.removeItem(at: file)
        }
        #expect(SequencingDelivery.lane(for: r1) == nil)
        #expect(SequencingDelivery.lane(for: root.appending(path: "GFX0000001_R1.fastq.gz")) == nil)
        #expect(SequencingDelivery.nameParts("000006543210-E250000001_L01_UDB-401_1.fq.gz")?.library == "UDB-401" && SequencingDelivery.nameParts("S1_L001_R1_001.fastq.gz") == nil)
    }

    @Test func aKitOfTwoRunsGetsExactCountsAndItsRunsOnTheCard() throws {
        var old = LaneRecord(flowCell: "E250000001", lane: "L01", sample: "000006543210", library: "UDB-401")
        old.machineID = "R2100000000001"; old.runStart = "2024-11-11 11:49:12"; old.reads = 42_847_986; old.readLength = 150; old.q30Percent = 93.16
        var second = old
        second.flowCell = "E250000003"; second.machineID = "R2100000000002"; second.reads = 42_663_036; second.q30Percent = 92.47
        var new = LaneRecord(flowCell: "E250000002", lane: "L01", sample: "000006543210", library: "UDB-732")
        new.machineID = "R1100000000003"; new.runStart = "2026-04-17 16:57:30"; new.reads = 101_845_826; new.readLength = 150; new.q30Percent = 98.2
        var card = KitCard()
        // What the estimate from file sizes said, and an old card's date: the lab's counts replace the first, the lab's date fills the second's gap only.
        card.add(.readPairs, "about 100", source: "file sizes")
        card.add(.coverage, "about 1.0x", source: "reads × length ÷ 3.1 Gb")
        card.add(.flowcells, "E250000001", source: "read names")
        card.take(deliveries: [old, second, new], of: 3)
        #expect(card[.readPairs] == (42_847_986 + 42_663_036 + 101_845_826).formatted() && card.fact(.readPairs)?.source.contains("3 lanes") == true)
        let expected = Double(42_847_986 + 42_663_036 + 101_845_826) * 2 * 150 / 3.1e9
        #expect(card[.coverage] == String(format: "about %.1fx", expected))
        #expect(card[.runs] == "2 runs: 11 Nov 2024 (2 lanes), 17 Apr 2026 (1 lane)")
        #expect(card[.testDate] == "2024-11-11" && card.fact(.testDate)?.source.contains("earliest of 2 runs") == true)
        #expect(card[.instrumentID] == "R1100000000003, R2100000000001, R2100000000002" && card[.library] == "UDB-401, UDB-732")
        #expect(card[.flowcells] == "E250000001, E250000002, E250000003" && card[.readLength] == "150 bp")
        // Q30 over the reads, and by run.
        #expect(card[.q30]?.hasPrefix("9") == true && card[.q30]?.contains("by run") == true, Comment(rawValue: card[.q30] ?? "none"))
        // A lane with no record leaves the estimate alone (partial counts would understate); a date is never taken from a lane with no run table.
        var partial = KitCard()
        partial.add(.readPairs, "about 100", source: "file sizes")
        partial.take(deliveries: [old], of: 3)
        #expect(partial[.readPairs] == "about 100" && partial[.runs] != nil)
        #expect(KitCard.shortDate("2026-04-17") == "17 Apr 2026" && KitCard.shortDate("junk") == "junk")
    }
}

@Suite struct LaneCompanionTests {
    @Test func companionsAreFoundAndRecordCompletenessIsJudged() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lane-\(UUID().uuidString)")
        let lane = root.appending(path: "E250000001_L01")
        try FileManager.default.createDirectory(at: lane, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stem = "000006543210-E250000001_L01_UDB-401"
        for name in ["\(stem)_1.fq.gz", "\(stem)_2.fq.gz", "\(stem).report.html", "\(stem)_1.fq.fqStat.txt", "\(stem)_2.fq.fqStat.txt",
                     "\(stem)_1.fq.gz.md5.txt", "\(stem)_2.fq.gz.md5.txt"] {
            try Data("x".utf8).write(to: lane.appending(path: name))
        }
        try Data("x".utf8).write(to: root.appending(path: "E250000001_L01.txt"))
        try Data("x".utf8).write(to: root.appending(path: "finished.txt"))
        let r1 = lane.appending(path: "\(stem)_1.fq.gz")
        let files = SequencingDelivery.companionFiles(for: r1).map(\.lastPathComponent)
        #expect(files.count == 6 && files.contains("E250000001_L01.txt") && !files.contains("finished.txt") && !files.contains("\(stem)_1.fq.gz"))
        #expect(SequencingDelivery.finishedFile(for: r1)?.lastPathComponent == "finished.txt")
        var record = LaneRecord(flowCell: "E250000001", lane: "L01", sample: "000006543210", library: "UDB-401")
        #expect(!SequencingDelivery.isComplete(record, for: r1))
        record.reads = 1; record.q30Percent = 90; record.runStart = "2024-11-11 11:49:12"
        #expect(!SequencingDelivery.isComplete(record, for: r1), "a sum the lab sent is missing from the record")
        record.md5 = ["\(stem)_1.fq.gz": String(repeating: "a", count: 32), "\(stem)_2.fq.gz": String(repeating: "b", count: 32)]
        #expect(SequencingDelivery.isComplete(record, for: r1))
    }

    /// A delivery is built as it comes, its lanes never joined first: every lane goes from its own two files into the aligner, on GRCh38
    /// and T2T alike, all of them into the same bins, each with a read group of its own, also two barcodes of one lane.
    @Test func lanesAreBuiltUnjoined() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-lanes-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        for (cell, lane, barcode) in [("E250000001", 1, "401"), ("E250000001", 1, "402"), ("E250000001", 2, "401"), ("E250000002", 1, "401")] {
            let folder = root.appending(path: "\(cell)_L0\(lane)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for mate in 1...2 {
                try "@\(cell)L\(lane)C001R00100000001/\(mate)\nACGTACGTAC\n+\nFFFFFFFFFF\n"
                    .write(to: folder.appending(path: "000006543210-\(cell)_L0\(lane)_UDB-\(barcode)_\(mate).fq"), atomically: true, encoding: .utf8)
            }
        }
        let inputs = InputScanner.scan(root).filter { $0.kind == .fastqPair }.sorted { $0.files[0].path < $1.files[0].path }
        #expect(inputs.count == 4 && inputs.allSatisfy { $0.files.count == 2 })
        let lanes = try inputs.map { FASTQLane(input: $0, forensics: FASTQParser.forensics(try String(contentsOf: $0.files[0], encoding: .utf8))) }
        #expect(Pipelines.readGroups(lanes, sample: "654321").map(\.id) == ["E250000001.1.1", "E250000001.1.2", "E250000001.2", "E250000002.1"])
        let bin = URL(fileURLWithPath: "/tools/bin")
        var tools = ToolSet(samtools: bin.appending(path: "samtools"), bcftools: bin.appending(path: "bcftools"), mem4: bin.appending(path: "bwa-mem4"), environment: [:])
        tools.minibwa = bin.appending(path: "minibwa"); tools.bins = bin.appending(path: "genacgt-bins")
        let fasta = root.appending(path: "ref.fa")
        try ">chr1\nACGT\n".write(to: fasta, atomically: true, encoding: .utf8)
        let plan = ResourcePlanner.plan(profile: HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30))
        for (engine, stage, assembly) in [(AlignerEngine.minibwa, ArtifactStage.bam37, "GRCh38"), (.bwaMem, .bamT2T, "T2T")] {
            var request = Pipelines.AlignRequest(source: .fastq(lanes), reference: ReferenceGuardian.inspect(fasta: fasta), engine: engine, markDuplicates: true,
                                                 stage: stage, assembly: assembly, kit: KitIdentity(lab: "Biocampus", kitID: "654321"))
            request.writesCRAM = true
            let steps = Pipelines.align(request, folders: RunFolders(results: root.appending(path: "results"), scratch: root.appending(path: "scratch")),
                                        plan: plan, sortPlan: plan, tools: tools).steps.map(\.title)
            #expect(steps.filter { $0.hasPrefix("Align ") }.count == 4, "\(steps)")
            #expect(steps.contains("Sort, mark duplicates, and write the CRAM") && !steps.contains { $0.contains("Merge") || $0.contains("Join") }, "\(steps)")
        }
    }
}
