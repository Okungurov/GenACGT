import Foundation
import Testing
@testable import GenACGTKit

// What a run leaves when it does not finish, the reads an unpack kept back, and the clock without pauses.

private func folder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "GenACGT-\(name)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func bundledTools() -> ToolSet? {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let folder = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
    let tools = BinaryCatalog.scan(folder)
    return try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools)).get()
}

private let bash = URL(fileURLWithPath: "/bin/sh")

@Suite("Unfinished files")
struct UnfinishedFilesTests {
    /// A failed run takes its half-written files with it; one it never reached, and one it had finished and recorded, stay.
    @Test func onlyHalfWrittenFilesGo() async throws {
        let work = try folder("partials")
        defer { try? FileManager.default.removeItem(at: work) }
        let half = work.appending(path: "half.gz"), over = work.appending(path: "over.gz")
        let earlier = work.appending(path: "earlier.gz"), made = work.appending(path: "made.gz")
        try Data("old".utf8).write(to: over)
        try Data("old".utf8).write(to: earlier)
        let log = work.appending(path: "log.txt")
        func plan() -> PipelinePlan {
            var plan = PipelinePlan(kind: .merge, title: "partials", steps: [
                PipelineStep("Write", .task { _ in
                    try Data("whole".utf8).write(to: made)
                    try Pipelines.record(ProducedArtifact(stage: .fastq, assembly: "FASTQ", path: made.path), log: log)
                    try Data("ha".utf8).write(to: half)
                    try Data("ov".utf8).write(to: over)
                }),
                .run("Fail", ToolCommand(bash, ["-c", "exit 3"])),
            ], outputs: [], environment: [:], workingDirectory: work, logURL: log)
            plan.partials = [half, over, earlier, made]
            return plan
        }
        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: work.path).filter { $0.hasSuffix(".gz") }.sorted()
        }
        guard case .failed = await PipelineRunner(plan: plan()).run() else { Issue.record("it should fail"); return }
        #expect(try names() == ["earlier.gz", "made.gz"])

        // A file the run records before it checks it (a CRAM) goes when the check fails.
        var checked = plan()
        checked.checksWhatItRecorded = true
        _ = await PipelineRunner(plan: checked).run()
        #expect(try names() == ["earlier.gz"])
    }

    /// The lone reads of the parts: a pair found again is left out, every other read is kept whole.
    @Test func loneReadsAreKept() throws {
        let work = try folder("lone")
        defer { try? FileManager.default.removeItem(at: work) }
        let a = work.appending(path: "a.fastq"), b = work.appending(path: "b.fastq"), out = work.appending(path: "out.fastq")
        try "@r1\nACGT\n+\nIIII\n@split extra\nAAAA\n+\n@@@@\n".write(to: a, atomically: true, encoding: .utf8)
        try "@split\nCCCC\n+\nIIII\n@r2\tBC:Z:x\nGGGG\n+\nJJJJ\n".write(to: b, atomically: true, encoding: .utf8)
        #expect(Pipelines.splitPairNames([a, b]) == ["split"])
        #expect(try Pipelines.writeLoneReads([a, b], except: ["split"], to: out) == 2)
        #expect(try String(contentsOf: out, encoding: .utf8) == "@r1\nACGT\n+\nIIII\n@r2\tBC:Z:x\nGGGG\n+\nJJJJ\n")
        #expect(try Pipelines.writeLoneReads([a, b], except: [], to: out) == 4)
    }

    @Test func gzipFilesJoin() throws {
        let work = try folder("append")
        defer { try? FileManager.default.removeItem(at: work) }
        let one = work.appending(path: "1.txt"), two = work.appending(path: "2.txt"), whole = work.appending(path: "whole.txt")
        try Data("one\n".utf8).write(to: one)
        try Data("two\n".utf8).write(to: two)
        try Pipelines.append(one, to: whole)
        try Pipelines.append(two, to: whole)
        #expect(try String(contentsOf: whole, encoding: .utf8) == "one\ntwo\n")
    }

    /// Unpacked whole or in parts, a BAM's every read comes out: pairs, a read without its mate, a read marked neither R1 nor R2.
    @Test(.enabled(if: bundledTools() != nil, "Run scripts/bundle_binaries.sh first"), arguments: [1, 3])
    func everyReadComesOut(parts: Int) async throws {
        let tools = try #require(bundledTools())
        let work = try folder("every-read")
        defer { try? FileManager.default.removeItem(at: work) }
        let sam = work.appending(path: "x.sam"), bam = work.appending(path: "x.bam")
        let bases = String(repeating: "ACGTA", count: 10), quality = String(repeating: "I", count: 50)
        var lines = ["@HD\tVN:1.6\tSO:unsorted", "@SQ\tSN:chr1\tLN:248956422", "@SQ\tSN:chr2\tLN:242193529"]
        for i in 1...60 {
            let contig = i % 2 == 0 ? "chr1" : "chr2", at = i * 3_000_000
            lines.append("p\(i)\t99\t\(contig)\t\(at)\t60\t50M\t=\t\(at + 200)\t250\t\(bases)\t\(quality)")
            lines.append("p\(i)\t147\t\(contig)\t\(at + 200)\t60\t50M\t=\t\(at)\t-250\t\(bases)\t\(quality)")
        }
        lines.append("lone\t73\tchr1\t5000000\t60\t50M\t=\t5000000\t0\t\(bases)\t\(quality)")
        for i in 1...3 { lines.append("mark\(i)\t0\tchr2\t\(i * 50_000_000)\t60\t50M\t*\t0\t0\t\(bases)\t\(quality)") }
        try lines.joined(separator: "\n").appending("\n").write(to: sam, atomically: true, encoding: .utf8)
        let view = Process()
        view.executableURL = tools.samtools
        view.arguments = ["view", "-b", "-o", bam.path, sam.path]
        view.environment = tools.environment
        try view.run()
        view.waitUntilExit()
        #expect(view.terminationStatus == 0)
        let folders = RunFolders(results: work.appending(path: "results", directoryHint: .isDirectory), scratch: work.appending(path: "scratch", directoryHint: .isDirectory))
        let plan = Pipelines.bamToFASTQ(bam, size: InputScanner.size(bam), reference: nil, card: KitCard(), kit: KitIdentity(lab: "Test", kitID: "K1"),
                                        coverage: nil, folders: folders, plan: ResourcePlanner.plan(profile: HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4,
                                                                                                                    efficiencyCores: 0, physicalMemory: 16 << 30)), tools: tools, parts: parts)
        #expect(await PipelineRunner(plan: plan).run() == .succeeded, "log: \((try? String(contentsOf: plan.logURL, encoding: .utf8)) ?? "")")
        let made = try #require(ProducedArtifact.read(log: plan.logURL).first)
        func names(_ path: String) -> [String] {
            (Gzip.text(of: URL(fileURLWithPath: path)) ?? "").split(separator: "\n").enumerated().filter { $0.offset % 4 == 0 }
                .map { String($0.element.dropFirst().prefix { $0 != "/" && $0 != " " }) }.sorted()
        }
        let pairs = (1...60).map { "p\($0)" }.sorted()
        #expect(names(made.path) == pairs)
        let r2 = try #require(made.companions.first { $0.hasSuffix("R2.fastq.gz") }), singles = try #require(made.companions.first { $0.hasSuffix("singles.fastq.gz") })
        #expect(names(r2) == pairs)
        #expect(names(singles) == ["lone", "mark1", "mark2", "mark3"])
    }

    @Test func pausesAreNotWork() {
        let start = Date(timeIntervalSince1970: 0)
        func at(_ s: Double) -> Date { start.addingTimeInterval(s) }
        var clock = StepClock(started: start)
        clock.pause(at: at(10))
        clock.pause(at: at(15))
        #expect(clock.step(at: at(100)) == 10 && clock.run(at: at(100)) == 10)
        clock.resume(at: at(110))
        clock.resume(at: at(115))
        #expect(clock.step(at: at(120)) == 20)
        // The next step starts while the run stands still: its clock starts when the run goes on.
        clock.pause(at: at(130))
        clock.nextStep(at: at(140))
        #expect(clock.step(at: at(150)) == 0)
        clock.resume(at: at(160))
        #expect(clock.step(at: at(165)) == 5 && clock.run(at: at(165)) == 35)
    }
}
