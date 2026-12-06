import Foundation
import SQLite3

/// Where the kits database lives and what its file is called (the rule; the app reads the person's choice, Settings ›
/// Folders › Database). The file is GenACGTAllkitsinfo.sqlite (it was .sql from 17 to 21 November 2026: the sqlite3 command reads an argument ending in .sql as a script, not as a database); before 17 November it was SessionVault.sqlite,
/// and the first launch after renames it (with its WAL files). A move copies the database as one consistent file (VACUUM INTO),
/// checks the copy, and only then does the app switch to it.
public enum DatabaseLocation {
    public static let fileName = "GenACGTAllkitsinfo.sqlite"
    /// The folder the database lives in: Application Support/GenACGT/Kits by default, and when the person moves it, <chosen>/GenACGT/Kits
    /// (the rule for every kind of data: `place`). One folder to move, copy, or back up as a whole: the file and its write-ahead
    /// files stay together. A chosen folder already called Kits (or BaseGenACGT, the name before) is used as it is.
    public static let folderName = "Kits"
    public static let earlierFolderName = "BaseGenACGT"
    public static func folder(in chosen: URL) -> URL {
        let name = chosen.lastPathComponent
        if name == folderName || name == earlierFolderName { return chosen }
        return place(folderName, in: chosen)
    }

    /// Where one kind of data goes inside a place the person chose: <chosen>/GenACGT/<kind>. A chosen folder already named
    /// GenACGT is used as it is, so a person who picks ~/Documents/GenACGT gets ~/Documents/GenACGT/<kind>.
    public static func place(_ kind: String, in chosen: URL) -> URL {
        let base = chosen.lastPathComponent == "GenACGT" ? chosen : chosen.appending(path: "GenACGT", directoryHint: .isDirectory)
        return base.lastPathComponent == kind ? base : base.appending(path: kind, directoryHint: .isDirectory)
    }
    /// The names it had before, newest first: GenACGTAllkitsinfo.sql until 21 November 2026, GenACGT.sqlite for a few hours on
    /// 17 November, SessionVault.sqlite before.
    public static let earlierFileNames = ["GenACGTAllkitsinfo.sql", "GenACGT.sqlite", "SessionVault.sqlite"]

    /// A folder a service syncs: a live SQLite database there (three files written at different moments) is damaged by
    /// the sync, and the service may swap a file for a placeholder. The kits database must stay on a disk of this Mac.
    public static func syncService(of folder: URL) -> String? {
        let path = folder.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let services: [(String, String)] = [
            ("iCloud Drive", home + "/Library/Mobile Documents"),
            ("iCloud Drive", home + "/Library/CloudStorage/iCloud"),
            ("Google Drive", home + "/Library/CloudStorage/GoogleDrive"),
            ("Google Drive", "/Volumes/GoogleDrive"),
            ("Dropbox", home + "/Library/CloudStorage/Dropbox"),
            ("Dropbox", home + "/Dropbox"),
            ("OneDrive", home + "/Library/CloudStorage/OneDrive"),
            ("Box", home + "/Library/CloudStorage/Box"),
        ]
        return services.first { path == $0.1 || path.hasPrefix($0.1 + "/") || path.hasPrefix($0.1) && $0.1.contains("CloudStorage") }?.0
    }

    /// The database's files: the file, its write-ahead log, and its shared memory file.
    public static func files(_ database: URL) -> [URL] {
        [database, URL(fileURLWithPath: database.path + "-wal"), URL(fileURLWithPath: database.path + "-shm")]
    }

    /// Gives the earlier name's database (and its WAL files) the current name, when the folder has the earlier and not
    /// the current one: a rename on the same disk, so nothing is copied. Returns whether it renamed.
    @discardableResult
    public static func renameEarlier(in folder: URL) -> Bool {
        let fm = FileManager.default
        let new = folder.appending(path: fileName)
        guard !fm.fileExists(atPath: new.path),
              let old = earlierFileNames.map({ folder.appending(path: $0) }).first(where: { fm.fileExists(atPath: $0.path) }) else { return false }
        for (from, to) in zip(files(old), files(new)) where fm.fileExists(atPath: from.path) {
            do { try fm.moveItem(at: from, to: to) } catch { return false }
        }
        return true
    }

    public enum MoveError: Error, Equatable, LocalizedError {
        case alreadyThere(String)
        case failed(String)
        case notTheSame(String)

        public var errorDescription: String? {
            switch self {
            case .alreadyThere(let path): "There is a database in \(path) already: GenACGT does not replace it."
            case .failed(let why): "The database could not be copied: \(why)"
            case .notTheSame(let why): "The copy did not match the database (\(why)): nothing was moved."
            }
        }
    }

    /// Copies `source` to `destination` as one file, then opens the copy and checks it: SQLite's own integrity check, and
    /// the same number of rows in every table. Nothing is removed here, and a copy that fails the check is deleted.
    public static func copy(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw MoveError.alreadyThere(destination.deletingLastPathComponent().path) }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open_v2(source.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            let why = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(db)
            throw MoveError.failed(why)
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_busy_timeout(db, 5_000)
        let quoted = destination.path.replacingOccurrences(of: "'", with: "''")
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, "VACUUM INTO '\(quoted)'", nil, nil, &message) == SQLITE_OK else {
            let why = message.map { String(cString: $0) } ?? "VACUUM INTO failed"
            sqlite3_free(message)
            try? fm.removeItem(at: destination)
            throw MoveError.failed(why)
        }
        do {
            let before = try counts(db), copied = try counts(at: destination)
            guard before == copied else { throw MoveError.notTheSame("rows differ") }
            guard try integrity(at: destination) == "ok" else { throw MoveError.notTheSame("integrity check") }
        } catch {
            for file in files(destination) { try? fm.removeItem(at: file) }
            throw error
        }
    }

    // MARK: Checks

    private static func counts(at url: URL) throws -> [String: Int64] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            throw MoveError.failed("the copy cannot be opened")
        }
        defer { sqlite3_close_v2(db) }
        return try counts(db)
    }

    private static func counts(_ db: OpaquePointer?) throws -> [String: Int64] {
        var tables: [String] = []
        try run(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'") { tables.append($0) }
        var result: [String: Int64] = [:]
        for table in tables {
            try run(db, "SELECT count(*) FROM \"\(table)\"") { result[table] = Int64($0) ?? -1 }
        }
        return result
    }

    private static func integrity(at url: URL) throws -> String {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            throw MoveError.failed("the copy cannot be opened")
        }
        defer { sqlite3_close_v2(db) }
        var answer = ""
        try run(db, "PRAGMA integrity_check") { if answer.isEmpty { answer = $0 } }
        return answer
    }

    private static func run(_ db: OpaquePointer?, _ sql: String, row: (String) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw MoveError.failed(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            row(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
    }
}
