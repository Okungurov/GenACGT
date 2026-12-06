import Foundation
import GenACGTKit

/// GenACGT's own copies of genomes' .fai files (a few kB each), so a genome that comes (downloaded, back from the Trash,
/// put in the folder again) has its table of contents at once instead of samtools reading 3 GB to make it. The known
/// references' ship with the app (BundledResources/references/fai, made from the FASTAs whose MD5 the list has); any
/// other one GenACGT made is kept in Application Support/GenACGT/fai and goes only with the app (Uninstall removes the
/// support folder). The copy beside the FASTA is the one tools read: htslib looks for <fasta>.fai there and builds one
/// itself when it is missing.
enum FaiStore {
    /// Where GenACGT keeps the ones it made; nil in a test store, which keeps none. Read on the main actor, passed on.
    static var ownFolder: URL? { Store.isOverridden ? nil : Store.supportFolder.appending(path: "fai", directoryHint: .isDirectory) }

    nonisolated static var shippedFolder: URL? {
        Bundle.main.resourceURL.flatMap { BinaryCatalog.locate(resourceURL: $0) }?
            .appending(path: "references/fai", directoryHint: .isDirectory)
    }

    /// Lays a kept .fai beside the FASTA when there is none there and one of its name fits its size. True when placed.
    @discardableResult
    nonisolated static func place(beside fasta: URL, own: URL?) -> Bool {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: fasta.path + ".fai")
        guard !fm.fileExists(atPath: target.path), fasta.pathExtension.lowercased() != "gz" else { return false }
        let size = InputScanner.size(fasta)
        let name = fasta.lastPathComponent + ".fai"
        for folder in [own, shippedFolder].compactMap({ $0 }) {
            let kept = folder.appending(path: name)
            guard let text = try? String(contentsOf: kept, encoding: .utf8), FaiIndex.fits(text, fileSize: size) else { continue }
            do { try text.write(to: target, atomically: true, encoding: .utf8); return true } catch { return false }
        }
        return false
    }

    /// Whether a FASTA of this name and size is the known genome the app ships the .fai of (its sequence ends where that
    /// table says). How a genome with no size in the index list is told in a Trash or another folder before its MD5 is read.
    nonisolated static func fitsShipped(name: String, size: Int64) -> Bool {
        guard size > 0, let folder = shippedFolder,
              let text = try? String(contentsOf: folder.appending(path: name + ".fai"), encoding: .utf8) else { return false }
        return FaiIndex.fits(text, fileSize: size)
    }

    /// Keeps the .fai beside the FASTA when it fits and is not one the app ships already.
    nonisolated static func keep(beside fasta: URL, own: URL?) {
        let fm = FileManager.default
        let fai = URL(fileURLWithPath: fasta.path + ".fai")
        guard let own, let text = try? String(contentsOf: fai, encoding: .utf8),
              FaiIndex.fits(text, fileSize: InputScanner.size(fasta)) else { return }
        let name = fai.lastPathComponent
        if let shipped = shippedFolder.map({ $0.appending(path: name) }), (try? String(contentsOf: shipped, encoding: .utf8)) == text { return }
        try? fm.createDirectory(at: own, withIntermediateDirectories: true)
        try? text.write(to: own.appending(path: name), atomically: true, encoding: .utf8)
    }
}
