import Foundation
import Testing
@testable import GenACGTKit

@Suite("The peak memory of a run's tools")
struct MemoryPeakTests {
    @Test("Nothing sampled gives no line in the log")
    func nothingSampled() {
        let peak = MemoryPeak()
        peak.record([])
        #expect(peak.summary == nil)
    }

    @Test("The peak is the most the tools held together, not the last sample")
    func keepsTheHighest() {
        let peak = MemoryPeak()
        peak.record([.init(name: "bcftools", bytes: 300 << 20), .init(name: "samtools", bytes: 100 << 20)])
        peak.record([.init(name: "bcftools", bytes: 200 << 20)])
        let line = peak.summary ?? ""
        #expect(line.contains("400 MB"))
        #expect(line.contains("2 running at once"))
        #expect(line.contains("largest single 300 MB, bcftools"))
    }

    @Test("A process that has ended is left out of a sample")
    func endedProcessesSkipped() {
        #expect(MemoryPeak.sample([(name: "none", pid: -1)]).isEmpty)
    }

    @Test("The app's footprint keeps its peak, and each step's line says both")
    func appPeak() {
        let peak = MemoryPeak()
        peak.recordApp(500 << 20)
        peak.recordApp(300 << 20)
        #expect(peak.appLine?.contains("now 300 MB, most so far 500 MB") == true)
        #expect(peak.summary?.contains("footprint) 500 MB") == true)
    }

    @Test("This process has a footprint")
    func ownFootprint() {
        #expect((MemoryPeak.footprintBytes(of: getpid()) ?? 0) > 0)
    }

    @Test("This process has resident memory")
    func ownMemory() {
        #expect((MemoryPeak.residentBytes(of: getpid()) ?? 0) > 0)
    }
}
