import CryptoKit
import Foundation

/// MD5 of a lab file, to compare with the checksum the lab publishes for its download.
public enum Checksum {
    /// The MD5 in lowercase hex, read in 8 MB chunks; `progress` gets 0…1 now and then. Cancellable.
    public static func md5(of file: URL, progress: @Sendable (Double) -> Void = { _ in }) async throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let total = max(1, Double((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 1))
        var hasher = Insecure.MD5()
        var read = 0.0, reported = 0.0
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            read += Double(chunk.count)
            if read - reported > 268_435_456 { progress(read / total); reported = read }
        }
        progress(1)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// A checksum as people paste it: 32 hex digits, maybe with spaces, a file name, or capitals around it.
    public static func normalized(_ text: String) -> String? {
        let hex = text.lowercased().split(whereSeparator: { !$0.isHexDigit }).map(String.init).first { $0.count == 32 }
        return hex
    }

    /// The MD5 a lab ships beside a file: x.md5, x.md5sum, or a line naming it in md5.txt / MD5SUMS / checksums.txt.
    public static func published(for file: URL) -> String? {
        let folder = file.deletingLastPathComponent()
        for name in [file.lastPathComponent + ".md5", file.lastPathComponent + ".md5sum"] {
            if let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8), let md5 = normalized(text) { return md5 }
        }
        for name in ["md5.txt", "MD5SUMS", "md5sums.txt", "checksums.txt", "checksum.txt"] {
            guard let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) where line.contains(file.lastPathComponent) {
                if let md5 = normalized(String(line)) { return md5 }
            }
        }
        return nil
    }
}
