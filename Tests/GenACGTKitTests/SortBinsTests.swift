import Foundation
import Testing
@testable import GenACGTKit

@Suite("Sorting in bins")
struct SortBinsTests {
    @Test func binsFitTheMemoryOfEachSort() {
        let profile = HardwareProfile(chip: "M1 Pro", model: "t", totalCores: 10, performanceCores: 8, efficiencyCores: 2, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let layout = SortBins.Layout.plan(plan, expectedGB: 83)   // a 100 Gbp kit's unsorted BAM
        #expect(layout.parallel >= 1 && layout.parallel <= plan.threads / layout.threadsEach)
        #expect(layout.threadsEach == 2)
        // Every bin, held in memory at 3.5 times its compressed size, fits its sort's memory (the unplaced reads' bin aside).
        let perBin = 83.0 * 3.5 * Double(1 << 30) / Double(layout.bins - 1)
        #expect(perBin <= Double(layout.memoryEach) * Double(layout.threadsEach), "\(layout)")
        // All sorts side by side stay inside the plan's memory.
        #expect(UInt64(layout.parallel * layout.threadsEach) * layout.memoryEach <= plan.memoryBudget)
        #expect(SortBins.Layout.plan(plan, expectedGB: 0.01).bins == 64)
        #expect(SortBins.Layout.plan(plan, expectedGB: 100_000).bins == 2048)
    }

    /// As many sorts as the cores take two threads each, each with the least memory measured: no Mac by its name.
    @Test func theCoresAndTheMemoryDecideHowManySort() {
        func layout(_ gb: UInt64, cores: Int) -> SortBins.Layout {
            let profile = HardwareProfile(chip: "M", model: "t", totalCores: cores, performanceCores: cores - 2, efficiencyCores: 2, physicalMemory: gb << 30)
            return SortBins.Layout.plan(ResourcePlanner.plan(profile: profile), expectedGB: 30, environment: [:])
        }
        #expect(layout(16, cores: 10).parallel == 5, "an M1 Pro")
        #expect(layout(24, cores: 18).parallel == 9, "an M5 Pro")
        #expect(layout(64, cores: 32).parallel == 16)
        #expect((1...3).contains(layout(8, cores: 8).parallel), "its memory holds it back: \(layout(8, cores: 8))")
        #expect(layout(8, cores: 8).memoryEach * 2 >= SortBins.Layout.leastMemory / 2)
    }

    @Test func theSwitchAndTheNamedToolDecide() {
        let defaults = UserDefaults(suiteName: "sortbins-\(UUID().uuidString)")!
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "/x/genacgt-bins"], defaults: defaults)?.path == "/x/genacgt-bins")
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "0"], defaults: defaults) == nil)
        defaults.set(false, forKey: SortBins.key)
        #expect(SortBins.locate(environment: ["GENACGT_BINS_TOOL": "/x/genacgt-bins"], defaults: defaults) == nil)
    }

    /// Parts with no FASTQ on disk: on every Mac unless the switch says no.
    @Test func partsStreamUnlessSwitchedOff() {
        let defaults = UserDefaults(suiteName: "sortbins-\(UUID().uuidString)")!
        #expect(SortBins.streamsParts(defaults: defaults))
        defaults.set(false, forKey: SortBins.streamPartsKey)
        #expect(!SortBins.streamsParts(defaults: defaults))
        defaults.set(true, forKey: SortBins.streamPartsKey)
        #expect(SortBins.streamsParts(defaults: defaults))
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

    /// `genacgt-bins parts` reads the source once and gives each record the part `samtools view -e` with that part's filter gave it:
    /// placed pairs, pairs with one read placed, unplaced pairs (key 0), and the unplaced share's wider first part. With `--whole` the
    /// records are the filter's; without it each goes on with only its name, flags, bases and qualities, and the secondary and
    /// supplementary ones not at all, since the parts become FASTQ (24 December 2026).
    @Test func partsGiveWhatTheFiltersGave() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
        guard let tools = try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog)).get(), let split = tools.bins else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-parts-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var sam = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:c1\tLN:100000\n@SQ\tSN:c2\tLN:50000\n"
        var rng = SystemRandomNumberGenerator()
        for n in 0..<3000 {
            let a = Int.random(in: 1...99000, using: &rng), b = Int.random(in: 1...99000, using: &rng)
            switch n % 4 {
            case 0:  // both placed
                sam += "p\(n)\t99\tc1\t\(a)\t60\t10M\t=\t\(b)\t0\tACGTACGTAC\t*\np\(n)\t147\tc1\t\(b)\t60\t10M\t=\t\(a)\t0\tACGTACGTAC\t*\n"
            case 1:  // one placed, its mate beside it unplaced
                sam += "p\(n)\t73\tc2\t\(a % 49000 + 1)\t60\t10M\t=\t\(a % 49000 + 1)\t0\tACGTACGTAC\t*\np\(n)\t133\tc2\t\(a % 49000 + 1)\t0\t*\t=\t\(a % 49000 + 1)\t0\tACGTACGTAC\t*\n"
            case 2:  // across chromosomes
                sam += "p\(n)\t97\tc1\t\(a)\t60\t10M\tc2\t\(b % 49000 + 1)\t0\tACGTACGTAC\t*\np\(n)\t145\tc2\t\(b % 49000 + 1)\t60\t10M\tc1\t\(a)\t0\tACGTACGTAC\t*\n"
                // the same first read's supplementary record, with tags
                sam += "p\(n)\t2145\tc2\t\(a % 49000 + 1)\t60\t6H4M\t=\t\(b % 49000 + 1)\t0\tGTAC\tIIII\tNM:i:0\tSA:Z:c1,\(a),+,10M,60,0;\n"
            default: // neither placed
                sam += "p\(n)\t77\t*\t0\t0\t*\t*\t0\t0\tACGTACGTAC\t*\np\(n)\t141\t*\t0\t0\t*\t*\t0\t0\tACGTACGTAC\t*\n"
            }
        }
        let samFile = folder.appending(path: "in.sam"), bam = folder.appending(path: "in.bam")
        try sam.write(to: samFile, atomically: true, encoding: .utf8)
        func run(_ tool: URL, _ args: [String], stdin: URL? = nil) throws -> String {
            let p = Process(); p.executableURL = tool; p.arguments = args; p.environment = tools.environment
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            if let stdin { p.standardInput = try FileHandle(forReadingFrom: stdin) }
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0, "\(tool.lastPathComponent) \(args)")
            return String(decoding: data, as: UTF8.self)
        }
        _ = try run(tools.samtools, ["view", "-b", "-o", bam.path, samFile.path])
        let ubam = folder.appending(path: "in.u.bam")
        _ = try run(tools.samtools, ["view", "-u", "-o", ubam.path, bam.path])
        for (parts, unplaced) in [(2, 0.0), (6, 0.0), (6, 0.25)] {
            let edges = Pipelines.unpackEdges(parts, unplacedShare: unplaced)
            let filters = Pipelines.unpackExpressions(parts, unplacedShare: unplaced)
            let outs = (0..<parts).map { folder.appending(path: "part\(parts)-\($0).bam") }
            _ = try run(split, ["parts", "--edges", edges.map(String.init).joined(separator: ","), "--level", "1", "--whole"] + outs.map(\.path), stdin: ubam)
            var total = 0
            for (i, filter) in filters.enumerated() {
                let byFilter = try run(tools.samtools, ["view", "-e", filter, bam.path])
                let byParts = try run(tools.samtools, ["view", outs[i].path])
                #expect(byParts == byFilter, "part \(i + 1) of \(parts), unplaced \(unplaced)")
                #expect(try run(tools.samtools, ["view", "-H", outs[i].path]).contains("@SQ\tSN:c2"))
                total += byParts.split(separator: "\n").count
            }
            #expect(total == 6750)
            _ = try run(split, ["parts", "--edges", edges.map(String.init).joined(separator: ","), "--level", "1"] + outs.map(\.path), stdin: ubam)
            for (i, filter) in filters.enumerated() {
                let forFASTQ = try run(tools.samtools, ["view", "-F", "0x900", "-e", filter, bam.path]).split(separator: "\n").map { line -> String in
                    let f = line.split(separator: "\t", omittingEmptySubsequences: false)
                    return ([f[0], f[1], "*", "0", "0", "*", "*", "0", "0", f[9], f[10]] as [Substring]).joined(separator: "\t")
                }
                #expect(try run(tools.samtools, ["view", outs[i].path]).split(separator: "\n").map(String.init) == forFASTQ, "part \(i + 1) of \(parts) for FASTQ")
            }
        }
    }
}
