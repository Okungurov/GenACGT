import Foundation

/// Where a kit's Source folder went when it is no longer where its session says (moved to another disk: AKlementev's
/// from ~/GenomeData/Kits to /Volumes/Kits). Found by the files the session's journal listed (names and sizes), in
/// the folders around other kits' Source folders. iCloud's folders, the Trash, and Optimize's archives are never looked
/// in; files GenACGT removed on purpose are not looked for (the caller leaves them out).
public enum KitRelocation {
    /// Files smaller than this say little (an index, a .DS_Store): only the lab's big files count.
    public static let bigFile: Int64 = 50_000_000

    /// The folder holding the most of the kit's big files with the same names and sizes; nil when none holds one.
    /// - Parameters:
    ///   - files: the Source list the session kept (path relative to its Source folder → size).
    ///   - roots: folders to look in, one and two levels down.
    ///   - excluding: folders never taken (Optimize's archive): files put there went on purpose.
    public static func find(missing: URL, files: [String: Int64], roots: [URL], excluding: [String] = []) -> URL? {
        let wanted = files.filter { $0.value >= bigFile }
        guard !wanted.isEmpty else { return nil }
        let fm = FileManager.default
        var seen = Set<String>(), candidates: [URL] = []
        func children(_ folder: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && !isCloud($0) }
        }
        for root in roots where !isCloud(root) && fm.fileExists(atPath: root.path) {
            for child in children(root) {
                for folder in [child] + children(child) where seen.insert(real(folder)).inserted {
                    candidates.append(folder)
                }
            }
        }
        var best: (folder: URL, matched: Int, sameName: Bool)?
        let excluded = excluding.map { real(URL(fileURLWithPath: $0)) }
        for folder in candidates where real(folder) != real(missing)
            && !excluded.contains(where: { real(folder) == $0 || real(folder).hasPrefix($0 + "/") || $0.hasPrefix(real(folder) + "/") }) {
            let matched = wanted.filter { relative, size in InputScanner.size(folder.appending(path: relative)) == size }.count
            guard matched > 0 else { continue }
            let sameName = folder.lastPathComponent == missing.lastPathComponent
            if best == nil || (matched, sameName ? 1 : 0) > (best!.matched, best!.sameName ? 1 : 0) {
                best = (folder, matched, sameName)
            }
        }
        return best?.folder
    }

    /// The kit's old folder when `folder` is that kit moved by hand (14 December 2026: a kit's folder moved from one disk to
    /// another in the Finder, then opened again, made a second session): a file GenACGT recorded for it, 50 MB or more,
    /// lies in `folder` at the same place under it (up to three folders deep), with the same size. The old folder is the
    /// record's path less that place; the one most records agree on wins. nil when no big record is found there.
    public static func movedRoot(records: [(path: String, size: Int64)], in folder: URL) -> String? {
        var votes: [String: Int] = [:]
        for record in records where record.size >= bigFile {
            let parts = record.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            for depth in 1...min(4, max(1, parts.count - 1)) {
                let relative = parts.suffix(depth).joined(separator: "/")
                guard InputScanner.size(folder.appending(path: relative)) == record.size else { continue }
                let old = "/" + parts.dropLast(depth).joined(separator: "/")
                if real(URL(fileURLWithPath: old)) != real(folder) { votes[old, default: 0] += 1 }
                break
            }
        }
        return votes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// A path with its links resolved (/var is /private/var), for comparing folders.
    static func real(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// iCloud Drive and the File Provider folders (a file there may be only in the cloud).
    public static func isCloud(_ url: URL) -> Bool {
        let path = url.path
        return path.contains("/Library/Mobile Documents") || path.contains("/Library/CloudStorage")
    }
}
