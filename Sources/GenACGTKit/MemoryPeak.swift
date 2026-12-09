import Darwin
import Foundation

/// The resident memory of the tools a run starts, sampled while they run, so the run's log says the most they held together
/// (5 December 2026: a run's log had no memory, so a peak of 600 MB could not be checked afterwards).
public final class MemoryPeak: @unchecked Sendable {
    public struct Sample: Sendable, Equatable {
        public let name: String
        public let bytes: UInt64
        public init(name: String, bytes: UInt64) {
            self.name = name
            self.bytes = bytes
        }
    }

    private let lock = NSLock()
    private var total: UInt64 = 0
    private var processesAtTotal = 0
    private var largest: UInt64 = 0
    private var largestName = ""
    private var app: UInt64 = 0
    private var appPeak: UInt64 = 0

    public init() {}

    /// The app's own physical footprint (what Activity Monitor calls Memory), sampled through the run and its steps.
    public func recordApp(_ bytes: UInt64) {
        lock.withLock {
            app = bytes
            appPeak = max(appPeak, bytes)
        }
    }

    /// The line a step ends with: the app's footprint now and its peak so far, so growth shows step by step.
    public var appLine: String? {
        lock.withLock {
            guard app > 0 else { return nil }
            return "   GenACGT's memory now \(Self.megabytes(app)) MB, most so far \(Self.megabytes(appPeak)) MB"
        }
    }

    /// Records one sample: the tools running at that moment and what each holds.
    public func record(_ samples: [Sample]) {
        guard !samples.isEmpty else { return }
        let sum = samples.reduce(UInt64(0)) { $0 + $1.bytes }
        let biggest = samples.max { $0.bytes < $1.bytes }
        lock.withLock {
            if sum > total {
                total = sum
                processesAtTotal = samples.count
            }
            if let biggest, biggest.bytes > largest {
                largest = biggest.bytes
                largestName = biggest.name
            }
        }
    }

    /// The line the run's log ends with, or nil when nothing was sampled.
    public var summary: String? {
        lock.withLock {
            var lines: [String] = []
            if total > 0 {
                lines.append("# Peak memory of the tools together \(Self.megabytes(total)) MB (\(processesAtTotal) running at once); "
                    + "largest single \(Self.megabytes(largest)) MB, \(largestName)")
            }
            if appPeak > 0 {
                lines.append("# Peak memory of GenACGT itself (footprint) \(Self.megabytes(appPeak)) MB")
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    static func megabytes(_ bytes: UInt64) -> String {
        (bytes >> 20).formatted()
    }

    /// Resident memory of a process as the kernel reports it, or nil when it has ended.
    public static func residentBytes(of pid: Int32) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return info.pti_resident_size
    }

    /// Physical footprint of a process (the figure Activity Monitor shows as Memory), or nil when it cannot be read.
    public static func footprintBytes(of pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// One sample of the named processes; those that have ended are left out.
    public static func sample(_ processes: [(name: String, pid: Int32)]) -> [Sample] {
        processes.compactMap { process in
            residentBytes(of: process.pid).map { Sample(name: process.name, bytes: $0) }
        }
    }
}
