import Foundation

/// A lab's ZIP brought into the kit's folder: unpacked into a hidden folder beside it first, then its files moved in one by
/// one. Unpacked straight into the kit's folder, ditto wrote over a file of the same name without a word (tried
/// 23 December 2026): a ZIP must never change what is already there.
public enum ZipUnpack {
    /// The hidden folder a ZIP is unpacked in, beside the kit's files (the same disk, so the files then move in an instant).
    public static let workPrefix = ".genacgt-unzip-"

    public static func workFolder(in folder: URL) -> URL {
        folder.appending(path: workPrefix + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
    }

    /// Moves every ordinary file under `work` to the same place under `folder`. A name already taken there keeps its file and
    /// is returned in `kept`, unless both files hold the same bytes. Links are left behind: a ZIP's link may point anywhere.
    public static func moveIn(from work: URL, to folder: URL) throws -> (moved: [URL], kept: [String]) {
        let fm = FileManager.default
        guard let walk = fm.enumerator(atPath: work.path) else { throw CocoaError(.fileReadUnknown) }
        var names: [String] = []
        for case let name as String in walk where walk.fileAttributes?[.type] as? FileAttributeType == .typeRegular { names.append(name) }
        var moved: [URL] = [], kept: [String] = []
        for name in names.sorted() {
            let from = work.appending(path: name), to = folder.appending(path: name)
            if fm.fileExists(atPath: to.path) {
                if !fm.contentsEqual(atPath: from.path, andPath: to.path) { kept.append(name) }
                continue
            }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
            moved.append(to)
        }
        return (moved, kept)
    }

    /// Unpacking folders that a quit or a crash left in the kit's folder: nothing in them is whole, and the ZIP is still there.
    public static func removeLeftovers(in folder: URL) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(workPrefix) {
            try? fm.removeItem(at: folder.appending(path: name))
        }
    }
}
