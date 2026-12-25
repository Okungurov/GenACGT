import Foundation
import Synchronization

/// How samtools-rs' minibwa runs on this Mac: on the CPU, or with one of its GPU modes, and with how much memory (22 December
/// 2026, the person's decision: settings per Mac). The SAM is the same at every setting; only time and memory change. A GPU
/// mode pays only when the GPU is fast enough and memory is left for it (genacgt-measurements, 2026-12-22-gpu-or-memory):
/// an M1 Pro's takes three times the CPU's time, an M4 Pro lost to memory.
///
/// A Mac we measured with whole builds takes its settings from `measured`; any other from its own speed test (`Calibration`)
/// and a memory rule; without an answer, the CPU.
public struct MinibwaSettings: Codable, Sendable, Equatable {
    /// SAMTOOLS_RS_ACCEL for minibwa alone; nil: the CPU.
    public var acceleration: String?
    /// `--mem`: 0 (least) to 3; nil: minibwa's own.
    public var memory: Int?
    /// `--inflight`: batches in memory at once, 1 to 3; nil: minibwa's own.
    public var inflight: Int?

    public init(acceleration: String? = nil, memory: Int? = nil, inflight: Int? = nil) {
        self.acceleration = acceleration
        self.memory = memory
        self.inflight = inflight
    }

    public static let cpu = MinibwaSettings()
    public static let rescue = "gpu-rescue"
    public static let extend = "gpu-extd2"

    var arguments: [String] {
        (memory.map { ["--mem=\($0)"] } ?? []) + (inflight.map { ["--inflight=\($0)"] } ?? [])
    }

    /// Macs measured with whole builds, by chip (samtools-rs 0.2.3, 23 December 2026; the records the same in every mode): an M5
    /// Pro's gpu-extd2 takes 19-21% off the aligning, an M1 Pro's gpu-rescue 6.9% off a whole build, where its gpu-extd2 loses.
    static let measured: [String: MinibwaSettings] = [
        "Apple M5 Pro": MinibwaSettings(acceleration: extend),
        "Apple M1 Pro": MinibwaSettings(acceleration: rescue),
    ]

    public static func isMeasured(_ chip: String) -> Bool { measured[chip] != nil }

    /// What a GPU mode asks of a Mac no whole build was measured on: the memory it has, and its share of the CPU's time in the
    /// speed test. The made-up genome says nothing of memory (gpu-extd2 won on chr20 and lost on GRCh38 on an M4 Pro), so
    /// gpu-extd2, 2-3 GB over the CPU, is asked for more of both; gpu-rescue is 0.4-0.7 GB over it, and was the faster one in
    /// whole builds on a Mac with 16 GB (the M1 Pro above), where `room` looks at the memory before each part.
    static let rules: [(mode: String, memoryGB: Int, share: Double)] = [
        (rescue, 16, 0.95),
        (extend, 32, 0.90),
    ]

    /// The memory not taken (`MemorySnapshot.unused`) that a GPU mode asks for as a part of the aligning starts (23 December
    /// 2026, the person's idea: look first, and take the GPU in only when there is room). On an M5 Pro with 24 GB, samtools-rs
    /// 0.2.3's gpu-extd2 (10 GB of its own) was 19% faster than the CPU with nothing else in memory, 11% with 3 GB taken, and
    /// took twice the CPU's time with 6 GB taken: macOS compressed 146 million pages under it. The port's own way back to the
    /// CPU (0.2.3) looks at the GPU's speed, which stays the same then, so it does not see this. gpu-rescue (7.2 GB, the CPU's
    /// mode 6.5) was 8% faster with nothing and with 6 GB taken alike.
    static let room: [String: UInt64] = [
        extend: 16 << 30,
        rescue: 8 << 30,
    ]

    /// What a part starting now runs with: `mode` when its room is there, else gpu-rescue, which takes less, when that fits,
    /// else nil, the CPU; also when macOS is short of memory or gives no answer.
    static func fitting(_ mode: String, memory: MemorySnapshot?) -> String? {
        guard let memory, memory.systemPressureLevel <= 1 else { return nil }
        return [mode, rescue].first { memory.unused >= room[$0] ?? room[extend]! }
    }

    /// The settings for a Mac: the table's, else the fastest GPU mode its speed test allows, else the CPU.
    /// `gpu` is `CalibrationScore.gpuSeconds`: seconds by mode, the CPU's under `Calibration.cpuMode`.
    public static func pick(chip: String, memoryGB: Int, gpu: [String: Double]?) -> MinibwaSettings {
        if let known = measured[chip] { return known }
        guard let gpu, let cpu = gpu[Calibration.cpuMode], cpu > 0 else { return .cpu }
        let allowed = rules.compactMap { rule -> (mode: String, seconds: Double)? in
            guard memoryGB >= rule.memoryGB, let seconds = gpu[rule.mode], seconds > 0, seconds <= cpu * rule.share else { return nil }
            return (rule.mode, seconds)
        }
        guard let best = allowed.min(by: { $0.seconds < $1.seconds }) else { return .cpu }
        // --mem=0 took 0.2 GB off gpu-rescue at no cost in time.
        return MinibwaSettings(acceleration: best.mode, memory: best.mode == rescue ? 0 : nil)
    }

    /// This Mac's, set at launch and after a speed test; the CPU until then.
    private static let current = Mutex<MinibwaSettings>(.cpu)
    public static var here: MinibwaSettings { current.withLock { $0 } }
    public static func use(_ settings: MinibwaSettings) { current.withLock { $0 = settings } }

    /// What Hardware says of them.
    public var title: String {
        switch acceleration {
        case nil: "CPU"
        case Self.rescue: "CPU, mate rescue on the GPU"
        case Self.extend: "CPU, extension on the GPU"
        case let mode?: mode
        }
    }
}
