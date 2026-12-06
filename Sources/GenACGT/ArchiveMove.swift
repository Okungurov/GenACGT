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
    let sourceDevice = try fm.attributesOfItem(atPath: source.path)[.systemNumber] as? NSNumber
    let targetDevice = try fm.attributesOfItem(atPath: target.deletingLastPathComponent().path)[.systemNumber] as? NSNumber
    if sourceDevice == nil || sourceDevice == targetDevice {
        try fm.moveItem(at: source, to: target)
        return
    }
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
    try fm.removeItem(at: source)
}
