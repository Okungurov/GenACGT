import Darwin
import Foundation

/// What one step of a run cost besides time and processor (15 December 2026: a whole build on the M1 spent 14% of its
/// processor time in the system and its aligning 3%, and the run's log could not tell which step held the rest):
/// the bytes its tools read from and wrote to disk, the most memory they held together, and how much the Mac's memory
/// compressor worked meanwhile. Sampled with the run's memory every 3 seconds; a tool's disk bytes are its last sample,
/// so the last 3 seconds of a tool that ends are not counted.
public final class StepGauge: @unchecked Sendable {
    private let lock = NSLock()
    /// Each tool's bytes read and written so far, by pid, for the step.
    private var disk: [Int32: (read: UInt64, written: UInt64)] = [:]
    private var peak: UInt64 = 0
    private var compressorAtStart: (compressions: UInt64, decompressions: UInt64)?

    public init() {}

    /// A new step begins.
    public func start() {
        lock.withLock {
            disk = [:]
            peak = 0
            compressorAtStart = Self.compressor()
        }
    }

    /// One sample of the tools running now.
    public func record(_ pids: [Int32]) {
        var resident: UInt64 = 0
        var seen: [Int32: (UInt64, UInt64)] = [:]
        for pid in pids {
            guard let usage = Self.usage(of: pid) else { continue }
            resident += usage.ri_resident_size
            seen[pid] = (usage.ri_diskio_bytesread, usage.ri_diskio_byteswritten)
        }
        lock.withLock {
            peak = max(peak, resident)
            for (pid, bytes) in seen { disk[pid] = (bytes.0, bytes.1) }
        }
    }

    /// The step's line: "Disk 41.2 GB read, 38.0 GB written · tools at most 7,912 MB · compressor 2.1 M pages in, 2.2 M out".
    public var line: String {
        lock.withLock {
            let read = disk.values.reduce(UInt64(0)) { $0 + $1.read }
            let written = disk.values.reduce(UInt64(0)) { $0 + $1.written }
            var parts = ["Disk \(Self.gigabytes(read)) read, \(Self.gigabytes(written)) written by the tools"]
            if peak > 0 { parts.append("tools at most \((peak >> 20).formatted()) MB") }
            if let start = compressorAtStart, let now = Self.compressor() {
                let into = now.compressions &- start.compressions, out = now.decompressions &- start.decompressions
                parts.append("the Mac's memory compressor \(Self.millions(into)) pages in, \(Self.millions(out)) out")
            }
            return parts.joined(separator: " · ")
        }
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        bytes >= 1 << 30 ? String(format: "%.1f GB", Double(bytes) / Double(1 << 30)) : "\((bytes >> 20).formatted()) MB"
    }

    static func millions(_ pages: UInt64) -> String {
        pages >= 1_000_000 ? String(format: "%.1f M", Double(pages) / 1_000_000) : pages.formatted()
    }

    static func usage(of pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info : nil
    }

    /// The Mac's memory compressor so far: pages compressed and decompressed since it started.
    static func compressor() -> (compressions: UInt64, decompressions: UInt64)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return (UInt64(stats.compressions), UInt64(stats.decompressions))
    }
}
