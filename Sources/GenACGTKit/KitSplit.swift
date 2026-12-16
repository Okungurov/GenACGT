import Foundation

/// One folder holding several people's kits loose side by side (twenty CRAMs of a project, a lab's batch; 14 December 2026,
/// the person's question): a kit is a folder, so each person's reads go into a folder of their own inside it, named by the
/// kit, and each becomes a kit of its own. Until then the folder is no kit: its card would mix twenty people's facts.
public enum KitSplit {
    /// One person's reads at the folder's top, by the kit their headers (or file names) name.
    public struct Kit: Equatable, Sendable {
        public var id: String
        public var reads: [URL]
        public init(id: String, reads: [URL]) {
            self.id = id
            self.reads = reads
        }
    }

    /// A kit's folder and the files that go into it.
    public struct Part: Equatable, Sendable {
        public var kit: String
        public var folder: URL
        public var moves: [Move]
    }

    public struct Move: Equatable, Sendable {
        public var from: URL
        public var to: URL
    }

    public struct Plan: Equatable, Sendable {
        public var parts: [Part]
        /// Reads no kit could be told for (a header without a sample, a file name without a kit): they stay where they are.
        public var left: [URL]
    }

    /// The kits that make a folder several people's: two or more distinct kit IDs among the reads at its top.
    /// One kit, or none told, is one kit (its files may still be one person's BAM and its Y cut).
    public static func isSeveral(_ kits: [Kit]) -> Bool {
        Set(kits.map { $0.id.lowercased() }).count > 1
    }

    /// Groups reads by kit ID (case aside, the first spelling kept), sorted by kit.
    public static func group(_ pairs: [(kit: String?, files: [URL])]) -> (kits: [Kit], left: [URL]) {
        var order: [String] = []
        var byKey: [String: Kit] = [:]
        var left: [URL] = []
        for pair in pairs {
            guard let kit = pair.kit?.trimmingCharacters(in: .whitespaces), !kit.isEmpty else { left += pair.files; continue }
            let key = kit.lowercased()
            if byKey[key] == nil { order.append(key); byKey[key] = Kit(id: kit, reads: []) }
            byKey[key]?.reads += pair.files
        }
        let kits = order.compactMap { byKey[$0] }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return (kits, left)
    }

    /// Each kit's reads and the files named after them (`X.cram.crai`, `X.bai`, `X.cram.md5`) into <root>/<kit>; a name
    /// taken in that folder leaves the kit's files where they are (they move together or not at all), and a kit whose
    /// folder name is a file is left too. Nothing else in the folder moves.
    public static func plan(root: URL, kits: [Kit], left: [URL] = []) -> Plan {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        let loose = items.filter {
            let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
        var parts: [Part] = []
        var leftOver = left
        var claimed = Set<String>()
        for kit in kits {
            let name = ResultsLayout.cleanKit(kit.id)
            guard !name.isEmpty else { leftOver += kit.reads; continue }
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), !isDirectory.boolValue { leftOver += kit.reads; continue }
            let reads = Set(kit.reads.map(\.lastPathComponent))
            let files = loose.filter { LabFolder.isNamedAfter($0.lastPathComponent, reads: reads) && !claimed.contains($0.lastPathComponent) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let moves = files.map { Move(from: $0, to: folder.appending(path: $0.lastPathComponent)) }
            guard !moves.isEmpty, !moves.contains(where: { fm.fileExists(atPath: $0.to.path) }) else { leftOver += kit.reads; continue }
            claimed.formUnion(files.map(\.lastPathComponent))
            parts.append(Part(kit: kit.id, folder: folder, moves: moves))
        }
        return Plan(parts: parts, left: leftOver.sorted { $0.lastPathComponent < $1.lastPathComponent })
    }

    /// Carries out one part: its folder made, each file renamed into it; all or nothing.
    public static func carry(_ part: Part) throws {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: part.folder.path)
        try fm.createDirectory(at: part.folder, withIntermediateDirectories: true)
        var done: [Move] = []
        do {
            for move in part.moves {
                try fm.moveItem(at: move.from, to: move.to)
                done.append(move)
            }
        } catch {
            for back in done.reversed() { try? fm.moveItem(at: back.to, to: back.from) }
            if !existed, (try? fm.contentsOfDirectory(atPath: part.folder.path))?.isEmpty == true { try? fm.removeItem(at: part.folder) }
            throw error
        }
    }
}
