import Darwin
import Foundation

/// CPU use across every core, from the kernel's tick counters.
/// Each `sample()` returns the busy share since the previous call (0...1).
public struct CPUSampler: Sendable {
    private var last: [UInt64] = []

    public init() {}

    /// CPU use since the last call: all cores together and each core alone.
    public struct Load: Sendable, Equatable {
        /// Busy share of every core together, 0...1.
        public var total: Double
        /// Busy share of each core, 0...1.
        public var cores: [Double]

        public init(total: Double, cores: [Double]) {
            self.total = total
            self.cores = cores
        }

        /// Cores working at least half the time: what "cores in use" means.
        public var busyCores: Int { cores.filter { $0 >= 0.5 }.count }
    }

    /// Load since the last call; nil on the first call or when unreadable.
    public mutating func load() -> Load? {
        guard let ticks = Self.ticks() else { return nil }
        defer { last = ticks }
        guard last.count == ticks.count, !ticks.isEmpty else { return nil }
        var busy: UInt64 = 0, total: UInt64 = 0
        var cores: [Double] = []
        for core in stride(from: 0, to: ticks.count, by: 4) {
            let user = ticks[core] &- last[core], system = ticks[core + 1] &- last[core + 1]
            let idle = ticks[core + 2] &- last[core + 2], nice = ticks[core + 3] &- last[core + 3]
            busy += user + system + nice
            total += user + system + nice + idle
            cores.append(Self.share(busy: user + system + nice, total: user + system + nice + idle) ?? 0)
        }
        guard let share = Self.share(busy: busy, total: total) else { return nil }
        return Load(total: share, cores: cores)
    }

    /// busy / total, clamped to 0...1.
    public static func share(busy: UInt64, total: UInt64) -> Double? {
        total == 0 ? nil : min(1, max(0, Double(busy) / Double(total)))
    }

    /// user, system, idle, nice per core, in that order.
    private static func ticks() -> [UInt64]? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var result: [UInt64] = []
        result.reserveCapacity(Int(count) * 4)
        for core in 0..<Int(count) {
            let base = core * Int(CPU_STATE_MAX)
            for state in [CPU_STATE_USER, CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE] {
                result.append(UInt64(UInt32(bitPattern: info[base + Int(state)])))
            }
        }
        return result
    }
}
