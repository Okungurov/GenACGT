import Foundation
import Testing
@testable import GenACGTKit

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let samtools = repo.appending(path: "BundledResources/bin/samtools")

/// The kit's own reads where a tool reads them, for the Dock (S-039): a BAM at the byte, a FASTQ however it is packed, and
/// the place told by the running tools.
@Suite("The kit's reads where a tool reads them")
struct LiveReadsTests {
    private static func text(_ read: LiveReads.Read) -> String { String(read.map { Array("ACGT")[$0] }) }

    private static func reverseComplement(_ text: String) -> String {
        String(text.reversed().map { ["A": "T", "C": "G", "G": "C", "T": "A"][$0]! })
    }

    /// 12,000 reads of 100 random bases as sequenced; every third on the reverse strand, stored reverse-complemented as an
    /// aligner stores it. A sorted BAM of them, and the FASTQ samtools writes from it (BGZF).
    private static func files(in folder: URL) throws -> (bam: URL, fastq: URL, sequenced: [String]) {
        var generator = SystemRandomNumberGenerator()
        let letters = Array("ACGT")
        var sam = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:10000000\n"
        var sequenced: [String] = []
        for i in 0..<12_000 {
            let read = String((0..<100).map { _ in letters[Int(generator.next() % 4)] })
            sequenced.append(read)
            let reverse = i % 3 == 2
            let stored = reverse ? reverseComplement(read) : read
            sam += "r\(i)\t\(reverse ? 16 : 0)\tchr1\t\(1 + i * 500)\t60\t100M\t*\t0\t0\t\(stored)\t\(String(repeating: "I", count: 100))\n"
        }
        let samFile = folder.appending(path: "x.sam"), bam = folder.appending(path: "x.bam"), fastq = folder.appending(path: "x.fastq.gz")
        try sam.write(to: samFile, atomically: true, encoding: .utf8)
        for arguments in [["view", "-b", "-o", bam.path, samFile.path], ["fastq", "-0", fastq.path, bam.path]] {
            let process = Process()
            process.executableURL = samtools
            process.arguments = arguments
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        return (bam, fastq, sequenced)
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "livereads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: samtools.path)))
    func aBAMGivesItsReadsAtTheByteAsTheyWereSequenced() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (bam, _, sequenced) = try Self.files(in: folder)
        #expect(LiveReads.kind(of: bam) == .bam)
        let size = InputScanner.size(bam)
        let live = LiveReads()
        let reads = live.reads(at: .init(file: bam, offset: size / 2), count: 5)
        #expect(reads.count == 5)
        // Each a read as sequenced, the reverse ones turned back; one after another in the file, from about its middle.
        let found = reads.map { sequenced.firstIndex(of: Self.text($0)) }
        #expect(found.allSatisfy { $0 != nil })
        let indexes = found.compactMap { $0 }
        #expect(zip(indexes, indexes.dropFirst()).allSatisfy { $1 == $0 + 1 })
        #expect(indexes.contains { $0 % 3 == 2 })
        #expect((4_000...8_000).contains(indexes[0]))
        // Being written: its newest reads, the last one last.
        let newest = live.reads(at: .init(file: bam, offset: size, writing: true), count: 3)
        #expect(newest.map(Self.text) == Array(sequenced.suffix(3)), "\(newest.map { sequenced.firstIndex(of: Self.text($0)) ?? -1 }) of \(sequenced.count)")
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: samtools.path)))
    func aFASTQIsReadWhereverItIsPackedHowever() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, bgzf, sequenced) = try Self.files(in: folder)
        // The same reads as plain text and in one gzip stream, as a lab's pipeline packs them.
        let plain = folder.appending(path: "y.fastq"), stream = folder.appending(path: "y.fq.gz")
        try sequenced.enumerated().map { "@r\($0)\n\($1)\n+\n\(String(repeating: "I", count: 100))\n" }.joined()
            .write(to: plain, atomically: true, encoding: .utf8)
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-c", plain.path]
        let out = try FileHandle(forWritingTo: { FileManager.default.createFile(atPath: stream.path, contents: nil); return stream }())
        gzip.standardOutput = out
        try gzip.run()
        gzip.waitUntilExit()
        try out.close()
        #expect(LiveReads.kind(of: bgzf) == .bgzfFASTQ)
        #expect(LiveReads.kind(of: plain) == .fastq)
        #expect(LiveReads.kind(of: stream) == .gzipFASTQ)
        let live = LiveReads()
        for file in [bgzf, plain, stream] {
            let reads = live.reads(at: .init(file: file, offset: InputScanner.size(file) / 2), count: 4)
            let indexes = reads.compactMap { sequenced.firstIndex(of: Self.text($0)) }
            // Whole reads of the file, from about where the tool is (a stream's: what was inflated up to there).
            #expect(indexes.count == 4, "\(file.lastPathComponent)")
            #expect(indexes.allSatisfy { (3_000...8_000).contains($0) }, "\(file.lastPathComponent): \(indexes)")
        }
        // A stream followed further on: later reads.
        let later = live.reads(at: .init(file: stream, offset: InputScanner.size(stream) * 9 / 10), count: 1)
        #expect(later.compactMap { sequenced.firstIndex(of: Self.text($0)) }.allSatisfy { $0 > 9_000 })
    }

    /// A FIFO named like a BAM (the sorted bins' s0005.bam) is never opened: reading it takes bytes from markdup's stream.
    @Test func aFIFONamedLikeABAMIsNeverOpened() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "livereads-fifo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fifo = folder.appending(path: "s0005.bam"), plain = folder.appending(path: "plain.bam")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        try Data([1, 2, 3, 4]).write(to: plain)
        #expect(LiveReads.readFiles(["cat", fifo.path, plain.path], written: false) == [plain])
        #expect(LiveReads.kind(of: fifo) == nil)
    }

    /// Only the kit's own files, and a FASTQ in Temp: never a build's work there (its bins, an unsorted BAM).
    @Test func onlyTheKitsFilesAndTempFASTQ() {
        let kit = URL(fileURLWithPath: "/kits/K"), temp = URL(fileURLWithPath: "/temp")
        func entry(_ args: [String]) -> ToolLog.Entry {
            ToolLog.Entry(id: 1, tool: "samtools", arguments: args, purpose: nil, pid: 7, started: .now)
        }
        let at: (URL, Int32) -> Int64? = { _, _ in 100 }
        #expect(LiveReads.place([entry(["cat", "/temp/genacgt-1/bins/s0005.bam"])], kit: [kit], temp: temp, position: at) == nil)
        #expect(LiveReads.place([entry(["sort", "/temp/genacgt-1/unsorted.bam"])], kit: [kit], temp: temp, position: at) == nil)
        #expect(LiveReads.place([entry(["map", "/temp/genacgt-1/part1.R1.fastq.gz"])], kit: [kit], temp: temp, position: at)?.file.path == "/temp/genacgt-1/part1.R1.fastq.gz")
        #expect(LiveReads.place([entry(["view", "/kits/K/K.bam"])], kit: [kit], temp: temp, position: at)?.file.path == "/kits/K/K.bam")
        #expect(LiveReads.place([entry(["view", "/elsewhere/x.bam"])], kit: [kit], temp: temp, position: at) == nil)
    }

    @Test func theRunningToolsTellWhereTheReadsAre() throws {
        func entry(_ pid: Int32, _ tool: String, _ arguments: [String]) -> ToolLog.Entry {
            ToolLog.Entry(id: Int(pid), tool: tool, arguments: arguments, purpose: nil, pid: pid, started: .now)
        }
        let aligner = entry(10, "minibwa", ["mem", "-t", "8", "/refs/GRCh38.fa", "/work/R1.fq.gz", "/work/R2.fq.gz"])
        let opened: [String: Int64] = ["/work/R1.fq.gz": 1234, "/refs/GRCh38.fa": 99]
        #expect(LiveReads.place([aligner], position: { file, _ in opened[file.path] }) == .init(file: URL(fileURLWithPath: "/work/R1.fq.gz"), offset: 1234))
        // A CRAM can't be read here: the FASTQ samtools writes from it, at its end, instead; never the reference or /dev/null.
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = folder.appending(path: "part1_R1.fastq.gz")
        try Data("@r\nACGT\n+\nIIII\n".utf8).write(to: part)
        let view = entry(11, "samtools", ["view", "-T", "/refs/hs38DH.fa", "/kit/x.cram"])
        let fastq = entry(12, "samtools", ["fastq", "-n", "-1", part.path, "-2", "/dev/null", "-0", "/dev/null", "-"])
        let place = LiveReads.place([view, fastq], position: { file, _ in file.path.hasSuffix(".cram") ? 5000 : nil })
        #expect(place == .init(file: part, offset: InputScanner.size(part), writing: true))
        // Nothing that works on reads: none.
        #expect(LiveReads.place([entry(13, "minibwa", ["index", "-l", "/refs/GRCh38.fa"])], position: { _, _ in 1 }) == nil)
    }
}
