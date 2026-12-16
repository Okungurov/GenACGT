import Foundation

/// Room on disk for a run's work (Temp): what a build writes there before its result goes to Results.
public enum DiskRoom {
    /// Bytes of Temp per gigabase of reads. A whole-genome build writes an unsorted BAM (YSEQ's 162 Gbp: 130 GB at -1), then
    /// sort's parts beside it, then the sorted BAM while both are still there; minibwa's pick writes the unsorted BAM alone.
    /// It was 1.7, which a 103.8 Gbp Dante kit on the M1 Pro passed with 174 GB free and filled twice (28 November 2026): the
    /// unsorted BAM 83.1 GB (0.80 per Gbp), sort's first 32 parts 81.8 GB beside it, then 9 GB left and the next part's write
    /// failed with "Operation timed out" (APFS on a full disk), before the sorted BAM (about 0.6 per Gbp at -l 1) was begun.
    /// Raised to 2.4 then; 1.8 since 6 December 2026, measured: the peak is at the end of sort's reading, the unsorted BAM and
    /// every part side by side (twice the unsorted BAM: Dante's 0.80 per Gbp gives 1.6, the worst kit known; PersonC's 154 Gbp
    /// from FASTQ peaked at 168 GB of Temp, 1.09 per Gbp); after it the unsorted BAM is emptied (`Pipelines.emptyOnceSorted`)
    /// and the parts and the output are less. 1.8 is the worst kit and an eighth more. 2.4 refused PersonC's rebuild with 385 GB
    /// free (370 GB asked for Temp, 77 more for the BAM on the same disk) where 182 GB was used in all.
    public static let wholeBuildPerGigabase: Double = 1.8e9
    /// Sorted in bins (`SortBins`, 14 December 2026): the bins (the unsorted BAM's size) and then, as each sorted bin is read
    /// and removed, the BAM growing in their place. Measured on a 104 Gbp Dante kit on an M5 Pro: 84 GB at the peak against
    /// 179 GB sorted the old way (0.81 GB per gigabase against 1.72); 1.0 leaves the worst kit known an eighth more.
    public static let binnedBuildPerGigabase: Double = 1.0e9
    public static let pickPerGigabase: Double = 0.9e9
    /// A BAM or CRAM realigned in parts writes no whole unsorted BAM: the parts' FASTQ, then each part's unsorted and sorted BAM as the FASTQ
    /// goes, and at the end the sorted parts beside the merged BAM. Measured: a whole build of a 46 GB, 104 Gbp BAM on an M5 Pro took 63.7 GB of
    /// the disk at its peak (0.61 GB per gigabase, docs/measurements/runs.csv, 19 November 2026); a third more for other kits and labs.
    public static let partsBuildPerGigabase: Double = 0.8e9

    /// Bytes of the sorted, marked BAM a whole build leaves in Results per gigabase of reads: on the Temp's disk too it is
    /// written while the sorted parts are still there. Measured: a 104 Gbp kit's GRCh38 BAM was 46.2 GB (0.44 GB per gigabase;
    /// an M1 Pro with Temp and Results on its own SSD went from 104 GB free to 13 GB at the end, 19 November 2026).
    public static let builtBAMPerGigabase: Double = 0.5e9

    /// Free space where `url` is, for files a user writes (the nearest folder that exists is asked: Temp may not be made yet).
    public static func free(at url: URL) -> Int64? {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return free
    }

    /// The disk `url` is on: the volume of the nearest folder that exists (a target folder may not be made yet), or nil
    /// when the system can't say.
    public static func volume(of url: URL) -> URL? {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder = folder.deletingLastPathComponent() }
        return try? folder.resourceValues(forKeys: [.volumeURLKey]).volume
    }

    /// Whether two folders are on the same disk (then moving the work from one to the other gains nothing).
    public static func sameDisk(_ a: URL, _ b: URL) -> Bool { volume(of: a) == volume(of: b) }

    /// Whether moving `a` to `b` is a rename on one disk: both disks known and the same. A disk the system can't name
    /// is not taken for the same one, since a move across disks copies (minutes for a genome, on the main thread).
    public static func movesByRename(_ a: URL, to b: URL) -> Bool {
        guard let from = volume(of: a), let to = volume(of: b) else { return false }
        return from == to
    }
}
