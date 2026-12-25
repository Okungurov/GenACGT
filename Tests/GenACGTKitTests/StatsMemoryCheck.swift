import Darwin
import os
import Foundation
import Testing
@testable import GenACGTKit

/// The statistics' read sample of a real BAM (STATS_MEMORY_BAM, with STATS_MEMORY_REF), read as the whole text and counted
/// line by line: the same Sample, and the process's memory at its highest in each. PersonC's 46 GB GRCh38 BAM, 6 December 2026.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STATS_MEMORY_BAM"] != nil))
struct StatsMemoryCheck {
    private func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    /// The highest footprint while `work` runs, sampled every 20 ms, above where it started.
    private func peak<T>(_ work: () throws -> T) rethrows -> (T, Int) {
        let base = footprint()
        let highest = OSAllocatedUnfairLock(initialState: base)
        let done = OSAllocatedUnfairLock(initialState: false)
        let sampler = Thread { while !done.withLock({ $0 }) { let now = self.footprint(); highest.withLock { $0 = max($0, now) }; usleep(20_000) } }
        sampler.start()
        let value = try work()
        done.withLock { $0 = true }
        return (value, (highest.withLock { $0 } - base) >> 20)
    }

    @Test func theSampleCountedLineByLineIsTheSameInLessMemory() throws {
        let env = ProcessInfo.processInfo.environment
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let tools = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
        let set = try #require(try? ToolSet.from(tools, environment: BinaryCatalog.environment(for: tools)).get())
        let bam = env["STATS_MEMORY_BAM"]!
        let idx = ForensicsReader.output(set.samtools, ["idxstats", bam], environment: set.environment, limit: 64 << 20)
        let contigs = AlignmentStats.parse(idxstats: idx.text).0
        let args = ["view", bam] + AlignmentStats.sampleRegions(contigs)
        let (streamed, streamedMB) = peak { () -> AlignmentStats.Sample? in
            var counter = AlignmentStats.SampleCounter()
            ForensicsReader.forEachLine(set.samtools, args, environment: set.environment, lines: 200_000) { counter.add($0) }
            return counter.sample
        }
        let (whole, wholeMB) = peak { () -> AlignmentStats.Sample? in
            let text = ForensicsReader.output(set.samtools, args, environment: set.environment, limit: 256 << 20, lines: 200_000).text
            return AlignmentStats.sample(samLines: text)
        }
        #expect(streamed == whole)
        print("STATS_MEMORY sample: whole text +\(wholeMB) MB, line by line +\(streamedMB) MB, reads \(streamed?.reads ?? 0), same: \(streamed == whole)")
        if let ref = env["STATS_MEMORY_REF"] {
            let windows = AlignmentStats.sampleRegions(contigs)
            let (lineByLine, lineMB) = peak { () -> AlignmentStats.Mixture in
                var counter = AlignmentStats.Mixture.Counter()
                for region in windows {
                    ForensicsReader.forEachLine(set.samtools, ["mpileup", "-A", "-Q", "20", "-q", "30", "-f", ref, "-r", region, bam],
                                                environment: set.environment, bytes: 16 << 20) { counter.add($0) }
                }
                return counter.mixture
            }
            let (asText, textMB) = peak { () -> AlignmentStats.Mixture in
                var text = ""
                for region in windows {
                    text += ForensicsReader.output(set.samtools, ["mpileup", "-A", "-Q", "20", "-q", "30", "-f", ref, "-r", region, bam],
                                                   environment: set.environment, limit: 16 << 20).text
                }
                return AlignmentStats.Mixture.read(pileup: text)
            }
            #expect(lineByLine == asText)
            print("STATS_MEMORY mixture: whole text +\(textMB) MB, line by line +\(lineMB) MB, sites \(lineByLine.variableSites), same: \(lineByLine == asText)")
        }

        // The Y markers' pileup (every 50th base of chrY here, more positions than the markers), as HaplogroupFinder reads it
        // now (line by line) and as it did (the whole text, then parsed).
        if let ref = env["STATS_MEMORY_REF"], let y = contigs.first(where: { $0.name == "chrY" }) {
            let positions = Array(stride(from: 2_800_000, to: min(y.length, 56_800_000), by: 50))
            let (lineByLine, lineMB) = try peak { () -> [Int: PileupCall] in
                (try? HaplogroupFinder.pileupY(URL(fileURLWithPath: bam), positions: positions, reference: URL(fileURLWithPath: ref),
                                               samtools: set.samtools, environment: set.environment)) ?? [:]
            }
            let list = FileManager.default.temporaryDirectory.appending(path: "ypos-check.txt")
            try positions.map { "chrY\t\($0)" }.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: list) }
            let (whole, wholeMB) = peak { () -> [Int: PileupCall] in
                let text = ForensicsReader.output(set.samtools, ["mpileup", "-A", "-Q", "20", "-r", "chrY", "-l", list.path, "-f", ref, bam],
                                                  environment: set.environment, limit: 1 << 30).text
                return Dictionary(text.split(separator: "\n").compactMap(YPicture.parse).map { ($0.position, $0.call) }, uniquingKeysWith: { _, last in last })
            }
            #expect(lineByLine == whole)
            print("STATS_MEMORY Y pileup: whole text +\(wholeMB) MB, line by line +\(lineMB) MB, sites \(lineByLine.count), same: \(lineByLine == whole)")
        }
    }
}
