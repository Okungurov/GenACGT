import Foundation

/// Stops a move that is copying onto another disk. It is checked between pieces of the copy, so a cancel waits at most
/// one piece (8 MB), then the part copied is removed and the original stays where it was.
nonisolated final class MoveCanceller: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }
}

nonisolated enum MoveError: Error {
    case cancelled
    case copyIncomplete
}

/// Moves one file. On the same disk that is a rename. Across disks it is a copy in pieces, so a cancel can stop it,
/// and the original goes only once the copy is whole and its size is the original's.
nonisolated func moveFile(_ source: URL, to target: URL, canceller: MoveCanceller) throws {
    let fm = FileManager.default
    if try sameDisk(source, target.deletingLastPathComponent()) {
        try fm.moveItem(at: source, to: target)
        return
    }
    try copyFile(source, to: target, canceller: canceller)
    try fm.removeItem(at: source)
}

nonisolated private func sameDisk(_ a: URL, _ b: URL) throws -> Bool {
    let fm = FileManager.default
    let one = try fm.attributesOfItem(atPath: a.path)[.systemNumber] as? NSNumber
    let two = try fm.attributesOfItem(atPath: b.path)[.systemNumber] as? NSNumber
    return one == nil || one == two
}

/// Moves a whole folder (a kit: the lab's files and GenACGT's folders as they lie). On the same disk a rename; across
/// disks every file is copied first and the original folder goes only once the whole copy is there, so a cancel or a
/// failure removes the copy and leaves the kit where it was.
nonisolated func moveFolder(_ source: URL, to target: URL, canceller: MoveCanceller) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: target.path) { throw CocoaError(.fileWriteFileExists) }
    if try sameDisk(source, target.deletingLastPathComponent()) {
        try fm.moveItem(at: source, to: target)
        return
    }
    do {
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let base = source.standardizedFileURL.path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let walk = fm.enumerator(at: source, includingPropertiesForKeys: keys) else { throw CocoaError(.fileReadUnknown) }
        for case let item as URL in walk {
            if canceller.isCancelled { throw MoveError.cancelled }
            let relative = String(item.standardizedFileURL.path.dropFirst(base.count + 1))
            let to = target.appending(path: relative)
            let values = try item.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                try fm.copyItem(at: item, to: to)
            } else if values.isDirectory == true {
                try fm.createDirectory(at: to, withIntermediateDirectories: true)
            } else {
                try copyFile(item, to: to, canceller: canceller)
            }
        }
    } catch {
        try? fm.removeItem(at: target)
        throw error
    }
    try fm.removeItem(at: source)
}

/// Copies one file in pieces (a cancel waits at most one piece) and checks the copy's size; a partial copy is removed.
nonisolated func copyFile(_ source: URL, to target: URL, canceller: MoveCanceller) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: target.path) { throw CocoaError(.fileWriteFileExists) }
    guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
    do {
        let input = try FileHandle(forReadingFrom: source)
        let output = try FileHandle(forWritingTo: target)
        defer { try? input.close(); try? output.close() }
        while true {
            if canceller.isCancelled { throw MoveError.cancelled }
            let piece = try input.read(upToCount: 8 << 20) ?? Data()
            if piece.isEmpty { break }
            try output.write(contentsOf: piece)
        }
        try output.synchronize()
    } catch {
        try? fm.removeItem(at: target)
        throw error
    }
    let copied = try fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber
    let original = try fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber
    guard copied != nil, copied == original else {
        try? fm.removeItem(at: target)
        throw MoveError.copyIncomplete
    }
}
