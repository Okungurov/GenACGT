import Darwin
import Foundation

/// GenACGT's tools still running with no GenACGT over them. Quitting stops a run's tools (`AppDelegate.applicationShouldTerminate`),
/// but an app that ended otherwise (a crash, Force Quit, kill -9, a restart of the Mac's session) leaves them going: macOS hands
/// them to launchd, and samtools or the aligner go on for hours, holding cores and memory and writing into a Temp folder no run
/// will read. The next launch marks the run interrupted (`SessionVault.markInterruptedRuns`); this finds its tools.
///
/// Only the app's own bundled programs, by their path, and only those whose parent is launchd (pid 1): the tools of a GenACGT
/// still running, a second copy or a test run, have that app as their parent and are never touched.
public enum OrphanTools {
    public struct Found: Sendable, Equatable {
        public var pid: Int32
        public var path: String

        public init(pid: Int32, path: String) {
            self.pid = pid
            self.path = path
        }

        /// "samtools (12345)".
        public var text: String { "\(URL(fileURLWithPath: path).lastPathComponent) (\(pid))" }
    }

    /// The running processes whose program is one of `programs` and whose parent is launchd.
    public static func find(programs: [URL]) -> [Found] {
        let wanted = Set(programs.map(canonical))
        guard !wanted.isEmpty else { return [] }
        return allPIDs().compactMap { pid in
            guard pid > 1, parent(of: pid) == 1, let path = path(of: pid), wanted.contains(path) else { return nil }
            return Found(pid: pid, path: path)
        }
    }

    /// The running processes whose program lies in `folder` and whose parent is launchd: the tools an ended launch ran from its
    /// own copy (`LaunchTools`). Asked before that copy is deleted: afterwards macOS no longer tells their path.
    public static func find(in folder: URL) -> [Found] {
        let inside = canonical(folder) + "/"
        return allPIDs().compactMap { pid in
            guard pid > 1, parent(of: pid) == 1, let path = path(of: pid), path.hasPrefix(inside) else { return nil }
            return Found(pid: pid, path: path)
        }
    }

    /// Stops them and waits until they are gone, those that don't listen by SIGKILL after `patience` seconds: a build that goes
    /// on (`CarryOn`) writes into the very folder they wrote into.
    @discardableResult
    public static func end(_ found: [Found], patience: Double = 2) -> [Found] {
        let stopped = stop(found)
        func alive() -> [Found] { stopped.filter { path(of: $0.pid) == $0.path } }
        let limit = Date.now.addingTimeInterval(patience)
        while !alive().isEmpty, Date.now < limit { usleep(20_000) }
        for process in alive() { kill(process.pid, SIGKILL) }
        return stopped
    }

    /// Stops them: SIGCONT first (one the RAM guard had paused would not act on SIGTERM until it ran again), then SIGTERM.
    /// Returns those that took the signal.
    @discardableResult
    public static func stop(_ found: [Found]) -> [Found] {
        var stopped: [Found] = []
        for process in found {
            kill(process.pid, SIGCONT)
            if kill(process.pid, SIGTERM) == 0 { stopped.append(process) }
        }
        return stopped
    }

    static func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Array(pids.prefix(Int(got))) : []
    }

    /// The process's parent, or nil when it cannot be read (gone, or another user's).
    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// The process's program, its links resolved, or nil.
    static func path(of pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE (4 × MAXPATHLEN).
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return canonical(URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self)))
    }
}
