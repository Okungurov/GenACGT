import Foundation
import Testing
@testable import GenACGTKit

/// A lab BAM read once into parts, each part's pairs through a pipe into its own aligner, one after another (21 December 2026; `bins pairs`
/// in place of `collate | fastq` since the 24th), gives the records the unpacked FASTQ of the parts gives, byte for byte.
@Suite("Parts streamed one after another", .serialized)
struct StreamPartsTests {
    private static func tools() -> ToolSet? {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let catalog = BinaryCatalog.scan(repo.appending(path: "BundledResources", directoryHint: .isDirectory))
        return try? ToolSet.from(catalog, environment: BinaryCatalog.environment(for: catalog)).get()
    }

    private func run(_ tool: URL, _ args: [String], environment: [String: String]) throws -> String {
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

    @Test func sameRecordsAsThePartsOnDisk() async throws {
        guard let tools = Self.tools(), tools.bins != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-stream-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { if ProcessInfo.processInfo.environment["GENACGT_KEEP_TEST"] == nil { try? FileManager.default.removeItem(at: folder) } }
        let genome = try SyntheticGenome.write(to: folder, sex: .male)
        let scratch = folder.appending(path: "scratch", directoryHint: .isDirectory)
        let profile = HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0, physicalMemory: 16 << 30)
        let plan = ResourcePlanner.plan(profile: profile)
        let kit = KitIdentity(lab: "Nebula Genomics", kitID: "NG00000001")
        let reference = ReferenceGuardian.inspect(fasta: genome.reference)
        let input = try #require(InputScanner.scan(folder.appending(path: "reads")).first)
        let lane = FASTQLane(input: input, forensics: nil)

        // The lab's BAM: the FASTQ aligned once.
        let labFolders = RunFolders(results: folder.appending(path: "lab", directoryHint: .isDirectory), scratch: scratch)
        let lab = Pipelines.align(.init(source: .fastq([lane]), reference: reference, engine: .bwaMem, markDuplicates: true,
                                        stage: .bam37, assembly: "GRCh37", kit: kit), folders: labFolders, plan: plan, tools: tools)
        #expect(await PipelineRunner(plan: lab).run() == .succeeded, "log: \(lab.logURL.path)")
        let labBAM = try #require(ProducedArtifact.read(log: lab.logURL).first).url

        // Records without the header (its @PG lines name the run's paths), each record's tags in sorted order: the parts on disk
        // merge with -c -p, which writes RG again after fixmate's MQ, MC, ms; the streamed parts keep the aligner's place for it.
        func records(_ bam: URL) throws -> String {
            try run(tools.samtools, ["view", bam.path], environment: tools.environment)
                .split(separator: "\n", omittingEmptySubsequences: false).map { line in
                    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                    guard fields.count > 11 else { return String(line) }
                    return (fields[..<11] + fields[11...].sorted()).joined(separator: "\t")
                }.joined(separator: "\n")
        }
        func realign(_ source: URL, streamed: Bool, _ name: String) async throws -> (URL, PipelinePlan) {
            var request = Pipelines.AlignRequest(source: .bam(source, size: InputScanner.size(source)), reference: reference, engine: .bwaMem,
                                                 markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: kit)
            request.unpackParts = 4
            request.streamsParts = streamed
            let realigned = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory), scratch: scratch),
                                            plan: plan, tools: tools)
            #expect(await PipelineRunner(plan: realigned).run() == .succeeded, "\(name) log: \(realigned.logURL.path)")
            return (try #require(ProducedArtifact.read(log: realigned.logURL).first).url, realigned)
        }

        let (onDisk, _) = try await realign(labBAM, streamed: false, "parts-on-disk")
        let (streamed, streamedPlan) = try await realign(labBAM, streamed: true, "parts-streamed")
        #expect(streamedPlan.steps.contains { $0.title.hasPrefix("Align ") && $0.title.contains("one after another") })
        #expect((try? String(contentsOf: streamedPlan.logURL, encoding: .utf8))?.contains("no pair was split between the parts") == true)
        let expected = try records(onDisk)
        #expect(!expected.isEmpty)
        #expect(try records(streamed) == expected, "streamed \(streamed.path) against on disk \(onDisk.path)")

        // Mate fields that disagree: every read 1 says its mate is at 1, so its pair falls in two parts. The split pairs follow the
        // last part's reads into its aligner through the rejoin FIFO; the same reads come out as from the parts on disk.
        let sam = try run(tools.samtools, ["view", "-h", labBAM.path], environment: tools.environment)
        let edited = sam.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 8, !line.hasPrefix("@"), let flag = Int(fields[1]), flag & 0x40 != 0, fields[7] != "0" else { return String(line) }
            fields[7] = "1"
            return fields.joined(separator: "\t")
        }.joined(separator: "\n")
        let brokenSAM = folder.appending(path: "broken-mates.sam"), broken = folder.appending(path: "broken-mates.bam")
        try edited.write(to: brokenSAM, atomically: true, encoding: .utf8)
        _ = try run(tools.samtools, ["view", "-b", "-o", broken.path, brokenSAM.path], environment: tools.environment)
        let (brokenOnDisk, _) = try await realign(broken, streamed: false, "broken-on-disk")
        let (brokenStreamed, brokenPlan) = try await realign(broken, streamed: true, "broken-streamed")
        #expect((try? String(contentsOf: brokenPlan.logURL, encoding: .utf8))?.contains("were split between the parts") == true)
        #expect(try records(brokenStreamed) == records(brokenOnDisk), "split pairs rejoined in the last part")
    }

    /// `bins parts --files` and `bins pairs` give the FASTQ and the lone reads that `collate -n N | fastq -n -F 0x900` give, byte for byte: reads
    /// of odd and tiny lengths, N and the other letters, no qualities, a lone mate, a read twice, reads that are no part of a pair, long names.
    @Test func pairsAsCollateAndFastq() throws {
        guard let tools = Self.tools(), let bins = tools.bins else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-pairs-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        struct Dice: RandomNumberGenerator {
            var state: UInt64 = 24_12_2026
            mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
        }
        var dice = Dice(), rows: [String] = []
        for i in 0..<20_000 {
            let place = Int.random(in: 1...99_000_000, using: &dice), mate = place + Int.random(in: 0...500, using: &dice)
            let name = i % 997 == 0 ? String(repeating: "n", count: 1 + i % 199) + "\(i)" : "A00\(i % 9):12:H7:1:\(Int.random(in: 0...9999, using: &dice)):\(i)"
            for first in [true, false] where first || i % 301 != 5 {
                let length = [150, 151, 149, 148, 100, 1, 2, 3, 4, 5, 36].randomElement(using: &dice)!
                let letters = Array(i % 7 == 0 ? "ACGTN" : i % 11 == 0 ? "ACGTRYKMSWBDHVN" : "ACGT")
                let bases = String((0..<length).map { _ in letters.randomElement(using: &dice)! })
                let qualities = i % 53 == 1 ? "*" : String((0..<length).map { _ in Array("#-8FI").randomElement(using: &dice)! })
                let flag = i % 401 == 7 ? (first ? 0 : 0xC1) : 1 | (first ? 0x40 : 0x80) | (Bool.random(using: &dice) ? 0x10 : 0)
                func row(_ flag: Int) -> String {
                    "\(name)\t\(flag)\tchr1\t\(first ? place : mate)\t60\t\(length)M\t=\t\(first ? mate : place)\t0\t\(bases)\t\(qualities)\tNM:i:\(i % 5)"
                }
                rows.append(row(flag))
                if i % 503 == 9 { rows.append(row(flag | 0x800)) }
                if i % 50 == 3 { rows.append(row(flag | 0x100)) }
                if i % 613 == 2 { rows.append(row(flag)) }
            }
        }
        rows.shuffle(using: &dice)
        let sam = folder.appending(path: "odd.sam")
        try ("@HD\tVN:1.6\tSO:unsorted\n@SQ\tSN:chr1\tLN:100000000\n" + rows.joined(separator: "\n") + "\n").write(to: sam, atomically: true, encoding: .utf8)
        let script = """
        set -e -o pipefail; cd '\(folder.path)'; S='\(tools.samtools.path)'; B='\(bins.path)'
        for level in 0 1; do
          "$S" view -b -u -o odd.bam odd.sam; [[ $level == 1 ]] && "$S" view -b -1 -o odd.bam odd.sam
          "$B" parts --edges 0,17,60,100 --files 7 --threads 3 p1 p2 p3 < odd.bam 2> /dev/null
          "$B" parts --edges 0,17,60,100 --level 1 p1.bam p2.bam p3.bam < odd.bam 2> /dev/null
          for p in p1 p2 p3; do
            "$S" collate -u -O -n 7 $p.bam c 2> /dev/null | "$S" fastq -n -F 0x900 -o $p.old -0 /dev/null -s $p.old.gz - 2> /dev/null
            "$B" pairs --files 7 --threads 3 --singles $p.new.gz $p > $p.new 2> /dev/null
            cmp $p.old $p.new; cmp <(gzip -dc $p.old.gz) <(gzip -dc $p.new.gz); [[ -s $p.new && -n "$(gzip -dc $p.new.gz | head -1)" && ! -e $p.0000 ]]
          done
        done
        print same
        """
        #expect(try run(URL(fileURLWithPath: "/bin/zsh"), ["-f", "-c", script], environment: tools.environment) == "same\n")
    }

    /// Reads without mates (Ultima's, MyHeritage's) go into the aligner as the file has them, nothing written into Temp to pair them.
    /// A file whose first reads only looked so is aligned again with its pairs put together: the records are the paired build's.
    @Test(arguments: [AlignerEngine.minibwa, .bwaMem]) func singleReadsAreNotPairedUp(engine: AlignerEngine) async throws {
        guard let tools = Self.tools(), tools.bins != nil else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-single-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { if ProcessInfo.processInfo.environment["GENACGT_KEEP_TEST"] == nil { try? FileManager.default.removeItem(at: folder) } }
        let genome = try SyntheticGenome.write(to: folder, sex: .male)
        let plan = ResourcePlanner.plan(profile: HardwareProfile(chip: "test", model: "test", totalCores: 4, performanceCores: 4, efficiencyCores: 0,
                                                                 physicalMemory: 16 << 30))
        let reference = ReferenceGuardian.inspect(fasta: genome.reference), kit = KitIdentity(lab: "MyHeritage", kitID: "MH000001")
        func build(_ source: Pipelines.AlignSource, _ name: String, single: Bool = false) async throws -> (bam: URL, log: String) {
            var request = Pipelines.AlignRequest(source: source, reference: reference, engine: engine, markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: kit)
            request.singleReads = single
            let run = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                   scratch: folder.appending(path: "scratch", directoryHint: .isDirectory)), plan: plan, tools: tools)
            #expect(await PipelineRunner(plan: run).run() == .succeeded, "\(name) log: \(run.logURL.path)")
            return (try #require(ProducedArtifact.read(log: run.logURL).first).url, try String(contentsOf: run.logURL, encoding: .utf8))
        }
        func records(_ bam: URL) throws -> [Substring] { try self.run(tools.samtools, ["view", bam.path], environment: tools.environment).split(separator: "\n") }
        func bam(_ url: URL) -> Pipelines.AlignSource { .bam(url, size: InputScanner.size(url)) }

        let r1 = SequencingInput(kind: .fastqSingle, files: [genome.reads[0]], name: "S1 R1", size: InputScanner.size(genome.reads[0]))
        let single = try await build(.fastq([FASTQLane(input: r1, forensics: nil)]), "single")
        let again = try await build(bam(single.bam), "single-again", single: true)
        #expect(!again.log.contains("collate") && !again.log.contains("aligned again"))
        let names = { (lines: [Substring]) in lines.filter { (Int($0.split(separator: "\t")[1]) ?? 0) & 0x900 == 0 }.map { $0.prefix { $0 != "\t" } }.sorted() }
        let before = names(try records(single.bam))
        let after = names(try records(again.bam))
        #expect(!before.isEmpty && after == before)

        let pairs = try #require(InputScanner.scan(folder.appending(path: "reads")).first)
        let paired = try await build(.fastq([FASTQLane(input: pairs, forensics: nil)]), "paired").bam
        let asPairs = try await build(bam(paired), "as-pairs"), mistaken = try await build(bam(paired), "mistaken", single: true)
        #expect(mistaken.log.contains("aligned again with the pairs put together") && mistaken.log.contains("collate"))
        let expected = try records(asPairs.bam), got = try records(mistaken.bam)
        #expect(!expected.isEmpty && got == expected)
    }

    /// A lab's whole CRAM of single reads built to GRCh38 and T2T with the app's own picks: as many reads out as in, time and the most Temp held.
    ///   SINGLE_KIT_CRAM=… SINGLE_KIT_REF=<the CRAM's genome> SINGLE_KIT_GENOMES=<folder of the genomes> tools/test.sh --filter wholeKitOfSingleReads
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SINGLE_KIT_CRAM"] != nil)) func wholeKitOfSingleReads() async throws {
        let env = ProcessInfo.processInfo.environment
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = repo.appending(path: "BundledResources", directoryHint: .isDirectory)
        var tools = try #require(Self.tools())
        tools.port = SamtoolsRS.Port(in: resources)
        let cram = URL(fileURLWithPath: try #require(env["SINGLE_KIT_CRAM"])), cramRef = URL(fileURLWithPath: try #require(env["SINGLE_KIT_REF"]))
        let genomes = URL(fileURLWithPath: try #require(env["SINGLE_KIT_GENOMES"]), isDirectory: true)
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-singlekit-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = HardwareProfile.current(), plan = ResourcePlanner.plan(profile: profile)
        func count(_ file: URL, _ reference: URL) throws -> Int {
            Int(try run(tools.samtools, ["view", "-c", "-@", "8", "-F", "0x900", "-T", reference.path, file.path], environment: tools.environment)
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        }
        let reads = try count(cram, cramRef)
        for (engine, stage, name, fasta) in [(AlignerEngine.minibwa, ArtifactStage.bam37, "GRCh38", "GCA_000001405.15_GRCh38_no_alt_analysis_set.fna"), (.bwaMem, .bamT2T, "T2T", "chm13v2.0.fa")] {
            let reference = ReferenceGuardian.inspect(fasta: genomes.appending(path: fasta))
            var request = Pipelines.AlignRequest(source: .bam(cram, size: InputScanner.size(cram)), reference: reference, engine: engine, markDuplicates: true,
                                                 stage: stage, assembly: name, kit: KitIdentity(lab: "MyHeritage", kitID: "MH000001"), sourceReference: cramRef)
            request.singleReads = true
            request.writesCRAM = true
            request.sourceReads = reads
            let scratch = folder.appending(path: "scratch-\(name)", directoryHint: .isDirectory)
            let bytes = UInt64(InputScanner.size(reference.fasta))
            let build = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory), scratch: scratch),
                                        plan: ResourcePlanner.alignmentPlan(profile: profile, indexBytes: engine == .minibwa ? bytes * 3 : bytes * 5 / 2), sortPlan: plan, tools: tools)
            let watch = Task.detached { () -> Int64 in
                var most: Int64 = 0
                while !Task.isCancelled {
                    var now: Int64 = 0
                    for file in FileManager.default.enumerator(at: scratch, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? [] {
                        now += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    }
                    most = max(most, now)
                    try? await Task.sleep(for: .seconds(1))
                }
                return most
            }
            let started = Date.now
            let outcome = await PipelineRunner(plan: build).run()
            let seconds = Int(Date.now.timeIntervalSince(started))
            watch.cancel()
            let log = (try? String(contentsOf: build.logURL, encoding: .utf8)) ?? ""
            #expect(outcome == .succeeded, "\(name): \(log.suffix(3000))")
            #expect(!log.contains("collate") && !log.contains("aligned again"))
            let made = try #require(ProducedArtifact.read(log: build.logURL).first).url
            let out = try count(made, reference.fasta)
            #expect(out == reads)
            print("SINGLE KIT \(name): \(seconds) s, reads in \(reads) out \(out), \(made.lastPathComponent) \(InputScanner.size(made) >> 20) MB, Temp at most \(await watch.value >> 20) MB, samtools-rs \(log.contains("samtools-rs/bin/"))")
        }
    }
}
