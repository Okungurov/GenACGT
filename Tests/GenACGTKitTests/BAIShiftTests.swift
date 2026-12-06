import Foundation
import Testing
@testable import GenACGTKit

/// The bundled samtools, or nil when BundledResources is not filled (then the test is skipped).
private func bundledSamtools() -> (samtools: URL, environment: [String: String])? {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let tools = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
    guard let set = try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools)).get() else { return nil }
    return (set.samtools, set.environment)
}

@Suite("A BAM's index moved with its new header", .enabled(if: bundledSamtools() != nil, "Run scripts/bundle_binaries.sh first"))
struct BAIShiftTests {
    private func samtools(_ args: [String], stdout: URL? = nil) throws {
        let (tool, env) = bundledSamtools()!
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.environment = env
        if let stdout {
            FileManager.default.createFile(atPath: stdout.path, contents: nil)
            process.standardOutput = try FileHandle(forWritingTo: stdout)
        }
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "samtools \(args.joined(separator: " ")) failed")
    }

    /// A sorted BAM of two contigs, over many BGZF blocks, with pairs whose mate is unmapped and reads with no coordinate,
    /// so the index has bins, intervals, the pseudo-bin's counts, and the count of reads with no coordinate.
    private func makeBAM(in folder: URL) throws -> URL {
        var generator = SystemRandomNumberGenerator()
        let bases = Array("ACGT")
        var sam = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chrA\tLN:2000000\n@SQ\tSN:chrB\tLN:1000000\n@RG\tID:lab\tSM:K\n"
        var lines: [(String, Int, String)] = []
        for i in 0..<30_000 {
            let contig = i % 3 == 0 ? "chrB" : "chrA"
            let position = 1 + Int(generator.next() % UInt64(contig == "chrA" ? 1_999_800 : 999_800))
            let read = String((0..<100).map { _ in bases[Int(generator.next() % 4)] })
            let flag = i % 50 == 0 ? 8 : 0
            lines.append((contig, position, "r\(i)\t\(flag)\t\(contig)\t\(position)\t60\t100M\t*\t0\t0\t\(read)\t\(String(repeating: "I", count: 100))\tRG:Z:lab"))
        }
        lines.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        sam += lines.map(\.2).joined(separator: "\n") + "\n"
        for i in 0..<200 {
            let read = String((0..<100).map { _ in bases[Int(generator.next() % 4)] })
            sam += "u\(i)\t4\t*\t0\t0\t*\t*\t0\t0\t\(read)\t\(String(repeating: "I", count: 100))\tRG:Z:lab\n"
        }
        let samFile = folder.appending(path: "reads.sam"), bam = folder.appending(path: "reads.bam")
        try sam.write(to: samFile, atomically: true, encoding: .utf8)
        try samtools(["view", "-b", "--no-PG", "-o", bam.path, samFile.path])
        try samtools(["index", bam.path])
        return bam
    }

    /// The header grows (a kit card's lines) or shrinks: the moved index is the one samtools builds, byte for byte.
    @Test(arguments: [true, false])
    func theMovedIndexIsTheOneSamtoolsBuilds(grows: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bai-shift-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bam = try makeBAM(in: folder)
        let oldIndex = try Data(contentsOf: URL(fileURLWithPath: bam.path + ".bai"))
        let firstBlock = try #require(BAIShift.firstDataBlock(bai: URL(fileURLWithPath: bam.path + ".bai"), bam: bam))

        let header = folder.appending(path: "header.sam")
        var text = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chrA\tLN:2000000\n@SQ\tSN:chrB\tLN:1000000\n"
        text += grows ? "@RG\tID:lab\tSM:K\tCN:Lab\n" + (0..<400).map { "@CO\tGenACGT-Fact: fact \($0) = a value long enough to take room · from the lab's file" }.joined(separator: "\n") + "\n"
                      : "@RG\tID:lab\n"
        try text.write(to: header, atomically: true, encoding: .utf8)
        let rewritten = folder.appending(path: "rewritten.bam")
        try samtools(["reheader", "--no-PG", header.path, bam.path], stdout: rewritten)
        // The old index beside the new file, moved as Write Kit Card into Files moves it.
        let bai = URL(fileURLWithPath: rewritten.path + ".bai")
        try oldIndex.write(to: bai)
        let delta = try #require(BAIShift.shiftIndex(bai, of: rewritten, from: firstBlock))
        #expect(grows ? delta > 0 : delta <= 0)
        let moved = try Data(contentsOf: bai)
        try FileManager.default.removeItem(at: bai)
        try samtools(["index", rewritten.path])
        let built = try Data(contentsOf: bai)
        #expect(moved == built)
        #expect(BAIShift.firstBlock(moved).map { BAIShift.blockStarts(at: $0, in: rewritten) } == true)
        // The old index does not fit the new file: its first block is not where a block starts.
        #expect(BAIShift.firstBlock(oldIndex).map { BAIShift.blockStarts(at: $0, in: rewritten) } == false)
    }

    @Test func notAnIndexIsRefused() {
        #expect(throws: BAIShift.Failure.notABAI) { try BAIShift.shifted(Data("CSI\u{1}".utf8), by: 10) }
    }

    /// A real BAM, when BAI_SHIFT_BAM names one (with its .bai): rewritten with a kit card's header into BAI_SHIFT_WORK (or
    /// beside it), its index moved, then compared with `samtools index` of the new file. HG002 chromosome 20 and PersonC's
    /// 46 GB GRCh38 BAM were checked this way on 6 December 2026.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BAI_SHIFT_BAM"] != nil))
    func aRealBAMsMovedIndexIsTheOneSamtoolsBuilds() throws {
        let env = ProcessInfo.processInfo.environment
        let bam = URL(fileURLWithPath: env["BAI_SHIFT_BAM"]!)
        let work = URL(fileURLWithPath: env["BAI_SHIFT_WORK"] ?? bam.deletingLastPathComponent().path, isDirectory: true)
            .appending(path: "bai-shift-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let firstBlock = try #require(BAIShift.firstDataBlock(bai: URL(fileURLWithPath: bam.path + ".bai"), bam: bam))
        let (tool, environment) = bundledSamtools()!
        let read = ForensicsReader.output(tool, ["view", "-H", "--no-PG", bam.path], environment: environment, limit: 64 << 20)
        let header = work.appending(path: "header.sam")
        try (read.text + (0..<40).map { "@CO\tGenACGT-Fact: check \($0) = a fact line · found by GenACGT" }.joined(separator: "\n") + "\n")
            .write(to: header, atomically: true, encoding: .utf8)
        let rewritten = work.appending(path: "rewritten.bam")
        try samtools(["reheader", "--no-PG", header.path, bam.path], stdout: rewritten)
        let bai = URL(fileURLWithPath: rewritten.path + ".bai")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: bam.path + ".bai"), to: bai)
        let start = Date.now
        let delta = try #require(BAIShift.shiftIndex(bai, of: rewritten, from: firstBlock))
        let moveTime = Date.now.timeIntervalSince(start)
        let moved = try Data(contentsOf: bai)
        try FileManager.default.removeItem(at: bai)
        let indexStart = Date.now
        try samtools(["index", "-@", "8", rewritten.path])
        let indexTime = Date.now.timeIntervalSince(indexStart)
        #expect(moved == (try Data(contentsOf: bai)))
        print("BAI_SHIFT \(bam.lastPathComponent): moved by \(delta) bytes in \(String(format: "%.2f", moveTime)) s; samtools index -@ 8 took \(String(format: "%.1f", indexTime)) s; same bytes: \(moved == (try Data(contentsOf: bai)))")
    }
}
