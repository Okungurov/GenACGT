import GenACGTKit
import SwiftUI

/// MD5 checks of the lab's files against the checksum the lab publishes. The expected sum (pasted, or read from a
/// .md5 beside the file) and the file's own sum are kept in the session, by file name and size.
@Observable
final class ChecksumStore {
    /// 0…1 while a file is being read.
    private(set) var progress: [String: Double] = [:]

    static func expectedKey(_ file: URL) -> String { "md5.expected|" + file.lastPathComponent }
    /// The file's own sum, by name, size, and the second it was last written: a file replaced by another of the same size
    /// (a download finished in place, a broken copy written over) is read again (Valery Metov's review, 14 December 2026).
    /// A move or a rename on the disk keeps the date. Not its path: the lab's files are tucked into a folder later.
    static func actualKey(_ file: URL) -> String { legacyActualKey(file) + "|\(modified(file))" }
    /// Before 14 December 2026: name and size only; a check kept so is still shown until the file is checked again.
    static func legacyActualKey(_ file: URL) -> String { "md5.actual|\(file.lastPathComponent)|\(InputScanner.size(file))" }
    static func modified(_ file: URL) -> Int {
        var info = stat()
        return stat(file.path, &info) == 0 ? Int(info.st_mtimespec.tv_sec) : 0
    }

    func expected(_ file: URL, in session: WGSSession) -> String? {
        session.overrides[Self.expectedKey(file)] ?? Checksum.published(for: file)
    }

    /// nil: not checked; else whether the file's MD5 is the lab's (or, with no published sum, just what it is).
    func result(_ file: URL, in session: WGSSession) -> (actual: String, matches: Bool?)? {
        guard let actual = session.overrides[Self.actualKey(file)] ?? session.overrides[Self.legacyActualKey(file)] else { return nil }
        return (actual, expected(file, in: session).map { $0 == actual })
    }

    /// Keeps the lab's sum and reads the file's (about 2 minutes for 50 GB), then keeps that too.
    func verify(_ file: URL, expected: String?, session: UUID, model: AppModel) {
        guard progress[file.path] == nil else { return }
        if let expected { model.perform { try model.vault.setOverride(session, key: Self.expectedKey(file), value: expected) } }
        progress[file.path] = 0
        let path = file.path
        Task {
            defer { progress[path] = nil }
            do {
                let md5 = try await Task.detached(priority: .utility) {
                    try await Checksum.md5(of: file) { fraction in Task { @MainActor in self.progress[path] = fraction } }
                }.value
                model.perform { try model.vault.setOverride(session, key: Self.actualKey(file), value: md5) }
                model.reload()
                let lab = model.sessions.first { $0.id == session }?.overrides[Self.expectedKey(file)].flatMap(Checksum.normalized)
                model.note(lab == nil || lab == md5 ? .check : .problem,
                           lab == nil ? "MD5 of \(file.lastPathComponent)" : lab == md5 ? "MD5 ✓ \(file.lastPathComponent) matches the lab’s"
                                                                          : "MD5 ✗ \(file.lastPathComponent) differs from the lab’s",
                           lab.map { "File \(md5), lab \($0)" } ?? md5, session: session)
            } catch {
                model.errorMessage = "GenACGT couldn’t read \(file.lastPathComponent) to check it: \(error.localizedDescription)"
            }
        }
    }
}
