import Foundation

/// Every external tool GenACGT starts (samtools, bcftools, the aligners, java for PharmCAT), while it runs and after:
/// what it is, why it runs, its whole command, how long it took, and how it ended. The Activity window shows it.
/// Kept for this launch only, the last 300 finished.
public final class ToolLog: @unchecked Sendable {
    public static let shared = ToolLog()

    /// Why the tools started inside it run: "Statistics of X.cram", "Y haplogroup of X.cram", a run's title.
    @TaskLocal public static var purpose: String?

    public struct Entry: Sendable, Identifiable, Equatable {
        public let id: Int
        /// The program: "samtools", "bcftools", "java".
        public let tool: String
        public let arguments: [String]
        public let purpose: String?
        public let pid: Int32
        public let started: Date
        public var ended: Date?
        /// 0 for success; nil while it runs.
        public var status: Int32?
        /// The last lines it wrote to stderr, when it failed.
        public var message: String?

        public var isRunning: Bool { ended == nil }

        /// "samtools coverage", "bcftools call", "pharmcat -vcf" (a jar java runs): the program and what it was asked to do.
        public var title: String {
            if tool == "java", let jar = arguments.firstIndex(of: "-jar"), arguments.count > jar + 1 {
                let name = URL(fileURLWithPath: arguments[jar + 1]).deletingPathExtension().lastPathComponent
                return ([name] + arguments.dropFirst(jar + 2).prefix(1)).joined(separator: " ")
            }
            guard let sub = arguments.first, !sub.hasPrefix("-"), !sub.contains("/") else { return tool }
            return "\(tool) \(sub)"
        }

        /// The file it works on: the last argument that is a BAM, CRAM, VCF, or FASTQ (an index path after ## is left out).
        public var file: URL? {
            let kinds = ["bam", "cram", "bcf", "vcf", "gz", "fastq", "fq", "fa", "fasta"]
            // What follows an output flag is written, not read (fastq -1 R1.fastq.gz), and no progress of reading comes from it.
            let outputs: Set<String> = ["-1", "-2", "-0", "-s", "-o", "-O"]
            let candidates = arguments.indices.filter { $0 == 0 || !outputs.contains(arguments[$0 - 1]) }.map { arguments[$0] }
            return candidates.reversed().lazy
                .map { String($0.split(separator: "#").first ?? Substring($0)) }
                .first { $0.hasPrefix("/") && kinds.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
                .map { URL(fileURLWithPath: $0) }
        }

        /// The whole command, as it could be pasted into Terminal.
        public var command: String {
            ([tool] + arguments).map { $0.contains(where: { " '\"$".contains($0) }) ? "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" : $0 }
                .joined(separator: " ")
        }

        public func duration(at date: Date = .now) -> TimeInterval { (ended ?? date).timeIntervalSince(started) }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var next = 0
    private static let kept = 300

    public init() {}

    /// A tool started: its entry's id, to end it with.
    @discardableResult
    public func start(_ executable: URL, _ arguments: [String], pid: Int32, purpose: String? = ToolLog.purpose) -> Int {
        lock.withLock {
            next += 1
            entries.append(Entry(id: next, tool: executable.lastPathComponent, arguments: arguments, purpose: purpose, pid: pid, started: .now))
            let done = entries.filter { !$0.isRunning }
            if done.count > Self.kept, let oldest = done.min(by: { $0.ended! < $1.ended! }) { entries.removeAll { $0.id == oldest.id } }
            return next
        }
    }

    /// It ended (once: a second call is ignored).
    public func end(_ id: Int, status: Int32, message: String? = nil) {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].isRunning else { return }
            entries[index].ended = .now
            entries[index].status = status
            if status != 0, let message {
                let lines = message.split(separator: "\n").suffix(6).joined(separator: "\n")
                entries[index].message = lines.isEmpty ? nil : String(lines)
            }
        }
    }

    /// What runs now (oldest first), and what ended (the last to end first).
    public func snapshot() -> (running: [Entry], done: [Entry]) {
        lock.withLock {
            (entries.filter(\.isRunning), entries.filter { !$0.isRunning }.sorted { ($0.ended!, $0.id) > ($1.ended!, $1.id) })
        }
    }

    public func clearFinished() {
        lock.withLock { entries.removeAll { !$0.isRunning } }
    }
}
