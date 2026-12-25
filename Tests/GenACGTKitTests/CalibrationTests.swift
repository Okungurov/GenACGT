import Foundation
import Testing
@testable import GenACGTKit

private func bundledTools() -> ToolSet? {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let folder = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
    let tools = BinaryCatalog.scan(folder)
    guard let set = try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools), carried: SamtoolsRS.Port(in: folder)).get(), set.minibwa != nil else { return nil }
    return set
}

private func score(_ chip: String, mini: Double, bwa: Double, cores: Double = 10, version: Int = Calibration.version) -> CalibrationScore {
    CalibrationScore(chip: chip, cores: Int(cores), memoryGB: 16, date: .now, version: version, threads: Int(cores), effectiveCores: cores,
                     megabases: 100, minibwaSeconds: mini, bwaSeconds: bwa, sortSeconds: 1, diskWriteMBps: nil, diskReadMBps: nil)
}

@Suite("This Mac's speed test")
struct CalibrationTests {
    @Test("A chip's factor is its work per core against the M1's, both aligners together")
    func factorsAgainstTheM1() {
        // The M5 does each megabase in half the M1's core time with minibwa: 2.
        let factors = Calibration.factors([score("Apple M1 Pro", mini: 20, bwa: 60), score("Apple M5 Pro", mini: 10, bwa: 20)])
        #expect(factors["Apple M1 Pro"] == 1)
        #expect(abs((factors["Apple M5 Pro"] ?? 0) - 2) < 1e-9)
    }

    @Test("Cores are counted: the same seconds on twice the cores is half the speed per core")
    func coresAreCounted() {
        let factors = Calibration.factors([score("Apple M1 Pro", mini: 20, bwa: 60, cores: 10), score("Apple M3 Max", mini: 20, bwa: 60, cores: 20)])
        #expect(abs((factors["Apple M3 Max"] ?? 0) - 0.5) < 1e-9)
    }

    @Test("Without an M1 scored, the oldest scored chip keeps its table factor and the others follow it")
    func anchorWithoutAnM1() {
        let factors = Calibration.factors([score("Apple M5 Pro", mini: 10, bwa: 30), score("Apple M3 Pro", mini: 20, bwa: 60)])
        #expect(factors["Apple M3 Pro"] == ChipSpeed.tableFactor("Apple M3 Pro"))
        #expect(abs((factors["Apple M5 Pro"] ?? 0) - 2 * ChipSpeed.tableFactor("Apple M3 Pro")) < 1e-9)
    }

    @Test("A score of another version of the test is not compared")
    func otherVersionsLeftOut() {
        let factors = Calibration.factors([score("Apple M1 Pro", mini: 20, bwa: 60), score("Apple M5 Pro", mini: 10, bwa: 20, version: 0)])
        #expect(factors["Apple M5 Pro"] == nil)
    }

    @Test("The test genome is its contigs and the reads come in pairs of 150 bases")
    func testGenome() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGT-cal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (reference, r1, r2) = try Calibration.writeTestGenome(in: folder, pairs: 1000, contigs: 2)
        let fasta = try String(contentsOf: reference, encoding: .ascii)
        #expect(fasta.components(separatedBy: ">").count - 1 == 2)
        for file in [r1, r2] {
            let lines = try String(contentsOf: file, encoding: .ascii).split(separator: "\n")
            #expect(lines.count == 4000)
            #expect(lines[1].count == 150)
        }
    }

    @Test("The scores are kept and read back")
    func book() {
        let url = FileManager.default.temporaryDirectory.appending(path: "GenACGT-cal-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        Calibration.record(score("Apple M1 Pro", mini: 20, bwa: 60), in: url)
        Calibration.record(score("Apple M5 Pro", mini: 10, bwa: 20), in: url)
        #expect(Calibration.read(url).map(\.chip) == ["Apple M1 Pro", "Apple M5 Pro"])
        #expect(Calibration.read(url).contains { $0.chip == "Apple M5 Pro" && $0.version == Calibration.version })
    }

    @Test("The hard reads keep each read's name, length, and quality, and change about half of them")
    func hardReads() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGT-cal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, r1, _) = try Calibration.writeTestGenome(in: folder, pairs: 2000, contigs: 1)
        let easy = try String(contentsOf: r1, encoding: .utf8).split(separator: "\n")
        let hard = try String(contentsOf: Calibration.writeHardReads(r1, seed: 1), encoding: .utf8).split(separator: "\n")
        #expect(easy.count == 8000 && hard.count == 8000)
        #expect(zip(easy, hard).allSatisfy { $0.utf8.count == $1.utf8.count })
        let changed = zip(easy, hard).enumerated().filter { $1.0 != $1.1 }.map(\.offset)
        #expect(changed.allSatisfy { $0 % 4 == 1 })
        #expect((900...1200).contains(changed.count))
    }

    @Test("The test runs on the bundled tools and leaves nothing behind", .enabled(if: bundledTools() != nil, "Run scripts/bundle_binaries.sh first"))
    func runsOnTheBundledTools() async throws {
        let work = FileManager.default.temporaryDirectory.appending(path: "GenACGT-cal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let stages = StageLog()
        let result = try await Calibration.run(tools: bundledTools()!, work: work, profile: .current(), pairs: 5000, diskMB: 16) { stages.add($0) }
        #expect(result.minibwaSeconds > 0 && result.sortSeconds > 0)
        #expect(result.megabases == 1.5)
        #expect(result.diskWriteMBps != nil)
        #expect(bundledTools()!.useMinibwaRS == (result.gpuSeconds?[Calibration.cpuMode] != nil))
        #expect(stages.all == Calibration.Stage.allCases)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }
}

private final class StageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stages: [Calibration.Stage] = []
    func add(_ stage: Calibration.Stage) { lock.withLock { stages.append(stage) } }
    var all: [Calibration.Stage] { lock.withLock { stages } }
}

/// The whole test on this Mac, printed as JSON: `GENACGT_MEASURE=1 tools/test.sh --filter measureThisMac`.
@Test("This Mac's full speed test", .enabled(if: ProcessInfo.processInfo.environment["GENACGT_MEASURE"] == "1" && bundledTools() != nil))
func measureThisMac() async throws {
    let work = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_MEASURE_WORK"] ?? NSTemporaryDirectory(), isDirectory: true)
    let started = Date.now
    let result = try await Calibration.run(tools: bundledTools()!, work: work, profile: .current())
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    print("CALIBRATION " + String(decoding: try encoder.encode(result), as: UTF8.self))
    print("CALIBRATION-TOTAL \(Int(Date.now.timeIntervalSince(started))) s")
}
