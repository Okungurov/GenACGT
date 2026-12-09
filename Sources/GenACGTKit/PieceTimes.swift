import Foundation

/// How long the pieces of a step that runs them side by side took, and what the Mac was doing at its start and end: one
/// line for the run's log, so a slow run says whether one piece held it back or every piece was slow (8 December 2026: the
/// M1's export panel step took 11:11 once and 2:38 when the same 40 pieces were run again by hand; the log could not say
/// why).
public struct PieceTimes: Sendable {
    public struct State: Sendable, Equatable {
        /// The 1-minute load average.
        public var load: Double
        public var thermal: ProcessInfo.ThermalState

        public init(load: Double, thermal: ProcessInfo.ThermalState) {
            self.load = load
            self.thermal = thermal
        }

        public static var now: State {
            var loads = [Double](repeating: 0, count: 3)
            _ = getloadavg(&loads, 3)
            return State(load: loads[0], thermal: ProcessInfo.processInfo.thermalState)
        }
    }

    public private(set) var pieces: [(label: String, seconds: Double)] = []

    public init() {}

    public mutating func add(_ label: String, seconds: Double) { pieces.append((label, seconds)) }

    /// "40 pieces, 52 s median (31–78 s, slowest chrY…), load 9.8 → 10.4, thermal nominal → fair"; nil under 4 pieces.
    public func summary(start: State, end: State) -> String? {
        guard pieces.count >= 4 else { return nil }
        let sorted = pieces.map(\.seconds).sorted()
        let median = sorted[sorted.count / 2]
        let slowest = pieces.max { $0.seconds < $1.seconds }!
        func s(_ value: Double) -> String { value < 10 ? String(format: "%.1f s", value) : "\(Int(value.rounded())) s" }
        func t(_ state: ProcessInfo.ThermalState) -> String {
            switch state {
            case .nominal: "nominal"
            case .fair: "fair"
            case .serious: "serious"
            case .critical: "critical"
            @unknown default: "unknown"
            }
        }
        return "   \(pieces.count) pieces: \(s(median)) median (\(s(sorted[0]))–\(s(slowest.seconds)), slowest \(slowest.label)); "
            + "load \(String(format: "%.1f", start.load)) → \(String(format: "%.1f", end.load)), thermal \(t(start.thermal)) → \(t(end.thermal))"
    }

    /// A piece's name in the line: its region (-r chr1:1-20000000) or region file (-R regions_003.tsv), else its number.
    public static func label(_ chain: CommandChain, index: Int) -> String {
        for command in chain.commands {
            if let at = command.arguments.firstIndex(where: { $0 == "-r" || $0 == "-R" }), at + 1 < command.arguments.count {
                let value = command.arguments[at + 1]
                return command.arguments[at] == "-R" ? URL(fileURLWithPath: value).lastPathComponent : value
            }
        }
        return "piece \(index + 1)"
    }
}
