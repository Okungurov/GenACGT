import AppKit
import Darwin
import GenACGTKit

/// The memory each other app holds now, for `MemoryAdvice`: every process's footprint (what it uses, its compressed pages
/// included: Activity Monitor's Memory column; resident size leaves the compressed part out, and Safari read 0.1 GB) added to
/// the app responsible for it, so Safari's web pages count as Safari. The responsible app is asked of macOS through a private
/// call (like the temperatures, `Thermals`): without it each app counts its own process alone.
enum OtherAppsMemory {
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: Responsible.self)
    }()

    /// The other apps with windows (Dock apps), GenACGT left out. Reads a few hundred processes' counters: a few milliseconds.
    @MainActor
    static func read() -> [AppMemory] {
        let own = getpid()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .map { ($0.processIdentifier, $0.localizedName ?? $0.bundleURL?.deletingPathExtension().lastPathComponent ?? "An app") }
        let names = Dictionary(apps, uniquingKeysWith: { first, _ in first })
        var totals: [pid_t: Int64] = [:]
        for pid in allPIDs() where pid > 0 {
            let owner = responsible?(pid) ?? pid
            let app = names[owner] != nil ? owner : pid
            guard names[app] != nil, let bytes = footprint(pid) else { continue }
            totals[app, default: 0] += bytes
        }
        return totals.compactMap { pid, bytes in names[pid].map { AppMemory(name: $0, bytes: bytes) } }
    }

    /// The advice for this Mac now, or nil (`MemoryAdvice`).
    @MainActor
    static func advice() -> String? {
        MemoryAdvice.advice(memory: ProcessInfo.processInfo.physicalMemory, others: read())
    }

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return got > 0 ? Array(pids.prefix(Int(got))) : []
    }

    private static func footprint(_ pid: pid_t) -> Int64? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return status == 0 ? Int64(info.ri_phys_footprint) : nil
    }
}
