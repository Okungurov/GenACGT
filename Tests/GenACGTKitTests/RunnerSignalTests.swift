import Darwin
import Foundation
import Testing
@testable import GenACGTKit

// PipelineRunner and the processes it signals: only macOS's own tools, so these run everywhere.

private func folder(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "GenACGT-\(name)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func plan(_ steps: [PipelineStep], in folder: URL) -> PipelinePlan {
    PipelinePlan(kind: .prepare, title: "signals", steps: steps, outputs: [], environment: [:],
                 workingDirectory: folder, logURL: folder.appending(path: "log.txt"))
}

/// Live (not zombie) children of this test process whose command line ends in `marker`.
private func liveChildren(marked marker: String) -> [Int32] {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-A", "-o", "pid=,ppid=,stat=,command="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    guard (try? ps.run()) != nil else { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    let me = getpid()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { row in
        let f = row.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard f.count == 4, let pid = Int32(f[0]), Int32(f[1]) == me, !f[2].contains("Z"), f[3].hasSuffix(marker) else { return nil }
        return pid
    }
}

@Suite("Pipeline engine: signals", .serialized)
struct RunnerSignalTests {
    /// `yes` dies of the broken pipe because the tool after it failed: the run names that tool, not `yes`.
    @Test func aBrokenPipeIsNotTheCulprit() async throws {
        let work = folder("culprit")
        defer { try? FileManager.default.removeItem(at: work) }
        let step = PipelineStep.run("yes | sh", ToolCommand(URL(fileURLWithPath: "/usr/bin/yes"), []),
                                    ToolCommand(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo No space left on device >&2; exit 3"]))
        let outcome = await PipelineRunner(plan: plan([step], in: work)).run()
        guard case .failed(let message) = outcome else { Issue.record("\(outcome)"); return }
        #expect(message.hasPrefix("sh stopped with code 3") && message.contains("No space left"), "\(message)")
    }

    /// A build's CRAM is extra: one that cannot be written leaves the BAM and the run whole, and nothing half-written behind.
    @Test func aFailedCRAMKeepsTheBuild() async throws {
        let work = folder("cram")
        defer { try? FileManager.default.removeItem(at: work) }
        let bam = work.appending(path: "x_partial.bam"), cram = work.appending(path: "x_partial.cram")
        try Data("bam".utf8).write(to: bam)
        try Data("half".utf8).write(to: cram)
        let no = URL(fileURLWithPath: "/usr/bin/false")
        let step = Pipelines.cramByContigs(bam: bam, output: cram, reference: work.appending(path: "r.fa"), tools: ToolSet(samtools: no, bcftools: no, mem4: no, environment: [:]),
                                           work: work, parallel: 2, weight: 1)
        #expect(await PipelineRunner(plan: plan([step], in: work)).run() == .succeeded)
        #expect(FileManager.default.fileExists(atPath: bam.path) && !FileManager.default.fileExists(atPath: cram.path))
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "cram-pieces").path))
        // A build that ended early: its half-written BAM goes, and the CRAM beside it.
        try Data("half".utf8).write(to: cram)
        let scratch = work.appending(path: "scratch")
        #expect(await PipelineRunner(plan: plan([Pipelines.cleanup(scratch, partial: bam)], in: work)).run() == .succeeded)
        #expect(!FileManager.default.fileExists(atPath: bam.path) && !FileManager.default.fileExists(atPath: cram.path))
    }

    /// What follows a chain runs in its place, before the next chain takes it; one that fails is the step failing, and
    /// nothing after it starts.
    @Test func followUpsKeepTheirPlace() async throws {
        let work = folder("then")
        defer { try? FileManager.default.removeItem(at: work) }
        let out = work.appending(path: "order.txt")
        func say(_ word: String, exit code: Int = 0) -> CommandChain {
            CommandChain([ToolCommand(URL(fileURLWithPath: "/bin/sh"), ["-c", "echo \(word) >> '\(out.path)'; exit \(code)"])])
        }
        func piece(_ word: String, then: [CommandChain]) -> CommandChain { CommandChain(say(word).commands, then: then) }
        func words() -> [String] { ((try? String(contentsOf: out, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        let good = PipelineStep("pieces", .chains([piece("a", then: [say("a2"), say("a3")]), piece("b", then: [say("b2")])], parallel: 1))
        #expect(await PipelineRunner(plan: plan([good], in: work)).run() == .succeeded)
        #expect(words() == ["a", "a2", "a3", "b", "b2"])
        try FileManager.default.removeItem(at: out)
        let bad = PipelineStep("pieces", .chains([piece("a", then: [say("a2", exit: 3), say("a3")]), piece("b", then: [])], parallel: 1))
        let outcome = await PipelineRunner(plan: plan([bad], in: work)).run()
        guard case .failed(let message) = outcome else { Issue.record("\(outcome)"); return }
        #expect(message.hasPrefix("sh stopped with code 3"), "\(message)")
        #expect(words() == ["a", "a2"])
    }

    /// Only GenACGT's own work folders are cleared away by themselves, never a folder of the person's with a like name.
    @Test func aWorkFolderIsToldByItsWholeName() {
        for own in ["genacgt-1A2B3C4D", "genacgt-deadbeef", "genacgt-speedtest-0F0F0F0F"] { #expect(InputScanner.isWorkFolderName(own)) }
        for other in ["genacgt-tests", "genacgt-measurements", "genacgt-", "genacgt-1A2B3C4D-copy", "genacgt-2026-12-23"] {
            #expect(!InputScanner.isWorkFolderName(other), "\(other)")
        }
    }

    /// The first tool of `sh -c 'exit 0' | sleep 600` ends at once. Foundation reaps it, so its PID is free for any new
    /// process; it must leave `running`, which pause, resume and cancel signal, instead of staying until the whole chain ends.
    @Test func aReapedToolLeavesRunning() async throws {
        let work = folder("reaped")
        defer { try? FileManager.default.removeItem(at: work) }
        let step = PipelineStep.run("exit | sleep", ToolCommand(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 0"]),
                                    ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["600"]))
        let runner = PipelineRunner(plan: plan([step], in: work))
        async let outcome = runner.run()
        var listed: [Int32: String] = [:]
        var reaped: [Int32] = []
        let start = ContinuousClock.now
        repeat {
            try await Task.sleep(for: .milliseconds(20))
            listed = await runner.runningTools
            reaped = listed.keys.filter { kill($0, 0) == -1 && errno == ESRCH }
            // `sleep` alone: `sh` alone is only the chain's start. A minute, for the whole suite's load; it ends as soon as it is so.
        } while (Array(listed.values) != ["sleep"] || !reaped.isEmpty) && ContinuousClock.now - start < .seconds(60)
        #expect(Array(listed.values) == ["sleep"], "running: \(listed)")
        #expect(reaped.isEmpty, "reaped PIDs still in running: \(reaped)")
        await runner.cancel()
        #expect(await outcome == .cancelled)
    }

    /// One piece fails while others end: a piece queued a moment before (its task cancelled with the group) must not start
    /// its tools, since nothing would stop them or wait for them. Before the fix, 40 runs at parallel 8 left tools behind in about a quarter
    /// of runs before.
    @Test func aFailureLeavesNoPieceRunning() async throws {
        let work = folder("orphans")
        defer { try? FileManager.default.removeItem(at: work) }
        let parallel = 8
        let marker = "20.\(Int.random(in: 100_000...999_999))"
        let sleep = URL(fileURLWithPath: "/bin/sleep"), sh = URL(fileURLWithPath: "/bin/sh")
        let chains = (0..<(parallel - 1)).map { _ in CommandChain([ToolCommand(sleep, ["0.2"])]) }
            + [CommandChain([ToolCommand(sh, ["-c", "sleep 0.2; exit 1"])])]
            + (0..<(2 * parallel)).map { _ in CommandChain([ToolCommand(sleep, [marker])]) }
        var left = 0
        for _ in 0..<10 {
            let runner = PipelineRunner(plan: plan([PipelineStep("pieces", .chains(chains, parallel: parallel))], in: work))
            let outcome = await runner.run()
            if case .failed = outcome {} else { Issue.record("expected a failure, got \(outcome)") }
            let children = liveChildren(marked: marker)
            left += children.count
            for pid in children { kill(pid, SIGKILL) }
        }
        #expect(left == 0, "\(left) tools went on running after run() returned")
    }

    /// A step with two tasks of its own (the parts streamed one after another): one fails, the other has a tool waiting for a
    /// pipe nobody will open. Its cancelling must stop that tool; before the fix (23 December 2026) the run never ended.
    @Test(.timeLimit(.minutes(1))) func aCancelledTaskStopsItsOwnTools() async throws {
        let work = folder("sibling")
        defer { try? FileManager.default.removeItem(at: work) }
        let fifo = work.appending(path: "nobody-\(UUID().uuidString).fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let step = PipelineStep("two halves", .task { context in
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask { try await context.run([CommandChain([ToolCommand(URL(fileURLWithPath: "/bin/cat"), [fifo.path])])], parallel: 1) }
                tasks.addTask {
                    try await Task.sleep(for: .milliseconds(300))
                    throw PipelineError.message("the other half failed")
                }
                while try await tasks.next() != nil {}
            }
        })
        let outcome = await PipelineRunner(plan: plan([step], in: work)).run()
        if case .failed(let why) = outcome { #expect(why.contains("the other half failed")) } else { Issue.record("expected a failure, got \(outcome)") }
        let left = liveChildren(marked: fifo.lastPathComponent)
        for pid in left { kill(pid, SIGKILL) }
        #expect(left.isEmpty, "\(left.count) tools went on running")
    }
}
