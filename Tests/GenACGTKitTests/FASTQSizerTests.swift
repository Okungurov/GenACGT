import Foundation
import Testing
@testable import GenACGTKit

@Suite struct FASTQSizerTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "genacgt-fastqsizer-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Records with bases and qualities that do not compress away: 150 bp, as a sequencer writes them.
    private func fastq(records: Int, seed: UInt64 = 7) -> Data {
        var state = seed
        func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        let bases = Array("ACGT".utf8), qualities = Array("#+5?FGHIJ".utf8)
        var data = Data(capacity: records * 330)
        for index in 0..<records {
            data.append(contentsOf: "@read\(index)\n".utf8)
            for _ in 0..<150 { data.append(bases[Int(next() % 4)]) }
            data.append(contentsOf: "\n+\n".utf8)
            for _ in 0..<150 { data.append(qualities[Int(next() % 9)]) }
            data.append(0x0A)
        }
        return data
    }

    private func gzip(_ data: Data, to file: URL) throws {
        let plain = file.deletingPathExtension()
        try data.write(to: plain)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-1", "-f", plain.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }

    @Test func aFASTQOverFourMegabytesIsCounted() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // The run of 12 November 2026: 618 MB of FASTQ, and "No candidate reads were written."
        let r1 = folder.appending(path: "big.R1.fastq.gz")
        try gzip(fastq(records: 60_000), to: r1)
        #expect(InputScanner.size(r1) > 4 << 20, "the test needs a file bigger than the head that is read")
        let estimate = try #require(FASTQSizer.estimateRecords(r1))
        #expect(abs(estimate - 60_000) < 3_000, "\(estimate) of 60,000")
        // A small file is counted, not estimated; plain text too.
        let small = folder.appending(path: "small.fastq.gz")
        try gzip(fastq(records: 25), to: small)
        #expect(FASTQSizer.estimateRecords(small) == 25)
        let plain = folder.appending(path: "plain.fastq")
        try fastq(records: 12).write(to: plain)
        #expect(FASTQSizer.estimateRecords(plain) == 12)
        #expect(FASTQSizer.estimateRecords(folder.appending(path: "none.fastq.gz")) == nil)
    }

    @Test func aCutGzipGivesWhatItHolds() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Two members end to end, as BGZF writes thousands: both are read, and a cut second one as far as it goes.
        let first = fastq(records: 2_000, seed: 1), second = fastq(records: 2_000, seed: 2)
        try gzip(first, to: folder.appending(path: "a.gz"))
        try gzip(second, to: folder.appending(path: "b.gz"))
        let a = try Data(contentsOf: folder.appending(path: "a.gz")), b = try Data(contentsOf: folder.appending(path: "b.gz"))
        #expect(GzipPrefix.inflate(a + b) == first + second)
        let cut = GzipPrefix.inflate(a + b.prefix(b.count / 2))
        #expect(cut.count > first.count && cut.count < first.count + second.count && cut == (first + second).prefix(cut.count))
        #expect(GzipPrefix.inflate(a + b, limit: 1_000).count == 1_000)
        #expect(GzipPrefix.inflate(Data("@read\nACGT\n".utf8)).isEmpty)
        #expect(GzipPrefix.inflate(Data()).isEmpty)
    }

    @Test func everyLineOfAGzipIsReadAcrossChunksAndMembers() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Lines across the 1 MB chunks, two members end to end, and a last line with no newline.
        let first = fastq(records: 9_000, seed: 3), second = Data("tail1\ntail2".utf8)
        try gzip(first, to: folder.appending(path: "a.gz"))
        try gzip(second, to: folder.appending(path: "b.gz"))
        let joined = folder.appending(path: "joined.gz")
        try (try Data(contentsOf: folder.appending(path: "a.gz")) + Data(contentsOf: folder.appending(path: "b.gz"))).write(to: joined)
        var lines: [String] = []
        #expect(GzipPrefix.forEachLine(in: joined) { lines.append(String(decoding: $0, as: UTF8.self)) })
        let expected = String(decoding: first + second, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(first.count > 1 << 20, "the test needs more than one chunk")
        #expect(lines == expected)
        // Plain text the same; a cut gzip says so, after the lines it held.
        let plain = folder.appending(path: "plain.txt")
        try Data("x\ny\n".utf8).write(to: plain)
        lines = []
        #expect(GzipPrefix.forEachLine(in: plain) { lines.append(String(decoding: $0, as: UTF8.self)) })
        #expect(lines == ["x", "y"])
        let cut = folder.appending(path: "cut.gz")
        let whole = try Data(contentsOf: folder.appending(path: "a.gz"))
        try whole.prefix(whole.count / 2).write(to: cut)
        var count = 0
        #expect(!GzipPrefix.forEachLine(in: cut) { _ in count += 1 })
        #expect(count > 0)
        #expect(!GzipPrefix.forEachLine(in: folder.appending(path: "none.gz")) { _ in })
    }

    @Test func whatARunWroteIsToldBySizeWhenNoCountCanBeRead() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let r1 = folder.appending(path: "x.R1.fastq.gz"), unpaired = folder.appending(path: "x.fastq.gz")
        // samtools writes both files always; with no reads each is an empty gzip.
        try gzip(Data(), to: r1)
        try gzip(Data(), to: unpaired)
        #expect(FASTQSizer.written(r1: r1, unpaired: unpaired) == .nothing)
        try gzip(fastq(records: 40), to: r1)
        #expect(FASTQSizer.written(r1: r1, unpaired: unpaired) == .pairs(40))
        try gzip(fastq(records: 90), to: unpaired)
        #expect(FASTQSizer.written(r1: r1, unpaired: unpaired) == .single(90))
        // Files whose heads give no count, one of them too big to be empty: the sizes say what was written.
        try (Data([0x1F, 0x8B]) + Data(repeating: 0xFF, count: 2 << 20)).write(to: r1)
        try gzip(Data(), to: unpaired)
        #expect(FASTQSizer.estimateRecords(r1) == nil)
        #expect(FASTQSizer.written(r1: r1, unpaired: unpaired) == .pairs(nil))
        try (Data([0x1F, 0x8B]) + Data(repeating: 0xFF, count: 3 << 20)).write(to: unpaired)
        #expect(FASTQSizer.written(r1: r1, unpaired: unpaired) == .single(nil))
    }
}
