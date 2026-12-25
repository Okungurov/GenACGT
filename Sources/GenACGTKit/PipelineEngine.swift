import Darwin
import Foundation
import Synchronization

/// One program call: `samtools sort -@ 8 …`.
public struct ToolCommand: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    /// What this command alone finds in its environment, besides the run's or in place of it (minibwa's GPU mode).
    public var environment: [String: String]

    public init(_ executable: URL, _ arguments: [String], environment: [String: String] = [:]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    public var name: String { executable.lastPathComponent }
    /// Shell-like text for the log.
    public var display: String {
        let words = environment.map { "\($0)=\($1)" }.sorted() + [name] + arguments
        return words.map { word in word.contains { $0.isWhitespace || $0 == "'" || $0 == "\"" } ? "'\(word)'" : word }.joined(separator: " ")
    }
}

/// Commands joined by pipes, like `bwa mem | samtools fixmate | samtools sort`.
public struct CommandChain: Sendable, Equatable {
    public var commands: [ToolCommand]
    /// The last command's standard output goes here (nil: discarded).
    public var stdout: URL?
    /// Run one after another in this chain's own place once it has ended well (a sorted bin's CRAM read back, then its bin
    /// removed): the place goes to the next chain after them, and one failing is this piece failing.
    public var then: [CommandChain] = []

    public init(_ commands: [ToolCommand], stdout: URL? = nil, then: [CommandChain] = []) {
        self.commands = commands
        self.stdout = stdout
        self.then = then
    }

    public var display: String {
        commands.map(\.display).joined(separator: " | ") + (stdout.map { " > \($0.lastPathComponent)" } ?? "")
    }
}

/// What a step runs: command chains (in parallel up to a limit) or Swift code.
public enum StepWork: Sendable {
    case chains([CommandChain], parallel: Int)
    case task(@Sendable (StepContext) async throws -> Void)
}

public struct PipelineStep: Sendable {
    public var title: String
    public var work: StepWork
    /// Relative cost for the ETA (about seconds per GB on one thread, any unit works if consistent).
    public var weight: Double
    /// Reads the aligner will report (R1 + R2), for progress from bwa's log.
    public var expectedReads: Int?
    /// The step may use swap (a one-time index build): the RAM guard never pauses it,
    /// because a paused process keeps its memory and the pressure would never ease.
    public var allowsSwap = false
    /// Progress for tools that print none: asked every few seconds with the step's running processes.
    public var probe: (@Sendable (_ pids: [Int32]) -> RunProgress?)?
    /// Runs even when the run is cancelled or fails (removing its temporary files): a cancelled T2T build left 17 GB of
    /// collate files in Temp before.
    public var alwaysRuns = false
    /// Its time is not told by the speed of the steps before it (`ProgressEstimator.ownRate`).
    public var ownRate = false

    public init(_ title: String, _ work: StepWork, weight: Double = 1, expectedReads: Int? = nil) {
        self.title = title
        self.work = work
        self.weight = weight
        self.expectedReads = expectedReads
    }

    public static func run(_ title: String, _ commands: ToolCommand..., stdout: URL? = nil, weight: Double = 1) -> PipelineStep {
        PipelineStep(title, .chains([CommandChain(commands, stdout: stdout)], parallel: 1), weight: weight)
    }

    public func allowingSwap() -> PipelineStep {
        var step = self
        step.allowsSwap = true
        return step
    }

    public func timedByItself() -> PipelineStep {
        var step = self
        step.ownRate = true
        return step
    }

    /// The step with `probe` telling how far it is.
    public func probing(_ probe: @escaping @Sendable (_ pids: [Int32]) -> RunProgress?) -> PipelineStep {
        var step = self
        step.probe = probe
        return step
    }
}

/// A file's size, date and number on its disk: whether a run has touched it. nil when there is none.
struct FileStamp: Equatable {
    var size: Int64, seconds: Int, nanoseconds: Int, number: UInt64

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        number = info.st_ino
    }
}

/// A whole run, ready to start.
public struct PipelinePlan: Sendable {
    public var kind: RunKind
    public var title: String
    public var steps: [PipelineStep]
    /// Files the run makes (for Show in Finder).
    public var outputs: [URL]
    /// Files a run writes in place and may leave half-written when it fails: removed when it does not succeed (30 November
    /// 2026: a failed Archive as CRAM left a 64-byte CRAM that GenACGT then showed as its own file, with no statistics).
    /// One that was there before the run and that the run had not touched yet stays; so does one the run has recorded as made
    /// (`ProducedArtifact`), unless the run still checks it after that (`checksWhatItRecorded`).
    public var partials: [URL] = []
    /// The run records its file before it has checked it (a CRAM against its BAM): a failure removes it even so.
    public var checksWhatItRecorded = false
    public var environment: [String: String]
    public var workingDirectory: URL
    public var logURL: URL
    /// For learning build speed: the engine, gigabases aligned, and threads.
    public var engine: AlignerEngine?
    public var gigabases: Double?
    /// For the speed book: "GRCh37" or "T2T", and "fastq", "bam", or "cram".
    public var buildTarget: String?
    /// The build the run writes or reads ("GRCh38", "T2T", "GRCh37"), for its colour in the app (Active, the window's frame).
    public var reference: String?
    public var buildSource: String?
    /// The build's input and conditions for the speed book (the app adds the lab, coverage, and counted reads).
    public var speedFacts: SpeedRun.Facts?
    /// The file the build reads (a BAM or CRAM, or the first FASTQ).
    public var buildInput: URL?
    public var threads: Int = 1
    /// What the build has aligned so far, kept so that it can go on after a crash (`CarryOn`); nil for a run that keeps no record.
    var journal: CarryOnJournal?
    /// The run goes on from a build cut off: its time is not a whole build's, so no speed is learned from it.
    public var carriedOn = false
    /// Stopped now (a quit, a full disk), the build could go on from what it has aligned.
    public var canGoOnLater: Bool { journal?.holdsWork ?? false }
    /// The tools run at a lower priority (nice 10), so the Mac stays responsive while the person works: every run the app
    /// starts (`RunController`); tests run at normal priority.
    public var lowPriority = false
    /// Said at the top of the run's log, under its title: how it came to run as it does (started from an address, its work
    /// beside Results because Temp was short of room).
    public var notes: [String] = []

    public init(kind: RunKind, title: String, steps: [PipelineStep], outputs: [URL], environment: [String: String],
                workingDirectory: URL, logURL: URL) {
        self.kind = kind
        self.title = title
        self.steps = steps
        self.outputs = outputs
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.logURL = logURL
    }
}

/// Lets a Swift step log, report progress, and run more commands.
public struct StepContext: Sendable {
    let runner: PipelineRunner
    /// How the run ended, for the clean-up steps of one that did not succeed (`alwaysRuns`); nil while it runs.
    var ending: RunOutcome?
    public func log(_ line: String) { runner.sink.write(line) }
    public func progress(_ fraction: Double, _ detail: String, genome: GenomeProgress? = nil) {
        runner.sink.progress(RunProgress(fraction: fraction, detail: detail, genome: genome))
    }
    /// `onEach` gets how many have ended.
    public func run(_ chains: [CommandChain], parallel: Int, onEach: (@Sendable (Int) -> Void)? = nil) async throws {
        var counted: (@Sendable (PieceProgress) -> Void)?
        if let onEach { counted = { pieces in onEach(pieces.finished) } }
        try await runner.runChains(chains, parallel: parallel, onEach: counted)
    }
    /// `onPieces` gets which have ended and which are running: they end in any order.
    public func run(_ chains: [CommandChain], parallel: Int, onPieces: @escaping @Sendable (PieceProgress) -> Void) async throws {
        try await runner.runChains(chains, parallel: parallel, onEach: onPieces)
    }
    /// `room` is asked before each chain starts and once a second while some wait, with the chains running (their index and
    /// when each started), and says how many may run then (at most `parallel`, one at least): the sorted bins take turns by
    /// the memory free at that moment, not at the step's start.
    public func runByRoom(_ chains: [CommandChain], parallel: Int, room: @escaping @Sendable ([Int: Date]) -> Int,
                          onPieces: (@Sendable (PieceProgress) -> Void)? = nil) async throws {
        try await runner.runChains(chains, parallel: parallel, onEach: onPieces, room: room)
    }
}

/// Where a step of chains run side by side stands: which have ended and which are running, by their index.
public struct PieceProgress: Sendable, Equatable {
    public var total: Int
    public var done: Set<Int> = []
    public var running: Set<Int> = []
    public var finished: Int { done.count }
    public init(total: Int, done: Set<Int> = [], running: Set<Int> = []) {
        self.total = total
        self.done = done
        self.running = running
    }
}

public struct RunProgress: Sendable, Equatable {
    public var fraction: Double?
    public var detail: String?
    /// Where along the genome the step is, when it goes chromosome by chromosome (`GenomeProgress`).
    public var genome: GenomeProgress?
    public init(fraction: Double? = nil, detail: String? = nil, genome: GenomeProgress? = nil) {
        self.fraction = fraction
        self.detail = detail
        self.genome = genome
    }
}

public enum RunOutcome: Sendable, Equatable {
    case succeeded
    case failed(String)
    case cancelled
    /// Ended by a signal from outside GenACGT (Activity Monitor's Quit, `kill`, a shutdown): no tool failed.
    case stopped(String)
}

public enum RunEvent: Sendable, Equatable {
    case step(index: Int, total: Int, title: String)
    case log(String)
    case progress(RunProgress)
    case paused(Bool)
    case finished(RunOutcome)
}

public enum PipelineError: Error, LocalizedError, Equatable {
    case cancelled
    case failed(command: String, status: Int32, lastLine: String?)
    /// A tool was ended by a signal GenACGT did not send (SIGTERM, SIGKILL, SIGINT, SIGHUP), the rest of its chain with it.
    case stopped(command: String, signal: Int32)
    case launch(String)
    case message(String)
    /// The folder the run works in is gone (its disk disconnected, the folder deleted or moved): nothing in GenACGT failed.
    case folderGone(String)

    /// The run itself ends (a cancel, a stop from outside, its folder gone): a step that can do without its result never
    /// swallows these.
    var endsTheRun: Bool {
        switch self {
        case .cancelled, .stopped, .folderGone: true
        case .failed, .launch, .message: false
        }
    }

    /// What a run whose folder went says, on its card and in its log.
    public static func folderGoneText(_ path: String) -> String {
        "The run's folder is gone: \(path). Its disk was disconnected, or the folder (or one it is in) was deleted or moved while the "
            + "run went. Nothing failed in GenACGT: put the folder back or connect the disk, then run it again."
    }

    public var errorDescription: String? {
        switch self {
        case .cancelled: "Cancelled."
        case .stopped(let command, let signal):
            "Stopped from outside GenACGT: \(command) was ended by signal \(signal) (\(signal == SIGKILL ? "SIGKILL" : signal == SIGINT ? "SIGINT" : signal == SIGHUP ? "SIGHUP" : "SIGTERM")), "
                + "by Activity Monitor, a kill command, or the Mac shutting down. Nothing failed; run it again to finish."
        case .failed(let command, let status, let line):
            "\(command) stopped with code \(status)" + (line.map { ": \($0)" } ?? ".")
        case .launch(let message): "Could not start a tool: \(message)"
        case .folderGone(let path): Self.folderGoneText(path)
        case .message(let message): message
        }
    }
}

/// Writes the log file and turns tool output into events.
final class LogSink: Sendable {
    /// A tool's line written this many times is counted after, not written: bcftools said "The sequence "20" was not
    /// found" once per position of a reference named unlike the BAM, and one export's log grew to 5 GB in five minutes.
    static let repeatLimit = 20
    /// The tools' output a run's log keeps at most; the rest is counted.
    static let toolBytesLimit = 64 << 20
    /// An aligner's line per batch (about 8,900 in one Nebula build, 23 December 2026): the log keeps one a minute, enough
    /// to see the speed change along the run; the reads are counted from every one.
    static let batchLineEvery: Duration = .seconds(60)

    static func isBatchLine(_ line: String) -> Bool {
        line.contains("mem_process_seqs") || line.contains("worker_pipeline") || line.hasPrefix("[M::process]")
    }

    private struct State {
        var handle: FileHandle?
        /// The unfinished last line of each stream (one per process: tools of one name run side by side).
        var partial: [String: String] = [:]
        var seen: [String: Int] = [:]
        var toolBytes = 0
        var held = 0
        /// When each stream's last batch line was written, and how many were not.
        var batchWritten: [String: ContinuousClock.Instant] = [:]
        var batchesLeftOut = 0
        var mostHeld: (line: String, count: Int)?
        var lastLine: [String: String] = [:]
        /// The first line of each tool that `RunFailure.explain` knows: what a failure then says.
        var tellingLine: [String: String] = [:]
        var readsAligned = 0
        var expectedReads: Int?
    }
    private let state: Mutex<State>
    let continuation: AsyncStream<RunEvent>.Continuation

    init(url: URL, continuation: AsyncStream<RunEvent>.Continuation) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        state = Mutex(State(handle: try? FileHandle(forWritingTo: url)))
        self.continuation = continuation
    }

    func write(_ line: String) {
        // `write(contentsOf:)`, never `write(_:)`: that one raises an Objective-C exception on a full disk, and the app dies
        // with the run.
        state.withLock { _ = try? $0.handle?.write(contentsOf: Data((line + "\n").utf8)) }
        continuation.yield(.log(line))
    }

    func progress(_ progress: RunProgress) { continuation.yield(.progress(progress)) }

    /// Tool stderr: split into lines, keep the last one per tool, read bwa's read count. `stream` tells apart the processes
    /// of one tool running side by side, whose lines would otherwise be cut into each other.
    func append(_ data: Data, from tool: String, stream: String? = nil) {
        let text = String(decoding: data, as: UTF8.self)
        let key = stream ?? tool
        let (lines, reads, expected): ([String], Int?, Int?) = state.withLock { state in
            let combined = (state.partial[key] ?? "") + text
            var parts = combined.components(separatedBy: "\n")
            state.partial[key] = parts.removeLast()
            var reads: Int?
            for line in parts where !line.isEmpty {
                state.lastLine[tool] = line
                // A line GenACGT can explain says why, not the last line, which is often its echo down the pipe
                // ("Failed to read header for "-"" after the reader's "Failed to open reference file").
                if state.tellingLine[tool] == nil, RunFailure.explain(line) != nil { state.tellingLine[tool] = line }
                // [M::mem_process_seqs] Processed 400000 reads in 120.3 CPU sec
                if line.contains("mem_process_seqs"), let match = line.firstMatch(of: /Processed (\d+) reads/), let n = Int(match.1) {
                    state.readsAligned += n
                    reads = state.readsAligned
                }
                // [M::worker_pipeline::369.9*15.2] mapped 100000200 bp in 666668 sequences (minibwa: a line per batch)
                if line.contains("worker_pipeline"), let match = line.firstMatch(of: /mapped \d+ bp in (\d+) sequences/), let n = Int(match.1) {
                    state.readsAligned += n
                    reads = state.readsAligned
                }
            }
            var written: [String] = []
            for line in parts where !line.isEmpty {
                let entry = "[\(tool)] \(line)"
                // Lines that differ only in their numbers (bwa's batches) are different lines; a repeat is the same text.
                // The aligners' batch lines are never the same twice (their counts differ): kept out of the repeats, where each
                // took a key for nothing, a whole line held for the run's length.
                let isBatchLine = Self.isBatchLine(line)
                if isBatchLine {
                    let now = ContinuousClock.now
                    if let last = state.batchWritten[key], now - last < Self.batchLineEvery {
                        state.batchesLeftOut += 1
                        continue
                    }
                    state.batchWritten[key] = now
                }
                let count = isBatchLine ? 1 : (state.seen[entry] ?? 0) + 1
                if !isBatchLine, state.seen.count < 200_000 || state.seen[entry] != nil { state.seen[entry] = count }
                guard count <= Self.repeatLimit, state.toolBytes < Self.toolBytesLimit else {
                    state.held += 1
                    if count > (state.mostHeld?.count ?? 0) { state.mostHeld = (entry, count) }
                    continue
                }
                let bytes = Data((entry + "\n").utf8)
                state.toolBytes += bytes.count
                try? state.handle?.write(contentsOf: bytes)
                written.append(line)
                if count == Self.repeatLimit {
                    try? state.handle?.write(contentsOf: Data("[\(tool)] (the line above came \(Self.repeatLimit) times: more of it is counted, not written)\n".utf8))
                }
            }
            return (written, reads, state.expectedReads)
        }
        // The aligners print a line per batch; only the count matters on screen.
        for line in lines where !Self.isBatchLine(line) {
            continuation.yield(.log("[\(tool)] \(line)"))
        }
        if let reads {
            let fraction = expected.map { min(0.99, Double(reads) / Double(max(1, $0))) }
            let total = expected.map { " of about \($0.formatted())" } ?? ""
            continuation.yield(.progress(RunProgress(fraction: fraction, detail: "\(reads.formatted())\(total) reads aligned")))
        }
    }

    func lastLine(of tool: String) -> String? { state.withLock { $0.tellingLine[tool] ?? $0.lastLine[tool] } }

    func startStep(expectedReads: Int?) {
        state.withLock {
            $0.expectedReads = expectedReads
            $0.readsAligned = 0
        }
    }

    func close() {
        state.withLock { state in
            if state.held > 0 {
                let most = state.mostHeld.map { " The most repeated, \($0.count.formatted()) times: \($0.line)" } ?? ""
                try? state.handle?.write(contentsOf: Data("# \(state.held.formatted()) lines of the tools' output were not written (repeats, or past \(Self.toolBytesLimit >> 20) MB).\(most)\n".utf8))
            }
            if state.batchesLeftOut > 0 {
                try? state.handle?.write(contentsOf: Data("# \(state.batchesLeftOut.formatted()) of the aligner's lines, one per batch, were not written: one a minute is kept.\n".utf8))
            }
            try? state.handle?.close()
            state.handle = nil
        }
    }
}

/// Runs a plan step by step. One runner per run.
public actor PipelineRunner {
    public nonisolated let events: AsyncStream<RunEvent>
    nonisolated let sink: LogSink
    public let plan: PipelinePlan

    private var running: [Int32: String] = [:]
    /// The PIDs of each command line at work, by its own key: a cancelled task stops its own tools (`stopChain`).
    private var chainPIDs: [UUID: [Int32]] = [:]
    private(set) var isCancelled = false
    private var isPaused = false
    /// The most memory the run's tools held together, sampled while they run (`MemoryPeak`), written at the run's end.
    nonisolated let memoryPeak = MemoryPeak()

    public init(plan: PipelinePlan) {
        self.plan = plan
        let (stream, continuation) = AsyncStream.makeStream(of: RunEvent.self, bufferingPolicy: .unbounded)
        events = stream
        sink = LogSink(url: plan.logURL, continuation: continuation)
    }

    public func run() async -> RunOutcome {
        let cpuAtStart = CPUTime.children()
        // GenACGT's own footprint every 3 s for the whole run, so growth between steps is kept too.
        // One sampler for the whole run: every tool running at that moment, parallel pieces included, and GenACGT's footprint.
        let peak = memoryPeak
        let gauge = StepGauge()
        let me = getpid()
        let watcher = Task {
            while !Task.isCancelled {
                peak.record(self.toolSamples())
                gauge.record(Array(self.running.keys))
                if let bytes = MemoryPeak.footprintBytes(of: me) { peak.recordApp(bytes) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        defer { watcher.cancel() }
        sink.write("# GenACGT \(plan.title) — \(Date.now.formatted(date: .abbreviated, time: .standard))")
        for note in plan.notes { sink.write("# \(note)") }
        let partialsBefore = plan.partials.map(FileStamp.init)
        var outcome: RunOutcome
        do {
            for (index, step) in plan.steps.enumerated() {
                if isCancelled { throw PipelineError.cancelled }
                sink.startStep(expectedReads: step.expectedReads)
                sink.continuation.yield(.step(index: index, total: plan.steps.count, title: step.title))
                let started = Date.now
                let cpuAtStep = CPUTime.children()
                gauge.start()
                // The clock time each step starts: a log read days later tells when each phase began.
                sink.write("## \(index + 1)/\(plan.steps.count) \(step.title) · \(started.formatted(date: .omitted, time: .standard))")
                switch step.work {
                case .chains(let chains, let parallel):
                    let watcher = step.probe.map { probe in
                        Task { [sink] in
                            while !Task.isCancelled {
                                try? await Task.sleep(for: .seconds(3))
                                guard !Task.isCancelled, !self.paused else { continue }
                                if let progress = probe(self.runningPIDs) { sink.progress(progress) }
                            }
                        }
                    }
                    defer { watcher?.cancel() }
                    try await runChains(chains, parallel: parallel)
                case .task(let body):
                    try await body(StepContext(runner: self))
                }
                sink.write("   done in \(Duration.seconds(Date.now.timeIntervalSince(started)).formatted(.units(allowed: [.hours, .minutes, .seconds])))")
                // Each step's own processor time (15 December 2026: a whole build on the M1 spent 14% in the system and its
                // aligning alone 3%; which step held the rest could not be told from the run's one line).
                sink.write("   " + CPUTime.children().since(cpuAtStep).stepLine)
                sink.write("   " + gauge.line)
                // What a step freed goes back to macOS: malloc otherwise keeps it (after the panel step of a 30x export,
                // about 270 MB with almost nothing in it, 6 December 2026).
                malloc_zone_pressure_relief(nil, 0)
                if let bytes = MemoryPeak.footprintBytes(of: getpid()) { memoryPeak.recordApp(bytes) }
                if let line = memoryPeak.appLine { sink.write(line) }
            }
            outcome = .succeeded
        } catch PipelineError.cancelled {
            outcome = .cancelled
        } catch let error as PipelineError where { switch error { case .stopped, .folderGone: true; default: false } }() {
            outcome = isCancelled ? .cancelled : .stopped(error.localizedDescription)
        } catch {
            outcome = isCancelled ? .cancelled : .failed(error.localizedDescription)
        }
        // Stopped by GenACGT for a reason of its own (the run's folder went): said as that, not as a cancel.
        if outcome == .cancelled, let stopReason { outcome = .stopped(stopReason) }
        // Clean-up steps run whatever happened; they are quick tasks, never tools to cancel.
        if outcome != .succeeded {
            for step in plan.steps where step.alwaysRuns {
                if case .task(let body) = step.work {
                    sink.write("## \(step.title)")
                    try? await body(StepContext(runner: self, ending: outcome))
                }
            }
        }
        if outcome != .succeeded {
            let whole = plan.checksWhatItRecorded ? [] : Set(ProducedArtifact.read(log: plan.logURL).flatMap { [$0.path] + $0.companions })
            for (url, before) in zip(plan.partials, partialsBefore) {
                guard let now = FileStamp(url), now != before, !whole.contains(url.path) else { continue }
                try? FileManager.default.removeItem(at: url)
                sink.write("Removed the half-written \(url.lastPathComponent): the run did not finish")
            }
        }
        // The processor time the run's tools used, so a slowdown can be told apart later (user, system) from the log alone.
        sink.write(CPUTime.children().since(cpuAtStart).logLine)
        if let peak = memoryPeak.summary { sink.write(peak) }
        switch outcome {
        case .succeeded: sink.write("# Finished")
        case .cancelled: sink.write("# Cancelled")
        case .failed(let message): sink.write("# Failed: \(message)")
        case .stopped(let message): sink.write("# Stopped: \(message)")
        }
        sink.continuation.yield(.finished(outcome))
        sink.continuation.finish()
        sink.close()
        return outcome
    }

    var runningPIDs: [Int32] { Array(running.keys) }
    /// The same tools with their names (for the tests).
    var runningTools: [Int32: String] { running }

    /// The resident memory of every tool running now, each under its name.
    func toolSamples() -> [MemoryPeak.Sample] {
        running.compactMap { pid, name in
            MemoryPeak.residentBytes(of: pid).map { MemoryPeak.Sample(name: name, bytes: $0) }
        }
    }

    /// Why GenACGT stopped the run itself (`stop(because:)`), said as the run's end.
    private var stopReason: String?

    /// Stops the run for a reason that is not the person's (its folder went): it ends as stopped, with the reason.
    public func stop(because reason: String) {
        guard stopReason == nil else { return }
        stopReason = reason
        sink.write("# " + reason)
        cancel()
    }

    /// Stops every process of the run.
    public func cancel() {
        isCancelled = true
        for pid in running.keys {
            kill(pid, SIGCONT)
            kill(pid, SIGTERM)
        }
    }

    /// Freezes every process (SIGSTOP) until `resume`. Used by the RAM guard, which says why in the log.
    public func pause(why: String? = nil) {
        guard !isPaused, !isCancelled else { return }
        isPaused = true
        for pid in running.keys { kill(pid, SIGSTOP) }
        sink.write("# Paused" + (why.map { ": \($0)" } ?? ""))
        sink.continuation.yield(.paused(true))
    }

    public func resume(why: String? = nil) {
        guard isPaused else { return }
        isPaused = false
        for pid in running.keys { kill(pid, SIGCONT) }
        sink.write("# Resumed" + (why.map { ": \($0)" } ?? ""))
        sink.continuation.yield(.paused(false))
    }

    public var paused: Bool { isPaused }

    /// A line of GenACGT's own in the run's log (the time left it shows, `EstimateLogLine`).
    public func note(_ line: String) { sink.write(line) }

    /// Runs `chains` at most `parallel` at a time, in their order, the next one starting as soon as any one ends. It once
    /// waited for them in order, so a slow first piece held every core that had finished behind it idle.
    /// `room` is asked again every `again` while chains wait, not only when one ends: a build's first, biggest bin sorted alone
    /// for 40-69 s on the M5 with the memory for all nine free (24 December 2026).
    func runChains(_ chains: [CommandChain], parallel: Int, onEach: (@Sendable (PieceProgress) -> Void)? = nil,
                   room: (@Sendable ([Int: Date]) -> Int)? = nil, again: Duration = .seconds(1)) async throws {
        let limit = max(1, parallel)
        var progress = PieceProgress(total: chains.count)
        var started: [Int: Date] = [:]
        func allowed() -> Int { min(limit, max(1, room?(started.filter { progress.running.contains($0.key) }) ?? limit)) }
        var times = PieceTimes()
        let state = PieceTimes.State.now
        // A chain's index, or nil from the clock that asks for room again.
        try await withThrowingTaskGroup(of: Int?.self) { group in
            var next = 0, clock = false
            func startNext() {
                guard next < chains.count else { return }
                let index = next, chain = chains[index]
                started[index] = .now
                group.addTask { try await self.runPiece(chain); return index }
                progress.running.insert(index)
                next += 1
            }
            func startMore() {
                while next < chains.count && progress.running.count < allowed() { startNext() }
            }
            func setClock() {
                guard room != nil, !clock, next < chains.count, progress.running.count < limit, !isCancelled, !Task.isCancelled else { return }
                clock = true
                group.addTask { try? await Task.sleep(for: again); return nil }
            }
            startMore()
            setClock()
            do {
                while progress.finished < chains.count, let ended = try await group.next() {
                    guard let index = ended else {
                        clock = false
                        if !isPaused { startMore() }
                        setClock()
                        continue
                    }
                    progress.running.remove(index)
                    progress.done.insert(index)
                    if let start = started[index] {
                        times.add(PieceTimes.label(chains[index], index: index), seconds: Date.now.timeIntervalSince(start))
                    }
                    startMore()
                    setClock()
                    onEach?(progress)
                }
                group.cancelAll()   // the clock, if it still goes
                if let line = times.summary(start: state, end: .now) { sink.write(line) }
            } catch {
                group.cancelAll()
                cancelRunningAfterFailure()
                throw error
            }
        }
    }

    private func processEnded(_ pid: Int32) {
        running[pid] = nil
    }

    /// Stops the tools of one command line that still run (a reaped PID may be another program's by now).
    private func stopChain(_ key: UUID) {
        for pid in chainPIDs[key] ?? [] where running[pid] != nil { kill(pid, SIGCONT); kill(pid, SIGTERM) }
    }

    private func cancelRunningAfterFailure() {
        for pid in running.keys { kill(pid, SIGCONT); kill(pid, SIGTERM) }
    }

    /// A chain and what follows it in its place (`CommandChain.then`).
    private func runPiece(_ chain: CommandChain) async throws {
        try await runChain(chain)
        for next in chain.then { try await runPiece(next) }
    }

    private func runChain(_ chain: CommandChain) async throws {
        if isCancelled { throw PipelineError.cancelled }
        // A tool started in a folder that is gone does not start, and Process says only that a file does not exist: on the M1
        // the kit's folder was deleted under a T2T build, which went on 2.4 h and then said "Reinstall GenACGT".
        guard FileManager.default.fileExists(atPath: plan.workingDirectory.path) else { throw PipelineError.folderGone(plan.workingDirectory.path) }
        let (chain, note) = SamtoolsRS.fitting(chain, memory: .current(physical: ProcessInfo.processInfo.physicalMemory))
        if let note { sink.write(note) }
        sink.write("$ \(chain.display)")
        var processes: [Process] = []
        var stderrPipes: [Pipe] = []
        for command in chain.commands {
            let process = Process()
            process.executableURL = SamtoolsRS.runnable(command.executable, command.arguments)
            process.arguments = command.arguments
            process.environment = plan.environment.merging(command.environment) { _, own in own }
            process.currentDirectoryURL = plan.workingDirectory
            let errors = Pipe()
            let sink = sink
            let tool = command.name
            let stream = "\(tool)#\(UUID().uuidString)"
            errors.fileHandleForReading.readabilityHandler = { @Sendable handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    sink.append(data, from: tool, stream: stream)
                }
            }
            process.standardError = errors
            stderrPipes.append(errors)
            processes.append(process)
        }
        for i in 0..<(processes.count - 1) {
            let pipe = Pipe()
            processes[i].standardOutput = pipe
            processes[i + 1].standardInput = pipe
        }
        processes.first?.standardInput = FileHandle.nullDevice
        var output: FileHandle?
        if let url = chain.stdout {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            output = try FileHandle(forWritingTo: url)
            processes.last?.standardOutput = output
        } else {
            processes.last?.standardOutput = FileHandle.nullDevice
        }
        defer { try? output?.close() }

        // Wait for every process; collect exit codes.
        // Each tool in the Activity window, under the run's title; one that never reports back ends as stopped.
        var logged: [Int] = []
        let purpose = ToolLog.purpose ?? plan.title
        defer { for id in logged { ToolLog.shared.end(id, status: -1) } }
        // A step may run two command lines side by side in tasks of its own (the streamed parts). One failing stops every tool
        // running then (`cancelRunningAfterFailure`), but the other task may start its next one just after, before its
        // cancelling reaches it: those tools would wait for ever on a pipe nobody opens. So a cancelled task stops its own.
        let key = UUID()
        defer { chainPIDs[key] = nil }
        let statuses = try await withTaskCancellationHandler { try await withThrowingTaskGroup(of: (Int, Int32, Process.TerminationReason).self) { group in
            var results: [(Int, Int32, Process.TerminationReason)] = []
            let exits = processes.enumerated().map { index, process in
                let (stream, continuation) = AsyncStream.makeStream(of: (Int32, Process.TerminationReason).self)
                process.terminationHandler = { @Sendable finished in
                    continuation.yield((finished.terminationStatus, finished.terminationReason))
                    continuation.finish()
                }
                return (index, stream)
            }
            // A piece that runChains queued just before another piece failed gets here after the group was cancelled:
            // started now, its tools would never be stopped or waited for.
            if Task.isCancelled { throw PipelineError.cancelled }
            for (index, process) in processes.enumerated() {
                do {
                    try process.run()
                } catch {
                    for started in processes where started.isRunning { started.terminate() }
                    throw PipelineError.launch("\(chain.commands[index].name): \(error.localizedDescription)")
                }
                if plan.lowPriority { setpriority(PRIO_PROCESS, id_t(process.processIdentifier), 10) }
                running[process.processIdentifier] = chain.commands[index].name
                chainPIDs[key, default: []].append(process.processIdentifier)
                logged.append(ToolLog.shared.start(chain.commands[index].executable, chain.commands[index].arguments,
                                                   pid: process.processIdentifier, purpose: purpose))
                if isPaused { kill(process.processIdentifier, SIGSTOP) }
            }
            for (index, stream) in exits {
                let pid = processes[index].processIdentifier
                group.addTask {
                    for await (status, reason) in stream {
                        // The process is reaped: its PID may be reused, so pause and cancel must not signal it any more.
                        await self.processEnded(pid)
                        return (index, status, reason)
                    }
                    return (index, -1, .uncaughtSignal)
                }
            }
            for try await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }
        } } onCancel: { Task { await self.stopChain(key) } }
        for process in processes { running[process.processIdentifier] = nil }
        for (index, status, _) in statuses where index < logged.count {
            ToolLog.shared.end(logged[index], status: status, message: status == 0 ? nil : sink.lastLine(of: chain.commands[index].name))
        }
        // Let the last stderr bytes arrive.
        try? await Task.sleep(for: .milliseconds(50))
        if isCancelled { throw PipelineError.cancelled }
        // Ended by a signal from outside (no tool exited with an error of its own; the ones before it in the pipe see SIGPIPE):
        // stopped, not failed.
        let failed = statuses.filter { $0.1 != 0 }
        let outside: Set<Int32> = [SIGTERM, SIGKILL, SIGINT, SIGHUP]
        if !failed.isEmpty, failed.allSatisfy({ $0.2 == .uncaughtSignal }),
           let killed = failed.first(where: { outside.contains($0.1) }) {
            throw PipelineError.stopped(command: chain.commands[killed.0].name, signal: killed.1)
        }
        // The culprit, not a tool that only lost its pipe because the next one ended (SIGPIPE, or its own "Broken pipe"): the
        // first whose words GenACGT can explain, else the first.
        func lostItsPipe(_ index: Int, _ status: Int32, _ reason: Process.TerminationReason) -> Bool {
            reason == .uncaughtSignal && status == SIGPIPE
                || sink.lastLine(of: chain.commands[index].name)?.localizedCaseInsensitiveContains("broken pipe") == true
        }
        let culprits = failed.filter { !lostItsPipe($0.0, $0.1, $0.2) }
        if let failure = culprits.first(where: { sink.lastLine(of: chain.commands[$0.0].name).flatMap(RunFailure.explain) != nil })
            ?? culprits.first ?? failed.first {
            let name = chain.commands[failure.0].name
            throw PipelineError.failed(command: name, status: failure.1, lastLine: sink.lastLine(of: name))
        }
    }
}
