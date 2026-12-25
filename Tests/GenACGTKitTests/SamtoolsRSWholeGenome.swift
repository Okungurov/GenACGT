import Foundation
import Testing
@testable import GenACGTKit

// The whole-genome export as the Export sheet runs it (gVCF ticked with the whole-genome VCF, 23andMe v5, GEDmatch, and the
// panel VCF), once with bcftools and once with samtools-rs making the gVCF's pieces. SRS_BAM=<a GRCh38 BAM>,
// SRS_REF=<its FASTA>, SRS_OUT=<work folder>; writes times.tsv there. Then compare the files.
@Suite("samtools-rs whole genome", .serialized, .enabled(if: ProcessInfo.processInfo.environment["SRS_BAM"] != nil))
struct SamtoolsRSWholeGenome {
    @Test func bothWays() async throws {
        let env = ProcessInfo.processInfo.environment
        let v = HG002ExportValidation()
        let bam = URL(fileURLWithPath: env["SRS_BAM"]!)
        let reference = ReferenceGuardian.inspect(fasta: URL(fileURLWithPath: env["SRS_REF"]!))
        let out = URL(fileURLWithPath: env["SRS_OUT"]!, isDirectory: true)
        let plan = ResourcePlanner.plan(profile: HardwareProfile.current())
        let entry = PanelLibrary.Entry(url: v.resources.appending(path: "manifests/23andMe_v5_GRCh37.tsv.gz"), title: "23andMe v5 GRCh37", isBuiltIn: true)
        let panel = try #require(PanelLibrary.load(entry))
        var lines: [String] = []
        let ways = (env["SRS_WAYS"] ?? "bcftools,samtools-rs").split(separator: ",").map(String.init)
        for way in ways {
            let tools = try v.toolSet(port: way == "samtools-rs")
            #expect((tools.port != nil) == (way == "samtools-rs"))
            let forensics = SAMHeaderParser.forensics(header: try v.run(tools.samtools, ["view", "-H", bam.path], tools.environment))
            let build = forensics.identity.build
            let chain = ChainFile.load(v.resources.appending(path: "liftover/hg19ToHg38.over.chain.gz"))
            let lifted = try #require(panel.manifest(for: build, chain: chain))
            let request = Pipelines.ExportRequest(bam: bam, contigs: forensics.contigs, build: build, reference: reference,
                                                  manifest: lifted.manifest, manifestName: entry.title,
                                                  outputs: [.genomeGVCF, .genomeVCF, .twentyThreeAndMeV5, .gedmatch, .panelVCF],
                                                  sex: .male, kit: KitIdentity(lab: "Dante", kitID: "GFX0000001"), coverage: 18.8)
            let folder = out.appending(path: way, directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: folder)
            let folders = RunFolders(results: folder, scratch: out.appending(path: "scratch-\(way)", directoryHint: .isDirectory))
            let export = Pipelines.export(request, folders: folders, plan: plan, tools: tools)
            let start = Date.now
            let result = await PipelineRunner(plan: export).run()
            #expect(result == .succeeded, "log: \(export.logURL.path)")
            lines.append("\(way)\t\(Int(Date.now.timeIntervalSince(start))) s\t\(result)\t\(export.logURL.path)")
            try lines.joined(separator: "\n").appending("\n").write(to: out.appending(path: "times.tsv"), atomically: true, encoding: .utf8)
        }
    }
}
