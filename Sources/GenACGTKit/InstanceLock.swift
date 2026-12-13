import Foundation

/// One copy of GenACGT per database: an exclusive `flock` on a file beside it, held for as long as the process keeps the
/// descriptor open. The system lets go of it when the process ends, a crash included, so no lock is ever left behind; the
/// descriptor is close-on-exec, so a tool GenACGT starts never keeps it after GenACGT has quit (13 December 2026: two copies
/// on one database each downloaded the kit's genome into the same file, #23).
public enum InstanceLock {
    public enum Outcome: Equatable, Sendable {
        /// This process holds it: keep the descriptor open.
        case held(Int32)
        /// Another process holds it.
        case taken
        /// The file could not be locked here (a disk that doesn't take locks): run without one, as before.
        case unavailable(String)
    }

    /// Takes the lock on `file` (made when it isn't there) without waiting.
    public static func acquire(_ file: URL) -> Outcome {
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return .unavailable(String(cString: strerror(errno))) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return .held(fd) }
        let failure = errno
        close(fd)
        return failure == EWOULDBLOCK ? .taken : .unavailable(String(cString: strerror(failure)))
    }

    /// The lock file for a database: hidden, beside it (`.GenACGTAllkitsinfo.sqlite.lock`).
    public static func file(for database: URL) -> URL {
        database.deletingLastPathComponent().appending(path: "." + database.lastPathComponent + ".lock")
    }
}
