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
    /// Sorted in bins (`SortBins`), from FASTQ, from a BAM or CRAM streamed in parts, or from its parts unpacked to disk: the bins, then
    /// the result growing in their place. Whole builds with a CRAM on the same disk took, per gigabase, 1.12 (126 Gbp) and 1.05
    /// (111 Gbp) streamed, 1.05 (95 Gbp) by parts on disk, 1.12 (85 Gbp) from FASTQ (23 and 24 December 2026): a ninth more than the worst.
    /// Streamed had 1.35 of its own, from builds that wrote a BAM too (that is in `builtBAMPerGigabase`): a Mac was asked for 170 GB where 141 were used.
    public static let binnedBuildPerGigabase: Double = 1.25e9
    public static let pickPerGigabase: Double = 0.9e9
    /// A BAM or CRAM realigned in parts without the bins writes no whole unsorted BAM: the parts' FASTQ, then each part's unsorted and sorted BAM as the FASTQ
    /// goes, and at the end the sorted parts beside the merged BAM. Measured on 23 December 2026 (genacgt-measurements), Temp's peak
    /// per gigabase: 1.55 for a 111 Gbp kit in 4 parts, 1.31 for a 126 Gbp one in 6, 1.03 for a 95 Gbp one in 6; an eighth more
    /// than the worst. It was 0.8, from one kit of 19 November (0.61): a Mac with 100 GB free was told the 111 Gbp kit fits.
    public static let partsBuildPerGigabase: Double = 1.75e9
    /// Bytes of the sorted, marked BAM a whole build leaves in Results per gigabase of reads: on the Temp's disk too it is
    /// written while the sorted parts are still there. It goes by the lab's qualities: 0.44 for a 104 Gbp kit (46.2 GB, 19 November
    /// 2026), 0.61, 0.82 and 0.83 for the 95, 111 and 126 Gbp ones (23 December 2026); an eighth more than the worst.
    public static let builtBAMPerGigabase: Double = 0.95e9
    /// The CRAM 3.1 a build leaves in place of the BAM: 0.30, 0.49 and 0.48 for the same three kits (23 December 2026), 50 to 60%
    /// of the BAM; an eighth more than the worst.
    public static let builtCRAMPerGigabase: Double = 0.55e9
    /// The work and the result on one disk are never both at their most: the bins go as the BAM grows. The disk's own peak was
    /// 0.68 to 0.70 of the two together in four whole builds (23 December 2026).
    static let togetherShare = 0.7
    /// What a run takes at its peak of the one disk its work and its result are on.
    public static func atPeak(work: Int64, output: Int64) -> Int64 { max(work, output, Int64(Double(work + output) * togetherShare)) }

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
