import Foundation
import Testing
@testable import GenACGTKit

/// A build that keeps a CRAM and no BAM (23 December 2026): the records are the BAM build's, read for read, on each path that
/// writes one (one lane, two lanes, several files of one lane); the CRAM reads with no reference at hand; and a CRAM
/// that does not hold what went into it fails the build, since no BAM stands behind it.
@Suite("CRAM with no BAM")
struct CRAMAloneTests {
    struct Bench {
        var tools: ToolSet
        var folder: URL
        var genome: SyntheticGenome
        var plan: ResourcePlan

        init?(_ name: String) throws {
            let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let catalog = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
            guard let tools = try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog)).get(), tools.minibwa != nil else { return nil }
            #expect(tools.bins != nil, "genacgt-bins is built beside the tests")
            self.tools = tools
            folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-cramalone-\(name)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            genome = try SyntheticGenome.write(to: folder, sex: .male)
            plan = ResourcePlanner.plan(profile: HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0,
                                                                 physicalMemory: 16 << 30))
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }

        /// The genome's reads as `count` lanes; `shared`: all of one flowcell and lane, as a library of several barcodes comes (MGI).
        func lanes(_ count: Int, shared: Bool = false) throws -> [FASTQLane] {
            var files = Array(repeating: [URL](), count: count)
            for (mate, file) in genome.reads.enumerated() {
                let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
                let records = lines.count / 4
                for i in 0..<count {
                    let out = folder.appending(path: "lane\(count)\(shared ? "s" : "")_\(i + 1)_R\(mate + 1).fastq")
                    try (lines[(records * i / count * 4)..<(records * (i + 1) / count * 4)].joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
                    files[i].append(out)
                }
            }
            return try files.enumerated().map { i, pair in
                FASTQLane(input: SequencingInput(kind: .fastqPair, files: pair, name: "lane \(i + 1)", size: pair.map(InputScanner.size).reduce(0, +)),
                          forensics: i == 0 || shared ? FASTQParser.forensics(String(try String(contentsOf: pair[0], encoding: .utf8).prefix(4000))) : nil)
            }
        }

        func build(_ name: String, _ lanes: [FASTQLane], cram: Bool, mark: Bool = true, tools: ToolSet? = nil) async -> (state: RunOutcome, plan: PipelinePlan) {
            var request = Pipelines.AlignRequest(source: .fastq(lanes), reference: ReferenceGuardian.inspect(fasta: genome.reference), engine: .minibwa,
                                                 markDuplicates: mark, stage: .bam37, assembly: "GRCh37", kit: KitIdentity(lab: "Dante Labs", kitID: "DN000005"))
            request.writesCRAM = cram
            let run = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                   scratch: folder.appending(path: name + "-scratch", directoryHint: .isDirectory)),
                                      plan: plan, sortPlan: plan, tools: tools ?? self.tools)
            return (await PipelineRunner(plan: run).run(), run)
        }

        func view(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = tools.samtools
            p.arguments = ["view"] + args
            // No reference to be found but the one inside the CRAM.
            p.environment = tools.environment.merging(["REF_PATH": "/nonexistent/%s", "REF_CACHE": "/nonexistent/%s"]) { $1 }
            let pipe = Pipe()
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0, "samtools view \(args)")
            return String(decoding: data, as: UTF8.self)
        }

        /// The records with their tags in the order of their names, MD and NM left out (a CRAM makes them again).
        func records(_ file: URL) throws -> [String] {
            try view([file.path]).split(separator: "\n").map { line in
                let f = line.split(separator: "\t", omittingEmptySubsequences: false)
                return (f.prefix(11) + f.dropFirst(11).filter { !$0.hasPrefix("MD:") && !$0.hasPrefix("NM:") }.sorted()).joined(separator: "\t")
            }
        }
    }

    struct Case: Sendable, CustomStringConvertible {
        var name: String, lanes: Int, shared: Bool, mark: Bool, step: String
        var description: String { name }
    }
    static let cases = [
        Case(name: "one lane", lanes: 1, shared: false, mark: true, step: "Sort, mark duplicates, and write the CRAM"),
        Case(name: "one lane, duplicates not marked", lanes: 1, shared: false, mark: false, step: "Sort by position and write the CRAM"),
        Case(name: "two lanes", lanes: 2, shared: false, mark: true, step: "Sort, mark duplicates, and write the CRAM"),
        Case(name: "three files of one lane", lanes: 3, shared: true, mark: true, step: "Sort, mark duplicates, and write the CRAM"),
    ]

    @Test(arguments: cases) func theCRAMHoldsTheBAMBuildsRecords(_ one: Case) async throws {
        guard let bench = try Bench("same") else { return }
        defer { bench.remove() }
        let fm = FileManager.default
        let lanes = try bench.lanes(one.lanes, shared: one.shared)
        // One after the other: the first makes the genome's index, which the second reads.
        let bamRun = await bench.build("bam", lanes, cram: false, mark: one.mark)
        let cramRun = await bench.build("cram", lanes, cram: true, mark: one.mark)
        #expect(bamRun.state == .succeeded, "log: \(bamRun.plan.logURL.path)")
        #expect(cramRun.state == .succeeded, "log: \(cramRun.plan.logURL.path)")
        #expect(cramRun.plan.steps.contains { $0.title == one.step }, "\(cramRun.plan.steps.map(\.title))")
        let bam = try #require(ProducedArtifact.read(log: bamRun.plan.logURL).first).url
        let artifacts = ProducedArtifact.read(log: cramRun.plan.logURL)
        #expect(artifacts.count == 1 && artifacts.first?.stage == .bam37, "\(artifacts.map(\.path))")
        let cram = try #require(artifacts.first).url
        #expect(cram.pathExtension == "cram" && artifacts.first?.companions == [cram.path + ".crai"])
        let left = fm.enumerator(at: bench.folder.appending(path: "cram"), includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(!left.contains { $0.contains(".bam") || $0.contains("partial") }, "\(left)")
        #expect((try String(contentsOf: cramRun.plan.logURL, encoding: .utf8)).contains("The CRAM is whole: "))
        // The reference goes: what the CRAM needs of it is inside.
        try fm.removeItem(at: bench.genome.reference.deletingLastPathComponent())
        let expected = try bench.records(bam), held = try bench.records(cram)
        #expect(!expected.isEmpty && held == expected, "\(held.count) records of \(expected.count)")
        let header = try bench.view(["-H", cram.path])
        #expect(header.contains("SO:coordinate"))
        #expect(header.split(separator: "\n").filter { $0.hasPrefix("@SQ") }.allSatisfy { $0.contains("\tM5:") })
        func groups(_ text: String) -> [Substring] { text.split(separator: "\n").filter { $0.hasPrefix("@RG") } }
        #expect(groups(header) == groups(try bench.view(["-H", bam.path])))
        let ids = groups(header).compactMap { $0.split(separator: "\t").first { $0.hasPrefix("ID:") }?.dropFirst(3) }
        #expect(Set(ids).count == one.lanes, "\(ids)")
        // Every read names a group of the header, the files of one lane one each.
        #expect(Set(held.compactMap { $0.split(separator: "\t").first { $0.hasPrefix("RG:Z:") }?.dropFirst(5) }) == Set(ids))
        if one.shared { #expect(ids.map { $0.suffix(2) } == [".1", ".2", ".3"]) }
    }

    /// A writer that loses reads: the piece's count is not its bin's, and the build fails with nothing kept or recorded.
    @Test func aCRAMThatLosesReadsFailsTheBuild() async throws {
        guard let bench = try Bench("loses") else { return }
        defer { bench.remove() }
        let losing = bench.folder.appending(path: "samtools")
        try """
        #!/bin/zsh
        if [[ $1 == view && "$*" == *cram,version=3.1*-o* ]]; then shift; exec '\(bench.tools.samtools.path)' view -F 0x10 "$@"; fi
        exec '\(bench.tools.samtools.path)' "$@"
        """.write(to: losing, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: losing.path)
        var tools = bench.tools
        tools.samtools = losing
        for (name, lanes) in [("bins", try bench.lanes(1)), ("shared", try bench.lanes(2, shared: true))] {
            let (state, plan) = await bench.build(name, lanes, cram: true, tools: tools)
            #expect(state != .succeeded, "\(name)")
            #expect(ProducedArtifact.read(log: plan.logURL).isEmpty)
            let left = FileManager.default.enumerator(at: bench.folder.appending(path: name), includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
            #expect(!left.contains { $0.hasSuffix(".cram") || $0.hasSuffix(".bam") }, "\(name): \(left)")
        }
    }

    /// The bin's stretch of the genome as the tool cuts it: every base in one bin, the bins in order, the last with none.
    @Test func theBinsCoverTheGenomeOnce() {
        let contigs = [Contig(name: "chr1", length: 1000), Contig(name: "chr2", length: 333), Contig(name: "chrM", length: 7)]
        for bins in [2, 5, 17, 101] {
            var next: [String: Int] = [:]
            for k in 0..<bins {
                for stretch in SortBins.stretches(ofBin: k, of: bins, contigs: contigs) {
                    #expect(stretch.bases.lowerBound == next[stretch.name, default: 1], "\(bins) bins, bin \(k)")
                    next[stretch.name] = stretch.bases.upperBound + 1
                }
            }
            #expect(next.values.sorted() == [8, 334, 1001], "\(bins) bins: \(next)")
            #expect(SortBins.stretches(ofBin: bins - 1, of: bins, contigs: contigs).isEmpty)
        }
    }

    /// A build written as a CRAM keeps its build's stage, says CRAM, and lies with the CRAMs, in both layouts of Results.
    @Test func aCRAMBuildLiesWithTheCRAMs() {
        let results = URL(fileURLWithPath: "/tmp/kit-results", isDirectory: true)
        let folders = RunFolders(results: results, scratch: results)
        for stage in [ArtifactStage.bam37, .bamT2T, .bamLab] {
            #expect(folders.file(stage, "K_GRCh38_30.0x.cram").deletingLastPathComponent() == folders.folder(for: .cram))
            #expect(folders.file(stage, "K_GRCh38_30.0x.bam").deletingLastPathComponent() == folders.folder(for: stage))
            let made = ArtifactRecord(sessionID: UUID(), stage: stage, assembly: "GRCh38", path: "/tmp/K.cram")
            #expect(made.title.contains("CRAM") && !made.title.contains("BAM") && !made.shortTitle.contains("BAM"), "\(made.title), \(made.shortTitle)")
        }
        #expect(ArtifactRecord(sessionID: UUID(), stage: .bamT2T, assembly: "T2T", path: "/tmp/K.bam").title == ArtifactStage.bamT2T.title)
        #expect(folders.file(.export, "K.vcf.gz").deletingLastPathComponent() == folders.folder(for: .export))
    }

    /// The lab's BAM kept as a CRAM is named as a build of the same reads is: a build goes beside it, never over it.
    @Test func aBuildNeverWritesOverTheLabsCopy() async throws {
        guard let bench = try Bench("labcopy") else { return }
        defer { bench.remove() }
        let lanes = try bench.lanes(1)
        let (first, plan) = await bench.build("results", lanes, cram: true)
        #expect(first == .succeeded, "log: \(plan.logURL.path)")
        let cram = try #require(ProducedArtifact.read(log: plan.logURL).first).url
        // The file there is the lab's reads now; a second build of the same name leaves it as it is.
        FileResults.write("labcopy", Data("{}".utf8), for: cram)
        #expect(Pipelines.isLabCopy(cram))
        let before = try Data(contentsOf: cram)
        let (second, again) = await bench.build("results", lanes, cram: true)
        #expect(second == .succeeded, "log: \(again.logURL.path)")
        let beside = try #require(ProducedArtifact.read(log: again.logURL).first).url
        #expect(beside.lastPathComponent == cram.deletingPathExtension().lastPathComponent + ".build.cram")
        #expect(try Data(contentsOf: cram) == before)
        #expect(FileManager.default.fileExists(atPath: beside.path + ".crai"))
    }

    /// The Y and MT candidates come out of a CRAM build as out of a BAM's: the same pairs, with no reference named.
    @Test func theCandidatesComeOutOfACRAMToo() async throws {
        guard let bench = try Bench("candidates") else { return }
        defer { bench.remove() }
        let lanes = try bench.lanes(1)
        var texts: [[String]] = []
        for cram in [false, true] {
            let name = cram ? "cram" : "bam"
            let (state, plan) = await bench.build(name, lanes, cram: cram)
            #expect(state == .succeeded, "log: \(plan.logURL.path)")
            let built = try #require(ProducedArtifact.read(log: plan.logURL).first).url
            #expect(built.isCRAM == cram)
            let pick = Pipelines.extractCandidates(fromT2T: built, kit: KitIdentity(lab: "Dante Labs", kitID: "DN000005"), coverage: 30,
                                                   folders: RunFolders(results: bench.folder.appending(path: name + "-hg", directoryHint: .isDirectory),
                                                                       scratch: bench.folder.appending(path: name + "-hg-scratch", directoryHint: .isDirectory)),
                                                   plan: bench.plan, tools: bench.tools)
            #expect(await PipelineRunner(plan: pick).run() == .succeeded, "log: \(pick.logURL.path)")
            let picked = try #require(ProducedArtifact.read(log: pick.logURL).first)
            #expect(picked.stage == .fastqHG)
            texts.append(([picked.url] + picked.companions.map { URL(fileURLWithPath: $0) }).map { Gzip.text(of: $0) ?? "" })
        }
        #expect(texts[0].count == 3 && !texts[0][0].isEmpty, "\(texts.map { $0.map(\.count) })")
        // collate gives the pairs out in no order of its own: compared as a set of reads.
        func reads(_ text: String) -> [String] {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            return stride(from: 0, to: lines.count - 3, by: 4).map { lines[$0..<$0 + 4].joined(separator: "\n") }.sorted()
        }
        for file in 0..<3 { #expect(reads(texts[0][file]) == reads(texts[1][file])) }
    }

    /// Optimize Disk Space: a build that is a CRAM is kept (nothing else holds it), and a BAM beside it can go, unticked.
    @Test func theStorageAdvisorKeepsACRAMBuild() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-cramstore-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func record(_ name: String, _ stage: ArtifactStage) -> ArtifactRecord {
            let url = dir.appending(path: name)
            FileManager.default.createFile(atPath: url.path, contents: Data(count: 100))
            return ArtifactRecord(sessionID: UUID(), stage: stage, assembly: "GRCh38", path: url.path, size: 100)
        }
        let cram = record("A_K_GRCh38_30.0x.cram", .bam37), bam = record("A_K_GRCh38_30.1x.bam", .bam37)
        let alone = try #require(StorageAdvisor.plan(lab: [], artifacts: [cram], leftovers: []).first)
        #expect(alone.kind == .kept && !alone.suggested)
        let both = StorageAdvisor.plan(lab: [], artifacts: [cram, bam], leftovers: [])
        #expect(both.first { $0.title == cram.url.lastPathComponent }?.kind == .kept)
        #expect(both.first { $0.title == bam.url.lastPathComponent }.map { $0.kind == .reproducible && !$0.suggested } == true)
    }
}
