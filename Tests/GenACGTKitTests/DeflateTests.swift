import Foundation
import Testing
@testable import GenACGTKit

/// libdeflate's raw DEFLATE is the form Apple's NSData .zlib wrote into the database before: each reads the other's, so
/// every row kept before reads the same.
@Suite("Deflate for what the database keeps")
struct DeflateTests {
    static func sample(_ megabytes: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        let words = ["chr1", "\t", "A", "C", "G", "T", "PASS", "0/1", "1/1", "\n", "rs", "GRCh38", " "]
        var text = ""
        text.reserveCapacity(megabytes << 20)
        while text.utf8.count < megabytes << 20 { text += words[Int(generator.next() % UInt64(words.count))] + String(generator.next() % 100_000) }
        return Data(text.utf8)
    }

    @Test func eachReadsTheOthers() throws {
        let data = Self.sample(3)
        let apple = try (data as NSData).compressed(using: .zlib) as Data
        #expect(Deflate.unpack(apple) == data)
        let ours = try #require(Deflate.pack(data))
        #expect(try (ours as NSData).decompressed(using: .zlib) as Data == data)
        #expect(Deflate.unpack(ours) == data)
        // Empty, and more than four times its packed size (the room grows).
        #expect(Deflate.unpack(try #require(Deflate.pack(Data()))) == Data())
        let zeros = Data(count: 20 << 20)
        #expect(Deflate.unpack(try #require(Deflate.pack(zeros))) == zeros)
        #expect(Deflate.unpack(Data([1, 2, 3, 4, 5])) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GENACGT_DEFLATE_TIMING"] != nil))
    func timing() throws {
        let data = Self.sample(64)
        func time(_ name: String, _ work: () throws -> Data?) rethrows -> Data? {
            let start = Date.now
            var out: Data?
            for _ in 0..<3 { out = try work() }
            print("DEFLATETIME \(name): \(String(format: "%.3f", Date.now.timeIntervalSince(start) / 3)) s, \(out?.count ?? 0) bytes")
            return out
        }
        let apple = try time("Apple pack") { try (data as NSData).compressed(using: .zlib) as Data }!
        let ours = time("libdeflate pack") { Deflate.pack(data) }!
        _ = try time("Apple unpack") { try (apple as NSData).decompressed(using: .zlib) as Data }
        _ = time("libdeflate unpack") { Deflate.unpack(ours) }
    }
}

/// Every way GenACGT now reads gzip in the app gives what /usr/bin/gzip -dc gives: a plain gzip, two members joined, BGZF;
/// and a cut file is no file.
@Suite("gzip read in the app, as gzip reads it")
struct GzipInTheAppTests {
    static func gunzipByGzip(_ url: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-dc", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    @Test func plainMembersAndBlocks() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "gzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var lines: [String] = []
        for i in 0..<60_000 { lines.append("@read\(i) 1:N:0\nACGTTGCA\(i % 97)\n+\nIIIIIIII\(i % 7)") }
        let text = Data((lines.joined(separator: "\n") + "\n").utf8)
        let half = text.count / 2

        let plain = folder.appending(path: "plain.gz"), members = folder.appending(path: "members.gz"), blocks = folder.appending(path: "blocks.gz")
        try #require(Deflate.gzip(text)).write(to: plain)
        try (try #require(Deflate.gzip(text.prefix(half))) + (try #require(Deflate.gzip(text.suffix(from: half))))).write(to: members)
        try AlphaMissenseIndexTests.bgzf(Array(text), blockText: 60_000).write(to: blocks)

        for file in [plain, members, blocks] {
            // gzip itself reads what libdeflate wrote, and the app reads each as gzip does.
            #expect(try Self.gunzipByGzip(file) == text, "\(file.lastPathComponent)")
            #expect(Gzip.text(of: file) == String(decoding: text, as: UTF8.self), "\(file.lastPathComponent)")
            #expect(GzipPrefix.inflate(try Data(contentsOf: file)) == text, "\(file.lastPathComponent)")
            var seen: [String] = []
            #expect(GzipPrefix.forEachLine(in: file) { seen.append(String(decoding: $0, as: UTF8.self)) })
            #expect(seen == lines.flatMap { $0.split(separator: "\n").map(String.init) }, "\(file.lastPathComponent)")
            #expect(ForensicsReader.head(of: file, bytes: 5_000) == String(decoding: text.prefix(5_000), as: UTF8.self))
            #expect(Pipelines.splitPairNames([file, file]).count == 60_000)
        }
        // A BGZF file into a file on every core; a plain one is left to gzip.
        let out = folder.appending(path: "out.txt")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        #expect(try BGZF.decompress(blocks, into: handle))
        #expect(try BGZF.decompress(plain, into: handle) == false)
        try handle.close()
        #expect(try Data(contentsOf: out) == text)

        // Cut: no whole text (gzip -dc fails on it too), but the head gives what it holds.
        let cut = folder.appending(path: "cut.gz")
        let whole = try Data(contentsOf: plain)
        try whole.prefix(whole.count / 2).write(to: cut)
        #expect(Gzip.text(of: cut) == nil)
        #expect(GzipPrefix.inflate(try Data(contentsOf: cut)).count > 0)
        let cutBlocks = folder.appending(path: "cutblocks.gz")
        let blocked = try Data(contentsOf: blocks)
        try blocked.prefix(blocked.count / 2).write(to: cutBlocks)
        #expect(Gzip.text(of: cutBlocks) == nil)
        let partial = GzipPrefix.inflate(try Data(contentsOf: cutBlocks))
        #expect(partial.count > 0 && text.starts(with: partial))
    }
}
