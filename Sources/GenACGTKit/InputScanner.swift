import Foundation

/// A sequencing input found in a session's Reads folder.
public struct SequencingInput: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case fastqPair, fastqSingle, bam, cram, ora
    }

    public var kind: Kind
    /// R1 (or the only file) first, then R2.
    public var files: [URL]
    /// "HG002_L001" for a pair, the file name for others.
    public var name: String
    /// Lane number from the file name ("L001" -> "1"), if any.
    public var lane: String?
    public var size: Int64

    public init(kind: Kind, files: [URL], name: String, lane: String? = nil, size: Int64) {
        self.kind = kind
        self.files = files
        self.name = name
        self.lane = lane
        self.size = size
    }

    public var id: String { files.map(\.path).joined(separator: "|") }
    public var isFASTQ: Bool { kind == .fastqPair || kind == .fastqSingle }
    public var isAlignment: Bool { kind == .bam || kind == .cram }
}

public enum InputScanner {
    public static let fastqSuffixes = ["fastq.gz", "fq.gz", "fastq", "fq", "fastq.bz2", "fq.bz2"]

    /// Finds FASTQ (paired by name), BAM, CRAM, and ORA files, two folder levels deep.
    /// The folder GenACGT writes a kit's results into, inside the kit's folder: never read as the lab's files.
    public static let resultsFolderName = "GenACGT"

    /// A folder GenACGT made for a kit's results, in any layout (`ResultsLayout`): GenACGT,
    /// or one of the GenACGT-FASTQ, GenACGT-BAM… folders. None is ever read as the lab's files.
    public static func isResultsFolderName(_ name: String) -> Bool {
        name == resultsFolderName || ResultsLayout.isPrefixedName(name)
    }

    /// A run's work folder (genacgt-<run>): beside Results when Temp has no room. Never Source, never a kit's file (its collate
    /// parts are BAMs that name their chromosomes and need no reference of their own).
    /// Told by the whole name, "genacgt-" (or the speed test's "genacgt-speedtest-") and eight hex digits: these folders are
    /// cleared away by themselves, and a folder of the person's such as genacgt-notes must never be.
    public static func isWorkFolderName(_ name: String) -> Bool {
        name.wholeMatch(of: /genacgt-(speedtest-)?[0-9A-Fa-f]{8}/) != nil
    }

    /// A build's file while it is written (x_GRCh38_partial.bam, in the kit's results root, which is Source for a kit whose
    /// results lie beside its files): never a kit's file. Read as one, it gave the card a person ("… partial"), a Y and
    /// MT cut out, and another build's coverage (15 December 2026).
    public static func isPartialFileName(_ name: String) -> Bool {
        name.contains("_partial.")
    }

    public static func scan(_ folder: URL, fileManager: FileManager = .default) -> [SequencingInput] {
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if enumerator.level > 3 { enumerator.skipDescendants(); continue }
            if isResultsFolderName(url.lastPathComponent) || isWorkFolderName(url.lastPathComponent) { enumerator.skipDescendants(); continue }
            if isPartialFileName(url.lastPathComponent) { continue }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(url) }
        }
        return classify(files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
    }

    public static func classify(_ files: [URL]) -> [SequencingInput] {
        var inputs: [SequencingInput] = []
        var fastqs: [URL] = []
        for url in files {
            let name = url.lastPathComponent.lowercased()
            if name.hasSuffix(".bam") {
                inputs.append(SequencingInput(kind: .bam, files: [url], name: url.lastPathComponent, size: size(url)))
            } else if name.hasSuffix(".cram") {
                inputs.append(SequencingInput(kind: .cram, files: [url], name: url.lastPathComponent, size: size(url)))
            } else if name.hasSuffix(".fastq.ora") || name.hasSuffix(".ora") {
                inputs.append(SequencingInput(kind: .ora, files: [url], name: url.lastPathComponent, size: size(url)))
            } else if fastqSuffixes.contains(where: { name.hasSuffix("." + $0) }) {
                fastqs.append(url)
            }
        }

        // Pair by the name with the mate marker taken out.
        var groups: [String: [Int: URL]] = [:]
        var order: [String] = []
        for url in fastqs {
            let (key, mate) = mateKey(url)
            if groups[key] == nil { order.append(key) }
            groups[key, default: [:]][mate] = url
        }
        for key in order {
            let group = groups[key]!
            let stem = URL(fileURLWithPath: key).lastPathComponent
            if let r1 = group[1], let r2 = group[2] {
                inputs.append(SequencingInput(kind: .fastqPair, files: [r1, r2], name: stem, lane: lane(in: stem),
                                              size: size(r1) + size(r2)))
            } else {
                for url in group.values.sorted(by: { $0.path < $1.path }) {
                    inputs.append(SequencingInput(kind: .fastqSingle, files: [url], name: url.lastPathComponent,
                                                  lane: lane(in: url.lastPathComponent), size: size(url)))
                }
            }
        }
        return inputs
    }

    /// "HG002_L001_R1_001.fastq.gz" -> ("…/HG002_L001_001", 1); "GFX0000001-R1.fastq.gz" -> ("…/GFX0000001", 1).
    public static func mateKey(_ url: URL) -> (String, Int) {
        var name = url.lastPathComponent
        for suffix in fastqSuffixes where name.lowercased().hasSuffix("." + suffix) {
            name = String(name.dropLast(suffix.count + 1))
            break
        }
        let folder = url.deletingLastPathComponent().path
        let patterns: [(Regex<(Substring, Substring)>, String)] = [
            (/[_.\-][Rr]([12])(?=[_.\-]|$)/, "_R"), (/[_\-]([12])$/, "_"), (/\.([12])$/, "."), (/_read([12])(?=_|$)/, "_read"),
        ]
        for (pattern, _) in patterns {
            if let match = name.firstMatch(of: pattern), let mate = Int(match.1) {
                let stem = name.replacingCharacters(in: match.range, with: "")
                return ("\(folder)/\(stem)", mate)
            }
        }
        return ("\(folder)/\(name)", 0)
    }

    static func lane(in name: String) -> String? {
        name.firstMatch(of: /_L0*(\d+)(?=_|$)/).map { String($0.1) }
    }

    /// A file's size as it is on disk now; 0 for a folder or a missing file. Asked of the file system each time: a
    /// URL keeps the resource values it read (its copies share them) and, off the main thread, never reads them again,
    /// so a file measured through the same URL before and after it was written kept its first size.
    public static func size(_ url: URL) -> Int64 {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return 0 }
        return Int64(info.st_size)
    }
}
