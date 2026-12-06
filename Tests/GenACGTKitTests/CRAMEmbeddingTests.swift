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

@Suite("CRAM reference embedding", .enabled(if: bundledSamtools() != nil, "Run scripts/bundle_binaries.sh first"))
struct CRAMEmbeddingTests {
    /// A small reference, reads from it, and two CRAMs of them: one with its reference embedded, one that needs the FASTA.
    private func makeCRAMs() throws -> (folder: URL, embedded: URL, plain: URL, fasta: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "cram-embed-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var generator = SystemRandomNumberGenerator()
        let bases = Array("ACGT")
        let sequence = String((0..<5_000).map { _ in bases[Int(generator.next() % 4)] })
        let fasta = folder.appending(path: "ref.fa")
        try (">chrT\n" + stride(from: 0, to: sequence.count, by: 60).map { i -> String in
            let start = sequence.index(sequence.startIndex, offsetBy: i)
            return String(sequence[start..<sequence.index(start, offsetBy: min(60, sequence.count - i))])
        }.joined(separator: "\n") + "\n").write(to: fasta, atomically: true, encoding: .utf8)
        var sam = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chrT\tLN:5000\n"
        for i in 0..<300 {
            let p = 1 + (i * 13) % 4_800
            let read = String(sequence.dropFirst(p - 1).prefix(100))
            sam += "r\(i)\t0\tchrT\t\(p)\t60\t100M\t*\t0\t0\t\(read)\t\(String(repeating: "I", count: 100))\n"
        }
        let samFile = folder.appending(path: "reads.sam")
        try sam.write(to: samFile, atomically: true, encoding: .utf8)
        let (samtools, env) = bundledSamtools()!
        let embedded = folder.appending(path: "embedded.cram"), plain = folder.appending(path: "plain.cram")
        try runSamtools(samtools, ["view", "-C", "-T", fasta.path, "--output-fmt-option", "embed_ref=1", "-o", embedded.path, samFile.path], env)
        try runSamtools(samtools, ["view", "-C", "-T", fasta.path, "-o", plain.path, samFile.path], env)
        return (folder, embedded, plain, fasta)
    }

    private func runSamtools(_ tool: URL, _ args: [String], _ env: [String: String]) throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.environment = env
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "samtools \(args.joined(separator: " ")) failed")
    }

    @Test func embeddedReferenceDecodesWithoutFASTA() throws {
        let (samtools, env) = bundledSamtools()!
        let made = try makeCRAMs()
        defer { try? FileManager.default.removeItem(at: made.folder) }
        // The FASTA is gone: only the embedded reference can decode the bases.
        try FileManager.default.removeItem(at: made.fasta)
        try FileManager.default.removeItem(at: made.fasta.appendingPathExtension("fai"))
        #expect(CRAMEmbedding.decodesWithoutFASTA(made.embedded, samtools: samtools, environment: env))
    }

    @Test func plainCRAMNeedsItsFASTA() throws {
        let (samtools, env) = bundledSamtools()!
        let made = try makeCRAMs()
        defer { try? FileManager.default.removeItem(at: made.folder) }
        try FileManager.default.removeItem(at: made.fasta)
        try FileManager.default.removeItem(at: made.fasta.appendingPathExtension("fai"))
        #expect(!CRAMEmbedding.decodesWithoutFASTA(made.plain, samtools: samtools, environment: env))
    }

    @Test func aBAMIsNotACRAM() {
        let (samtools, env) = bundledSamtools()!
        #expect(!CRAMEmbedding.decodesWithoutFASTA(URL(fileURLWithPath: "/tmp/not-a-cram.bam"), samtools: samtools, environment: env))
    }
}
