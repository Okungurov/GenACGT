import Foundation
import SQLite3

/// The folders a sequencing session works with.
public enum FolderRole: String, CaseIterable, Sendable, Codable, Identifiable {
    /// FASTQ, BAM, or CRAM files from the sequencer.
    case input
    /// The reference genome (FASTA and its indexes).
    case reference
    /// Where results go.
    case output
    /// Temporary files for sorting. Optional: falls back to the output folder.
    case scratch

    public var id: String { rawValue }
    /// Reads and Reference must be chosen; Results defaults to the Reads folder, Scratch to Results.
    public var isRequired: Bool { self == .input || self == .reference }
}

/// A folder chosen for a session. The bookmark finds it again after a move or rename.
public struct FolderRef: Sendable, Equatable {
    public var role: FolderRole
    public var path: String
    public var bookmark: Data?

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    public init(role: FolderRole, path: String, bookmark: Data? = nil) {
        self.role = role
        self.path = path
        self.bookmark = bookmark
    }
}

/// One sequencing run: a name and its folders.
public struct WGSSession: Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The kit's number in reports (K-7F3A9C): drawn from its random ID, so it tells nothing of the person, the lab, or the
    /// kit, and the person sees which of their kits a report means (26 November 2026, the person's idea).
    public var reportID: String { "K-" + id.uuidString.prefix(6) }
    public var name: String
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var folders: [FolderRole: FolderRef]
    /// Typed by the person; nil means "from the @RG header".
    public var lab: String? = nil
    public var kitID: String? = nil
    /// The last kit card GenACGT put together (kept when the input files are gone).
    public var kitCard: KitCard? = nil
    /// Facts the person corrected by hand (KitCard.Key raw value -> value).
    public var overrides: [String: String] = [:]

    /// Every required folder is chosen.
    public var hasRequiredFolders: Bool {
        FolderRole.allCases.filter(\.isRequired).allSatisfy { folders[$0] != nil }
    }

    /// Where results go: the Results folder, else the Reads folder (results sit next to the reads).
    public var resultsFolder: FolderRef? { folders[.output] ?? folders[.input] }

    /// Session override saying where this kit's results go: "source" (beside the lab's files, `<Source>/GenACGT`;
    /// every session made since this rule), or a folder the person chose for this kit (its path). Missing in sessions made
    /// before: they keep the shared Results rule, so their files stay where they are.
    public static let resultsPlaceKey = "results.place"
    public static let besideSource = "source"

    /// The folder the person chose for this kit's results, if any.
    public var chosenResultsFolder: URL? {
        overrides[Self.resultsPlaceKey].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
    }

    /// Results beside the lab's files: the session's default, and Source can take them (written to, not in iCloud).
    public var resultsBesideSource: Bool {
        guard overrides[Self.resultsPlaceKey] == Self.besideSource, let reads = folders[.input]?.url else { return false }
        return Self.canHoldResults(reads)
    }

    /// A folder GenACGT may write a kit's results into: writable, and not in iCloud Drive (a BAM there is uploaded).
    public static func canHoldResults(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        if path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/") { return false }
        return FileManager.default.isWritableFile(atPath: path)
    }

    /// Session override: "new" asks for the GenACGT-FASTQ, GenACGT-BAM… folders where the kit still has the earlier ones
    /// (Storage › Use GenACGT-… Folders for This Kit moves its files there).
    public static let resultsLayoutKey = "results.layout"
    public static let newLayout = "new"

    /// Where this kit's files go, and how they are laid out (`ResultsLayout`): the folder chosen for it; else beside its
    /// source files (the default for sessions made since that rule, when Source can be written): the kit's own folder,
    /// with GenACGT-FASTQ, GenACGT-BAM… in it; else, with a Results folder in Settings, a folder there: one named for the
    /// kit when its reads sit inside Results (~/Kits/PersonA-GFX0000001 for the reads in ~/Kits/PersonA-GFX0000001/…), else one
    /// named after the source folder (~/Kits/K1 for /Volumes/Lab/K1). Without one, the source folder itself. A kit that
    /// already has an earlier results folder (GenACGT) or earlier stage folders (FASTQ, BAM…) keeps them.
    public var resultsLayout: ResultsLayout? {
        let kit = name
        let forceNew = overrides[Self.resultsLayoutKey] == Self.newLayout
        if let chosen = chosenResultsFolder { return ResultsLayout.detect(at: chosen, forceNew: forceNew, kit: kit) }
        if resultsBesideSource, let reads = folders[.input]?.url { return ResultsLayout.inKitFolder(reads, forceNew: forceNew, kit: kit) }
        guard let root = folders[.output]?.url.standardizedFileURL else {
            // Without a Results folder, the source folder itself; two earlier stage folders in it, not one: a lab's own FASTQ folder is no sign.
            return folders[.input].map { ResultsLayout.detect(at: $0.url, forceNew: forceNew, needing: 2, kit: kit) }
        }
        if let reads = folders[.input]?.url.standardizedFileURL {
            let base = root.pathComponents, inside = reads.pathComponents
            if inside.count > base.count, Array(inside.prefix(base.count)) == base {
                return ResultsLayout.inKitFolder(root.appending(path: inside[base.count], directoryHint: .isDirectory), forceNew: forceNew, kit: kit)
            }
        }
        // Named after the source folder, which stays put when the session is renamed.
        let folder = folders[.input]?.url.lastPathComponent ?? ""
        return ResultsLayout.detect(at: root.appending(path: folder.isEmpty ? id.uuidString : folder, directoryHint: .isDirectory), forceNew: forceNew, kit: kit)
    }

    /// The folder that holds this kit's stage folders (`resultsLayout.root`).
    public var kitResultsFolder: URL? { resultsLayout?.root }

    /// GenACGT can write this kit's results where `kitResultsFolder` says (the folder, or the nearest one that exists above it).
    public var canWriteResults: Bool {
        guard var folder = kitResultsFolder?.standardizedFileURL else { return false }
        let fm = FileManager.default
        while !fm.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
        return Self.canHoldResults(folder)
    }

    /// Temp when none is chosen in Settings: on the Mac's internal disk (the system's temporary folder), which as a rule
    /// writes several times faster than an external one; sorting, collate, and markdup are write-bound.
    public static var internalTemp: URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "GenACGT-Temp", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Where a run's work goes: Temp from Settings, else the internal disk.
    public var tempFolder: URL { folders[.scratch]?.url ?? Self.internalTemp }

}

public enum VaultError: Error, LocalizedError, Equatable {
    case open(String)
    case sql(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .open(let message): "Could not open the session database: \(message)"
        case .sql(let message): "The session database reported an error: \(message)"
        case .notFound: "That session no longer exists."
        }
    }
}

/// Sessions and their folders in one SQLite file (WAL mode).
/// One instance for the app (`FileResults.vault`), used from the main actor and from background steps: every statement and
/// transaction holds `lock`, so calls from several threads are safe; a transaction is never joined by another thread's write.
public final class SessionVault {
    public let url: URL
    private var db: OpaquePointer?
    /// One connection, used from several threads (a result is written from a background step while the page reads):
    /// every statement and every transaction holds this lock, so a transaction is never joined by another thread's write.
    private let lock = NSRecursiveLock()

    public static let schemaVersion: Int32 = 15
    /// The one snapshot of the database, kept beside it in Backups (`backupBeforeMigration`): written over at each schema change.
    public static let snapshotName = "snapshot.sqlite"

    public init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close_v2(db)
            db = nil
            throw VaultError.open(message)
        }
        sqlite3_busy_timeout(db, 3_000)
        // Pages freed by a delete can go back to the disk without a full VACUUM (`incrementalVacuum`). Only a new file takes
        // this at once; an older one takes it with the VACUUM below.
        try execute("PRAGMA auto_vacuum = INCREMENTAL")
        try execute("PRAGMA journal_mode = WAL")
        // The write-ahead file is cut back to this size after it is merged: a big write once left it as big as the write
        // until the app quit.
        try execute("PRAGMA journal_size_limit = 8388608")
        // A deleted row's bytes are overwritten, not left in free pages: a kit's health findings must not stay on the disk.
        try execute("PRAGMA secure_delete = ON")
        try execute("PRAGMA foreign_keys = ON")
        try migrate()
        try ensureIncrementalVacuum()
    }

    /// The database's free pages go back to the disk only when auto_vacuum is INCREMENTAL, which a file made before schema
    /// 14 has only after one VACUUM. A VACUUM that failed (no room, a stop) is tried again at the next launch, until it holds.
    private func ensureIncrementalVacuum() throws {
        let mode = try query("PRAGMA auto_vacuum") { $0.int(0) }.first ?? 0
        guard mode != 2 else { return }
        // Not fatal: a database that stays as it is still works, and the next launch tries again.
        lock.lock(); defer { lock.unlock() }
        try? execute("PRAGMA auto_vacuum = INCREMENTAL")
        try? execute("VACUUM")
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: Sessions

    public func allSessions() throws -> [WGSSession] {
        let folders = try folderMap()
        return try query("SELECT id, name, notes, created_at, updated_at, lab, kit_id, kit_card, overrides FROM sessions ORDER BY created_at DESC") { row in
            row.session(folders: folders)
        }.compactMap { $0 }
    }

    public func session(id: UUID) throws -> WGSSession {
        let folders = try folderMap(for: id)[id] ?? [:]
        let rows = try query("SELECT id, name, notes, created_at, updated_at, lab, kit_id, kit_card, overrides FROM sessions WHERE id = ?",
                             [.text(id.uuidString)]) { $0.session(folders: [id: folders]) }
        guard let found = rows.first ?? nil else { throw VaultError.notFound }
        return found
    }

    @discardableResult
    public func createSession(name: String) throws -> WGSSession {
        let now = Date.now
        let session = WGSSession(id: UUID(), name: SessionNaming.clean(name), notes: "",
                                 createdAt: now, updatedAt: now, folders: [:])
        try execute("INSERT INTO sessions (id, name, notes, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
                    [.text(session.id.uuidString), .text(session.name), .text(""),
                     .real(now.timeIntervalSince1970), .real(now.timeIntervalSince1970)])
        return session
    }

    public func rename(_ id: UUID, to name: String) throws {
        try update(id, "UPDATE sessions SET name = ?, updated_at = ? WHERE id = ?",
                   [.text(SessionNaming.clean(name)), .real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
    }

    public func setNotes(_ id: UUID, to notes: String) throws {
        try update(id, "UPDATE sessions SET notes = ?, updated_at = ? WHERE id = ?",
                   [.text(notes), .real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
    }

    /// Deletes the session and its folder choices. Files on disk stay.
    /// Health data under the kit's folders goes with it (the kit's findings are not kept once the kit is gone); with
    /// `results`, everything else kept of its files too (`removeKitResults`: statistics, haplogroups and their reads,
    /// indexes), the person's choice when deleting (16 December 2026). Kept, they come back if the kit is added again.
    public func delete(_ id: UUID, results: Bool = false) throws {
        try atomically {
            try removeHealthResults(for: id)
            if results { try removeKitResults(for: id) }
            try update(id, "DELETE FROM sessions WHERE id = ?", [.text(id.uuidString)])
        }
        incrementalVacuum()
    }

    /// The kit's paths: its Source folder (the lab's files and the GenACGT folders beside them) and every file recorded for it.
    private func kitPaths(for id: UUID) throws -> (prefixes: [String], files: Set<String>) {
        let source = try folderMap(for: id)[id]?[.input]?.path
        let records = try artifacts(for: id)
        let files = Set(records.flatMap { [$0.path] + $0.companions })
        return (source.map { [$0.hasSuffix("/") ? $0 : $0 + "/"] } ?? [], files)
    }

    /// The folders that hold this kit's files and no other's: its Source, the folder chosen for its results, or its own
    /// folder in the shared Results. Never the shared folders themselves (Results, Reference, Temp: every session holds
    /// them). By the paths alone, so no disk is woken.
    static func ownFolders(of session: WGSSession) -> [String] {
        let source = session.folders[.input]?.url.standardizedFileURL
        var own = [source, session.chosenResultsFolder?.standardizedFileURL].compactMap { $0?.path }
        // A kit from before results went beside Source (`resultsLayout`): <Results>/<its folder>.
        if session.overrides[WGSSession.resultsPlaceKey] == nil, let source, let shared = session.folders[.output]?.url.standardizedFileURL {
            let base = shared.pathComponents, inside = source.pathComponents
            let name = inside.count > base.count && Array(inside.prefix(base.count)) == base ? inside[base.count] : source.lastPathComponent
            own.append(shared.appending(path: name).path)
        }
        return own.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
    }

    /// The rows kept of this kit's files: a file some kit has a record of is that kit's; another is the kit's whose own
    /// folder holds it most closely; one in no kit's folder and gone from its place is this kit's when only this kit has a
    /// record of that name (a kit moved to another disk: its results still say where it was).
    private func resultRows(of id: UUID, kinds: [String]? = nil) throws -> [Int64] {
        let sessions = try allSessions()
        var recorded: [String: Set<UUID>] = [:], names: [String: Set<UUID>] = [:]
        for session in sessions {
            for path in try artifacts(for: session.id).flatMap({ [$0.path] + $0.companions }) {
                recorded[path, default: []].insert(session.id)
                names[(path as NSString).lastPathComponent, default: []].insert(session.id)
            }
        }
        let folders = sessions.flatMap { session in Self.ownFolders(of: session).map { (prefix: $0, id: session.id) } }
        // A blank session has nothing of its own.
        guard folders.contains(where: { $0.id == id }) || recorded.values.contains(where: { $0.contains(id) }) else { return [] }
        let rows = try query("SELECT rowid, kind, name, path, inode, size FROM file_results WHERE path != ''") {
            (rowid: $0.int64(0), kind: $0.text(1), name: $0.text(2), path: $0.text(3), inode: $0.int64(4), size: $0.int64(5))
        }
        return rows.filter { row in
            if let kinds, !kinds.contains(row.kind) { return false }
            if let kits = recorded[row.path] { return kits.contains(id) }
            let holding = folders.filter { row.path.hasPrefix($0.prefix) }
            if let closest = holding.map(\.prefix.count).max() {
                return holding.contains { $0.prefix.count == closest && $0.id == id }
            }
            return names[row.name] == [id] && !Self.lives(path: row.path, inode: row.inode, size: row.size)
        }.map(\.rowid)
    }

    /// Removes every result kept of the kit's files (`resultRows`). Readings shared by several files
    /// (kind ypileup, by their bytes) stay: `collectPileups` takes them once no record names them.
    public func removeKitResults(for id: UUID) throws {
        try atomically {
            for row in try resultRows(of: id) { try execute("DELETE FROM file_results WHERE rowid = ?", [.int(row)]) }
        }
    }

    /// Indexes kept for files no kit holds any more (a kit deleted, a file gone from every kit's folders): at launch.
    /// A kit's file in cold storage keeps its index: it lies under that kit's Source or is one of its records.
    @discardableResult
    public func removeOrphanIndexes() throws -> Int {
        let ids = try allSessions().map(\.id)
        var prefixes: [String] = [], files = Set<String>()
        for id in ids {
            let paths = try kitPaths(for: id)
            prefixes += paths.prefixes
            files.formUnion(paths.files)
        }
        let rows = try query("SELECT rowid, path, inode, size FROM file_results WHERE kind = 'index'") { ($0.int64(0), $0.text(1), $0.int64(2), $0.int64(3)) }
        let orphans = rows.filter { row in
            !files.contains(row.1) && !prefixes.contains(where: row.1.hasPrefix) && !Self.lives(path: row.1, inode: row.2, size: row.3)
        }
        guard !orphans.isEmpty else { return 0 }
        try atomically { for row in orphans { try execute("DELETE FROM file_results WHERE rowid = ?", [.int(row.0)]) } }
        incrementalVacuum()
        return orphans.count
    }

    /// Gives the pages deletes freed back to the disk, a part of the file at a time (seconds, no rewrite of the whole file);
    /// nothing happens in a database made before schema 14 until its VACUUM has run.
    public func incrementalVacuum(pages: Int = 25_600) {
        try? execute("PRAGMA incremental_vacuum(\(max(1, pages)))")
    }

    // MARK: Folders

    public func setFolder(_ folder: URL, role: FolderRole, for id: UUID) throws {
        let folder = folder.standardizedFileURL
        let bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        try transaction {
            try update(id, "UPDATE sessions SET updated_at = ? WHERE id = ?",
                       [.real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
            try execute("""
                INSERT INTO session_folders (session_id, role, path, bookmark) VALUES (?, ?, ?, ?)
                ON CONFLICT (session_id, role) DO UPDATE SET path = excluded.path, bookmark = excluded.bookmark
                """, [.text(id.uuidString), .text(role.rawValue), .text(folder.path), bookmark.map(SQLValue.blob) ?? .null])
        }
    }

    public func clearFolder(role: FolderRole, for id: UUID) throws {
        try transaction {
            try update(id, "UPDATE sessions SET updated_at = ? WHERE id = ?",
                       [.real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
            try execute("DELETE FROM session_folders WHERE session_id = ? AND role = ?",
                        [.text(id.uuidString), .text(role.rawValue)])
        }
    }

    /// Follows the bookmark when the folder moved, and saves the new path.
    /// Returns the folder's current location.
    @discardableResult
    public func refreshLocation(of ref: FolderRef, in id: UUID) throws -> URL {
        guard let bookmark = ref.bookmark else { return ref.url }
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                      relativeTo: nil, bookmarkDataIsStale: &stale) else { return ref.url }
        if resolved.standardizedFileURL.path != ref.path || stale {
            try setFolder(resolved, role: ref.role, for: id)
        }
        return resolved
    }

    // MARK: Runs

    public func addRun(_ run: RunRecord) throws {
        try execute("""
            INSERT INTO runs (id, session_id, kind, title, status, started_at, finished_at, outputs, log_path, message, origin)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, run.values)
    }

    public func finishRun(_ id: UUID, status: RunRecord.Status, message: String = "", finishedAt: Date = .now) throws {
        try execute("UPDATE runs SET status = ?, finished_at = ?, message = ? WHERE id = ?",
                    [.text(status.rawValue), .real(finishedAt.timeIntervalSince1970), .text(message), .text(id.uuidString)])
    }

    public func runs(for sessionID: UUID) throws -> [RunRecord] {
        try query("""
            SELECT id, session_id, kind, title, status, started_at, finished_at, outputs, log_path, message, origin
            FROM runs WHERE session_id = ? ORDER BY started_at DESC
            """, [.text(sessionID.uuidString)]) { $0.run() }.compactMap { $0 }
    }

    /// Runs still marked running when the app starts were cut off: mark them interrupted.
    @discardableResult
    public func markInterruptedRuns() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        try execute("UPDATE runs SET status = ?, finished_at = ?, message = ? WHERE status = ?",
                    [.text(RunRecord.Status.interrupted.rawValue), .real(Date.now.timeIntervalSince1970),
                     .text("GenACGT quit while this run was going."), .text(RunRecord.Status.running.rawValue)])
        return Int(sqlite3_changes(db))
    }

    // MARK: Lab and kit

    /// nil clears a field back to "from the header".
    public func setKit(_ id: UUID, lab: String?, kitID: String?) throws {
        try update(id, "UPDATE sessions SET lab = ?, kit_id = ?, updated_at = ? WHERE id = ?",
                   [lab.map(SQLValue.text) ?? .null, kitID.map(SQLValue.text) ?? .null,
                    .real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
    }

    /// Sets or (with nil) clears one hand-corrected fact.
    public func setOverride(_ id: UUID, key: String, value: String?) throws {
        // Read and written in one step: another thread's fact set between the two would be lost.
        try atomically {
            var current = try session(id: id).overrides
            current[key] = value.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            let json = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
            try update(id, "UPDATE sessions SET overrides = ?, updated_at = ? WHERE id = ?",
                       [.text(json), .real(Date.now.timeIntervalSince1970), .text(id.uuidString)])
        }
    }

    public func setKitCard(_ id: UUID, _ card: KitCard?) throws {
        let json = card.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        try execute("UPDATE sessions SET kit_card = ? WHERE id = ?", [json.map(SQLValue.text) ?? .null, .text(id.uuidString)])
    }

    // MARK: Artifacts

    public func addArtifact(_ a: ArtifactRecord) throws {
        // A rebuild writes over the same file: the newer record replaces the older one.
        try execute("DELETE FROM artifacts WHERE session_id = ? AND path = ? AND deleted_at IS NULL",
                    [.text(a.sessionID.uuidString), .text(a.path)])
        let companions = String(decoding: (try? JSONEncoder().encode(a.companions)) ?? Data("[]".utf8), as: UTF8.self)
        try execute("""
            INSERT INTO artifacts (id, session_id, run_id, stage, assembly, path, companions, coverage, size, created_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(a.id.uuidString), .text(a.sessionID.uuidString), a.runID.map { .text($0.uuidString) } ?? .null,
                    .text(a.stage.rawValue), .text(a.assembly), .text(a.path), .text(companions),
                    a.coverage.map(SQLValue.real) ?? .null, .int(a.size), .real(a.createdAt.timeIntervalSince1970),
                    a.deletedAt.map { .real($0.timeIntervalSince1970) } ?? .null])
    }

    public func artifacts(for sessionID: UUID) throws -> [ArtifactRecord] {
        try query("""
            SELECT id, session_id, run_id, stage, assembly, path, companions, coverage, size, created_at, deleted_at
            FROM artifacts WHERE session_id = ? ORDER BY created_at DESC
            """, [.text(sessionID.uuidString)]) { $0.artifact() }.compactMap { $0 }
    }

    public func updateArtifactPaths(_ id: UUID, path: String, companions: [String]) throws {
        let json = String(decoding: (try? JSONEncoder().encode(companions)) ?? Data("[]".utf8), as: UTF8.self)
        try execute("UPDATE artifacts SET path = ?, companions = ? WHERE id = ?", [.text(path), .text(json), .text(id.uuidString)])
    }

    /// Two records of one file, left when files were moved or renamed to one place: the newer stays (`addArtifact` does the
    /// same for a file written again). After the moves, not in each: a file may take the name another is about to leave.
    @discardableResult
    public func mergeRepeatedArtifacts() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        try execute("""
            DELETE FROM artifacts WHERE deleted_at IS NULL AND EXISTS (
                SELECT 1 FROM artifacts AS b WHERE b.session_id = artifacts.session_id AND b.path = artifacts.path AND b.deleted_at IS NULL
                AND (b.created_at > artifacts.created_at OR (b.created_at = artifacts.created_at AND b.rowid > artifacts.rowid)))
            """)
        return Int(sqlite3_changes(db))
    }

    public func markArtifactDeleted(_ id: UUID, at date: Date = .now) throws {
        try execute("UPDATE artifacts SET deleted_at = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .text(id.uuidString)])
    }

    /// Follows renamed outputs in run records too.
    public func replaceRunOutput(_ old: String, with new: String, session: UUID) throws {
        for run in try runs(for: session) where run.outputs.contains(old) {
            let outputs = run.outputs.map { $0 == old ? new : $0 }
            let json = String(decoding: (try? JSONEncoder().encode(outputs)) ?? Data("[]".utf8), as: UTF8.self)
            try execute("UPDATE runs SET outputs = ? WHERE id = ?", [.text(json), .text(run.id.uuidString)])
        }
    }

    public func setRunOutputs(_ id: UUID, _ outputs: [String]) throws {
        let json = String(decoding: (try? JSONEncoder().encode(outputs)) ?? Data("[]".utf8), as: UTF8.self)
        try execute("UPDATE runs SET outputs = ? WHERE id = ?", [.text(json), .text(id.uuidString)])
    }

    // MARK: Keepsakes

    /// A small file kept in the database.
    public struct Keepsake: Sendable, Equatable, Identifiable {
        public var path: String
        public var name: String
        /// Bytes of the file (not of its compressed copy).
        public var size: Int64
        public var modified: Date
        public var savedAt: Date
        public var stored: Int64
        public var id: String { path }
    }

    /// Files up to this size are copied into the database.
    public static let keepsakeLimit: Int64 = 50_000_000

    /// What is worth a copy in the database: what a person keeps or sends (microarray files, a panel VCF), and what
    /// GenACGT wrote about a kit (logs, cards, results). Not indexes (made again in seconds), reads, or alignments (their
    /// record and recipe make them again).
    public static func isKeepsake(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        // What GenACGT exports (23andMe v5, GEDmatch and its ZIP, the panel VCF, the whole-genome VCF and gVCF) lies beside
        // the kit's reads and is made again from them: never kept (21 November 2026: 17 MB of one set of genotypes in three
        // files a kit, a 48 MB VCF of a 1.8x genome).
        if isMadeExport(name) { return false }
        // The sequencing centre's lane report (MGI's .report.html) is kept too: its numbers are read into the lane's record, and the file goes.
        return [".txt", ".zip", ".vcf", ".vcf.gz", ".log", ".json", ".csv", ".tsv", ".md5", ".report.html"].contains { name.hasSuffix($0) }
    }

    /// An export GenACGT wrote (`MadeFile`'s names: x.23andMe_v5.txt, x.GEDmatch.txt and its .zip, x.panel.vcf,
    /// x.genome.vcf.gz, x.genome.g.vcf.gz), by its lowercased name. The lab's own VCFs (a chip's, a Big Y's) are not these.
    public static func isMadeExport(_ lowercasedName: String) -> Bool {
        [".23andme_v5.txt", ".gedmatch.txt", ".gedmatch.txt.zip", ".gedmatch.zip", ".panel.vcf", ".genome.vcf.gz", ".genome.g.vcf.gz"]
            .contains { lowercasedName.hasSuffix($0) }
    }

    /// Copies a small file in (compressed), unless the copy is already current. A copy under the file's earlier name
    /// (renamed with its session, Lab, or Kit ID: the same size and date, and nothing at that path any more) goes, so a
    /// rename never keeps a file twice. Returns whether it was saved.
    @discardableResult
    public func keep(_ file: URL, in session: UUID) throws -> Bool {
        guard let wanted = try keepsakeWanted(file, in: session) else { return false }
        try storeKeepsake(wanted, packed: try Self.packKeepsake(file), in: session)
        return true
    }

    /// A file to copy in: its size and date when read.
    public struct KeepsakeFile: Sendable {
        public var url: URL
        public var size: Int64
        public var modified: Double
    }

    /// The file when a copy of it is worth making now (a keepsake, small enough, not kept as it is), else nil. Quick: the
    /// file's size and date and the database's row, so the reading and packing can happen off the main thread
    /// (`packKeepsake`) and the copy go in after (`storeKeepsake`).
    public func keepsakeWanted(_ file: URL, in session: UUID) throws -> KeepsakeFile? {
        guard Self.isKeepsake(file) else { return nil }
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, Int64(size) <= Self.keepsakeLimit else { return nil }
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let current = try query("SELECT size, modified FROM keepsakes WHERE session_id = ? AND path = ?",
                                [.text(session.uuidString), .text(file.path)]) { ($0.int(0), $0.real(1)) }.first
        if let current, Int(current.0) == size, abs(current.1 - modified) < 1 { return nil }
        return KeepsakeFile(url: file, size: Int64(size), modified: modified)
    }

    /// The file's bytes as the database keeps them (zlib): reads up to `keepsakeLimit`, so not on the main thread.
    public static func packKeepsake(_ file: URL) throws -> Data {
        let data = try Data(contentsOf: file)
        return Deflate.pack(data) ?? data
    }

    /// Puts a packed copy in; a copy under the file's earlier name (same size and date, nothing at that path) goes.
    public func storeKeepsake(_ file: KeepsakeFile, packed: Data, in session: UUID) throws {
        let renamed = try query("SELECT path FROM keepsakes WHERE session_id = ? AND size = ? AND abs(modified - ?) < 1 AND path != ?",
                                [.text(session.uuidString), .int(file.size), .real(file.modified), .text(file.url.path)]) { $0.text(0) }
            .filter { !FileManager.default.fileExists(atPath: $0) }
        for path in renamed {
            try execute("DELETE FROM keepsakes WHERE session_id = ? AND path = ?", [.text(session.uuidString), .text(path)])
        }
        try execute("INSERT OR REPLACE INTO keepsakes (session_id, path, name, size, modified, saved_at, data) VALUES (?, ?, ?, ?, ?, ?, ?)",
                    [.text(session.uuidString), .text(file.url.path), .text(file.url.lastPathComponent), .int(file.size),
                     .real(file.modified), .real(Date.now.timeIntervalSince1970), .blob(packed)])
    }

    public func keepsakes(for session: UUID) throws -> [Keepsake] {
        try query("SELECT path, name, size, modified, saved_at, length(data) FROM keepsakes WHERE session_id = ? ORDER BY name",
                  [.text(session.uuidString)]) { row in
            Keepsake(path: row.text(0), name: row.text(1), size: Int64(row.int(2)), modified: Date(timeIntervalSince1970: row.real(3)),
                     savedAt: Date(timeIntervalSince1970: row.real(4)), stored: Int64(row.int(5)))
        }
    }

    /// The file as it was kept.
    public func keepsakeData(_ path: String, in session: UUID) throws -> Data? {
        guard let packed = try query("SELECT data FROM keepsakes WHERE session_id = ? AND path = ?",
                                     [.text(session.uuidString), .text(path)], { $0.blob(0) }).first ?? nil else { return nil }
        return Deflate.unpackKept(packed) ?? packed
    }

    // MARK: File results

    /// A file's identity for its results: name and size, and its inode (same after a rename or a move on the disk).
    public static func identity(_ file: URL) -> (name: String, size: Int64, inode: Int64)? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        return (file.lastPathComponent, Int64(info.st_size), Int64(info.st_ino))
    }

    public func setFileResult(_ kind: String, _ data: Data, for file: URL) throws {
        guard let id = Self.identity(file) else { return }
        try atomically {
            // A renamed file keeps one row: the old name's row goes.
            try execute("DELETE FROM file_results WHERE kind = ? AND inode = ? AND size = ? AND inode != 0", [.text(kind), .int(id.inode), .int(id.size)])
            // A row of the same name and size whose own file is gone is this file's earlier one (back from cold storage); a
            // row whose file is still there is another file's (two kits' sample.bam of one size) and stays.
            let others = try query("SELECT rowid, path, inode, size FROM file_results WHERE kind = ? AND name = ? AND size = ? AND inode != ?",
                                   [.text(kind), .text(id.name), .int(id.size), .int(id.inode)]) { ($0.int64(0), $0.text(1), $0.int64(2), $0.int64(3)) }
            for (rowid, path, inode, size) in others where !Self.lives(path: path, inode: inode, size: size) {
                try execute("DELETE FROM file_results WHERE rowid = ?", [.int(rowid)])
            }
            try execute("INSERT OR REPLACE INTO file_results (kind, name, size, inode, path, saved_at, data) VALUES (?, ?, ?, ?, ?, ?, ?)",
                        [.text(kind), .text(id.name), .int(id.size), .int(id.inode), .text(file.path), .real(Date.now.timeIntervalSince1970), .blob(data)])
        }
    }

    /// Whether the file a row was kept for is still where it was (same inode and size): then the row is that file's, and
    /// another file of the same name is not it.
    static func lives(path: String, inode: Int64, size: Int64) -> Bool {
        guard inode != 0, !path.isEmpty else { return false }
        var info = stat()
        return stat(path, &info) == 0 && Int64(info.st_ino) == inode && Int64(info.st_size) == size
    }

    /// By inode first (renamed or moved on the disk), else by name and size (copied back from cold storage) from a row whose
    /// own file is gone: never another file's that is still there.
    public func fileResult(_ kind: String, for file: URL) throws -> Data? {
        guard let id = Self.identity(file) else { return nil }
        if let data = try query("SELECT data FROM file_results WHERE kind = ? AND inode = ? AND size = ?", [.text(kind), .int(id.inode), .int(id.size)], { $0.blob(0) }).first ?? nil {
            return data
        }
        let rows = try query("SELECT path, inode, size, data FROM file_results WHERE kind = ? AND name = ? AND size = ? ORDER BY path = ? DESC, saved_at DESC",
                             [.text(kind), .text(id.name), .int(id.size), .text(file.path)]) { ($0.text(0), $0.int64(1), $0.int64(2), $0.blob(3)) }
        return rows.first { !Self.lives(path: $0.0, inode: $0.1, size: $0.2) }?.3 ?? nil
    }

    /// The row a gone file's result is in, found by its name: the one kept under its path first, else the newest whose own
    /// file is gone too (a file of that name still on a disk is another kit's).
    private func goneRow(_ kind: String, named name: String, path: String?) throws -> (rowid: Int64, data: Data?)? {
        let rows = try query("SELECT rowid, path, inode, size, data FROM file_results WHERE kind = ? AND name = ? ORDER BY path = ? DESC, saved_at DESC",
                             [.text(kind), .text(name), .text(path ?? "")]) { ($0.int64(0), $0.text(1), $0.int64(2), $0.int64(3), $0.blob(4)) }
        return rows.first { !Self.lives(path: $0.1, inode: $0.2, size: $0.3) }.map { ($0.0, $0.4) }
    }

    /// A gone file's result, found by its name, replaced (`goneRow`; none: a row of its own, with no inode).
    public func replaceFileResult(_ kind: String, _ data: Data, named name: String, path: String? = nil) throws {
        let now = Date.now.timeIntervalSince1970
        if let row = try goneRow(kind, named: name, path: path) {
            try execute("UPDATE file_results SET data = ?, saved_at = ? WHERE rowid = ?", [.blob(data), .real(now), .int(row.rowid)])
        } else {
            try execute("INSERT OR REPLACE INTO file_results (kind, name, size, inode, path, saved_at, data) VALUES (?, ?, 0, 0, ?, ?, ?)",
                        [.text(kind), .text(name), .text(path ?? ""), .real(now), .blob(data)])
        }
    }

    /// A gone file's result by its name (`goneRow`): never that of a file of the same name still on a disk.
    public func fileResult(_ kind: String, named name: String, path: String? = nil) throws -> Data? {
        try goneRow(kind, named: name, path: path)?.data
    }

    /// Files results were kept for under a folder (by the path they had then) and their sizes: what a kit's Source held,
    /// even after the files left it.
    public func fileResultFiles(under folder: String) throws -> [String: Int64] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let rows = try query("SELECT DISTINCT path, size FROM file_results WHERE substr(path, 1, ?) = ?",
                             [.int(Int64(prefix.unicodeScalars.count)), .text(prefix)]) { row in (row.text(0), row.int64(1)) }
        var files: [String: Int64] = [:]
        for (path, size) in rows where path.hasPrefix(prefix) { files[String(path.dropFirst(prefix.count))] = size }
        return files
    }

    /// The results of one kind kept for files under a folder (by the path they had then): a kit's lane records, say.
    public func fileResults(kind: String, under folder: String) throws -> [(path: String, savedAt: Date, data: Data)] {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return try query("SELECT path, saved_at, data FROM file_results WHERE kind = ? AND substr(path, 1, ?) = ? ORDER BY path",
                         [.text(kind), .int(Int64(prefix.unicodeScalars.count)), .text(prefix)]) { row in
            (row.text(0), Date(timeIntervalSince1970: row.real(1)), row.blob(2) ?? Data())
        }
    }

    // MARK: Moved files

    /// A result whose file is not at the path it was kept under: its row, and the inode and size its file had.
    public struct MissingResult: Sendable, Equatable {
        public var rowid: Int64
        public var path: String
        public var inode: Int64
        public var size: Int64
    }

    /// The results kept under `roots` whose file is no longer at its path (a file with an inode, so it can be found again).
    public func missingResults(under roots: [URL]) throws -> [MissingResult] {
        var seen = Set<Int64>(), missing: [MissingResult] = []
        for root in roots {
            let prefix = root.standardizedFileURL.path + "/"
            let rows = try query("SELECT rowid, path, inode, size FROM file_results WHERE inode != 0 AND path != '' AND substr(path, 1, ?) = ?",
                                 [.int(Int64(prefix.unicodeScalars.count)), .text(prefix)]) { row in
                MissingResult(rowid: row.int64(0), path: row.text(1), inode: row.int64(2), size: row.int64(3))
            }
            for row in rows where !FileManager.default.fileExists(atPath: row.path) && seen.insert(row.rowid).inserted {
                missing.append(row)
            }
        }
        return missing
    }

    /// Points results at the files' new paths (a file moved on the same disk: its name, kind, and bytes stay as they were).
    public func repointResults(_ moves: [Int64: String]) throws {
        try atomically {
            for (rowid, path) in moves {
                try execute("UPDATE file_results SET path = ? WHERE rowid = ?", [.text(path), .int(rowid)])
            }
        }
    }

    /// The results kept under a kit's old place say the new one (Move Whole Kit, a kit found moved by hand). On another disk
    /// the files have other inodes, so `missingResults` can't find them; their name and size still do (`fileResult`).
    public func repointResults(from old: String, to new: String) throws {
        let prefix = old.hasSuffix("/") ? old : old + "/", place = new.hasSuffix("/") ? new : new + "/"
        guard prefix != place else { return }
        let rows = try query("SELECT rowid, path, inode, size FROM file_results WHERE substr(path, 1, ?) = ?",
                             [.int(Int64(prefix.unicodeScalars.count)), .text(prefix)]) { ($0.int64(0), $0.text(1), $0.int64(2), $0.int64(3)) }
        try repointResults(Dictionary(uniqueKeysWithValues: rows.filter { !Self.lives(path: $0.1, inode: $0.2, size: $0.3) }
            .map { ($0.0, place + $0.1.dropFirst(prefix.count)) }))
    }

    // MARK: Shared results

    /// A result that belongs to no one file (a Y reading named by a hash of its bytes, a build's position list): a row of
    /// file_results with no file behind it (size 0, inode 0, no path).
    public func setShared(_ kind: String, _ name: String, _ data: Data) throws {
        try execute("INSERT OR REPLACE INTO file_results (kind, name, size, inode, path, saved_at, data) VALUES (?, ?, 0, 0, '', ?, ?)",
                    [.text(kind), .text(name), .real(Date.now.timeIntervalSince1970), .blob(data)])
    }

    public func shared(_ kind: String, _ name: String) throws -> Data? {
        try query("SELECT data FROM file_results WHERE kind = ? AND name = ? AND size = 0 AND inode = 0 AND path = ''",
                  [.text(kind), .text(name)], { $0.blob(0) }).first ?? nil
    }

    /// Readings no record names any more (a record replaced, a kit deleted) go. A reading saved in the last `grace`
    /// seconds stays: its record may be about to be written.
    @discardableResult
    public func collectPileups(grace: TimeInterval = 3600) throws -> Int {
        // A T2T call filled in from a GRCh38 reading names that one too (`yFillRef`): it stays while the call does.
        struct Named: Decodable { var pileupRef: String?; var yFillRef: String?; var pictureRef: String? }
        let named = try query("SELECT data FROM file_results WHERE kind = 'haplogroups'") { $0.blob(0) }
            .compactMap { $0.flatMap { try? JSONDecoder().decode(Named.self, from: $0) } }
        let used = Set(named.flatMap { [$0.pileupRef, $0.yFillRef, $0.pictureRef].compactMap { $0 } })
        var removed = 0
        for kind in [YPileup.kind, YPicture.kind] {
            let rows = try query("SELECT name FROM file_results WHERE kind = ? AND size = 0 AND inode = 0 AND path = '' AND saved_at < ?",
                                 [.text(kind), .real(Date.now.timeIntervalSince1970 - grace)]) { $0.text(0) }
            try atomically {
                for name in rows where !used.contains(name) {
                    try execute("DELETE FROM file_results WHERE kind = ? AND name = ? AND size = 0 AND inode = 0", [.text(kind), .text(name)])
                    removed += 1
                }
            }
        }
        if removed > 0 { incrementalVacuum() }
        return removed
    }

    /// The result of this file and no other: by its path, or by its identity (inode and size) when it is still there. Never by
    /// name alone: another kit's file of the same name (AncestryDNA.txt) has its own results.
    public func removeFileResult(_ kind: String, for file: URL) throws {
        if let id = Self.identity(file), id.inode != 0 {
            try execute("DELETE FROM file_results WHERE kind = ? AND (path = ? OR (inode = ? AND size = ?))",
                        [.text(kind), .text(file.path), .int(id.inode), .int(id.size)])
        } else {
            try execute("DELETE FROM file_results WHERE kind = ? AND path = ?", [.text(kind), .text(file.path)])
        }
    }

    /// The kinds that hold a person's health data (findings, the reads they came from, PharmCAT's and AlphaMissense's reports).
    public static let healthKinds = ["health", "healthreads", "pharmcat", "alphamissense"]

    /// Removes a kit's health data, of every file of it: on withdrawal of consent, and when the kit is deleted.
    /// This kit's only (`resultRows`): the folders a session holds include the shared Results, so going by them took every
    /// kit's findings there, even when a blank session was dropped, and left those of a kit whose results are elsewhere
    /// (23 December 2026).
    public func removeHealthResults(for id: UUID) throws {
        try atomically {
            for row in try resultRows(of: id, kinds: Self.healthKinds) { try execute("DELETE FROM file_results WHERE rowid = ?", [.int(row)]) }
        }
    }

    // MARK: Journal

    /// A line of the kit's history, unless it says again what the history already says (`KitHistory.isRepeat`).
    /// - Returns: whether it was written.
    @discardableResult
    public func addEvent(_ event: JournalEvent) throws -> Bool {
        var written = false
        // The repeat check and the write together: another thread's line cannot come between them.
        try atomically {
            guard !KitHistory.isRepeat(event, after: try events(for: event.sessionID)) else { return }
            try execute("INSERT OR REPLACE INTO events (id, session_id, at, kind, title, detail) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(event.id.uuidString), .text(event.sessionID.uuidString), .real(event.at.timeIntervalSince1970),
                         .text(event.kind.rawValue), .text(event.title), .text(event.detail)])
            written = true
        }
        return written
    }

    public func events(for session: UUID) throws -> [JournalEvent] {
        try query("SELECT id, session_id, at, kind, title, detail FROM events WHERE session_id = ? ORDER BY at DESC",
                  [.text(session.uuidString)]) { row in
            guard let id = UUID(uuidString: row.text(0)), let sessionID = UUID(uuidString: row.text(1)),
                  let kind = JournalEvent.Kind(rawValue: row.text(3)) else { return nil }
            return JournalEvent(id: id, sessionID: sessionID, at: Date(timeIntervalSince1970: row.real(2)), kind: kind,
                                title: row.text(4), detail: row.text(5))
        }.compactMap { $0 }
    }

    /// A run's log, zlib-compressed, in its row.
    public func setRunLog(_ id: UUID, _ text: String) throws {
        let data = Data(text.utf8)
        let packed = Deflate.pack(data) ?? data
        try execute("UPDATE runs SET log = ? WHERE id = ?", [.blob(packed), .text(id.uuidString)])
    }

    public func runLog(_ id: UUID) throws -> String? {
        guard let packed = try query("SELECT log FROM runs WHERE id = ?", [.text(id.uuidString)], { $0.blob(0) }).first ?? nil else { return nil }
        let data = Deflate.unpackKept(packed) ?? packed
        return String(decoding: data, as: UTF8.self)
    }

    /// Runs whose log is still only a file (a run cut off: GenACGT quit or stopped while it went), or was found empty (its
    /// file gone; a kept copy may hold it).
    public func runsWithLogFiles() throws -> [(id: UUID, session: UUID, path: String)] {
        try query("SELECT id, session_id, log_path FROM runs WHERE (log IS NULL OR length(log) < 16) AND log_path != ''") { row in
            guard let id = UUID(uuidString: row.text(0)), let session = UUID(uuidString: row.text(1)) else { return nil }
            return (id, session, row.text(2))
        }.compactMap { $0 }
    }

    // MARK: Schema

    /// The snapshot of the database before a schema change, in Backups: the one file, written over each time, so copies never
    /// pile up (a schema changes rarely; the last state before the change is the one a restore needs). It is written under
    /// another name first and put in place only when complete, so a failed copy leaves the last snapshot as it was.
    /// The snapshot holds no health data (`removeHealthData`). A copy that fails stops the migration.
    /// The copy being written has a name of its own: every database in one folder shares its Backups, and with one fixed
    /// name (snapshot.sqlite.partial) two opened at once (the unit tests, all in the temporary folder) removed each other's
    /// copy mid-write: "disk I/O error", SQLITE_IOERR_VNODE. Copies left by a launch that was cut off (and their
    /// -journal) go after an hour.
    func backupBeforeMigration() throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: Self.snapshotName)
        for leftover in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where leftover.lastPathComponent.hasPrefix(Self.snapshotName) && leftover.lastPathComponent.contains(".partial")
            && ((try? leftover.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).flatMap { $0 } ?? .distantPast) < Date.now.addingTimeInterval(-3600) {
            try? fm.removeItem(at: leftover)
        }
        let partial = folder.appending(path: "\(Self.snapshotName).\(UUID().uuidString.prefix(8)).partial")
        let quoted = partial.path.replacingOccurrences(of: "'", with: "''")
        try execute("VACUUM INTO '\(quoted)'")
        do { try Self.removeHealthData(from: partial) } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        // One step, over the last snapshot or none: a check for it and then a move could meet another database's copy between them.
        guard Darwin.rename(partial.path, target.path) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: partial)
            throw VaultError.sql("the snapshot before the schema change could not be put in place: \(reason)")
        }
    }

    /// Deletes the health kinds from a copy and rewrites its file without them (secure_delete: the bytes are overwritten).
    static func removeHealthData(from copy: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            throw VaultError.open("the copy of the database cannot be opened")
        }
        defer { sqlite3_close_v2(db) }
        let kinds = healthKinds.map { "'\($0)'" }.joined(separator: ", ")
        let script = "PRAGMA secure_delete = ON; DELETE FROM file_results WHERE kind IN (\(kinds)); VACUUM;"
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, script, nil, nil, &message) == SQLITE_OK else {
            let why = message.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(message)
            throw VaultError.sql(why)
        }
    }

    /// A new file gets the whole schema at once. A file of schema 13 (21 November 2026) is copied first (`backupBeforeMigration`),
    /// then takes 14, which is the incremental auto-vacuum `ensureIncrementalVacuum` gives. A file older than 13 was made by a
    /// GenACGT from before its first release, whose migrations are gone (5 December 2026): it is refused, unchanged.
    private func migrate() throws {
        let version = try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version < Self.schemaVersion else { return }
        guard version == 0 || version >= 13 else {
            throw VaultError.open("it was made by a GenACGT from before 21 November 2026 (schema \(version)), which this version no longer reads")
        }
        if version > 0 { try backupBeforeMigration() }
        try transaction {
            if version == 0 { try createSchema() }
            // 15 (14 December 2026): two files of one name and size (two kits' sample.bam) each keep their results; the key
            // was kind, name, and size, so the second's row replaced the first's.
            if version > 0 && version < 15 { try keyFileResultsByInode() }
            try execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    private func keyFileResultsByInode() throws {
        try execute("ALTER TABLE file_results RENAME TO file_results_14")
        try execute("DROP INDEX IF EXISTS file_results_by_inode")
        try createFileResults()
        try execute("INSERT OR REPLACE INTO file_results (kind, name, size, inode, path, saved_at, data) SELECT kind, name, size, inode, path, saved_at, data FROM file_results_14")
        try execute("DROP TABLE file_results_14")
    }

    private func createSchema() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                notes TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                lab TEXT,
                kit_id TEXT,
                kit_card TEXT,
                overrides TEXT
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS session_folders (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                role TEXT NOT NULL,
                path TEXT NOT NULL,
                bookmark BLOB,
                PRIMARY KEY (session_id, role)
            )
            """)
        // Each run's log is kept here (zlib), not in a logs folder beside the kit.
        try execute("""
            CREATE TABLE IF NOT EXISTS runs (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                status TEXT NOT NULL,
                started_at REAL NOT NULL,
                finished_at REAL,
                outputs TEXT NOT NULL DEFAULT '[]',
                log_path TEXT NOT NULL DEFAULT '',
                message TEXT NOT NULL DEFAULT '',
                log BLOB,
                origin TEXT NOT NULL DEFAULT ''
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS runs_by_session ON runs (session_id, started_at)")
        try execute("""
            CREATE TABLE IF NOT EXISTS artifacts (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                run_id TEXT,
                stage TEXT NOT NULL,
                assembly TEXT NOT NULL,
                path TEXT NOT NULL,
                companions TEXT NOT NULL DEFAULT '[]',
                coverage REAL,
                size INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                deleted_at REAL
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS artifacts_by_session ON artifacts (session_id, created_at)")
        // Small files worth more than their size (the lab's lane files, ZIPs, VCFs, logs), copied in, zlib-compressed, so
        // they outlive the files on disk (`isKeepsake`).
        try execute("""
            CREATE TABLE IF NOT EXISTS keepsakes (
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                path TEXT NOT NULL,
                name TEXT NOT NULL,
                size INTEGER NOT NULL,
                modified REAL NOT NULL,
                saved_at REAL NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY (session_id, path)
            )
            """)
        // The kit's history: what happened to it besides runs (`KitHistory`).
        try execute("""
            CREATE TABLE IF NOT EXISTS events (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                at REAL NOT NULL,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                detail TEXT NOT NULL DEFAULT ''
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS events_by_session ON events (session_id, at)")
        // What GenACGT measured or found in a file (statistics, haplogroups), kept here rather than beside it: the lab's
        // folder stays the lab's, and the results outlive the file on cold storage.
        try createFileResults()
    }

    private func createFileResults() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS file_results (
                kind TEXT NOT NULL,
                name TEXT NOT NULL,
                size INTEGER NOT NULL,
                inode INTEGER NOT NULL DEFAULT 0,
                path TEXT NOT NULL,
                saved_at REAL NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY (kind, name, size, inode)
            )
            """)
        try execute("CREATE INDEX IF NOT EXISTS file_results_by_inode ON file_results (kind, inode, size)")
    }

    private func folderMap(for id: UUID? = nil) throws -> [UUID: [FolderRole: FolderRef]] {
        var sql = "SELECT session_id, role, path, bookmark FROM session_folders"
        var values: [SQLValue] = []
        if let id {
            sql += " WHERE session_id = ?"
            values.append(.text(id.uuidString))
        }
        var result: [UUID: [FolderRole: FolderRef]] = [:]
        let rows = try query(sql, values) { row -> (UUID, FolderRef)? in
            guard let id = UUID(uuidString: row.text(0)), let role = FolderRole(rawValue: row.text(1)) else { return nil }
            return (id, FolderRef(role: role, path: row.text(2), bookmark: row.blob(3)))
        }
        for case let (id, ref)? in rows { result[id, default: [:]][ref.role] = ref }
        return result
    }

    // MARK: SQLite

    enum SQLValue {
        case text(String), real(Double), int(Int64), blob(Data), null
    }

    struct Row {
        let statement: OpaquePointer?
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        func real(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func int(_ column: Int32) -> Int32 { sqlite3_column_int(statement, column) }
        func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func blob(_ column: Int32) -> Data? {
            guard sqlite3_column_type(statement, column) == SQLITE_BLOB,
                  let bytes = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }
        func run() -> RunRecord? {
            guard let id = UUID(uuidString: text(0)), let session = UUID(uuidString: text(1)),
                  let kind = RunKind(rawValue: text(2)), let status = RunRecord.Status(rawValue: text(4)) else { return nil }
            let outputs = (try? JSONDecoder().decode([String].self, from: Data(text(7).utf8))) ?? []
            return RunRecord(id: id, sessionID: session, kind: kind, title: text(3), status: status,
                             startedAt: Date(timeIntervalSince1970: real(5)),
                             finishedAt: sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: real(6)),
                             outputs: outputs, logPath: text(8), message: text(9),
                             origin: sqlite3_column_count(statement) > 10 ? text(10) : "")
        }
        func session(folders: [UUID: [FolderRole: FolderRef]]) -> WGSSession? {
            guard let id = UUID(uuidString: text(0)) else { return nil }
            return WGSSession(id: id, name: text(1), notes: text(2),
                              createdAt: Date(timeIntervalSince1970: real(3)),
                              updatedAt: Date(timeIntervalSince1970: real(4)),
                              folders: folders[id] ?? [:],
                              lab: optionalText(5), kitID: optionalText(6),
                              kitCard: optionalText(7).flatMap { try? JSONDecoder().decode(KitCard.self, from: Data($0.utf8)) },
                              overrides: optionalText(8).flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:])
        }
        func optionalText(_ column: Int32) -> String? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : text(column)
        }
        func artifact() -> ArtifactRecord? {
            guard let id = UUID(uuidString: text(0)), let session = UUID(uuidString: text(1)),
                  let stage = ArtifactStage(rawValue: text(3)) else { return nil }
            let companions = (try? JSONDecoder().decode([String].self, from: Data(text(6).utf8))) ?? []
            return ArtifactRecord(id: id, sessionID: session, runID: optionalText(2).flatMap(UUID.init(uuidString:)), stage: stage,
                                  assembly: text(4), path: text(5), companions: companions,
                                  coverage: sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : real(7),
                                  size: sqlite3_column_int64(statement, 8),
                                  createdAt: Date(timeIntervalSince1970: real(9)),
                                  deletedAt: sqlite3_column_type(statement, 10) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: real(10)))
        }
    }

    /// SQLITE_TRANSIENT: SQLite copies the bound bytes.
    private static var transient: sqlite3_destructor_type {
        unsafeBitCast(OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)
    }

    /// SQLite's words with its extended code ("disk I/O error, code 4874": SQLITE_IOERR_SHMSIZE), and the statement's
    /// first words when known: "disk I/O error" alone, once in a test, told nothing of which kind or where.
    private func error(_ sql: String? = nil) -> VaultError {
        var text = String(cString: sqlite3_errmsg(db)) + ", code \(sqlite3_extended_errcode(db))"
        if let sql { text += " in " + sql.split(whereSeparator: \.isWhitespace).prefix(4).joined(separator: " ") }
        return .sql(text)
    }

    private func prepare(_ sql: String, _ values: [SQLValue]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw error(sql) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32 = switch value {
            case .text(let text): sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .real(let number): sqlite3_bind_double(statement, index, number)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .null: sqlite3_bind_null(statement, index)
            case .blob(let data):
                data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), Self.transient) }
            }
            guard code == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw error()
            }
        }
        return statement
    }

    private func execute(_ sql: String, _ values: [SQLValue] = []) throws {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW { code = sqlite3_step(statement) }
        guard code == SQLITE_DONE else { throw error(sql) }
    }

    /// Runs a statement that must touch the session, or throws `notFound`.
    private func update(_ id: UUID, _ sql: String, _ values: [SQLValue]) throws {
        lock.lock(); defer { lock.unlock() }
        try execute(sql, values)
        guard sqlite3_changes(db) > 0 else { throw VaultError.notFound }
    }

    private func query<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw error() }
            rows.append(map(Row(statement: statement)))
        }
        return rows
    }

    /// A transaction of its own (BEGIN IMMEDIATE), holding the lock until it ends.
    private func transaction(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Several statements that must all happen or none: a savepoint, so it also works inside a transaction already open
    /// (a savepoint is never joined by another thread's statements, since the lock is held throughout).
    private func atomically(_ body: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("SAVEPOINT genacgt")
        do {
            try body()
            try execute("RELEASE genacgt")
        } catch {
            try? execute("ROLLBACK TO genacgt")
            try? execute("RELEASE genacgt")
            throw error
        }
    }
}

/// One pipeline run of a session.
public struct RunRecord: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable {
        case running, succeeded, failed, cancelled, interrupted
    }

    public var id: UUID
    public var sessionID: UUID
    public var kind: RunKind
    public var title: String
    public var status: Status
    public var startedAt: Date
    public var finishedAt: Date?
    public var outputs: [String]
    public var logPath: String
    public var message: String
    /// Who started it, when not the person at the Mac: `fromAddress` for a genacgt:// address (a terminal, Shortcuts).
    public var origin: String

    /// A run started from a genacgt:// address.
    public static let fromAddress = "address"

    public var startedFromAddress: Bool { origin == Self.fromAddress }

    public init(id: UUID = UUID(), sessionID: UUID, kind: RunKind, title: String, status: Status = .running,
                startedAt: Date = .now, finishedAt: Date? = nil, outputs: [String] = [], logPath: String = "", message: String = "",
                origin: String = "") {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.title = title
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outputs = outputs
        self.logPath = logPath
        self.message = message
        self.origin = origin
    }

    var values: [SessionVault.SQLValue] {
        let json = (try? String(decoding: JSONEncoder().encode(outputs), as: UTF8.self)) ?? "[]"
        return [.text(id.uuidString), .text(sessionID.uuidString), .text(kind.rawValue), .text(title), .text(status.rawValue),
                .real(startedAt.timeIntervalSince1970), finishedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                .text(json), .text(logPath), .text(message), .text(origin)]
    }
}

/// Session names: trimmed, single spaces, and a unique default.
public enum SessionNaming {
    public static let base = "New Session"

    public static func clean(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? base : words.joined(separator: " ")
    }

    /// "New Session", then "New Session 2", "New Session 3", ...
    public static func nextName(existing: [String]) -> String {
        let taken = Set(existing)
        if !taken.contains(base) { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}

/// A line of a kit's history besides its runs (shown with them in Kit History): what came and went, what GenACGT did with
/// the files, what was found or checked, what the person changed. Never GenACGT's decisions or its failed tries (Problems and
/// Activity hold those), and never a health finding (`KitHistory`).
public struct JournalEvent: Sendable, Equatable, Identifiable {
    /// What happened, each with one symbol in the history (no word of the title decides it).
    public enum Kind: String, Sendable, CaseIterable {
        /// The kit added (its session made).
        case session
        /// Files came into Source; the first look lists what it held.
        case added
        /// Files went from Source.
        case gone
        /// GenACGT moved files (into the kit's folders, the lab's into a folder, Source to where its files went) or
        /// followed them into a folder the person renamed.
        case moved
        /// Files sent to the Trash or an archive (Optimize, the lab's lane files, a BAM replaced by its CRAM).
        case storage
        /// Files made without a run: a chip converted, the lab's ZIP unpacked, files GenACGT made found and recorded,
        /// a BAM's results carried to its CRAM.
        case made
        /// A haplogroup found, or changed (a new tree, a mixed sample split by person).
        case haplogroup
        /// A check that passed: an MD5 read, a problem cleared.
        case check
        /// A check that failed, or a problem found or marked: an MD5 that differs, a lab file's problem.
        case problem
        /// Health: consent, its withdrawal, a reading, a report exported. What was read, never what was found.
        case health
        /// Changed by the person: the name, notes, a fact, Lab, Kit ID, Original or Yours, where results go.
        case edit
    }

    public var id: UUID
    public var sessionID: UUID
    public var at: Date
    public var kind: Kind
    public var title: String
    public var detail: String

    public init(id: UUID = UUID(), sessionID: UUID, at: Date = .now, kind: Kind, title: String, detail: String = "") {
        self.id = id
        self.sessionID = sessionID
        self.at = at
        self.kind = kind
        self.title = title
        self.detail = detail
    }
}
