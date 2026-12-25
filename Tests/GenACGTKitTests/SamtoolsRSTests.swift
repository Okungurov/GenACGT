import Foundation
import Testing
@testable import GenACGTKit

// samtools-rs as GenACGT carries and runs it: which program each command gets, on, off, and in a copy without it.
@Suite("samtools-rs")
struct SamtoolsRSTests {
    /// A BundledResources folder with empty scripts for programs: the stock ones in bin, the port's in its own folder.
    struct Copy {
        let resources = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-rs-\(UUID().uuidString)/BundledResources", directoryHint: .isDirectory)

        init(_ stock: [String], port: [String]) throws {
            for path in stock.map({ "bin/\($0)" }) + port.map({ "samtools-rs/bin/\($0)" }) {
                let program = resources.appending(path: path)
                try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("#!/bin/sh\n".utf8).write(to: program)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            }
        }

        var port: SamtoolsRS.Port? { SamtoolsRS.Port(in: resources) }
        func remove() { try? FileManager.default.removeItem(at: resources.deletingLastPathComponent()) }

        func tools(on: Bool) throws -> ToolSet {
            let stock = BinaryCatalog.scan(resources)
            return try ToolSet.from(stock, environment: BinaryCatalog.environment(for: stock, base: ["PATH": "/usr/bin"]), carried: port, on: on).get()
        }
    }

    static let stock = ["samtools", "bcftools", "bwa-mem4", "minibwa"]

    /// The path of a program inside its copy (the scan writes the temporary folder as /private/var, the copy as /var).
    func place(_ program: URL?, in copy: Copy) -> String? {
        guard let parts = program?.path.components(separatedBy: copy.resources.path + "/"), parts.count == 2 else { return nil }
        return parts[1]
    }

    @Test func aCopyWithoutSamtoolsOrBcftoolsHasNoPort() throws {
        for (programs, carried) in [([], false), (["samtools"], false), (["bcftools", "minibwa"], false),
                                    (["samtools", "bcftools"], true), (["samtools", "bcftools", "minibwa"], true)] as [([String], Bool)] {
            let copy = try Copy(Self.stock, port: programs)
            defer { copy.remove() }
            #expect((copy.port != nil) == carried, "\(programs)")
            #expect((copy.port?.minibwa != nil) == (carried && programs.contains("minibwa")), "\(programs)")
            #expect(copy.port?.programs.count ?? 0 == (carried ? programs.count : 0))
        }
    }

    /// Every samtools and bcftools command goes to the port while it is on, with its accelerations; the stock programs run when it
    /// is off or not there. The catalog and PATH hold the stock programs alone, whatever the switch says.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func theSwitchAndTheCopySayWhoRuns(carried: Bool, on: Bool) throws {
        let copy = try Copy(Self.stock, port: carried ? ["samtools", "bcftools", "minibwa"] : [])
        defer { copy.remove() }
        let tools = try copy.tools(on: on)
        let folder = carried && on ? "samtools-rs/bin" : "bin"
        #expect(place(tools.samtools, in: copy) == "\(folder)/samtools")
        #expect(place(tools.bcftools, in: copy) == "\(folder)/bcftools")
        #expect(tools.port == (on ? copy.port : nil))
        #expect(tools.environment["SAMTOOLS_RS_ACCEL"] == (carried && on ? "all" : nil))
        #expect(place(tools.minibwa, in: copy) == "bin/minibwa")
        #expect(BinaryCatalog.scan(copy.resources).count == Self.stock.count)
        #expect(tools.environment["PATH"]?.contains(SamtoolsRS.folderName) == false)
    }

    /// The switches: on for a person who never touched them, then as set; the environment has the last word.
    @Test func theSwitches() throws {
        let name = "GenACGTTests-switches-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // What the person set, what the environment says, and the answer.
        let cases: [(kept: Bool?, said: String?, on: Bool)] = [(nil, nil, true), (nil, "0", false), (true, nil, true), (true, "0", false),
                                                               (false, nil, false), (false, "", false), (false, "1", true)]
        for (kept, said, on) in cases {
            for key in [SamtoolsRS.key, SamtoolsRS.minibwaKey] { defaults.set(kept, forKey: key) }
            let both = said.map { [SamtoolsRS.overrideKey: $0, SamtoolsRS.minibwaOverrideKey: $0] } ?? [:]
            #expect(SamtoolsRS.isOn(defaults: defaults, environment: both) == on, "\(String(describing: kept)), \(said ?? "-")")
            #expect(SamtoolsRS.minibwaIsOn(defaults: defaults, environment: both) == on, "\(String(describing: kept)), \(said ?? "-")")
        }
    }

    /// A gVCF's region is one `mpileup-call` with both commands' arguments while the port runs; without it, and for the
    /// whole-genome VCF, the two commands in a pipe.
    @Test func aRegionIsOneProcessOnlyForTheGVCF() throws {
        let copy = try Copy(Self.stock, port: ["samtools", "bcftools"])
        defer { copy.remove() }
        func region(_ genome: Pipelines.ExportOutput, on: Bool) throws -> [ToolCommand] {
            func file(_ name: String) -> URL { URL(fileURLWithPath: "/kit/\(name)") }
            return Pipelines.genomePiece(genome, region: "chr7:1-9000000", reference: file("ref.fa"), groups: file("groups.txt"), input: file("kit.cram"),
                                         ploidy: file("ploidy.txt"), samples: file("samples.txt"), piece: file("7.vcf.gz"),
                                         tools: try copy.tools(on: on)).commands
        }
        let reading = "-f /kit/ref.fa -r chr7:1-9000000 -G /kit/groups.txt -q 20 -Q 20 -d 500 -a FORMAT/AD,FORMAT/DP -Ou /kit/kit.cram"
        let writing = "--ploidy-file /kit/ploidy.txt -S /kit/samples.txt -Oz -o /kit/7.vcf.gz"
        let gvcf = "-m --gvcf 1,4,10 \(writing)", vcf = "-m -v \(writing)"
        for (genome, on, lines) in [(.genomeGVCF, true, ["mpileup-call \(reading) -- \(gvcf)"]),
                                    (.genomeGVCF, false, ["mpileup \(reading)", "call \(gvcf)"]),
                                    (.genomeVCF, true, ["mpileup \(reading)", "call \(vcf)"]),
                                    (.genomeVCF, false, ["mpileup \(reading)", "call \(vcf)"])] as [(Pipelines.ExportOutput, Bool, [String])] {
            let commands = try region(genome, on: on)
            #expect(commands.map { $0.arguments.joined(separator: " ") } == lines, "\(genome), \(on)")
            #expect(commands.allSatisfy { place($0.executable, in: copy) == (on ? "samtools-rs/bin/bcftools" : "bin/bcftools") })
            #expect(PieceTimes.label(CommandChain(commands), index: 0) == "chr7:1-9000000")
        }
    }

    /// One command's own variable takes the run's place for that command alone, and is part of the line the log shows.
    @Test func aCommandsOwnVariable() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-variable-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = URL(fileURLWithPath: "/bin/sh"), print = ["-c", "echo $MODE $RUN"]
        let first = folder.appending(path: "first"), second = folder.appending(path: "second")
        let own = ToolCommand(shell, print, environment: ["MODE": "gpu"])
        let plan = PipelinePlan(kind: .prepare, title: "variables",
                                steps: [.run("own", own, stdout: first), .run("the run's", ToolCommand(shell, print), stdout: second)],
                                outputs: [], environment: ["MODE": "cpu", "RUN": "1"], workingDirectory: folder, logURL: folder.appending(path: "log"))
        #expect(await PipelineRunner(plan: plan).run() == .succeeded)
        #expect(try String(contentsOf: first, encoding: .utf8) == "gpu 1\n")
        #expect(try String(contentsOf: second, encoding: .utf8) == "cpu 1\n")
        #expect(own.display == "MODE=gpu sh -c 'echo $MODE $RUN'")
    }

    /// The mapping goes to the port's minibwa when it is there and its switch is on; the stock one keeps its name.
    @Test func whoMaps() throws {
        let copy = try Copy(Self.stock, port: ["samtools", "bcftools", "minibwa"])
        defer { copy.remove() }
        let port = copy.port?.minibwa
        for (minibwa, on, mapper) in [(port, true, "samtools-rs/bin/minibwa"), (port, false, "bin/minibwa"), (nil, true, "bin/minibwa")] as [(URL?, Bool, String)] {
            let tools = try copy.tools(on: true).with(minibwaRS: minibwa, on: on)
            #expect(place(tools.mapper, in: copy) == mapper)
            #expect(place(tools.minibwa, in: copy) == "bin/minibwa")
        }
    }

    /// A command the port lacks runs on the stock tool beside it (21 December 2026: the mtDNA haplogroup failed on
    /// `bcftools consensus`), every other command on the port, and a stock tool stays itself.
    @Test func missingCommandRunsOnStockTool() throws {
        let copy = try Copy(["samtools", "bcftools"], port: ["samtools", "bcftools"])
        defer { copy.remove() }
        let port = try #require(copy.port)
        let portB = port.bcftools, portS = port.samtools
        let stockB = copy.resources.appending(path: "bin/bcftools"), stockS = copy.resources.appending(path: "bin/samtools")
        #expect(SamtoolsRS.runnable(portB, ["consensus", "-f", "ref.fa"]) == portB, "0.2.0 has consensus")
        #expect(SamtoolsRS.runnable(portB, ["merge", "a.vcf.gz"]) == stockB)
        #expect(SamtoolsRS.runnable(portS, ["depth", "x.bam"]) == stockS)
        #expect(SamtoolsRS.runnable(portB, ["mpileup", "x.bam"]) == portB)
        #expect(SamtoolsRS.runnable(portS, ["markdup", "a", "b"]) == portS)
        #expect(SamtoolsRS.runnable(stockB, ["consensus"]) == stockB)
        #expect(SamtoolsRS.runnable(portS, ["view", "-q", "1", "-M", "-L", "y.bed", "x.bam", "chrY"]) == portS, "0.2.0 has -M -L")
        #expect(SamtoolsRS.runnable(portS, ["view", "-q", "1", "x.bam", "chrY"]) == portS)
        #expect(SamtoolsRS.runnable(portS, ["cat", "-o", "x.cram", "a.cram", "b.cram"]) == portS, "0.2.0 joins CRAM")
        #expect(SamtoolsRS.runnable(portS, ["cat", "-r", "chrY", "-o", "x.cram", "a.cram"]) == portS, "0.2.2 cuts a contig from a CRAM")
        #expect(SamtoolsRS.runnable(portS, ["cat", "-o", "x.bam", "a.bam", "b.bam"]) == portS)
        #expect(SamtoolsRS.runnable(portS, ["reheader", "--no-PG", "-i", "h.sam", "x.cram"]) == stockS, "0.2.3 has it for a BAM only")
        #expect(SamtoolsRS.runnable(portS, ["reheader", "--no-PG", "h.sam", "x.bam"]) == portS)
    }

    /// The CRAM's pieces are runs of whole contigs in header order, every contig once, of similar size.
    @Test func cramPiecesKeepTheHeadersOrder() {
        let lengths = [248, 242, 198, 190, 181, 171, 159, 145, 138, 134, 135, 133, 114, 107, 102, 90, 83, 80, 59, 64, 47, 51, 156, 57, 1, 2, 3]
        let groups = Pipelines.cramGroups(lengths, pieces: 8)
        #expect(groups.flatMap { $0 } == Array(lengths.indices))
        #expect(groups.count >= 6 && groups.count <= 12)
    }
}
