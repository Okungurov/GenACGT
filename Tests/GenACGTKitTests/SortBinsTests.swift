import Foundation
import Testing
@testable import GenACGTKit

@Suite("Sorting in bins")
struct SortBinsTests {
    @Test func binsFitTheMemoryOfEachSort() {
        let profile = HardwareProfile(chip: "M1 Pro", model: "t", totalCores: 10, performanceCores: 8, efficiencyCores: 2, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let layout = SortBins.Layout.plan(plan, expectedGB: 83)   // a 100 Gbp kit's unsorted BAM
        #expect(layout.parallel >= 1 && layout.parallel <= SortBins.Layout.mostAtOnce)
        #expect(layout.threadsEach == 2)
        // Every bin, held in memory at 3.5 times its compressed size, fits its sort's memory (the unplaced reads' bin aside).
        let perBin = 83.0 * 3.5 * Double(1 << 30) / Double(layout.bins - 1)
        #expect(perBin <= Double(layout.memoryEach) * Double(layout.threadsEach), "\(layout)")
        // All sorts side by side stay inside the plan's memory.
        #expect(UInt64(layout.parallel * layout.threadsEach) * layout.memoryEach <= plan.memoryBudget)
        #expect(SortBins.Layout.plan(plan, expectedGB: 0.01).bins == 64)
        #expect(SortBins.Layout.plan(plan, expectedGB: 100_000).bins == 2048)
    }

    @Test func aSixteenGigabyteMacSortsTwoAtATime() {
        func layout(_ gb: UInt64, cores: Int) -> SortBins.Layout {
            let profile = HardwareProfile(chip: "M", model: "t", totalCores: cores, performanceCores: cores - 2, efficiencyCores: 2, physicalMemory: gb << 30)
            return SortBins.Layout.plan(ResourcePlanner.plan(profile: profile), expectedGB: 30)
        }
        #expect(layout(16, cores: 10).parallel == SortBins.Layout.mostAtOnceSmall)
        #expect(layout(24, cores: 18).parallel == SortBins.Layout.mostAtOnce)
    }

    @Test func theSwitchAndTheNamedToolDecide() {
        let defaults = UserDefaults(suiteName: "sortbins-\(UUID().uuidString)")!
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "/x/genacgt-bins"], defaults: defaults)?.path == "/x/genacgt-bins")
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "0"], defaults: defaults) == nil)
        defaults.set(false, forKey: SortBins.key)
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "/x/genacgt-bins"], defaults: defaults) == nil)
    }

    /// Before each bin, the memory free then: more sorts while it holds them, none added under warning, one under critical.
    @Test func eachBinStartsByTheMemoryFreeNow() {
        let gb: UInt64 = 1 << 30
        func free(_ available: UInt64, level: Int = 1) -> MemorySnapshot {
            MemorySnapshot(physical: 24 * gb, used: 24 * gb - available, systemPressureLevel: level, freePercent: nil)
        }
        #expect(SortBins.sortsNow(planned: 8, running: 0, perSort: gb, memory: free(12 * gb)) == 8)
        #expect(SortBins.sortsNow(planned: 8, running: 2, perSort: gb, memory: free(6 * gb)) == 6)
        #expect(SortBins.sortsNow(planned: 8, running: 3, perSort: gb, memory: free(5 * gb, level: 2)) == 3)
        #expect(SortBins.sortsNow(planned: 8, running: 5, perSort: gb, memory: free(1 * gb, level: 4)) == 1)
        #expect(SortBins.sortsNow(planned: 8, running: 0, perSort: gb, memory: free(1 * gb)) == 1)
        #expect(SortBins.sortsNow(planned: 8, running: 4, perSort: gb, memory: nil) == 8)
        // The kernel's level counts compressible memory as free: it does not let another sort start.
        let compressible = MemorySnapshot(physical: 16 * gb, used: 13 * gb, systemPressureLevel: 1, freePercent: 80)
        #expect(SortBins.sortsNow(planned: 4, running: 1, perSort: 2 * gb, memory: compressible) == 1)
    }

    /// Two lanes, each binned, their headers joined: the same records and read groups as each lane sorted and then merged.
    @Test func twoLanesGiveWhatTheMergeGave() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
        guard let tools = try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog)).get(), tools.minibwa != nil else { return }
        #expect(tools.bins != nil, "genacgt-bins is built beside the tests")
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-bins-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let genome = try SyntheticGenome.write(to: folder, sex: .male)
        // The pair cut in two lanes: the second half's names keep their flowcell, its lane read from no name (lane 2).
        let lanesDir = folder.appending(path: "lanes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lanesDir, withIntermediateDirectories: true)
        var halves: [[URL]] = [[], []]
        for (mate, file) in genome.reads.enumerated() {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            let records = lines.count / 4, cut = records / 2 * 4
            for (h, range) in [0..<cut, cut..<(records * 4)].enumerated() {
                let out = lanesDir.appending(path: "L\(h + 1)_R\(mate + 1).fastq")
                try (lines[range].joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
                halves[h].append(out)
            }
        }
        let lanes = halves.enumerated().map { h, files in
            FASTQLane(input: SequencingInput(kind: .fastqPair, files: files, name: "lane \(h + 1)", size: files.map(InputScanner.size).reduce(0, +)),
                      forensics: h == 0 ? FASTQParser.forensics(String((try? String(contentsOf: files[0], encoding: .utf8))?.prefix(4000) ?? "")) : nil)
        }
        let reference = ReferenceGuardian.inspect(fasta: genome.reference)
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let request = Pipelines.AlignRequest(source: .fastq(lanes), reference: reference, engine: .minibwa, markDuplicates: true,
                                             stage: .bam37, assembly: "GRCh37", kit: KitIdentity(lab: "Dante Labs", kitID: "DN000002"))
        var plain = tools
        plain.bins = nil
        var bams: [URL] = []
        for (name, set) in [("binned", tools), ("merged", plain)] {
            let run = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                   scratch: folder.appending(path: "scratch", directoryHint: .isDirectory)),
                                      plan: plan, sortPlan: plan, tools: set)
            #expect(run.steps.contains { $0.title == "Sort and mark duplicates" } == (set.bins != nil), "\(name)")
            #expect(await PipelineRunner(plan: run).run() == .succeeded, "\(name) log: \(run.logURL.path)")
            bams.append(try #require(ProducedArtifact.read(log: run.logURL).first).url)
        }
        func view(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = tools.samtools
            p.arguments = args
            p.environment = tools.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        // samtools merge rewrites each read's RG tag to the end of the record; the bins keep the aligner's order of tags. The
        // same tags, read for read: the fields, then the tags in order of their names.
        func normal(_ text: String) -> [String] {
            text.split(separator: "\n").map { line in
                let f = line.split(separator: "\t", omittingEmptySubsequences: false)
                return (f.prefix(11) + f.dropFirst(11).sorted()).joined(separator: "\t")
            }
        }
        let binned = normal(try view(["view", bams[0].path])), merged = normal(try view(["view", bams[1].path]))
        #expect(!binned.isEmpty && binned == merged, "two lanes: the binned records are the merged ones, read for read")
        let groups = { (bam: URL) throws -> [String] in try view(["view", "-H", bam.path]).split(separator: "\n").filter { $0.hasPrefix("@RG") }.map(String.init) }
        #expect(try groups(bams[0]) == groups(bams[1]))
        #expect(try groups(bams[0]).count == 2)
        let header = try view(["view", "-H", bams[0].path])
        #expect(header.contains("SO:coordinate"))
        #expect(FileManager.default.fileExists(atPath: bams[0].path + ".bai"))
    }
}
