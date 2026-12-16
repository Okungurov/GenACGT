import Foundation

/// The lab's files lying loose in a kit's Source folder (an unzipped delivery: the CRAM beside the folders GenACGT makes) go
/// into a folder of their own named for the kit, so the Source's root holds that folder and GenACGT's, and nothing loose.
/// A rename on the same disk: nothing is copied, nothing is changed in a file.
public enum LabFolder {
    /// Names a download still being written carries (Chrome, Firefox, Safari's inner file, Transmission, wget, aria2,
    /// Opera, partial copies): a file moved from under its writer breaks the download.
    public static let downloadingSuffixes = [".crdownload", ".part", ".partial", ".download", ".opdownload", ".aria2", ".tmp", ".!qb"]

    /// A file a download is still writing, by its name (a path inside a folder too).
    public static func isDownloading(_ name: String) -> Bool {
        let lower = name.lowercased()
        return downloadingSuffixes.contains { lower.hasSuffix($0) }
    }

    /// The folder the lab's files go into: <root>/<the kit's name, cleaned>. Nil for a name that cleans to nothing.
    public static func folder(in root: URL, name: String) -> URL? {
        let folder = ResultsLayout.cleanKit(name)
        return folder.isEmpty ? nil : root.appending(path: folder, directoryHint: .isDirectory)
    }

    /// The moves for a Source folder: the lab's loose files into <root>/<name>, sorted by name. The lab's files are its
    /// reads (`InputScanner.classify`) and the files named after them (`X.cram.crai`, `X.bai`, `X.cram.md5`); nothing else
    /// in the folder moves (13 December 2026: with ~/Downloads as a kit's Source, every loose file there, a tax return and a
    /// passport scan among them, went into Downloads/Downloads). Nothing unless one of the reads is a big one
    /// (`KitRelocation.bigFile`): a folder with a note and a few small files is no delivery. Hidden files and folders stay.
    /// Nothing either while the delivery is still arriving (a file being downloaded, or one written in the last two
    /// minutes): the folder watcher asks again once it has settled. And nothing when a name is taken in the kit's folder:
    /// the CRAM stayed while its index went in alone (13 December 2026), so the lab's files move together or not at all.
    public static func moves(in root: URL, name: String, now: Date = .now) -> [(from: URL, to: URL)] {
        guard let target = folder(in: root, name: name) else { return [] }
        // Source already is the kit's folder (it narrowed into the one made earlier): the files are in it, not loose.
        guard ResultsLayout.cleanKit(root.lastPathComponent) != target.lastPathComponent else { return [] }
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        let loose = items.filter {
            let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
        let reads = Set(InputScanner.classify(loose).flatMap(\.files).map(\.lastPathComponent))
        guard loose.contains(where: { reads.contains($0.lastPathComponent) && InputScanner.size($0) >= KitRelocation.bigFile }) else { return [] }
        let lab = loose.filter { isNamedAfter($0.lastPathComponent, reads: reads) }
        let arriving = loose.contains { file in
            let name = file.lastPathComponent.lowercased()
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            return downloadingSuffixes.contains { name.hasSuffix($0) } || now.timeIntervalSince(changed) < 120
        }
        guard !arriving else { return [] }
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDirectory), !isDirectory.boolValue { return [] }
        let planned = lab.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0, target.appending(path: $0.lastPathComponent)) }
        guard !planned.contains(where: { fm.fileExists(atPath: $0.1.path) }) else { return [] }
        return planned.map { (from: $0.0, to: $0.1) }
    }

    /// A read, or a file named after one: its full name or its name without the last extension, then a dot and more
    /// (`X.cram` → `X.cram.crai`, `X.crai`; `X.fastq.gz` → `X.fastq.gz.md5`).
    public static func isNamedAfter(_ name: String, reads: Set<String>) -> Bool {
        if reads.contains(name) { return true }
        return reads.contains { read in
            let stem = (read as NSString).deletingPathExtension
            return name.hasPrefix(read + ".") || (!stem.isEmpty && name.hasPrefix(stem + "."))
        }
    }

    /// What `tuck` did: the files it moved, or the one it could not move and why (then nothing moved).
    public struct Tuck {
        public var moved: [(from: URL, to: URL)]
        public var failure: (file: URL, reason: String)?
    }

    /// Carries out `moves`: the kit's folder made, each file renamed into it. All or nothing: when a file cannot be moved
    /// (locked in the Finder, an ACL, a folder GenACGT may not write in), the files already moved go back, the folder made
    /// for them goes when it is left empty, and the reason comes back for the kit's history (13 December 2026: each failure
    /// was dropped with `try?`, so a locked CRAM was tried again on every refresh without a word).
    public static func tuck(in root: URL, name: String, now: Date = .now) -> Tuck {
        let planned = moves(in: root, name: name, now: now)
        guard let first = planned.first else { return Tuck(moved: [], failure: nil) }
        let fm = FileManager.default
        let folder = first.to.deletingLastPathComponent()
        let made = !fm.fileExists(atPath: folder.path)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return Tuck(moved: [], failure: (first.from, reason(error)))
        }
        var done: [(from: URL, to: URL)] = []
        for move in planned {
            do {
                try fm.moveItem(at: move.from, to: move.to)
                done.append(move)
            } catch {
                for back in done.reversed() { try? fm.moveItem(at: back.to, to: back.from) }
                if made, (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
                return Tuck(moved: [], failure: (move.from, reason(error)))
            }
        }
        return Tuck(moved: done, failure: nil)
    }

    /// Why a move failed, in words a person can act on. Foundation names the folder ("you don't have permission to access
    /// Kit") when the file itself is locked.
    static func reason(_ error: Error) -> String {
        let error = error as NSError
        let posix = (error.domain == NSPOSIXErrorDomain ? error : error.userInfo[NSUnderlyingErrorKey] as? NSError)
            .flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil }
        switch posix {
        case Int(EPERM): return "it is locked (Finder › Get Info › Locked) or macOS does not allow changing it"
        case Int(EACCES): return "its permissions, or its folder's, do not allow moving it"
        case Int(EROFS): return "its disk is read-only"
        default: return error.localizedDescription
        }
    }
}
