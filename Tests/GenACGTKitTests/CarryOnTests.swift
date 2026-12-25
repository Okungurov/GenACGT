import Foundation
import Testing
@testable import GenACGTKit

/// 23 December 2026: a build cut off goes on from the lanes or parts it has aligned and the bins it has packed, and ends with
/// the records an uncut build has. Every tool stands behind a script that fails where the test says while a file is there, so
/// the tools are the same ones in both runs.
@Suite("A build cut off goes on")
struct CarryOnTests {
    struct Rig {
        var bench: CRAMAloneTests.Bench
        var tools: ToolSet
        var folder: URL { bench.folder }

        /// `minibwa`, `samtools` and `genacgt-bins` fail when their arguments match these zsh patterns and `fault` says so.
        init?(_ name: String, minibwa: String = "", samtools: String = "", bins: String = "") throws {
            guard let bench = try CRAMAloneTests.Bench("carry-" + name) else { return nil }
            self.bench = bench
            tools = bench.tools
            let bin = bench.folder.appending(path: "tools", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            func wrap(_ tool: URL, _ pattern: String) throws -> URL {
                guard !pattern.isEmpty else { return tool }
                let script = bin.appending(path: tool.lastPathComponent)
                try """
                #!/bin/zsh -f
                if [[ -e '\(bench.folder.path)/fault' && "$*" == \(pattern) ]]; then
                  [[ "$(<'\(bench.folder.path)/fault')" == hang ]] && exec sleep 60
                  exit 9
                fi
                exec '\(tool.path)' "$@"
                """.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
                return script
            }
            tools.minibwa = try tools.minibwa.map { try wrap($0, minibwa) }
            tools.samtools = try wrap(tools.samtools, samtools)
            tools.bins = try tools.bins.map { try wrap($0, bins) }
        }

        func fault(_ how: String?) throws {
            let file = folder.appending(path: "fault")
            if let how { try how.write(to: file, atomically: true, encoding: .utf8) } else { try FileManager.default.removeItem(at: file) }
        }

        /// `crash`: no clean-up, as when the app or the Mac went down.
        func plan(_ name: String, _ source: Pipelines.AlignSource, cram: Bool, parts: Int = 1, on cut: CarryOn.Cut? = nil, crash: Bool = false) -> PipelinePlan {
            var request = Pipelines.AlignRequest(source: source, reference: ReferenceGuardian.inspect(fasta: bench.genome.reference), engine: .minibwa,
                                                 markDuplicates: true, stage: .bam37, assembly: "GRCh37", kit: KitIdentity(lab: "Dante Labs", kitID: "DN000005"),
                                                 headerLines: ["@CO\tGenACGT kit card"])
            request.writesCRAM = cram
            request.unpackParts = parts
            request.streamsParts = parts > 1
            request.carries = CarryOn.Words(session: UUID(), target: "grch37", input: "x", engine: "minibwa", format: cram ? "cram" : "bam")
            request.carryOn = cut
            var plan = Pipelines.align(request, folders: RunFolders(results: folder.appending(path: name, directoryHint: .isDirectory),
                                                                    scratch: folder.appending(path: name + "-scratch", directoryHint: .isDirectory)),
                                       plan: bench.plan, sortPlan: bench.plan, tools: tools)
            if crash { plan.steps.removeAll(where: \.alwaysRuns) }
            return plan
        }

        /// The one work folder a run left in its scratch, with its record.
        func cut(_ name: String) throws -> CarryOn.Cut? {
            let scratch = folder.appending(path: name + "-scratch", directoryHint: .isDirectory)
            let left = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("genacgt-") }
            #expect(left.count < 2)
            return left.first.flatMap { folder in CarryOn.read(folder).map { CarryOn.Cut(folder: folder, record: $0) } }
        }

        func log(_ plan: PipelinePlan) -> String { (try? String(contentsOf: plan.logURL, encoding: .utf8)) ?? "" }
    }

    struct Case: Sendable, CustomStringConvertible {
        var name: String, minibwa = "", samtools = "", cram = true, crash = false
        /// Lanes done when it was cut off, and whether the first lane may be aligned again.
        var done: Int
        /// Bins already packed are left as they are.
        var packed = false
        var description: String { name }
    }

    @Test(arguments: [
        Case(name: "aligner", minibwa: "*lane2_2_R1*", done: 1),
        Case(name: "aligner-crash", minibwa: "*lane2_2_R1*", crash: true, done: 1),
        Case(name: "aligner-bam", minibwa: "*lane2_2_R1*", cram: false, done: 1),
        Case(name: "packing", samtools: "*' -o '*/p???1.cram' -'", done: 2, packed: true),
        Case(name: "packing-crash", samtools: "*' -o '*/p???1.cram' -'", crash: true, done: 2, packed: true),
        Case(name: "joining", samtools: "'cat --no-PG '*", crash: true, done: 2, packed: true),
        Case(name: "indexing", samtools: "'index '*.cram", crash: true, done: 2, packed: true),
        Case(name: "naming", samtools: "'idxstats '*.cram", done: 2, packed: true),
    ]) func goesOn(_ c: Case) async throws {
        guard let rig = try Rig(c.name, minibwa: c.minibwa, samtools: c.samtools) else { return }
        defer { rig.bench.remove() }
        let source = Pipelines.AlignSource.fastq(try rig.bench.lanes(2))
        let whole = rig.plan("whole", source, cram: c.cram)
        #expect(await PipelineRunner(plan: whole).run() == .succeeded, "log: \(rig.log(whole).suffix(1500))")
        #expect(try rig.cut("whole") == nil, "an uncut build leaves nothing")
        let expected = try #require(ProducedArtifact.read(log: whole.logURL).first)

        try rig.fault("fail")
        let first = rig.plan("cut", source, cram: c.cram, crash: c.crash)
        let state = await PipelineRunner(plan: first).run()
        guard case .failed = state else { Issue.record("not cut off: \(state)"); return }
        let cut = try #require(try rig.cut("cut"), "nothing kept: \(rig.log(first).suffix(1500))")
        #expect(cut.record.done.map(\.index) == Array(1...c.done) && cut.record.units == 2)
        #expect(first.canGoOnLater)

        try rig.fault(nil)
        let second = rig.plan("cut", source, cram: c.cram, on: cut)
        #expect(second.carriedOn)
        #expect(await PipelineRunner(plan: second).run() == .succeeded, "log: \(rig.log(second).suffix(2500))")
        let log = rig.log(second)
        #expect(!log.contains("lane2_1_R1"), "the first lane was aligned again")
        #expect(log.contains("lane2_2_R1") == (c.done == 1))
        #expect(log.contains("were packed before the build was cut off") == c.packed)
        let made = try #require(ProducedArtifact.read(log: second.logURL).first)
        #expect(made.url.lastPathComponent == expected.url.lastPathComponent && made.coverage == expected.coverage)
        #expect(made.q30 != nil && made.q30 == expected.q30)
        let records = try rig.bench.records(made.url)
        #expect(!records.isEmpty)
        #expect(try records == rig.bench.records(expected.url))
        #expect(try rig.cut("cut") == nil, "the work folder went after the build")
    }

    /// A lab BAM streamed in parts, cut off in its third of four: the first two stay, their lone mates too.
    @Test(arguments: [false, true]) func goesOnFromItsParts(crash: Bool) async throws {
        guard let rig = try Rig("parts\(crash)", bins: "'pairs '*part3.reads") else { return }
        defer { rig.bench.remove() }
        let lab = rig.plan("lab", .fastq(try rig.bench.lanes(1)), cram: false)
        #expect(await PipelineRunner(plan: lab).run() == .succeeded, "log: \(rig.log(lab).suffix(1500))")
        let labBAM = try #require(ProducedArtifact.read(log: lab.logURL).first).url
        // Every read 1 says its mate is at 1: pairs fall in two parts and are read again by name for the last one.
        let edited = try rig.bench.view(["-h", labBAM.path]).split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 8, !line.hasPrefix("@"), let flag = Int(fields[1]), flag & 0x40 != 0, fields[7] != "0" else { return String(line) }
            fields[7] = "1"
            return fields.joined(separator: "\t")
        }.joined(separator: "\n")
        let sam = rig.folder.appending(path: "broken.sam"), broken = rig.folder.appending(path: "broken.bam")
        try edited.write(to: sam, atomically: true, encoding: .utf8)
        _ = try rig.bench.view(["-b", "-o", broken.path, sam.path])
        let source = Pipelines.AlignSource.bam(broken, size: InputScanner.size(broken))

        let whole = rig.plan("whole", source, cram: true, parts: 4)
        #expect(await PipelineRunner(plan: whole).run() == .succeeded, "log: \(rig.log(whole).suffix(1500))")
        #expect(rig.log(whole).contains("were split between the parts"))
        let expected = try #require(ProducedArtifact.read(log: whole.logURL).first)

        try rig.fault("fail")
        let first = rig.plan("cut", source, cram: true, parts: 4, crash: crash)
        let state = await PipelineRunner(plan: first).run()
        guard case .failed = state else { Issue.record("not cut off: \(state)"); return }
        let cut = try #require(try rig.cut("cut"), "nothing kept: \(rig.log(first).suffix(1500))")
        #expect(cut.record.done.map(\.index) == [1, 2] && cut.record.units == 4 && cut.record.edges?.count == 5)

        try rig.fault(nil)
        // Asked as if this Mac would now take one pipe: the build keeps its own parts.
        let second = rig.plan("cut", source, cram: true, parts: 1, on: cut)
        #expect(await PipelineRunner(plan: second).run() == .succeeded, "log: \(rig.log(second).suffix(2500))")
        let log = rig.log(second)
        #expect(!log.contains("part1.reads") && !log.contains("part2.reads") && log.contains("part3.reads"))
        let made = try #require(ProducedArtifact.read(log: second.logURL).first)
        #expect(made.q30 != nil && made.q30 == expected.q30)
        #expect(try rig.bench.records(made.url) == rig.bench.records(expected.url))
        #expect(try rig.cut("cut") == nil)
    }

    /// The person's cancel takes everything away; a stop of GenACGT's own (a quit) keeps what is aligned.
    @Test(arguments: [true, false]) func cancelledOrStopped(cancel: Bool) async throws {
        guard let rig = try Rig("stop\(cancel)", minibwa: "*lane2_2_R1*") else { return }
        defer { rig.bench.remove() }
        try rig.fault("hang")
        let plan = rig.plan("cut", .fastq(try rig.bench.lanes(2)), cram: true)
        let runner = PipelineRunner(plan: plan)
        let run = Task { await runner.run() }
        for _ in 0..<600 where !plan.canGoOnLater { try await Task.sleep(for: .milliseconds(100)) }
        #expect(plan.canGoOnLater)
        try await Task.sleep(for: .milliseconds(500))
        if cancel { await runner.cancel() } else { await runner.stop(because: "GenACGT was quit") }
        let state = await run.value
        #expect(state == (cancel ? .cancelled : .stopped("GenACGT was quit")))
        #expect(try (rig.cut("cut") == nil) == cancel)
        #expect(rig.log(plan).contains(cancel ? "removed " : "kept "))
    }

    /// Other source files, or another version of the tools: nothing is mixed, and what is aligned stays till the person says.
    @Test func refusesWhatDoesNotFit() async throws {
        guard let rig = try Rig("refuse", minibwa: "*lane2_2_R1*") else { return }
        defer { rig.bench.remove() }
        let lanes = try rig.bench.lanes(2)
        try rig.fault("fail")
        _ = await PipelineRunner(plan: rig.plan("cut", .fastq(lanes), cram: true)).run()
        try rig.fault(nil)
        let cut = try #require(try rig.cut("cut"))
        #expect(cut.record.same.changedFile == nil && cut.record.same.changed(tools: rig.tools) == nil)
        // The port's minibwa in place of the C one: other tools, though every C file is as it was.
        let port = rig.tools.with(minibwaRS: rig.tools.mem4, on: true)
        #expect(cut.record.same.changed(tools: port)?.contains("tools were updated") == true)
        // The same build as a BAM.
        guard case .failed(let other) = await PipelineRunner(plan: rig.plan("cut", .fastq(lanes), cram: false, on: cut)).run() else { Issue.record("went on"); return }
        #expect(other.contains("other settings"), "\(other)")
        let file = lanes[1].input.files[0]
        try Data(contentsOf: file).dropLast(1).write(to: file)
        #expect(cut.record.same.changedFile == file.lastPathComponent)
        #expect(cut.record.same.changed(tools: rig.tools) == "\(file.lastPathComponent) has changed or is not there")
        guard case .failed(let source) = await PipelineRunner(plan: rig.plan("cut", .fastq(lanes), cram: true, on: cut)).run() else { Issue.record("went on"); return }
        #expect(source.contains("source files"), "\(source)")
        #expect(try rig.cut("cut") != nil)
    }

    /// A file of the record cut short: the build says it has to start over, and the folder goes.
    @Test func aBinCutShortStartsOver() async throws {
        guard let rig = try Rig("short", minibwa: "*lane2_2_R1*") else { return }
        defer { rig.bench.remove() }
        let lanes = try rig.bench.lanes(2)
        try rig.fault("fail")
        _ = await PipelineRunner(plan: rig.plan("cut", .fastq(lanes), cram: true)).run()
        try rig.fault(nil)
        let cut = try #require(try rig.cut("cut"))
        let bin = try #require(cut.record.done[0].files.keys.sorted().first { $0.hasSuffix(".bin") })
        let handle = try FileHandle(forWritingTo: cut.folder.appending(path: bin))
        try handle.truncate(atOffset: 10)
        try handle.close()
        guard case .failed(let why) = await PipelineRunner(plan: rig.plan("cut", .fastq(lanes), cram: true, on: cut)).run() else { Issue.record("went on"); return }
        #expect(why.contains("start over"), "\(why)")
        #expect(!FileManager.default.fileExists(atPath: cut.folder.path))
    }

    @Test func binsByTheirNames() {
        #expect(CarryOn.bin(of: "bins/u3_0017.bin") == 17 && CarryOn.bin(of: "bins/u12_1203.ctx") == 1203)
        #expect(CarryOn.bin(of: "bins/hdr1.bam") == nil && CarryOn.bin(of: "quals1.txt") == nil)
    }
}
