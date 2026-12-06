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

    /// The moves for a Source folder: every loose file into <root>/<name>. Nothing unless a loose file is a lab's big one
    /// (`KitRelocation.bigFile`): a folder with a note and a few small files is no delivery. Hidden files and folders stay.
    /// Nothing either while the delivery is still arriving (a file being downloaded, or one written in the last two
    /// minutes): the folder watcher asks again once it has settled.
    public static func moves(in root: URL, name: String, now: Date = .now) -> [(from: URL, to: URL)] {
        let folder = ResultsLayout.cleanKit(name)
        guard !folder.isEmpty else { return [] }
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        let loose = items.filter {
            let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
        guard loose.contains(where: { InputScanner.size($0) >= KitRelocation.bigFile }) else { return [] }
        let arriving = loose.contains { file in
            let name = file.lastPathComponent.lowercased()
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            return downloadingSuffixes.contains { name.hasSuffix($0) } || now.timeIntervalSince(changed) < 120
        }
        guard !arriving else { return [] }
        var isDirectory: ObjCBool = false
        let target = root.appending(path: folder, directoryHint: .isDirectory)
        if fm.fileExists(atPath: target.path, isDirectory: &isDirectory), !isDirectory.boolValue { return [] }
        return loose.map { ($0, target.appending(path: $0.lastPathComponent)) }
            .filter { !fm.fileExists(atPath: $0.to.path) }
    }
}
