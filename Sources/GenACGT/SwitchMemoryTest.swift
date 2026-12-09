import Darwin
import Foundation
import GenACGTKit

/// Memory over kit switches, for agents (9 December 2026: GenACGT grew from 190 to 552 MB during a build while the
/// person opened six new kits one after another; the build's own steps added nothing). Test stores only.
///   APP_STORE=/tmp/x.sqlite APP_SWITCH_MEMORY=30 GenACGT
/// opens the store's sessions in turn, 30 times in all, each left `APP_SWITCH_SETTLE` seconds (4), then quits.
///   APP_STORE=/tmp/x.sqlite APP_SWITCH_KITS=/tmp/a,/tmp/b APP_SWITCH_SETTLE=15 APP_SWITCH_AFTER=300 GenACGT
/// opens each folder as a new kit (as File › Open Kit… does), one after another, then waits `APP_SWITCH_AFTER` seconds.
/// GenACGT's footprint and peak are printed every second (lines MEM), each switch as a SWITCH line.
enum SwitchMemoryTest {
    static func runIfRequested(model: AppModel) {
        let env = ProcessInfo.processInfo.environment
        let count = env["APP_SWITCH_MEMORY"].flatMap(Int.init) ?? 0
        let kits = env["APP_SWITCH_KITS"].map { $0.split(separator: ",").map { URL(fileURLWithPath: String($0), isDirectory: true) } } ?? []
        guard count > 0 || !kits.isEmpty else { return }
        guard Store.isOverridden, kits.allSatisfy(Store.isTemporary) else {
            print("APP_SWITCH refused: APP_STORE and the kits must be in /tmp")
            return
        }
        let settle = env["APP_SWITCH_SETTLE"].flatMap(Double.init) ?? 4
        let after = env["APP_SWITCH_AFTER"].flatMap(Double.init) ?? 0
        let start = Date()
        let line: @Sendable (String) -> Void = { text in report(text, since: start) }
        Task.detached {
            while true {
                try? await Task.sleep(for: .seconds(1))
                let running = ToolLog.shared.snapshot().running.map { "\($0.purpose ?? "?"): \($0.title)" }
                line("MEM [" + running.joined(separator: " | ") + "]")
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await model.workspaceLoaded()
            line("SWITCH 0 start")
            if !kits.isEmpty {
                for (i, kit) in kits.enumerated() {
                    model.loadReads(SourceFolder.narrowed(kit), from: nil)
                    await model.workspaceLoaded()
                    line("SWITCH \(i + 1) open \(kit.lastPathComponent)")
                    try? await Task.sleep(for: .seconds(settle))
                }
            } else {
                let sessions = model.sessions.sorted { $0.name < $1.name }
                for i in 1...max(1, count) where !sessions.isEmpty {
                    let session = sessions[(i - 1) % sessions.count]
                    model.selection = .session(session.id)
                    await model.workspaceLoaded()
                    try? await Task.sleep(for: .seconds(settle))
                    line("SWITCH \(i) \(session.name)")
                }
            }
            try? await Task.sleep(for: .seconds(after))
            line("END")
            exit(0)
        }
    }

    nonisolated private static func report(_ text: String, since start: Date) {
        let now = megabytes()
        print(String(format: "%6.1f", Date().timeIntervalSince(start)) + " \(text) footprint \(now.now) MB peak \(now.peak) MB")
        fflush(stdout)
    }

    nonisolated private static func megabytes() -> (now: UInt64, peak: UInt64) {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_CURRENT, $0) }
        }
        return result == 0 ? (info.ri_phys_footprint >> 20, info.ri_lifetime_max_phys_footprint >> 20) : (0, 0)
    }
}
