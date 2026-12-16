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
    /// The first tool of `sh -c 'exit 0' | sleep 600` ends at once. Foundation reaps it, so its PID is free for any new
    /// process; it must leave `running`, which pause, resume and cancel signal, instead of staying until the whole chain ends.
    @Test func aReapedToolLeavesRunning() async throws {
        let work = folder("reaped")
        defer { try? FileManager.default.removeItem(at: work) }
        let step = PipelineStep.run("exit | sleep", ToolCommand(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 0"]),
                                    ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["600"]))
        let runner = PipelineRunner(plan: plan([step], in: work))
        async let outcome = runner.run()
        var listed: [Int32] = []
        var reaped: [Int32] = []
        let start = ContinuousClock.now
        repeat {
            try await Task.sleep(for: .milliseconds(20))
            listed = await runner.runningPIDs
            reaped = listed.filter { kill($0, 0) == -1 && errno == ESRCH }
        } while (listed.count != 1 || !reaped.isEmpty) && ContinuousClock.now - start < .seconds(5)
        #expect(listed.count == 1, "running: \(listed)")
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
}
