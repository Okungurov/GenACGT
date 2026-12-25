import Foundation
import Testing
@testable import GenACGTKit

// The step after the aligning alone (`SortBins.finishCRAM`) with N bins at once, on the bins of a real build: tools/validate/keep_bins.zsh clones
// them when its aligning ends, and each run here works on a clone of that clone (APFS: no bytes copied), so the kept bins stay as they were.
//   SORT_BENCH=<folder holding `bins`> SORT_BENCH_REF=<the build's FASTA> SORT_BENCH_BINS=<how many bins, from the build's log>
//   [SORT_BENCH_AT_ONCE="9 12 14"] tools/test.sh --filter SortStepBench
// sort-bench.tsv beside the bins gets a line a run: the seconds, and the MD5 of the CRAM's records, which must be the same in all.
@Suite("Sort step bench", .serialized, .enabled(if: ProcessInfo.processInfo.environment["SORT_BENCH"] != nil))
struct SortStepBench {
    @Test func binsAtOnce() async throws {
        let env = ProcessInfo.processInfo.environment, fm = FileManager.default
        let kept = URL(fileURLWithPath: try #require(env["SORT_BENCH"]), isDirectory: true)
        let reference = URL(fileURLWithPath: try #require(env["SORT_BENCH_REF"]))
        let bins = try #require(env["SORT_BENCH_BINS"].flatMap(Int.init))
        let tools = try HG002ExportValidation().toolSet()
        let tool = try #require(tools.bins)
        let units = (1...64).prefix { fm.fileExists(atPath: SortBins.Files(work: kept).header($0).path) }.count
        #expect(units > 0, "no hdr1.bam in \(kept.path)/bins")
        let plan = ResourcePlanner.plan(profile: HardwareProfile.current())
        let table = kept.appending(path: "sort-bench.tsv")
        if !fm.fileExists(atPath: table.path) { try "date\tat_once\tthreads\tMiB_a_thread\tseconds\tcram_bytes\tcram_md5\tend\n".write(to: table, atomically: true, encoding: .utf8) }
        for atOnce in (env["SORT_BENCH_AT_ONCE"] ?? "9 12 14").split(separator: " ") {
            var layout = SortBins.Layout.plan(plan, expectedGB: 1, environment: ["GENACGT_SORTS_AT_ONCE": String(atOnce)])
            layout.bins = bins
            let work = kept.appending(path: "run-\(atOnce)", directoryHint: .isDirectory)
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }
            try fm.copyItem(at: SortBins.Files(work: kept).folder, to: SortBins.Files(work: work).folder)
            let output = work.appending(path: "out.cram")
            let step = SortBins.finishCRAM(title: "Sort, mark duplicates, and write the CRAM", tool: tool, files: SortBins.Files(work: work), units: units,
                                           layout: layout, combine: units > 1 ? ["-c", "-p"] : [], reference: reference, assembly: "GRCh38",
                                           output: output, records: work.appending(path: "records"), tools: tools, weight: 1, mark: true)
            let run = PipelinePlan(kind: .align, title: "Sort step, \(atOnce) at once", steps: [step], outputs: [output], environment: tools.environment,
                                   workingDirectory: work, logURL: kept.appending(path: "sort-bench-\(atOnce).log"))
            let start = Date.now
            let outcome = await PipelineRunner(plan: run).run()
            let seconds = Date.now.timeIntervalSince(start)
            // From a round hundred megabytes before its end: the header in front names each sort's memory (-m), which changes with N.
            let records = max(0, InputScanner.size(output) / 100_000_000 - 1) * 100_000_000
            let md5 = outcome == .succeeded
                ? try HG002ExportValidation().run(URL(fileURLWithPath: "/bin/zsh"), ["-c", "tail -c $1 $2 | /sbin/md5 -q", "zsh", String(records), output.path], [:]).prefix(8) : "-"
            let line = "\(Date.now.formatted(.iso8601))\t\(atOnce)\t\(layout.threadsEach)\t\(layout.memoryEach >> 20)\t\(String(format: "%.1f", seconds))\t"
                + "\(InputScanner.size(output))\t\(md5)\t\(outcome == .succeeded ? "ok" : "\(outcome)")\n"
            let handle = try FileHandle(forWritingTo: table)
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try handle.close()
            #expect(outcome == .succeeded, "\(run.logURL.path)")
        }
    }
}
