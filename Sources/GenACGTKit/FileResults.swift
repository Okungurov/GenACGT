import Foundation

/// Where statistics and haplogroup results of a file are kept: the sessions database (file_results), not files beside the lab's.
public enum FileResults {
    /// The app's database; set once at launch. Without one (unit tests), results go beside the file as before.
    nonisolated(unsafe) public static var vault: SessionVault?
    /// Whether a report beside a file may go once it is in the database (a test store keeps real folders untouched).
    nonisolated(unsafe) public static var mayRemoveSidecar: @Sendable (URL) -> Bool = { _ in true }

    static func sidecar(_ kind: String, for file: URL) -> URL { URL(fileURLWithPath: file.path + ".\(kind).json") }

    /// A results file an older GenACGT wrote beside a kit's file (x.cram.stats.json, x.bam.haplogroups.json,
    /// x.txt.summary.json): read no more since 5 December 2026 (the results are in the database or measured again), so
    /// it goes to the Trash when the kit's folders are looked through (16 December 2026, the person's word: a stats.json
    /// from 3 November still stood in Source as "GenACGT statistics").
    public static func isOldSidecar(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        guard let kind = [".stats.json", ".haplogroups.json", ".summary.json"].first(where: name.hasSuffix) else { return false }
        let data = String(name.dropLast(kind.count))
        return [".bam", ".cram", ".vcf", ".vcf.gz", ".txt", ".csv", ".zip", ".fastq.gz", ".fq.gz", ".fastq", ".fq"].contains(where: data.hasSuffix)
    }

    public static func read(_ kind: String, for file: URL) -> Data? {
        guard let vault else { return try? Data(contentsOf: sidecar(kind, for: file)) }
        if let data = try? vault.fileResult(kind, for: file) { return data }
        // A file that is gone (in cold storage, on a disk not connected): its results by its name, so a kit's health report
        // and the reads kept for it still open and update without the file (3 December 2026, the person's concept).
        if !FileManager.default.fileExists(atPath: file.path), let kept = try? vault.fileResult(kind, named: file.lastPathComponent, path: file.path) { return kept }
        return nil
    }

    public static func write(_ kind: String, _ data: Data, for file: URL) {
        guard let vault else { try? data.write(to: sidecar(kind, for: file), options: .atomic); return }
        // A file that is gone: its kept row, found by name, takes the new data (a report updated from kept reads).
        if !FileManager.default.fileExists(atPath: file.path) { try? vault.replaceFileResult(kind, data, named: file.lastPathComponent, path: file.path); return }
        try? vault.setFileResult(kind, data, for: file)
    }

    /// The results kept for `source` of these kinds, copied to `target` where it has none (a CRAM that holds the same reads
    /// as its BAM). Returns the kinds copied.
    @discardableResult
    public static func carry(_ kinds: [String], from source: URL, to target: URL) -> [String] {
        kinds.filter { kind in
            guard let kept = read(kind, for: source), read(kind, for: target) == nil else { return false }
            write(kind, kept, for: target)
            return read(kind, for: target) != nil
        }
    }

    /// The same for a source that is gone (its BAM went to the Trash): its results are found by its name.
    @discardableResult
    public static func carry(_ kinds: [String], fromGone name: String, to target: URL) -> [String] {
        kinds.filter { kind in
            guard let kept = (try? vault?.fileResult(kind, named: name)) ?? nil, read(kind, for: target) == nil else { return false }
            write(kind, kept, for: target)
            return read(kind, for: target) != nil
        }
    }

    public static func remove(_ kind: String, for file: URL) {
        try? vault?.removeFileResult(kind, for: file)
        try? FileManager.default.removeItem(at: sidecar(kind, for: file))
    }
}

/// Results whose file moved: a file moved on the same disk keeps its inode, so the file is found again under the folders a
/// kit's results may be in, by its inode and size, and its results' path follows it.
public enum MovedResults {
    /// The new path of each missing result that is found under `roots`, by its row.
    public static func locate(_ missing: [SessionVault.MissingResult], under roots: [URL], maxDepth: Int = 6) -> [Int64: String] {
        guard !missing.isEmpty else { return [:] }
        var wanted: [String: [Int64]] = [:]
        var sizes = Set<Int64>()
        for item in missing {
            wanted["\(item.inode)|\(item.size)", default: []].append(item.rowid)
            sizes.insert(item.size)
        }
        var found: [Int64: String] = [:]
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                              options: [.skipsPackageDescendants]) else { continue }
            // The walker names files by the root's real path (/private/var…); results are kept under the path the folder was
            // chosen by (/var…), so each path is written in that spelling: the root's, and the file's place below it (its
            // depth in the walk: the last components of its own path).
            let spelled = root.standardizedFileURL.path
            for case let file as URL in walker {
                if walker.level > maxDepth { walker.skipDescendants(); continue }
                guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                      let size = values.fileSize, sizes.contains(Int64(size)), let id = SessionVault.identity(file),
                      let rows = wanted["\(id.inode)|\(id.size)"] else { continue }
                let path = spelled + "/" + file.pathComponents.suffix(walker.level).joined(separator: "/")
                for rowid in rows where found[rowid] == nil { found[rowid] = path }
            }
        }
        return found
    }
}

/// The small reports WGS Extract's Stats page writes beside an alignment (x_idxstats.csv, x_bincvg.csv for x.cram):
/// kept in the database with that file (file_results kind wgse.<report>), and the files go from the kit's folder.
public enum WGSExtractReport {
    /// File name suffix, the database kind, and what the report holds.
    public static let reports: [(suffix: String, kind: String, title: String)] = [
        ("_idxstats.csv", "wgse.idxstats", "reads per chromosome"),
        ("_bincvg.csv", "wgse.bincvg", "coverage by chromosome"),
    ]

    /// The report this file is and the alignment it describes (beside it, x.cram or x.bam), or nil.
    public static func match(_ file: URL) -> (alignment: URL, kind: String, title: String)? {
        let name = file.lastPathComponent
        guard let report = reports.first(where: { name.hasSuffix($0.suffix) && name.count > $0.suffix.count }) else { return nil }
        let base = file.deletingLastPathComponent().appending(path: String(name.dropLast(report.suffix.count)))
        guard let alignment = ["cram", "bam"].map({ base.appendingPathExtension($0) })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        return (alignment, report.kind, report.title)
    }

    /// Into the database; true when it is there, so the file may go.
    public static func keep(_ file: URL) -> (alignment: URL, title: String)? {
        guard let vault = FileResults.vault, let report = match(file), let data = try? Data(contentsOf: file) else { return nil }
        try? vault.setFileResult(report.kind, data, for: report.alignment)
        guard (try? vault.fileResult(report.kind, for: report.alignment)) == data else { return nil }
        return (report.alignment, report.title)
    }
}

/// What is wrong with a lab file, kept with the file's identity in the database: shown wherever the file is loaded
/// again (another session, months later), until cleared.
public struct FileIssue: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// DNA of more than one person.
        case mixed
        /// R1 and R2 do not belong together (a copy, swapped, out of step, sizes that do not fit).
        case pair
        /// Typed by you.
        case note
    }

    public var id: String { kind.rawValue + "|" + note }
    public var kind: Kind
    public var note: String
    public var at: Date

    public init(kind: Kind, note: String, at: Date = .now) {
        self.kind = kind
        self.note = note
        self.at = at
    }
}

extension FileResults {
    public static func issues(for file: URL) -> [FileIssue] {
        guard let data = read("issues", for: file) else { return [] }
        return (try? JSONDecoder().decode([FileIssue].self, from: data)) ?? []
    }

    public static func setIssues(_ issues: [FileIssue], for file: URL) {
        if issues.isEmpty { remove("issues", for: file); return }
        if let data = try? JSONEncoder().encode(issues) { write("issues", data, for: file) }
    }
}

extension FASTQPairCheck {
    /// R1 and R2 of exactly the same size: one may be a copy of the other (R1 downloaded twice, one renamed R2). Sizes
    /// that merely differ say nothing (an MGI R1 is often the bigger one): which read each file holds is told by its read
    /// names (FASTQForensics: both files read 1, swapped, a copy, out of step), not guessed from sizes.
    public static func sizeNote(r1: Int64, r2: Int64) -> String? {
        guard r1 > 0, r2 > 0, r1 == r2 else { return nil }
        return "R1 and R2 are exactly the same size: one may be a copy of the other."
    }
}
