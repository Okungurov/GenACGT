import Foundation

/// How a kit's results are laid out on disk.
///
/// Since 16 November 2026 GenACGT makes one folder per kind of file directly in the kit's folder, named for what is in it:
///
///     <kit folder>/                     the lab's files (Source), and beside them
///         GenACGT-FASTQ/   GenACGT-BAM/   GenACGT-CRAM/   GenACGT-Microarray/   GenACGT-YFull/
///
/// A kit made before kept its files in `<kit folder>/GenACGT/<FASTQ, BAM, …>` (for a few days), or in
/// Results/<name>/<FASTQ, BAM, …>: the database records those paths, so such a kit keeps its folders (`plainNames`)
/// until the person moves it (Storage › Use GenACGT-… Folders for This Kit).
///
/// Since 17 November 2026 a new kit's folders carry its name: 6543210-GenACGT-BAM (`kit`). A kit that already has
/// GenACGT-BAM… folders keeps their names.
public struct ResultsLayout: Sendable, Equatable {
    public static let prefix = "GenACGT-"

    /// The folder that holds the stage folders: the kit's own folder, or an earlier results folder.
    public var root: URL
    /// The earlier names (FASTQ, BAM, CRAM, Microarray, YFull) instead of GenACGT-FASTQ…
    public var plainNames: Bool

    /// The kit's name (the session's: 6543210), written before the kind in every folder GenACGT makes: 6543210-GenACGT-BAM,
    /// as the kit's files are named (6543210_Biocampus_654321_GRCh37_70.6x.bam). Empty when none.
    public var kit: String

    public init(root: URL, plainNames: Bool, kit: String = "") { self.root = root; self.plainNames = plainNames; self.kit = Self.cleanKit(kit) }

    /// A name fit for a folder: letters, digits, and dashes.
    public static func cleanKit(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(Character.init))
    }

    /// The folder's name: <kit>-GenACGT-BAM. A kit that already has GenACGT-… folders keeps their style, so its folders
    /// never split between two namings (and the person may rename them: 6543210-GenACGT-BAM): the folder of this kind that
    /// is there, with any name before it, else the style of another kind's, else the kit's name.
    public func folderName(for stage: ArtifactStage) -> String {
        if plainNames { return stage.folderName }
        let base = Self.prefix + stage.folderName
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        if let same = names.filter({ $0 == base || $0.hasSuffix("-" + base) }).sorted().first { return same }
        for other in ArtifactStage.allCases where other != stage {
            let otherBase = Self.prefix + other.folderName
            if let there = names.first(where: { $0 == otherBase || $0.hasSuffix("-" + otherBase) }) {
                return String(there.dropLast(otherBase.count)) + base
            }
        }
        return kit.isEmpty ? base : kit + "-" + base
    }
    public func folder(for stage: ArtifactStage) -> URL { root.appending(path: folderName(for: stage), directoryHint: .isDirectory) }
    /// The folder a file of that stage lies in: a build written as a CRAM keeps its build's stage and lies with the CRAMs.
    public func folder(for stage: ArtifactStage, file: String) -> URL {
        folder(for: stage.folderName == ArtifactStage.bam37.folderName && URL(fileURLWithPath: file).isCRAM ? .cram : stage)
    }


    /// Whether a folder's name is a stage folder of GenACGT's, in either layout: never read as the lab's files.
    public static func isPrefixedName(_ name: String) -> Bool {
        ArtifactStage.allCases.contains { stage in
            let base = prefix + stage.folderName
            return name == base || (name.hasSuffix("-" + base) && name.count > base.count + 1)
        }
    }

    /// The results folder an earlier version made inside a kit's folder (GenACGT), if there.
    public static func earlierResultsFolder(in parent: URL) -> URL? {
        let fm = FileManager.default
        for name in [InputScanner.resultsFolderName] {
            let url = parent.appending(path: name, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { return url }
        }
        return nil
    }

    /// A kit's own folder: the new layout in it, unless an earlier results folder is already there (then that one, with
    /// the earlier names) or the person asked for the new layout (`forceNew`).
    public static func inKitFolder(_ folder: URL, forceNew: Bool, kit: String = "") -> ResultsLayout {
        if !forceNew, let earlier = earlierResultsFolder(in: folder) { return ResultsLayout(root: earlier, plainNames: true, kit: kit) }
        return ResultsLayout(root: folder, plainNames: false, kit: kit)
    }

    /// A folder that is only for results (a chosen one, or Results/<name>), judged by what it holds: GenACGT-… folders, the
    /// new layout; earlier names (`needing` of them: two where the folder may be a lab's own, which has a FASTQ folder of
    /// its own), the earlier layout; nothing, the new one.
    public static func detect(at root: URL, forceNew: Bool, needing: Int = 1, kit: String = "") -> ResultsLayout {
        guard !forceNew else { return ResultsLayout(root: root, plainNames: false, kit: kit) }
        let fm = FileManager.default
        let names = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
        if names.contains(where: isPrefixedName) { return ResultsLayout(root: root, plainNames: false, kit: kit) }
        let plain = Set(ArtifactStage.allCases.map(\.folderName))
        return ResultsLayout(root: root, plainNames: names.intersection(plain).count >= needing, kit: kit)
    }
}
