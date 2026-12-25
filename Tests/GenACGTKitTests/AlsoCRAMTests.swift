import Foundation
import Testing
@testable import GenACGTKit

/// Build BAM's "Also write the CRAM archive" (19 December 2026): samtools-rs' markdup writes the BAM and its CRAM in one pass
/// (`--rs-also-output`, 0.1.7 and later). The CRAM holds the BAM's records; a build without the tick makes no CRAM.
@Suite("CRAM in the same pass")
struct AlsoCRAMTests {
    @Test func theBuildWritesItsCRAMBesideTheBAM() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
        let catalog = BinaryCatalog.scan(resources)
        guard let tools = try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog), carried: SamtoolsRS.Port(in: resources), on: true).get(),
              tools.minibwa != nil, SamtoolsRS.alsoOutputSamtools(tools.port) != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-alsocram-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let genome = try SyntheticGenome.write(to: folder, sex: .male)
        let lane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: genome.reads, name: "lane 1",
                                                    size: genome.reads.map(InputScanner.size).reduce(0, +)),
                             forensics: FASTQParser.forensics(String((try? String(contentsOf: genome.reads[0], encoding: .utf8))?.prefix(4000) ?? "")))
        let reference = ReferenceGuardian.inspect(fasta: genome.reference)
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        var request = Pipelines.AlignRequest(source: .fastq([lane]), reference: reference, engine: .minibwa, markDuplicates: true,
                                             stage: .bam37, assembly: "GRCh37", kit: KitIdentity(lab: "Dante Labs", kitID: "DN000003"))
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
        for also in [true, false] {
            request.alsoCRAM = also
            let name = also ? "with" : "without"
            let run = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                   scratch: folder.appending(path: "scratch", directoryHint: .isDirectory)),
                                      plan: plan, sortPlan: plan, tools: tools)
            #expect(await PipelineRunner(plan: run).run() == .succeeded, "\(name) log: \(run.logURL.path)")
            let made = ProducedArtifact.read(log: run.logURL)
            let bam = try #require(made.first { $0.stage == .bam37 }).url
            let cram = made.first { $0.stage == .cram }
            #expect((cram != nil) == also, "\(name): \(made.map(\.path))")
            if let cram {
                #expect(FileManager.default.fileExists(atPath: cram.url.path + ".crai"), "the CRAM's index")
                #expect(cram.url.lastPathComponent == bam.deletingPathExtension().lastPathComponent + ".cram")
                // As the app's CRAM check compares them: each record's eleven fields and its read group (a CRAM stores the
                // other tags its own way: NM and MD made again, RG last).
                func core(_ text: String) -> [String] {
                    text.split(separator: "\n").map { line in
                        let f = line.split(separator: "\t", omittingEmptySubsequences: false)
                        return (f.prefix(11) + f.dropFirst(11).filter { $0.hasPrefix("RG:Z:") }).joined(separator: "\t")
                    }
                }
                let records = core(try view(["view", bam.path]))
                #expect(!records.isEmpty)
                #expect(core(try view(["view", "-T", genome.reference.path, cram.url.path])) == records, "the CRAM holds the BAM's records")
            }
        }
    }
}

/// samtools-rs' minibwa with fixmate inside it (0.1.8, `--rs-fixmate`; 20 December 2026): the same records as the chain, and
/// the BAM is still known for the app's own build (`LabProvenance.isAppBuild`), its only @PG minibwa's.
@Suite("Fixmate inside minibwa")
struct FusedFixmateTests {
    @Test func theFusedBuildIsTheChainsAndKnownAsOurs() async throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
        let catalog = BinaryCatalog.scan(resources)
        guard let stock = try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog), on: false).get(),
              stock.minibwa != nil, let rsMinibwa = SamtoolsRS.Port(in: resources)?.minibwa,
              SamtoolsRS.fusingFixmate(ToolCommand(rsMinibwa, ["map", "x"])) != nil else { return }
        let fused = stock.with(minibwaRS: rsMinibwa, on: true)
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-fused-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let genome = try SyntheticGenome.write(to: folder, sex: .male)
        let lane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: genome.reads, name: "lane 1",
                                                    size: genome.reads.map(InputScanner.size).reduce(0, +)),
                             forensics: FASTQParser.forensics(String((try? String(contentsOf: genome.reads[0], encoding: .utf8))?.prefix(4000) ?? "")))
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let request = Pipelines.AlignRequest(source: .fastq([lane]), reference: ReferenceGuardian.inspect(fasta: genome.reference), engine: .minibwa,
                                             markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: KitIdentity(lab: "Dante Labs", kitID: "DN000004"))
        func view(_ args: [String]) throws -> String {
            let p = Process(); p.executableURL = stock.samtools; p.arguments = args; p.environment = stock.environment
            let pipe = Pipe(); p.standardOutput = pipe; try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        var records: [String] = []
        for (name, set) in [("chain", stock), ("fused", fused)] {
            let run = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                   scratch: folder.appending(path: "scratch", directoryHint: .isDirectory)),
                                      plan: plan, sortPlan: plan, tools: set)
            #expect(await PipelineRunner(plan: run).run() == .succeeded, "\(name) log: \(run.logURL.path)")
            let bam = try #require(ProducedArtifact.read(log: run.logURL).first { $0.stage == .bam37 }).url
            records.append(try view(["view", bam.path]))
            let header = try view(["view", "-H", bam.path]).split(separator: "\n")
            // The chain's own @PG names the tools by their path, which here is the repository's, not an app bundle's: only the
            // fused run's is told by what it is (its --rs-fixmate).
            if name == "fused" {
                #expect(header.contains { $0.contains("--rs-fixmate") }, "the fused run's @PG")
                #expect(LabProvenance.isAppBuild(header), "the fused build is known as the app's own")
            }
        }
        #expect(!records[0].isEmpty && records[0] == records[1], "the same records")
    }

    @Test func aLabsMinibwaIsNotOurs() {
        #expect(!LabProvenance.isAppBuild(["@PG\tID:minibwa\tPN:minibwa\tVN:0.7-r429\tCL:minibwa map -t 32 ref.fa r1 r2"]))
        #expect(LabProvenance.isAppBuild(["@PG\tID:minibwa\tPN:minibwa\tCL:minibwa map --rs-fixmate --rs-output-fmt bam,level=0 ref.fa r1 r2"]))
        #expect(LabProvenance.isAppBuild(["@PG\tID:samtools.1\tCL:/Applications/GenACGT.app/Contents/Resources/BundledResources/samtools-rs/bin/samtools fixmate -m -u - -"]))
    }
}
