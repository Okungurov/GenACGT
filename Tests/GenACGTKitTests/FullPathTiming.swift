import Foundation
import Testing
@testable import GenACGTKit

// The whole main path timed on one real kit, step by step, as Build BAM and Export start it (docs/measurements/runs.csv):
//   3. FASTQ -> GRCh38 (minibwa)            1. a BAM -> FASTQ (the GRCh38 BAM just made, in parts)
//   gVCF + 23andMe v5, GEDmatch, panel VCF   2. a lab's CRAM -> FASTQ (FULL_TIMING_CRAM, with its reference)
//   T2T candidates (minibwa) -> bwa mem on them -> Y and MT cut for YFull
// Each line of times.tsv is written as its step ends, so a cut-off night keeps what was timed. Big files go at the end.
//   FULL_TIMING_R1=… FULL_TIMING_R2=… [FULL_TIMING_CRAM=… FULL_TIMING_CRAM_REF=…] tools/test.sh --filter FullPathTiming
@Suite("Full path timing", .serialized, .enabled(if: ProcessInfo.processInfo.environment["FULL_TIMING_R1"] != nil))
struct FullPathTiming {
    let env = ProcessInfo.processInfo.environment

    @Test func wholePath() async throws {
        let v = HG002ExportValidation()
        let tools = try v.toolSet()
        let out = v.scratch.appending(path: "full-timing", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let times = out.appending(path: "times.tsv")
        try "step\tseconds\tresult\n".write(to: times, atomically: true, encoding: .utf8)
        let profile = HardwareProfile.current()
        let plan = ResourcePlanner.plan(profile: profile)
        let kit = KitIdentity(lab: "Sequencing", kitID: "SQWN0001")
        let grch38 = ReferenceGuardian.inspect(fasta: v.genomes.appending(path: "GRCh38.d1.vd1.fa"))
        let t2t = ReferenceGuardian.inspect(fasta: v.genomes.appending(path: "chm13v2.0.fa"))
        func folders(_ name: String) -> RunFolders { RunFolders(results: out.appending(path: name, directoryHint: .isDirectory), scratch: v.scratch) }
        func alignPlan(_ reference: ReferenceStatus, _ engine: AlignerEngine) -> ResourcePlan {
            let fasta = UInt64(InputScanner.size(reference.fasta))
            return ResourcePlanner.alignmentPlan(profile: profile, indexBytes: engine == .minibwa ? fasta * 3 : reference.bwaIndexBytes)
        }
        @discardableResult
        func timed(_ step: String, _ run: PipelinePlan) async -> [ProducedArtifact] {
            let start = Date.now
            let outcome = await PipelineRunner(plan: run).run()
            let seconds = Int(Date.now.timeIntervalSince(start))
            let line = "\(step)\t\(seconds)\t\(outcome == .succeeded ? "ok" : "\(outcome) \(run.logURL.path)")\n"
            if let handle = try? FileHandle(forWritingTo: times) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
            #expect(outcome == .succeeded, "\(step): \(run.logURL.path)")
            return ProducedArtifact.read(log: run.logURL)
        }

        // 3. The lab's FASTQ -> GRCh38 with minibwa.
        let reads = [URL(fileURLWithPath: env["FULL_TIMING_R1"]!), URL(fileURLWithPath: env["FULL_TIMING_R2"]!)]
        let lane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: reads, name: "lab FASTQ", size: reads.map(InputScanner.size).reduce(0, +)), forensics: nil)
        var build = Pipelines.AlignRequest(source: .fastq([lane]), reference: grch38, engine: .minibwa, markDuplicates: true, stage: .bam37,
                                           assembly: "GRCh38", kit: kit)
        build.sortBesideAligner = profile.sortsBesideAligner
        let bam = try #require(await timed("FASTQ -> GRCh38 BAM (minibwa)", Pipelines.align(build, folders: folders("grch38"), plan: alignPlan(grch38, .minibwa), sortPlan: plan, tools: tools)).first).url

        // The gVCF and the chip files read from it.
        _ = try await timedExport(v, bam: bam, reference: grch38, tools: tools, plan: plan, folder: out.appending(path: "export"), times: times)

        // YFull: minibwa's candidates on T2T, bwa mem on them, the Y and MT cut.
        let picked = try #require(await timed("T2T candidates (minibwa, every read)", Pipelines.extractCandidates(source: .fastq([lane]), t2t: t2t, kit: kit, coverage: 30,
                                                                                                          folders: folders("candidates"), plan: alignPlan(t2t, .minibwa), tools: tools)).first)
        let hgLane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: [picked.url, URL(fileURLWithPath: picked.companions[0])], name: "FASTQ-hg",
                                                      size: InputScanner.size(picked.url)), forensics: nil)
        let t2tBAM = try #require(await timed("Candidates -> T2T BAM (bwa mem)", Pipelines.align(.init(source: .fastq([hgLane]), reference: t2t, engine: .bwaMem, markDuplicates: true,
                                                                                                    stage: .bamT2T, assembly: "T2T-hg", kit: kit),
                                                                                              folders: folders("t2t"), plan: alignPlan(t2t, .bwaMem), sortPlan: plan, tools: tools)).first).url
        let t2tHeader = SAMHeaderParser.forensics(header: try v.run(tools.samtools, ["view", "-H", t2tBAM.path], tools.environment))
        await timed("Y and MT cut for YFull", Pipelines.yfullCut(t2tBAM, contigs: t2tHeader.contigs, assembly: "T2T-hg", reference: t2t.fasta, kit: kit, coverage: 30,
                                                                folders: folders("yfull"), plan: plan, tools: tools))

        // 1. A BAM -> FASTQ (in parts, as Make FASTQ does on this Mac).
        let parts = min(6, max(4, profile.totalCores / 3))
        await timed("BAM -> FASTQ (\(parts) parts)", Pipelines.bamToFASTQ(bam, size: InputScanner.size(bam), reference: nil, card: KitCard(), kit: kit, coverage: 30,
                                                                    folders: folders("fromBAM"), plan: plan, tools: tools, parts: parts))
        try? FileManager.default.removeItem(at: out.appending(path: "fromBAM"))

        // 2. A lab's CRAM -> FASTQ, read with its reference.
        if let cramPath = env["FULL_TIMING_CRAM"], let refPath = env["FULL_TIMING_CRAM_REF"] {
            let cram = URL(fileURLWithPath: cramPath)
            await timed("CRAM -> FASTQ (\(parts) parts, \(cram.lastPathComponent))", Pipelines.bamToFASTQ(cram, size: InputScanner.size(cram), reference: URL(fileURLWithPath: refPath),
                                                                                                         card: KitCard(), kit: KitIdentity(lab: "Lab", kitID: "CRAM"), coverage: nil,
                                                                                                         folders: folders("fromCRAM"), plan: plan, tools: tools, parts: parts))
            try? FileManager.default.removeItem(at: out.appending(path: "fromCRAM"))
        }
        // The big files go; times, logs, and the small outputs stay.
        for name in ["grch38", "candidates", "t2t"] { try? FileManager.default.removeItem(at: out.appending(path: name)) }
        if let gvcf = try? FileManager.default.contentsOfDirectory(at: out.appending(path: "export/GenACGT-Microarray"), includingPropertiesForKeys: nil) {
            for file in gvcf where file.lastPathComponent.contains(".g.vcf.gz") { try? FileManager.default.removeItem(at: file) }
        }
    }

    func timedExport(_ v: HG002ExportValidation, bam: URL, reference: ReferenceStatus, tools: ToolSet, plan: ResourcePlan, folder: URL, times: URL) async throws -> URL {
        let start = Date.now
        let table = try await v.export(bam, reference: reference, outputs: [.twentyThreeAndMeV5, .gedmatch, .panelVCF, .genomeGVCF], only: nil,
                                       folder: folder, tools: tools, plan: plan)
        let line = "gVCF + 23andMe, GEDmatch, panel VCF\t\(Int(Date.now.timeIntervalSince(start)))\tok\n"
        if let handle = try? FileHandle(forWritingTo: times) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
        return table
    }
}
