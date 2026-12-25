import Foundation
import Testing
@testable import GenACGTKit

/// bwa-mem4 in bwa mem's place (`BWAMem4`).
@Suite("bwa-mem4 behind bwa mem")
struct BWAMem4Tests {
    /// A folder with a FASTA's name and the files asked for beside it, removed when `body` ends.
    func withReference(_ suffixes: [String], _ body: (ReferenceStatus) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mem4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fasta = folder.appending(path: "chm13v2.0.fa")
        for suffix in [""] + suffixes { try Data(">chr1\nACGT\n".utf8).write(to: URL(fileURLWithPath: fasta.path + suffix)) }
        try body(ReferenceGuardian.inspect(fasta: fasta))
    }

    let tools: ToolSet = {
        let bin = URL(fileURLWithPath: "/tools/bin")
        return ToolSet(samtools: bin.appending(path: "samtools"), bcftools: bin.appending(path: "bcftools"), mem4: bin.appending(path: "bwa-mem4"),
                       environment: [:])
    }()

    @Test func alignsWithFixmateInside() throws {
        try withReference(BWAMem4.indexSuffixes) { reference in
            #expect(reference.hasMem4Index)
            let aligner = Pipelines.alignerCommand(.bwaMem, tools: tools, reference: reference, threads: "18", readGroup: "@RG\\tID:a",
                                                   inputs: ["-"], interleaved: true, header: URL(fileURLWithPath: "/work/header.txt"))
            #expect(aligner.executable.lastPathComponent == "bwa-mem4")
            #expect(aligner.arguments == ["mem", "--fixmate-bam", "-t", "18", "-K", "100000000", "-Y", "-R", "@RG\\tID:a", "-H", "/work/header.txt",
                                          "-p", reference.fasta.path, "-"])
            #expect(BWAMem4.fixesMates(aligner))
            // Not samtools-rs' minibwa: nothing is added to its command.
            #expect(SamtoolsRS.fusingFixmate(aligner) == nil)
        }
    }

    /// bwa's own index, from before 25 December 2026, is no index for bwa-mem4.
    @Test func bwasIndexIsNotIts() throws {
        try withReference([".amb", ".ann", ".bwt", ".pac", ".sa"]) { #expect(!$0.hasMem4Index) }
    }

    /// A build's header says GenACGT aligned it, and names the aligner; the same program in a lab's file stays the lab's.
    @Test func itsProgramLineIsGenACGTs() {
        let ours = "@PG\tID:bwa-mem4\tPN:bwa-mem4\tVN:4.5.0\tCL:bwa-mem4 mem --fixmate-bam -t 18 -p chm13v2.0.fa -"
        #expect(LabProvenance.isAppBuild([ours]))
        #expect(!LabProvenance.isAppBuild(["@PG\tID:bwa-mem4\tPN:bwa-mem4\tVN:4.5.0\tCL:bwa-mem4 mem -t 18 ref.fa r1.fq r2.fq"]))
        let forensics = SAMHeaderParser.forensics(header: "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:248387328\n" + ours)
        #expect(forensics.programs.contains { $0.label.hasPrefix("BWA-MEM4") })
    }

    /// The bundled bwa-mem4, or nil when BundledResources is not filled (then the test is skipped).
    static let bundled: (mem4: URL, samtools: URL)? = {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = repo.appending(path: "BundledResources/bin", directoryHint: .isDirectory)
        let both = (bin.appending(path: "bwa-mem4"), bin.appending(path: "samtools"))
        return [both.0, both.1].allSatisfy { FileManager.default.isExecutableFile(atPath: $0.path) } ? both : nil
    }()

    /// A build hands over one stream with -p, whatever the kit: single-end reads (MyHeritage's, Ultima) have no mate beside them. bwa aligns
    /// them as single reads; bwa-mem4 4.5.0 itself refused them and the build failed (25 December 2026).
    @Test(.enabled(if: BWAMem4Tests.bundled != nil, "Run scripts/bundle_binaries.sh first")) func takesReadsWithoutAMate() throws {
        let (mem4, samtools) = try #require(Self.bundled)
        let folder = FileManager.default.temporaryDirectory.appending(path: "mem4-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func run(_ tool: URL, _ arguments: [String], stdout: URL? = nil) throws {
            let process = Process()
            process.executableURL = tool; process.arguments = arguments; process.standardError = FileHandle.nullDevice
            if let stdout { FileManager.default.createFile(atPath: stdout.path, contents: nil); process.standardOutput = try FileHandle(forWritingTo: stdout) }
            else { process.standardOutput = FileHandle.nullDevice }
            try process.run(); process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(tool.lastPathComponent) \(arguments[0]) failed")
        }
        var seed: UInt64 = 7
        let genome = (0..<60_000).map { _ -> Character in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Array("ACGT")[Int(seed >> 62)]
        }
        func read(_ name: String, at place: Int, length: Int, reversed: Bool = false) -> String {
            let bases = genome[place..<place + length]
            let complement: [Character: Character] = ["A": "T", "C": "G", "G": "C", "T": "A"]
            return "@\(name)\n\(reversed ? String(bases.reversed().map { complement[$0]! }) : String(bases))\n+\n\(String(repeating: "I", count: length))\n"
        }
        // 301 single reads, a pair after every third one: an odd number, and pairs in between.
        var fastq = "", pairs = 0
        for i in 0..<301 {
            fastq += read("single\(i)", at: 100 + i * 190, length: 150 + i % 100)
            if i % 3 == 0 { fastq += read("pair\(i)", at: 200 + i * 190, length: 150) + read("pair\(i)", at: 500 + i * 190, length: 150, reversed: true); pairs += 1 }
        }
        let fasta = folder.appending(path: "ref.fa"), reads = folder.appending(path: "reads.fq"), bam = folder.appending(path: "out.bam")
        try Data((">chr1\n" + String(genome) + "\n").utf8).write(to: fasta)
        try Data(fastq.utf8).write(to: reads)
        try run(mem4, ["index", fasta.path])
        let set = ToolSet(samtools: samtools, bcftools: samtools, mem4: mem4, environment: [:])
        let aligner = Pipelines.alignerCommand(.bwaMem, tools: set, reference: ReferenceGuardian.inspect(fasta: fasta), threads: "4",
                                               readGroup: "@RG\\tID:a\\tSM:a", inputs: [reads.path], interleaved: true)
        try run(aligner.executable, aligner.arguments, stdout: bam)
        let sam = folder.appending(path: "out.sam")
        try run(samtools, ["view", bam.path], stdout: sam)
        let flags = try String(contentsOf: sam, encoding: .utf8).split(separator: "\n").map { line -> (name: Substring, flag: Int) in
            let fields = line.split(separator: "\t"); return (fields[0], Int(fields[1])!)
        }
        #expect(flags.filter { $0.name.hasPrefix("single") }.map(\.flag) == Array(repeating: 0, count: 301))
        #expect(flags.filter { $0.name.hasPrefix("pair") && $0.flag & 3 == 3 }.count == pairs * 2)
    }
}
