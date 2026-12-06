import Foundation
import Testing
@testable import GenACGTKit

/// Pieces of a download written straight into their places, from a server on this Mac that serves byte ranges (Python's
/// http.server with Range added), and refused when an answer is not a range.
@Suite("A download's pieces into their places", .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
struct RangeDownloadTests {
    static let server = #"""
import http.server, os, re, sys
root = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        data = open(os.path.join(root, "file.bin"), "rb").read()
        m = re.match(r"bytes=(\d+)-(\d+)", self.headers.get("Range", ""))
        if self.path == "/file.bin" and m:
            a, b = int(m.group(1)), min(int(m.group(2)), len(data) - 1)
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (a, b, len(data)))
            body = data[a:b + 1]
        else:
            self.send_response(200)
            body = data
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
"""#

    @Test func piecesSideBySideMakeTheWholeFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ranges-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var generator = SystemRandomNumberGenerator()
        let total = 5 * 1_000_000 + 123
        let source = Data((0..<total).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try source.write(to: folder.appending(path: "file.bin"))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", Self.server, folder.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        defer { process.terminate() }
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
        let port = try #require(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        let url = URL(string: "http://127.0.0.1:\(port)/file.bin")!

        let target = folder.appending(path: "target.bin")
        FileManager.default.createFile(atPath: target.path, contents: nil)
        let handle = try FileHandle(forWritingTo: target)
        try handle.truncate(atOffset: UInt64(total))
        let descriptor = handle.fileDescriptor
        let ranges: [(Int64, Int64)] = [(0, 1_999_999), (2_000_000, 3_999_999), (4_000_000, Int64(total) - 1)]
        let written = try await withThrowingTaskGroup(of: Int64.self) { group in
            for (first, last) in ranges { group.addTask { try await RangeDownload.fetch(url, first, last, into: descriptor) } }
            return try await group.reduce(0, +)
        }
        try handle.close()
        #expect(written == Int64(total))
        #expect(try Data(contentsOf: target) == source)

        // An answer that is not a range is refused, not written as if it were the piece.
        let plain = URL(string: "http://127.0.0.1:\(port)/whole")!
        let other = try FileHandle(forWritingTo: target)
        await #expect(throws: RangeDownload.Failure.status(200)) {
            try await RangeDownload.fetch(plain, 0, 99, into: other.fileDescriptor)
        }
        try other.close()
        #expect(try Data(contentsOf: target) == source)
    }
}

/// One 64 MB piece of a real download (GENACGT_RANGE_URL=<url> tools/test.sh), written to GENACGT_RANGE_OUT, to compare with
/// curl's bytes of the same range: HTTPS and the server's redirect, as Zenodo serves the app's downloads.
@Suite("A real download's piece")
struct RealRangeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GENACGT_RANGE_URL"] != nil))
    func onePiece() async throws {
        let url = URL(string: ProcessInfo.processInfo.environment["GENACGT_RANGE_URL"]!)!
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GENACGT_RANGE_OUT"]!)
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        let start = Date.now
        let written = try await RangeDownload.fetch(url, 64 << 20, (128 << 20) - 1, into: handle.fileDescriptor)
        print("RANGECHECK \(written) bytes in \(Date.now.timeIntervalSince(start)) s")
    }
}
