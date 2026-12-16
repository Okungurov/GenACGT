import Darwin
import Foundation

/// What this Mac has: chip, cores by kind, and installed memory.
/// Read once at launch with `HardwareProfile.current()`.
public struct HardwareProfile: Sendable, Equatable {
    public var chip: String
    public var model: String
    /// Cores the scheduler can use, all clusters together.
    public var totalCores: Int
    /// Cores outside an "Efficiency" cluster (M5 Pro: Super + Performance = 18).
    public var performanceCores: Int
    /// Cores in a cluster macOS names "Efficiency" (M1 Pro: 2; M5 Pro: none).
    public var efficiencyCores: Int

    /// A parts build sorts a part beside the next one's alignment only with no efficiency cores: there a thread pushed onto one holds the
    /// aligner's whole batch back (`Pipelines.AlignRequest.sortBesideAligner`).
    public var sortsBesideAligner: Bool { efficiencyCores == 0 }
    /// Core clusters as macOS names them, fastest first: [("Super", 6), ("Performance", 12)].
    public var clusters: [CoreCluster]
    /// Installed memory in bytes.
    public var physicalMemory: UInt64

    public struct CoreCluster: Sendable, Equatable {
        public var name: String
        public var cores: Int
        public init(name: String, cores: Int) {
            self.name = name
            self.cores = cores
        }
        public var isEfficiency: Bool { name.lowercased().hasPrefix("efficiency") }
        /// A name GenACGT knows (Super, Performance, Efficiency): a chip that names its clusters otherwise is counted as
        /// all fast cores, which may be wrong for it.
        public var isKnown: Bool { ["super", "performance", "efficiency"].contains { name.lowercased().hasPrefix($0) } }
    }

    public init(chip: String, model: String, totalCores: Int, performanceCores: Int,
                efficiencyCores: Int, physicalMemory: UInt64, clusters: [CoreCluster]? = nil) {
        self.chip = chip
        self.model = model
        self.totalCores = max(1, totalCores)
        self.performanceCores = max(0, performanceCores)
        self.efficiencyCores = max(0, efficiencyCores)
        self.physicalMemory = physicalMemory
        self.clusters = clusters ?? [CoreCluster(name: "Performance", cores: performanceCores)]
            + (efficiencyCores > 0 ? [CoreCluster(name: "Efficiency", cores: efficiencyCores)] : [])
    }

    /// From named clusters: efficiency cores are those in a cluster named "Efficiency".
    public init(chip: String, model: String, clusters: [CoreCluster], physicalMemory: UInt64) {
        let total = clusters.map(\.cores).reduce(0, +)
        let efficiency = clusters.filter(\.isEfficiency).map(\.cores).reduce(0, +)
        self.init(chip: chip, model: model, totalCores: total, performanceCores: total - efficiency,
                  efficiencyCores: efficiency, physicalMemory: physicalMemory, clusters: clusters)
    }


    /// "18 (6 Super, 12 Performance)"
    public var coreSummary: String {
        clusters.count > 1 ? "\(totalCores) (\(clusters.map { "\($0.cores) \($0.name)" }.joined(separator: ", ")))" : "\(totalCores)"
    }

    public static func current() -> HardwareProfile {
        let total = Sysctl.int("hw.activecpu") ?? ProcessInfo.processInfo.activeProcessorCount
        let levels = Sysctl.int("hw.nperflevels") ?? 1
        let memory = Sysctl.int("hw.memsize").map { UInt64($0) } ?? ProcessInfo.processInfo.physicalMemory
        let chip = Sysctl.string("machdep.cpu.brand_string") ?? "Unknown chip"
        let model = Sysctl.string("hw.model") ?? "Mac"
        // Apple silicon names each cluster: "Performance"/"Efficiency" (M1–M4), "Super"/"Performance" (M5 Pro/Max).
        var clusters: [CoreCluster] = []
        for level in 0..<max(1, levels) {
            guard let cores = Sysctl.int("hw.perflevel\(level).physicalcpu") else { continue }
            clusters.append(CoreCluster(name: Sysctl.string("hw.perflevel\(level).name") ?? (level == 0 ? "Performance" : "Efficiency"), cores: cores))
        }
        guard !clusters.isEmpty, clusters.map(\.cores).reduce(0, +) == total else {
            return HardwareProfile(chip: chip, model: model, totalCores: total, performanceCores: total,
                                   efficiencyCores: 0, physicalMemory: memory)
        }
        return HardwareProfile(chip: chip, model: model, clusters: clusters, physicalMemory: memory)
    }
}

/// Memory in use right now, counted the way Activity Monitor counts it.
public struct MemorySnapshot: Sendable, Equatable {
    public var physical: UInt64
    /// App memory, wired memory, and compressed memory.
    public var used: UInt64
    /// What the system reports: 1 normal, 2 warning, 4 critical (0 when unknown).
    public var systemPressureLevel: Int
    /// The kernel's free-memory level in percent (`kern.memorystatus_level`, what `memory_pressure`
    /// prints as "memory free percentage"). It counts memory macOS can get back by compressing
    /// idle apps and dropping caches, which "used" does not. nil when unknown.
    public var freePercent: Int?

    public init(physical: UInt64, used: UInt64, systemPressureLevel: Int = 0, freePercent: Int? = nil) {
        self.physical = physical
        self.used = min(used, physical)
        self.systemPressureLevel = systemPressureLevel
        self.freePercent = freePercent.map { min(100, max(0, $0)) }
    }

    /// Memory a run can get: the kernel's free level when known, else installed minus used.
    public var available: UInt64 {
        let unused = physical - used
        guard let freePercent else { return unused }
        return max(unused, physical / 100 * UInt64(freePercent))
    }
    /// Installed less app, wired, and compressed memory: what is not taken now. Lower than `available`, which also counts
    /// what macOS could compress (15 December 2026: on the M1 the kernel's level read 75-84% while 60 MB were free and
    /// the Mac swapped 3.8 GB under a build's sorts).
    public var unused: UInt64 { physical - used }
    public var availableFraction: Double { physical == 0 ? 0 : Double(available) / Double(physical) }

    /// The higher of the system's own level and a level from free memory.
    public var pressure: MemoryPressure {
        let fromSystem: MemoryPressure = switch systemPressureLevel {
        case 4...: .critical
        case 2...: .warning
        default: .normal
        }
        let fromFree: MemoryPressure = switch availableFraction {
        case ..<0.08: .critical
        case ..<0.15: .warning
        default: .normal
        }
        return max(fromSystem, fromFree)
    }

    private static let host = mach_host_self()

    public static func current(physical: UInt64) -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        let used = (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        return MemorySnapshot(physical: physical, used: used,
                              systemPressureLevel: Sysctl.int("kern.memorystatus_vm_pressure_level") ?? 0,
                              freePercent: Sysctl.int("kern.memorystatus_level"))
    }
}

enum Sysctl {
    static func int(_ name: String) -> Int? {
        var buffer = [UInt8](repeating: 0, count: 8)
        var size = buffer.count
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw in
            switch size {
            case 4: Int(raw.loadUnaligned(as: Int32.self))
            case 8: Int(raw.loadUnaligned(as: Int64.self))
            default: nil
            }
        }
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
