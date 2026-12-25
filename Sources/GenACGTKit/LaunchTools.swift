import Foundation

/// The bundled tools and data this launch runs with, cloned out of the app at launch (13 December 2026, #25): a plain
/// `brew upgrade` swaps GenACGT.app under a running copy, so a run's later steps ran the new release's tools, and during
/// `brew reinstall` the tools were gone for seconds. A copy per launch (a clone on APFS: no room, no time) keeps one
/// launch on one set of tools; copies of launches that have ended are removed at the next launch, and what still runs from
/// them (a crash, Force Quit) is stopped first.
public enum LaunchTools {
    static let prefix = "launch-"

    /// `bundled` cloned into `folder`/launch-<pid>/BundledResources; nil when it can't be (the bundle's own is then used).
    /// `leftovers` hears of the tools of ended launches that were still running, now stopped.
    public static func snapshot(of bundled: URL, into folder: URL, pid: Int32 = getpid(),
                                isRunning: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
                                leftovers: ([OrphanTools.Found]) -> Void = { _ in }) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            guard let other = Int32(name.dropFirst(prefix.count)), other != pid, !isRunning(other) else { continue }
            // Before 23 December 2026 only the copy went: its samtools and aligner ran on for hours with no GenACGT over them,
            // and the sweep at launch (`AppModel.init`) looked for this launch's programs alone.
            let ended = folder.appending(path: name)
            let running = OrphanTools.end(OrphanTools.find(in: ended))
            if !running.isEmpty { leftovers(running) }
            try? fm.removeItem(at: ended)
        }
        let mine = folder.appending(path: prefix + String(pid), directoryHint: .isDirectory)
        let target = mine.appending(path: bundled.lastPathComponent, directoryHint: .isDirectory)
        try? fm.removeItem(at: mine)
        do {
            try fm.createDirectory(at: mine, withIntermediateDirectories: true)
            try fm.copyItem(at: bundled, to: target)   // clonefile on APFS
            return target
        } catch {
            try? fm.removeItem(at: mine)
            return nil
        }
    }
}
