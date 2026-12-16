import Foundation

/// The processor time the app's child processes have used, as the kernel counts it once each has ended.
/// A run reads it at its start and its end: the difference is the run's user and system time, whatever its tools
/// (the run's own pipes are all waited for before the end). It counts every child the app had in that span,
/// so a helper started meanwhile counts too, which is said where the time is written.
public struct CPUTime: Sendable, Equatable {
    public var user: Double
    public var system: Double

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }

    /// The app's children so far.
    public static func children() -> CPUTime {
        var usage = rusage()
        guard getrusage(RUSAGE_CHILDREN, &usage) == 0 else { return CPUTime(user: 0, system: 0) }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return CPUTime(user: seconds(usage.ru_utime), system: seconds(usage.ru_stime))
    }

    /// The time between two readings, never negative.
    public func since(_ start: CPUTime) -> CPUTime {
        CPUTime(user: max(0, user - start.user), system: max(0, system - start.system))
    }

    /// The line a run's log ends with, e.g. "# CPU: 1 h 2 min user, 14 min system (system 22% of the processor time)".
    public var logLine: String {
        let total = user + system
        let share = total > 0 ? Int((system / total * 100).rounded()) : 0
        return "# CPU of the run's tools: \(Self.text(user)) user, \(Self.text(system)) system (system \(share)% of the processor time)"
    }

    /// A step's own line: "CPU 3 h 1 min user, 5 min system (3% system)".
    public var stepLine: String {
        let total = user + system
        let share = total > 0 ? Int((system / total * 100).rounded()) : 0
        return "CPU \(Self.text(user)) user, \(Self.text(system)) system (\(share)% system)"
    }

    static func text(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}
