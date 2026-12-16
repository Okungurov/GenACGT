import Foundation

/// One file of reads opened as a kit (Open Kit…, Open With, the Dock icon): a lab often gives one CRAM or BAM, and it lands in
/// Downloads among everything else (13 December 2026, #9). A kit is a folder, so the file's folder is the kit when nothing
/// else in it is reads and it is no folder of the person's own (Downloads, Desktop, Documents, home); else the file and the
/// files named after it (its index, its MD5; a FASTQ's mate) go into a folder of their own beside it, once the person agrees.
public enum SingleFileKit {
    public enum Plan: Equatable {
        /// The file's folder is the kit's Source as it is.
        case folder(URL)
        /// A folder made beside the file for it, and the files that go into it (a rename on the same disk).
        case separate(folder: URL, moves: [Move])
        /// Not a file of reads GenACGT opens as a kit.
        case notReads
    }

    public struct Move: Equatable, Sendable {
        public var from: URL
        public var to: URL
    }

    /// Folders of the person's own that are never a kit's Source by themselves.
    static let ownFolders = ["Downloads", "Desktop", "Documents"]

    public static func plan(for file: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Plan {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        let loose = items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        let groups = InputScanner.classify(loose)
        let name = file.lastPathComponent
        guard let mine = groups.first(where: { $0.files.contains { $0.lastPathComponent == name } }) else { return .notReads }
        let others = groups.contains { group in !group.files.contains { $0.lastPathComponent == name } }
        let isOwn = folder.standardizedFileURL.path == home.standardizedFileURL.path
            || (ownFolders.contains(folder.lastPathComponent) && folder.deletingLastPathComponent().standardizedFileURL.path == home.standardizedFileURL.path)
        if !others, !isOwn { return .folder(folder) }
        let reads = Set(mine.files.map(\.lastPathComponent))
        let going = loose.filter { LabFolder.isNamedAfter($0.lastPathComponent, reads: reads) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var target = folder.appending(path: kitName(for: mine.files.map(\.lastPathComponent)), directoryHint: .isDirectory)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appending(path: kitName(for: mine.files.map(\.lastPathComponent)) + " \(n)", directoryHint: .isDirectory)
            n += 1
        }
        return .separate(folder: target, moves: going.map { Move(from: $0, to: target.appending(path: $0.lastPathComponent)) })
    }

    /// The new folder's name: the file's name without its kind (MyHeritage_full_sequencing.cram → MyHeritage_full_sequencing),
    /// a pair's without its mate's mark (sample_R1.fastq.gz → sample).
    static func kitName(for names: [String]) -> String {
        var stem = names.sorted().first ?? "Kit"
        for suffix in [".gz", ".fastq", ".fq", ".bam", ".cram", ".zip"] where stem.lowercased().hasSuffix(suffix) {
            stem = String(stem.dropLast(suffix.count))
        }
        for suffix in [".gz", ".fastq", ".fq"] where stem.lowercased().hasSuffix(suffix) { stem = String(stem.dropLast(suffix.count)) }
        if names.count > 1, let mark = stem.range(of: #"[._-]R?1$"#, options: [.regularExpression, .caseInsensitive]) {
            stem = String(stem[..<mark.lowerBound])
        }
        return stem.isEmpty ? "Kit" : stem
    }

    /// Carries out a plan's moves: the folder made, each file renamed into it; all or nothing.
    public static func separate(folder: URL, moves: [Move]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: [Move] = []
        do {
            for move in moves {
                try fm.moveItem(at: move.from, to: move.to)
                done.append(move)
            }
        } catch {
            for back in done.reversed() { try? fm.moveItem(at: back.to, to: back.from) }
            if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
            throw error
        }
    }
}
