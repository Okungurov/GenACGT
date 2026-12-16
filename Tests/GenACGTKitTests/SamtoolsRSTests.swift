import Foundation
import Testing
@testable import GenACGTKit

// samtools-rs (experimental, off by default): the whole-genome gVCF's pieces as one `bcftools mpileup-call` process with
// the pipe's arguments, only when turned on, carried, and reading a BAM or a CRAM; the pipe as before otherwise.
@Suite("samtools-rs (experimental)")
struct SamtoolsRSTests {
    let bcftools = URL(fileURLWithPath: "/app/BundledResources/bin/bcftools")
    let rs = URL(fileURLWithPath: "/app/BundledResources/samtools-rs/bin/bcftools")
    let work = URL(fileURLWithPath: "/tmp/work", isDirectory: true)

    func tools(carried: Bool, on: Bool) -> ToolSet {
        let u = URL(fileURLWithPath: "/x")
        return ToolSet(samtools: u, bcftools: bcftools, bwa: u, environment: [:], samtoolsRS: carried ? rs : nil, useSamtoolsRS: on)
    }

    /// The gVCF's piece for `input` as the export makes it.
    func piece(_ tools: ToolSet, input: String, _ genome: Pipelines.ExportOutput = .genomeGVCF) -> (chain: CommandChain, note: String?) {
        let fused = SamtoolsRS.gvcfTool(genome, tools: tools, input: URL(fileURLWithPath: input))
        let chain = Pipelines.genomePiece(genome, region: "chr20:1-20000000", reference: URL(fileURLWithPath: "/ref/hs37d5.fa"),
                                          groups: work.appending(path: "readgroups_gvcf.txt"), input: URL(fileURLWithPath: input),
                                          ploidy: work.appending(path: "ploidy.txt"), samples: work.appending(path: "samples.txt"),
                                          piece: work.appending(path: "gvcf_0000.vcf.gz"), tools: tools, samtoolsRS: fused.tool)
        return (chain, fused.note)
    }

    /// The pipe the export has always run, argument by argument.
    func pipe(input: String) -> CommandChain {
        CommandChain([
            ToolCommand(bcftools, ["mpileup", "-f", "/ref/hs37d5.fa", "-r", "chr20:1-20000000", "-G", "/tmp/work/readgroups_gvcf.txt",
                                   "-q", "20", "-Q", "20", "-d", "500", "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input]),
            ToolCommand(bcftools, ["call", "-m", "--gvcf", "1,4,10", "--ploidy-file", "/tmp/work/ploidy.txt", "-S", "/tmp/work/samples.txt",
                                   "-Oz", "-o", "/tmp/work/gvcf_0000.vcf.gz"]),
        ])
    }

    @Test func offTheGVCFPieceIsThePipeAsBefore() {
        for carried in [false, true] {
            let made = piece(tools(carried: carried, on: false), input: "/kit/HG002.bam")
            #expect(made.chain == pipe(input: "/kit/HG002.bam"))
            #expect(made.note == nil)
        }
        // The whole-genome VCF (variants only) keeps the pipe even when it is on: samtools-rs is for the gVCF.
        let vcf = piece(tools(carried: true, on: true), input: "/kit/HG002.bam", .genomeVCF)
        var variants = pipe(input: "/kit/HG002.bam")
        variants.commands[1].arguments = ["call", "-m", "-v"] + variants.commands[1].arguments.dropFirst(4)
        #expect(vcf.chain == variants && vcf.note == nil)
    }

    @Test func onWithABAMEachPieceIsOneSamtoolsRSProcess() throws {
        let made = piece(tools(carried: true, on: true), input: "/kit/HG002.bam")
        let stock = pipe(input: "/kit/HG002.bam")
        let command = try #require(made.chain.commands.first)
        #expect(made.chain.commands.count == 1 && made.chain.stdout == nil)
        #expect(command.executable == rs)
        // mpileup's arguments, "--", call's: the same as the pipe's, without the subcommands.
        #expect(command.arguments == ["mpileup-call"] + stock.commands[0].arguments.dropFirst() + ["--"] + stock.commands[1].arguments.dropFirst())
        #expect(command.environment == ["SAMTOOLS_RS_ACCEL": "all"])
        #expect(command.display.hasPrefix("SAMTOOLS_RS_ACCEL=all bcftools mpileup-call -f /ref/hs37d5.fa -r chr20:1-20000000 "))
        #expect(made.note?.contains("samtools-rs") == true)
        // The piece's label in the run's times is still its region.
        #expect(PieceTimes.label(made.chain, index: 0) == "chr20:1-20000000")
    }

    @Test func onWithACRAMEachPieceIsOneSamtoolsRSProcessToo() throws {
        let made = piece(tools(carried: true, on: true), input: "/kit/HG002.cram")
        let stock = pipe(input: "/kit/HG002.cram")
        let command = try #require(made.chain.commands.first)
        #expect(made.chain.commands.count == 1 && command.executable == rs)
        // The reference the CRAM is read with is mpileup's -f, as in the pipe.
        #expect(command.arguments == ["mpileup-call"] + stock.commands[0].arguments.dropFirst() + ["--"] + stock.commands[1].arguments.dropFirst())
        #expect(made.note?.contains("samtools-rs") == true)
    }

    @Test func anotherInputOrNoSamtoolsRSKeepsThePipe() {
        let sam = piece(tools(carried: true, on: true), input: "/kit/HG002.sam")
        #expect(sam.chain == pipe(input: "/kit/HG002.sam"))
        #expect(sam.note?.contains("only a BAM or a CRAM") == true)
        let missing = piece(tools(carried: false, on: true), input: "/kit/HG002.bam")
        #expect(missing.chain == pipe(input: "/kit/HG002.bam"))
        #expect(missing.note?.contains("does not carry it") == true)
    }

    @Test func offUnlessTurnedOnOrOverridden() throws {
        let name = "GenACGTTests-samtools-rs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!SamtoolsRS.isOn(defaults: defaults, environment: [:]))
        #expect(SamtoolsRS.isOn(defaults: defaults, environment: [SamtoolsRS.overrideKey: "1"]))
        defaults.set(true, forKey: SamtoolsRS.key)
        #expect(SamtoolsRS.isOn(defaults: defaults, environment: [:]))
        #expect(!SamtoolsRS.isOn(defaults: defaults, environment: [SamtoolsRS.overrideKey: "0"]))
    }

    /// Its own folder: found there, and never taken for the stock samtools and bcftools of the same names or put on their PATH.
    @Test func itsFolderIsApartFromTheStockTools() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        for path in ["bin/samtools", "bin/bcftools", "bin/bwa", "samtools-rs/bin/samtools", "samtools-rs/bin/bcftools"] {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\necho \(path)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let scanned = BinaryCatalog.scan(folder)
        #expect(scanned.count == 3 && !scanned.contains { $0.url.path.contains("/samtools-rs/") })
        #expect(BinaryCatalog.environment(for: scanned, base: ["PATH": "/usr/bin"])["PATH"]?.contains("samtools-rs") == false)
        let found = try #require(SamtoolsRS.bcftools(in: folder))
        #expect(found.path.hasSuffix("/samtools-rs/bin/bcftools"))
        let set = try ToolSet.from(scanned, environment: [:], samtoolsRS: found, useSamtoolsRS: true).get()
        #expect(set.bcftools.path.hasSuffix("/bin/bcftools") && !set.bcftools.path.contains("samtools-rs") && set.samtoolsRS == found)
        #expect(SamtoolsRS.bcftools(in: folder.appending(path: "bin")) == nil)
    }

    /// A command's own variables reach its process over the run's.
    @Test func aCommandsEnvironmentGoesOverTheRuns() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appending(path: "env.txt")
        let plan = PipelinePlan(kind: .prepare, title: "env", steps: [
            .run("env", ToolCommand(URL(fileURLWithPath: "/usr/bin/env"), [], environment: ["B": "command"]), stdout: out),
        ], outputs: [], environment: ["A": "run", "B": "run"], workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
        #expect(await PipelineRunner(plan: plan).run() == .succeeded)
        let lines = Set(try String(contentsOf: out, encoding: .utf8).split(separator: "\n").map(String.init))
        #expect(lines.contains("A=run") && lines.contains("B=command") && !lines.contains("B=run"))
    }
}
