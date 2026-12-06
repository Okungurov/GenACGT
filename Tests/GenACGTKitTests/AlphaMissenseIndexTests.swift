import Foundation
import Testing
import zlib
@testable import GenACGTKit

/// The map of AlphaMissense's blocks finds the same lines as reading the whole table, on a made-up table in BGZF blocks cut
/// mid-line, and (GENACGT_ALPHAMISSENSE_CHECK=<keys.tsv> tools/test.sh) on the real table with a person's worth of keys.
@Suite("AlphaMissense by its blocks")
struct AlphaMissenseIndexTests {
    /// BGZF: each block a gzip member with the BC field, raw deflate inside, then CRC32 and the size; an empty block ends it.
    static func bgzf(_ text: [UInt8], blockText: Int) -> Data {
        var out = Data()
        func block(_ chunk: ArraySlice<UInt8>) {
            var stream = z_stream()
            deflateInit2_(&stream, 6, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            var input = Array(chunk)
            var compressed = [UInt8](repeating: 0, count: input.count + 1024)
            let made: Int = input.withUnsafeMutableBufferPointer { inBuf in
                compressed.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_in = inBuf.baseAddress
                    stream.avail_in = uInt(inBuf.count)
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    deflate(&stream, Z_FINISH)
                    return outBuf.count - Int(stream.avail_out)
                }
            }
            deflateEnd(&stream)
            let crc = input.withUnsafeBufferPointer { UInt32(crc32(0, $0.baseAddress, uInt($0.count))) }
            let size = 12 + 6 + made + 8
            var header: [UInt8] = [0x1f, 0x8b, 8, 4, 0, 0, 0, 0, 0, 0xff, 6, 0, 0x42, 0x43, 2, 0]
            header += [UInt8((size - 1) & 0xff), UInt8((size - 1) >> 8)]
            out.append(contentsOf: header)
            out.append(contentsOf: compressed[0..<made])
            for value in [crc, UInt32(input.count)] { for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8((value >> UInt32(shift)) & 0xff)) } }
        }
        var at = 0
        while at < text.count { block(text[at..<min(text.count, at + blockText)]); at += blockText }
        block([])
        return out
    }

    @Test func theBlocksGiveTheSameLinesAsTheWholeTable() throws {
        var lines = ["# Copyright", "#", "#CHROM\tPOS\tREF\tALT\tgenome\tuniprot_id\ttranscript_id\tprotein_variant\tam_pathogenicity\tam_class"]
        var keys: [String] = []
        // Sorted as text, as AlphaMissense is: chr1, chr10, chr2. Three changes at each place.
        // Steps of 7 bases, with gaps of exactly 101 (joined into one stretch) and 102 (a new stretch) now and then.
        var last: [String: Int] = [:]
        for chrom in ["chr1", "chr10", "chr2"] {
            var position = 1_000 - 7
            for i in 0..<4_000 {
                position += i % 333 == 0 && i > 0 ? 102 : i % 111 == 0 && i > 0 ? 101 : 7
                last[chrom] = position
                for alt in ["A", "C", "T"] {
                    let score = Double((i * 31 + alt.unicodeScalars.first!.value.hashValue) % 1000) / 1000
                    lines.append("\(chrom)\t\(position)\tG\t\(alt)\thg38\tP\(i)\tENST\(i).1\tV\(i)L\t\(score)\t\(score >= 0.564 ? "likely_pathogenic" : "likely_benign")")
                    if i % 97 == 0, alt == "T" { keys.append("\(chrom):\(position):G:T\t1\t30\t14") }
                }
            }
        }
        // A key at the very first data line, one past the end, and one the table lacks.
        keys += ["chr1:1000:G:A\t2\t40\t39", "chr2:\(last["chr2"]!):G:C\t1\t20\t9", "chr2:999999:G:A\t1\t20\t9", "chrX:5:A:C\t1\t1\t1"]
        let text = Array((lines.joined(separator: "\n") + "\n").utf8)
        let folder = FileManager.default.temporaryDirectory.appending(path: "am-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let table = folder.appending(path: "AlphaMissense_hg38.tsv.gz"), kept = folder.appending(path: "index.json")
        // Blocks of 997 bytes: lines are cut between blocks everywhere.
        try Self.bgzf(text, blockText: 997).write(to: table)

        let (index, made) = try AlphaMissenseIndex.load(table: table, kept: kept)
        #expect(made && index.chromosomes == ["chr1", "chr10", "chr2"])
        #expect(try AlphaMissenseIndex.load(table: table, kept: kept).made == false)
        let keysText = keys.joined(separator: "\n") + "\n"
        let got = try index.matches(keys: keysText, table: table)

        // What reading the whole table gives: every table line whose CHROM:POS:REF:ALT is a key, in the table's order.
        var fields: [String: String] = [:]
        for key in keys { let parts = key.split(separator: "\t", maxSplits: 1); fields[String(parts[0])] = String(parts[1]) }
        let expected = lines.dropFirst(3).compactMap { line -> String? in
            let c = line.split(separator: "\t")
            return fields["\(c[0]):\(c[1]):\(c[2]):\(c[3])"].map { line + "\t" + $0 }
        }.joined(separator: "\n") + "\n"
        #expect(got == expected)
        #expect(got.split(separator: "\n").count == keys.count - 2)

        // The coding stretches, as the awk program that made them before writes them from the same text.
        let stretches = folder.appending(path: "regions.tsv")
        try AlphaMissenseIndex.codingStretches(table: table, to: stretches)
        let plain = folder.appending(path: "table.tsv")
        try Data(text).write(to: plain)
        let awk = Process()
        awk.executableURL = URL(fileURLWithPath: "/usr/bin/awk")
        awk.arguments = ["-F", "\t", AlphaMissense.regionsProgram, plain.path]
        let pipe = Pipe()
        awk.standardOutput = pipe
        try awk.run()
        let byAwk = pipe.fileHandleForReading.readDataToEndOfFile()
        awk.waitUntilExit()
        #expect(try Data(contentsOf: stretches) == byAwk)
        // Three chromosomes, each split at its 12 gaps of 102 (i = 333, 666 … 3996), never at a gap of 101.
        #expect(String(decoding: byAwk, as: UTF8.self).split(separator: "\n").count == 3 * 13)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GENACGT_ALPHAMISSENSE_CHECK"] != nil))
    func theRealTable() throws {
        let keys = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_ALPHAMISSENSE_CHECK"]!)
        let table = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GenACGT/alphamissense/AlphaMissense_hg38.tsv.gz")
        let kept = keys.deletingLastPathComponent().appending(path: "index.json")
        var start = Date.now
        let (index, _) = try AlphaMissenseIndex.load(table: table, kept: kept)
        print("AMCHECK map: \(index.offsets.count) blocks, \(index.chromosomes.count) chromosomes, \(Date.now.timeIntervalSince(start)) s")
        start = .now
        _ = try AlphaMissenseIndex.load(table: table, kept: kept)
        print("AMCHECK kept map read: \(Date.now.timeIntervalSince(start)) s")
        start = .now
        let got = try index.matches(keys: String(contentsOf: keys, encoding: .utf8), table: table)
        print("AMCHECK lookup: \(Date.now.timeIntervalSince(start)) s, \(got.split(separator: "\n").count) lines")
        try got.write(to: keys.deletingLastPathComponent().appending(path: "matches-index.tsv"), atomically: true, encoding: .utf8)
        start = .now
        try AlphaMissenseIndex.codingStretches(table: table, to: keys.deletingLastPathComponent().appending(path: "regions-swift.tsv"))
        print("AMCHECK coding stretches: \(Date.now.timeIntervalSince(start)) s")
    }
}
