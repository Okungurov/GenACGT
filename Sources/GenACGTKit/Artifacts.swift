import Foundation

/// Where a file sits in the chain
/// Lanes -> FASTQ -> BAM-Lab -> BAM-37 -> FASTQ-hg -> BAM-T2T -> CRAM.
public enum ArtifactStage: String, Sendable, Codable, CaseIterable {
    case lanes, fastq, bamLab, bam37, fastqHG, bamT2T, cram, export, yfull

    /// The folder in Results that holds files of this kind.
    public var folderName: String {
        switch self {
        case .lanes, .fastq, .fastqHG: "FASTQ"
        case .bamLab, .bam37, .bamT2T: "BAM"
        case .cram: "CRAM"
        case .export: "Microarray"
        case .yfull: "YFull"
        }
    }

    /// For tight places: "BAM-37", "T2T".
    public var shortTitle: String {
        switch self {
        case .lanes: "Lanes"
        case .fastq: "FASTQ"
        case .bamLab: "BAM-Lab"
        case .bam37: "BAM-37"
        case .fastqHG: "FASTQ-hg"
        case .bamT2T: "T2T"
        case .cram: "CRAM"
        case .export: "Export"
        case .yfull: "Haplogroup Data"
        }
    }

    public var title: String {
        switch self {
        case .lanes: "Lanes"
        case .fastq: "FASTQ"
        case .bamLab: "BAM-Lab"
        case .bam37: "BAM-37 (GRCh37)"
        case .fastqHG: "FASTQ-hg (candidates)"
        case .bamT2T: "BAM-T2T"
        case .cram: "CRAM (storage)"
        case .export: "Microarray file"
        case .yfull: "Haplogroup Data (Y + MT)"
        }
    }
}

/// A file GenACGT made. Files can be deleted from disk; the record stays.
public struct ArtifactRecord: Sendable, Equatable, Identifiable, Codable {
    /// For tight places, by what the file is: a build written as a CRAM says CRAM ("CRAM-37"), not its stage's BAM.
    public var shortTitle: String { url.isCRAM ? stage.shortTitle.replacingOccurrences(of: "BAM", with: "CRAM") : stage.shortTitle }
    /// The same, in full: "CRAM-T2T".
    public var title: String { url.isCRAM ? stage.title.replacingOccurrences(of: "BAM", with: "CRAM") : stage.title }

    public var id: UUID
    public var sessionID: UUID
    public var runID: UUID?
    public var stage: ArtifactStage
    /// "GRCh37", "T2T", "GRCh37-hg".
    public var assembly: String
    /// The main file.
    public var path: String
    /// Index, flagstat, R2, zip: renamed and deleted together with the main file.
    public var companions: [String]
    public var coverage: Double?
    public var size: Int64
    public var createdAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), sessionID: UUID, runID: UUID? = nil, stage: ArtifactStage, assembly: String, path: String,
                companions: [String] = [], coverage: Double? = nil, size: Int64 = 0, createdAt: Date = .now, deletedAt: Date? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.runID = runID
        self.stage = stage
        self.assembly = assembly
        self.path = path
        self.companions = companions
        self.coverage = coverage
        self.size = size
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var url: URL { URL(fileURLWithPath: path) }
    public var allPaths: [String] { [path] + companions }

    /// A FASTQ's mate file: the companion named like the main file with R2 for R1; nil for single-end reads (Ultima's,
    /// MyHeritage's), whose one file is the whole FASTQ.
    public var mateFile: URL? {
        let name = url.lastPathComponent
        guard let r1 = name.range(of: "R1.", options: .backwards) else { return nil }
        let mate = name.replacingCharacters(in: r1, with: "R2.")
        return companions.first { URL(fileURLWithPath: $0).lastPathComponent == mate }.map { URL(fileURLWithPath: $0) }
    }

    /// The reads of a FASTQ artifact as a lane for a build: the pair, or the one file of single-end reads.
    public func fastqLane(name: String, forensics: FASTQForensics? = nil, estimatedReads: Int? = nil) -> FASTQLane {
        let files = [url] + (mateFile.map { [$0] } ?? [])
        return FASTQLane(input: SequencingInput(kind: files.count == 2 ? .fastqPair : .fastqSingle, files: files, name: name,
                                                size: files.map(InputScanner.size).reduce(0, +)),
                         forensics: forensics, estimatedReads: estimatedReads ?? files.compactMap(FASTQSizer.estimateRecords).reduce(0, +))
    }
}

/// What a pipeline reports it made (written next to the run log).
public struct ProducedArtifact: Sendable, Equatable, Codable {
    public var stage: ArtifactStage
    public var assembly: String
    public var path: String
    public var companions: [String]
    public var coverage: Double?
    /// The share of the reads' bases at Q30 or better, counted as they went from the aligner into the bins.
    public var q30: Double?

    public init(stage: ArtifactStage, assembly: String, path: String, companions: [String] = [], coverage: Double? = nil, q30: Double? = nil) {
        self.q30 = q30
        self.stage = stage
        self.assembly = assembly
        self.path = path
        self.companions = companions
        self.coverage = coverage
    }

    public var url: URL { URL(fileURLWithPath: path) }

    public static func url(forLog log: URL) -> URL { URL(fileURLWithPath: log.path + ".artifacts.json") }

    public static func write(_ artifacts: [ProducedArtifact], log: URL) throws {
        try JSONEncoder().encode(artifacts).write(to: url(forLog: log))
    }

    public static func read(log: URL) -> [ProducedArtifact] {
        guard let data = try? Data(contentsOf: url(forLog: log)) else { return [] }
        return (try? JSONDecoder().decode([ProducedArtifact].self, from: data)) ?? []
    }
}

/// Lab and kit that name every output: [Lab]_[KitID]_[Assembly]_[MeanCoverage].[ext]
public struct KitIdentity: Sendable, Equatable {
    public var lab: String
    public var kitID: String
    /// The session's name as typed ("PersonA"): leads every file name, so a file says whose kit it is.
    public var name: String

    public init(lab: String, kitID: String, name: String = "") {
        self.lab = lab
        self.kitID = kitID
        self.name = name
    }

    /// Safe for file names: letters, digits, "-" and ".".
    public static func clean(_ text: String) -> String {
        let mapped = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "-.".unicodeScalars.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
    }

    public var prefix: String {
        let lab = Self.clean(lab).isEmpty ? KitCard.placeholderLab : Self.clean(lab), kit = Self.clean(kitID).isEmpty ? "Kit" : Self.clean(kitID)
        // The name first, unless it says no more than the kit ID (a session named after its kit).
        let name = Self.clean(name)
        let named = !name.isEmpty && name.lowercased() != kit.lowercased() && name.lowercased() != lab.lowercased()
        return (named ? "\(name)_" : "") + "\(lab)_\(kit)_"
    }

}

public enum ArtifactNaming {
    /// "32.5x"
    public static func coverageText(_ coverage: Double?) -> String {
        guard let coverage else { return "NAx" }
        return String(format: "%.1fx", coverage)
    }

    /// Dante_DN000001_GRCh37_32.5x.bam
    public static func fileName(kit: KitIdentity, assembly: String, coverage: Double?, ext: String) -> String {
        "\(kit.prefix)\(KitIdentity.clean(assembly))_\(coverageText(coverage)).\(ext)"
    }

    /// A file under the current lab and kit, whatever prefix it was made with: everything before
    /// "_<Assembly>" is the old prefix ("Lab_WGSE_T2T-hg_0.7x.bam" → "Nebula_NG00000001_T2T-hg_0.7x.bam").
    /// nil when the name already starts with the new prefix or holds no assembly.
    public static func renamed(_ path: String, assembly: String, to new: KitIdentity) -> String? {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        guard !name.hasPrefix(new.prefix) else { return nil }
        let marker = "_" + KitIdentity.clean(assembly)
        var search = name.startIndex..<name.endIndex
        while let found = name.range(of: marker, range: search) {
            let after = found.upperBound
            // The assembly ends at "_" (coverage) or "-" (T2T-hg, GRCh37-YMT, …), never inside a longer word.
            if after < name.endIndex, name[after] == "_" || name[after] == "-" || name[after] == "." {
                let rest = name[name.index(after: found.lowerBound)...]
                return url.deletingLastPathComponent().appending(path: new.prefix + rest).path
            }
            search = found.upperBound..<name.endIndex
        }
        return nil
    }

    /// Every move that brings the files to the current lab and kit; nil when a target exists already.
    public static func moves(for artifacts: [ArtifactRecord], to new: KitIdentity,
                             exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [(from: String, to: String)]? {
        var moves: [(String, String)] = []
        for artifact in artifacts where !artifact.isDeleted {
            for path in artifact.allPaths where exists(path) {
                guard let target = renamed(path, assembly: artifact.assembly, to: new) else { continue }
                if exists(target) { return nil }
                moves.append((path, target))
            }
        }
        return moves
    }

}

/// Mean depth from `samtools idxstats` and read length.
public enum CoverageEstimator {
    /// Mapped bases on chromosomes 1–22, X, Y divided by their length.
    public static func mean(idxstats: String, readLength: Double) -> Double? {
        var reads = 0.0, length = 0.0
        for line in idxstats.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: "\t")
            guard f.count >= 3, let len = Double(f[1]), let mapped = Double(f[2]), len > 0 else { continue }
            let name = BuildDetector.canonical(String(f[0]))
            guard BuildDetector.primary.contains(name), name != "MT" else { continue }
            reads += mapped
            length += len
        }
        guard length > 0, readLength > 0 else { return nil }
        return reads * readLength / length
    }

    /// The mean length of the first reads (150 when there are none). A lab that trims adapters leaves reads of 30-150 bases,
    /// nearly all of them whole: the middle of the shortest and the longest, 90, named a 36x genome 22.1x (17 December 2026).
    public static func readLength(samLines: String) -> Double {
        AlignmentStats.sample(samLines: samLines)?.meanReadLength ?? 150
    }
}

/// What an assembly's suffix says: "GRCh37-hg" and "T2T-hg" are the haplogroup candidates and builds of them,
/// "GRCh37-YMT" a Y and MT cut. Neither holds the genome.
public enum AssemblyPart {
    public static let candidates = "-hg", yAndMT = "-YMT"
    /// Made from the haplogroup candidates (T2T-hg): never the source of a kit's haplogroups when its own file is here.
    public static func isCandidates(_ assembly: String) -> Bool { assembly.hasSuffix(candidates) }
    /// A build of part of the reads: its coverage and sex say nothing about the kit.
    public static func isPart(_ assembly: String) -> Bool { assembly.hasSuffix(candidates) || assembly.hasSuffix(yAndMT) }
    /// The assembly in a GenACGT file name, "[Lab]_[KitID]_T2T-YMT_2.0x.bam" -> "T2T-YMT", for a file with no record
    /// (made by hand, or by another copy of GenACGT); nil when the name has no build.
    public static func assembly(inFileName name: String) -> String? {
        name.split(separator: "_").map(String.init).last { part in
            ["T2T", "GRCh37", "GRCh38", "hg19"].contains { part == $0 || part.hasPrefix($0 + "-") }
        }
    }
}
