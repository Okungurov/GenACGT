import Foundation
import Testing
@testable import GenACGTKit

/// A step's disk, memory, and the Mac's compressor, for the run's log.
@Suite("What a step cost")
struct StepGaugeTests {
    @Test func aStepSaysItsDiskMemoryAndCompressor() throws {
        let gauge = StepGauge()
        gauge.start()
        // This process writes a file: its own disk bytes count as a tool's would.
        let file = FileManager.default.temporaryDirectory.appending(path: "stepgauge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forWritingTo: { FileManager.default.createFile(atPath: file.path, contents: nil); return file }())
        try handle.write(contentsOf: Data(count: 8 << 20))
        try handle.synchronize()
        try handle.close()
        gauge.record([getpid()])
        let line = gauge.line
        #expect(line.hasPrefix("Disk "), "\(line)")
        #expect(line.contains("tools at most"), "\(line)")
        #expect(line.contains("compressor"), "\(line)")
        #expect(StepGauge.gigabytes(3 << 30) == "3.0 GB")
        #expect(StepGauge.millions(2_100_000) == "2.1 M")
    }
}
