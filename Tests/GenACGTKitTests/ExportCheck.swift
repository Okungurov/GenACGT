import Foundation
import Testing
@testable import GenACGTKit

// The export as the Export sheet makes it on a Mac of any size (docs/measurements/runs.csv): the gVCF with the chip files
// read from it, on one BAM and a reference named by environment, the output folder written to a summary the two Macs
// can be compared by. Run with /usr/bin/time -l for the peak memory.
//   EXPORT_CHECK_BAM=… EXPORT_CHECK_REF=… EXPORT_CHECK_OUT=… tools/test.sh --filter ExportCheck
@Suite("Export check", .serialized, .enabled(if: ProcessInfo.processInfo.environment["EXPORT_CHECK_BAM"] != nil))
struct ExportCheck {
    @Test func gvcfAndChipFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        let v = HG002ExportValidation()
        let tools = try v.toolSet()
        let bam = URL(fileURLWithPath: env["EXPORT_CHECK_BAM"]!)
        let reference = ReferenceGuardian.inspect(fasta: URL(fileURLWithPath: env["EXPORT_CHECK_REF"]!))
        let out = URL(fileURLWithPath: env["EXPORT_CHECK_OUT"]!, isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        let plan = ResourcePlanner.plan(profile: HardwareProfile.current())
        let start = Date.now
        let table = try await v.export(bam, reference: reference, outputs: [.twentyThreeAndMeV5, .gedmatch, .panelVCF, .genomeGVCF],
                                       only: nil, folder: out, tools: tools, plan: plan)
        let seconds = Int(Date.now.timeIntervalSince(start))
        let summary = "seconds\t\(seconds)\ncores\t\(HardwareProfile.current().totalCores)\nmemory_gb\t\(HardwareProfile.current().physicalMemory >> 30)\n"
        try summary.write(to: out.appending(path: "summary.tsv"), atomically: true, encoding: .utf8)
        #expect(FileManager.default.fileExists(atPath: table.path), "no 23andMe file")
    }
}
