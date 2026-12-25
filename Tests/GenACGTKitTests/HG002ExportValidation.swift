import Foundation
import Testing
@testable import GenACGTKit

// The main path, measured on real reads (docs/VALIDATION.md): HG002 (GIAB) aligned by GenACGT's own pipeline with minibwa
// to GRCh38 (the GDC's GRCh38.d1.vd1), then exported as 23andMe v5 the way the Export sheet does it (the GRCh37 panel read
// through UCSC hg19ToHg38, the file on GRCh37 positions), twice: from the reads, and from the gVCF the same run makes.
// - chr20: chromosome 20's reads at 30x; compared with GIAB's GRCh37 truth by tools/validate/compare_chip.py.
// - xymt: the read pairs a whole-genome GRCh37 build put on X, Y, and MT; also exported from that GRCh37 build directly,
//   and each file's Y and mtDNA haplogroups read as a chip's are (`ChipTest.read`), into haplogroups.json.
// Off unless HG002_EXPORT=1: it reads gigabytes and needs GRCh38's minibwa index and hs37d5.chr.fa.
//   HG002_EXPORT=1 tools/test.sh --filter HG002ExportValidation
@Suite("HG002 export validation", .serialized, .enabled(if: ProcessInfo.processInfo.environment["HG002_EXPORT"] == "1"))
struct HG002ExportValidation {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var data: URL { home.appending(path: "GenomeData/WGS/validation/HG002", directoryHint: .isDirectory) }
    var genomes: URL { home.appending(path: "GenomeData/WGS/ref/genomes", directoryHint: .isDirectory) }
    var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    var resources: URL { repo.appending(path: "BundledResources", directoryHint: .isDirectory) }
    /// The checks' own work folder, not the app's Temp: a run's log left there is taken into the kits database at launch.
    var scratch: URL { home.appending(path: "GenomeData/WGS/validation/work", directoryHint: .isDirectory) }

    @Test(arguments: ["chr20", "xymt"])
    func exportFromGRCh38(_ part: String) async throws {
        let tools = try toolSet()
        let reference = ReferenceGuardian.inspect(fasta: genomes.appending(path: "GRCh38.d1.vd1.fa"))
        let out = data.appending(path: "export-\(part)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: out)
        let plan = ResourcePlanner.plan(profile: HardwareProfile.current())
        let kit = KitIdentity(lab: "GIAB", kitID: "HG002")
        let reads = part == "chr20"
            ? [data.appending(path: "reads_R1.fq.gz"), data.appending(path: "reads_R2.fq.gz")]
            : [data.appending(path: "xymt/R1.fq.gz"), data.appending(path: "xymt/R2.fq.gz")]
        let lane = FASTQLane(input: SequencingInput(kind: .fastqPair, files: reads, name: "HG002 \(part)",
                                                    size: reads.map(InputScanner.size).reduce(0, +)), forensics: nil)
        let folders = RunFolders(results: out.appending(path: "build", directoryHint: .isDirectory), scratch: scratch)
        let align = Pipelines.align(.init(source: .fastq([lane]), reference: reference, engine: .minibwa, markDuplicates: true,
                                          stage: .bam37, assembly: "GRCh38", kit: kit), folders: folders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: align).run() == .succeeded, "log: \(align.logURL.path)")
        let bam = try #require(ProducedArtifact.read(log: align.logURL).first).url

        var tables: [String: URL] = [:]
        for way in ["reads", "gvcf"] {
            let outputs: [Pipelines.ExportOutput] = way == "reads" ? [.twentyThreeAndMeV5] : [.twentyThreeAndMeV5, .genomeGVCF]
            tables[way] = try await export(bam, reference: reference, outputs: outputs, only: part == "xymt" ? ["X", "Y", "MT"] : nil,
                                           folder: out.appending(path: way, directoryHint: .isDirectory), tools: tools, plan: plan)
        }
        if part == "xymt" {
            // The same pairs as a GRCh37 build has them: that whole-genome build read directly at the chip's X, Y, MT.
            let bam37 = URL(fileURLWithPath: "/Volumes/External/validation/HG002-wgs/minibwa/final.bam")
            let reference37 = ReferenceGuardian.inspect(fasta: genomes.appending(path: "hs37d5.chr.fa"))
            tables["grch37"] = try await export(bam37, reference: reference37, outputs: [.twentyThreeAndMeV5], only: ["X", "Y", "MT"],
                                                folder: out.appending(path: "grch37", directoryHint: .isDirectory), tools: tools, plan: plan)
        }
        // Each file as a chip: its haplogroups, as GenACGT reads a 23andMe file.
        var haplogroups: [String: [String: String]] = [:]
        for (way, table) in tables {
            let file = ChipTest.File(path: table.path, lab: "23andMe", build: "GRCh37", isVCF: false)
            let summary = try #require(ChipTest.read(file, data: resources.appending(path: "haplogroups")))
            haplogroups[way] = ["y": summary.y.map { "\($0)" } ?? "none", "mt": summary.mt.map { "\($0)" } ?? "none",
                                "sex": summary.sex?.rawValue ?? "?", "called": "\(summary.called) of \(summary.snps)"]
        }
        let json = try JSONSerialization.data(withJSONObject: haplogroups, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: out.appending(path: "haplogroups.json"))
        try tables.map { "\($0.key)\t\($0.value.path)" }.sorted().joined(separator: "\n").appending("\n")
            .write(to: out.appending(path: "tables.tsv"), atomically: true, encoding: .utf8)
    }

    func export(_ bam: URL, reference: ReferenceStatus, outputs: [Pipelines.ExportOutput], only: Set<String>?, folder: URL,
                tools: ToolSet, plan: ResourcePlan, gvcf: URL? = nil, template: URL? = nil, scratch: URL? = nil) async throws -> URL {
        let entry = PanelLibrary.Entry(url: template ?? resources.appending(path: "manifests/23andMe_v5_GRCh37.tsv.gz"), title: "23andMe v5 GRCh37", isBuiltIn: true)
        var panel = try #require(PanelLibrary.load(entry))
        if let only { panel.snps = panel.snps.filter { only.contains($0.chrom) } }
        let forensics = SAMHeaderParser.forensics(header: try run(tools.samtools, ["view", "-H", bam.path], tools.environment))
        let build = forensics.identity.build
        let chain = build == .grch38 ? ChainFile.load(resources.appending(path: "liftover/hg19ToHg38.over.chain.gz")) : nil
        let lifted = try #require(panel.manifest(for: build, chain: chain))
        var request = Pipelines.ExportRequest(bam: bam, contigs: forensics.contigs, build: build, reference: reference,
                                              manifest: lifted.manifest, manifestName: entry.title, outputs: outputs,
                                              sex: .male, kit: KitIdentity(lab: "GIAB", kitID: "HG002"), coverage: nil)
        request.gvcf = gvcf
        let folders = RunFolders(results: folder, scratch: scratch ?? self.scratch)
        let export = Pipelines.export(request, folders: folders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: export).run() == .succeeded, "log: \(export.logURL.path)")
        return Pipelines.exportOutput(request, .twentyThreeAndMeV5, folders: folders)
    }

    /// The bundled tools, samtools-rs in place of samtools and bcftools unless told otherwise.
    func toolSet(port: Bool = SamtoolsRS.isOn()) throws -> ToolSet {
        let catalog = BinaryCatalog.scan(resources)
        return try ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog), carried: SamtoolsRS.Port(in: resources), on: port).get()
    }

    func run(_ tool: URL, _ args: [String], _ environment: [String: String]) throws -> String {
        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

// Time of the exports on a real kit (docs/measurements/runs.csv): EXPORT_TIME_BAM=<a GRCh38 BAM on GRCh38.d1.vd1>.
// The chip's three files from the reads; the gVCF with them (the genome read once); the three again from that gVCF.
@Suite("Export timing", .serialized, .enabled(if: ProcessInfo.processInfo.environment["EXPORT_TIME_BAM"] != nil))
struct ExportTiming {
    @Test func threeWays() async throws {
        let v = HG002ExportValidation()
        let bam = URL(fileURLWithPath: ProcessInfo.processInfo.environment["EXPORT_TIME_BAM"]!)
        let tools = try v.toolSet()
        let reference = ReferenceGuardian.inspect(fasta: v.genomes.appending(path: "GRCh38.d1.vd1.fa"))
        let plan = ResourcePlanner.plan(profile: HardwareProfile.current())
        let out = v.scratch.appending(path: "export-timing", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: out)
        let chip: [Pipelines.ExportOutput] = [.twentyThreeAndMeV5, .gedmatch, .panelVCF]
        var lines: [String] = []
        for (name, outputs, gvcf) in [("reads", chip, nil as URL?), ("gvcf", chip + [.genomeGVCF], nil),
                                      ("fromgvcf", chip, out.appending(path: "gvcf/GenACGT-Microarray/x"))] {
            var base = gvcf
            if gvcf != nil {
                base = try FileManager.default.contentsOfDirectory(at: out.appending(path: "gvcf/GenACGT-Microarray"), includingPropertiesForKeys: nil)
                    .first { $0.path.hasSuffix(".genome.g.vcf.gz") }
            }
            let start = Date.now
            _ = try await v.export(bam, reference: reference, outputs: outputs, only: nil, folder: out.appending(path: name, directoryHint: .isDirectory),
                                   tools: tools, plan: plan, gvcf: base)
            lines.append("\(name)\t\(Int(Date.now.timeIntervalSince(start))) s")
        }
        try lines.joined(separator: "\n").appending("\n").write(to: out.appending(path: "times.tsv"), atomically: true, encoding: .utf8)
    }
}

// The chip files two templates give from one build (docs/VALIDATION.md): the same SNPs must read the same.
//   TEMPLATE_BAM=<bam> TEMPLATE_REF=<its fasta> TEMPLATES=<a.tsv.gz>,<b.tsv.gz> TEMPLATE_OUT=<folder> tools/test.sh --filter ExportTemplates
@Suite("Export templates", .serialized, .enabled(if: ProcessInfo.processInfo.environment["TEMPLATE_BAM"] != nil))
struct ExportTemplates {
    @Test func sameSNPsReadTheSame() async throws {
        let env = ProcessInfo.processInfo.environment, v = HG002ExportValidation()
        let out = URL(fileURLWithPath: try #require(env["TEMPLATE_OUT"]), isDirectory: true)
        let reference = ReferenceGuardian.inspect(fasta: URL(fileURLWithPath: try #require(env["TEMPLATE_REF"])))
        var tables: [[String: String]] = []
        for (i, path) in try #require(env["TEMPLATES"]).split(separator: ",").enumerated() {
            let folder = out.appending(path: "\(i)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = try await v.export(URL(fileURLWithPath: env["TEMPLATE_BAM"]!), reference: reference, outputs: [.twentyThreeAndMeV5, .gedmatch], only: nil,
                                          folder: folder, tools: try v.toolSet(), plan: ResourcePlanner.plan(profile: HardwareProfile.current()),
                                          template: URL(fileURLWithPath: String(path)), scratch: out)
            var rows: [String: String] = [:]
            for line in try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let f = line.split(separator: "\t")
                if f.count >= 4 { rows["\(f[1]):\(f[2])"] = String(f[3]) }
            }
            print("TEMPLATE", i, rows.count, "positions,", rows.values.count { $0.contains("-") }, "without a call")
            tables.append(rows)
        }
        let both = Set(tables[0].keys).intersection(tables[1].keys)
        let differ = both.filter { tables[0][$0] != tables[1][$0] }
        print("TEMPLATE", both.count, "positions in both,", differ.count, "read otherwise:", differ.sorted().prefix(10).map { "\($0) \(tables[0][$0]!)/\(tables[1][$0]!)" })
        #expect(differ.isEmpty)
    }
}
