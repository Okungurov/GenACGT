import Foundation

/// What a chosen folder holds, and whether it fits its role.
public struct FolderStatus: Sendable, Equatable {
    public enum Problem: Sendable, Equatable {
        case missing
        case notDirectory
        case notWritable
        case noReads
        case noReference
    }

    public var problem: Problem?
    /// Free space on the folder's volume.
    public var freeBytes: Int64?
    /// FASTQ, BAM, and CRAM files.
    public var readFiles: Int = 0
    /// FASTA files.
    public var referenceFiles: Int = 0
}

public enum FolderInspector {
    public static let readExtensions = ["fastq", "fq", "fastq.gz", "fq.gz", "fastq.bz2", "fq.bz2", "bam", "cram", "ora"]
    public static let referenceExtensions = ["fa", "fasta", "fna", "fa.gz", "fasta.gz", "fna.gz"]

    /// Looks two levels deep (lanes often sit in subfolders).
    public static func inspect(_ folder: URL, role: FolderRole, fileManager: FileManager = .default) -> FolderStatus {
        var status = FolderStatus()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) else {
            status.problem = .missing
            return status
        }
        guard isDirectory.boolValue else {
            status.problem = .notDirectory
            return status
        }
        status.freeBytes = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage

        if let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let file as URL in enumerator {
                if enumerator.level > 2 { enumerator.skipDescendants(); continue }
                let name = file.lastPathComponent.lowercased()
                if readExtensions.contains(where: { name.hasSuffix("." + $0) }) { status.readFiles += 1 }
                if referenceExtensions.contains(where: { name.hasSuffix("." + $0) }) { status.referenceFiles += 1 }
            }
        }

        switch role {
        case .input where status.readFiles == 0: status.problem = .noReads
        case .reference where status.referenceFiles == 0: status.problem = .noReference
        case .output, .scratch:
            if !fileManager.isWritableFile(atPath: folder.path) { status.problem = .notWritable }
        default: break
        }
        return status
    }
}

/// Free and total space of the volume a folder is on, in one statfs call. A folder that is gone
/// is measured at its nearest existing parent, so a new Results folder still shows its disk.
public struct DiskSpace: Sendable, Equatable {
    public var free: Int64
    public var total: Int64
    /// "Macintosh HD", "Samsung T7".
    public var volume: String
    public var usedShare: Double { total > 0 ? 1 - Double(free) / Double(total) : 0 }

    public init(free: Int64, total: Int64, volume: String) {
        (self.free, self.total, self.volume) = (free, total, volume)
    }

    public static func of(_ folder: URL) -> DiskSpace? {
        var url = folder.standardizedFileURL
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url = url.deletingLastPathComponent() }
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeLocalizedNameKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity else { return nil }
        return DiskSpace(free: free, total: Int64(total), volume: values.volumeLocalizedName ?? url.lastPathComponent)
    }
}
