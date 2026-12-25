import Foundation

/// What a kit's files are worth keeping, and what can go because it can be made again.
/// Irreplaceable: the lab's originals. Reproducible: what GenACGT made from them (a fixed FASTQ pair, candidates,
/// a BAM kept as CRAM). Duplicates: the lab's FASTQ when the lab's BAM (MD5-checked) holds the same reads.
/// Leftovers: half-written files and work folders of runs that stopped.
public enum StorageAdvisor {
    public enum Kind: String, Sendable {
        case original, kept, reproducible, duplicate, leftover
        /// A BAM with its index that a CRAM can take over: the CRAM is made, then the BAM goes.
        case toCRAM
    }

    public struct Item: Sendable, Identifiable, Equatable {
        public var id: String { files.first?.path ?? title }
        public var kind: Kind
        public var title: String
        public var files: [URL]
        public var bytes: Int64
        /// Why it can go, or why it stays.
        public var reason: String
        /// How to make it again, with a rough time, when it can go.
        public var remake: String?
        /// The record of a file GenACGT made (marked deleted when it goes; its run history stays).
        public var artifact: ArtifactRecord?
        /// Ticked in the list when it opens.
        public var suggested: Bool
        /// For a BAM that a CRAM would replace: the bytes freed once the CRAM is made and the BAM goes (about half).
        public var saves: Int64 = 0

        public var canGo: Bool { kind == .reproducible || kind == .duplicate || kind == .leftover }
    }

    /// A lab file in Source.
    public struct LabFile: Sendable {
        public var input: SequencingInput
        /// Its header shows only the lab's tools (FASTQ: always true unless marked as yours).
        public var isOriginal: Bool
        /// Its MD5 was checked and matches the lab's.
        public var verified: Bool
        /// A BAM or CRAM with reads on the autosomes.
        public var wholeGenome: Bool
        /// Reads it holds, when known: an alignment's records (idxstats: mapped and unmapped), a FASTQ's reads in all its
        /// files (the lab's counts, else an estimate). nil when not counted.
        public var reads: Int?
        /// An alignment's reads that mapped nowhere, when known: 0 means the lab left them out of the file.
        public var unmappedReads: Int?

        public init(input: SequencingInput, isOriginal: Bool, verified: Bool, wholeGenome: Bool, reads: Int? = nil, unmappedReads: Int? = nil) {
            self.input = input
            self.isOriginal = isOriginal
            self.verified = verified
            self.wholeGenome = wholeGenome
            self.reads = reads
            self.unmappedReads = unmappedReads
        }
    }

    /// Whether the lab's genome BAM can stand for its FASTQ, by what is counted: a BAM without its unmapped reads, or
    /// with fewer reads than the FASTQ, lacks some of them (a BAM counts supplementary records too, so it holds at least
    /// as many as a FASTQ it was made from). nil when nothing was counted.
    public static func holdsReads(of fastq: LabFile, in bam: LabFile) -> Bool? {
        if bam.unmappedReads == 0 { return false }
        guard let inBAM = bam.reads, let inFASTQ = fastq.reads, inFASTQ > 0 else { return nil }
        // An estimate from the file's head can be a few percent off.
        return Double(inBAM) >= Double(inFASTQ) * 0.97
    }

    /// Minutes for `bytes` at a rate measured on this kind of work (Fix Pair: 39 GB in 15.5 min on an M5 Pro).
    public static func minutes(_ bytes: Int64, perGB: Double) -> String {
        let m = max(1, Int((Double(bytes) / 1e9 * perGB).rounded()))
        return m < 90 ? "about \(m) min" : String(format: "about %.1f h", Double(m) / 60)
    }

    public static func plan(lab: [LabFile], artifacts: [ArtifactRecord], leftovers: [URL]) -> [Item] {
        var items: [Item] = []
        let live = artifacts.filter { !$0.isDeleted && FileManager.default.fileExists(atPath: $0.path) }
        let genomeBAM = lab.first { $0.input.isAlignment && $0.wholeGenome && $0.isOriginal }

        for file in lab {
            let size = file.input.size
            // A lab BAM with no CRAM yet: a CRAM takes about half its space; the lab's file stays until you choose.
            if file.input.isAlignment, file.input.files[0].pathExtension.lowercased() == "bam", file.isOriginal {
                let bam = file.input.files[0]
                let hasCRAM = FileManager.default.fileExists(atPath: bam.deletingPathExtension().appendingPathExtension("cram").path)
                if !hasCRAM, Pipelines.CRAMCheck.current(for: bam) == nil {
                    items.append(Item(kind: .toCRAM, title: bam.lastPathComponent, files: file.input.files, bytes: size,
                                      reason: "Make a CRAM from the lab's BAM: the same reads and reference in about half the space. The lab's BAM stays until you choose.",
                                      remake: "Make CRAM (\(CRAMSpeed.estimate(bytes: size)), \(CRAMSpeed.measured ? "measured on this Mac" : "an estimate until one is made here"))",
                                      artifact: nil, suggested: false, saves: size / 2))
                    continue
                }
            }
            // A BAM whose CRAM was checked against it (same reads, same counts): the BAM can go, and its index with it.
            // The CRAM must still be the file that was checked: written again since (an archive run started over), it is not.
            if file.input.isAlignment, !file.input.isFASTQ, let check = Pipelines.CRAMCheck.current(for: file.input.files[0]),
               live.contains(where: { $0.path == check.cram }) {
                let bam = file.input.files[0]
                let indexes = AlignmentFileStatus.indexes(beside: bam)
                items.append(Item(kind: .reproducible, title: bam.lastPathComponent, files: [bam] + indexes,
                                  bytes: size + indexes.map(InputScanner.size).reduce(0, +),
                                  reason: "Checked: \(URL(fileURLWithPath: check.cram).lastPathComponent) holds the same reads, every record compared. Choose what to do with the BAM.",
                                  remake: "Archive as CRAM again (\(CRAMSpeed.estimate(bytes: size)), \(CRAMSpeed.measured ? "measured on this Mac" : "an estimate until one is made here"))", artifact: nil, suggested: false))
                continue
            }
            if file.input.isFASTQ, let bam = genomeBAM, file.isOriginal, holdsReads(of: file, in: bam) != false {
                let name = bam.input.files[0].lastPathComponent
                let counted = holdsReads(of: file, in: bam) == true
                let reads = file.reads.map { " (\($0.formatted()) reads)" } ?? ""
                items.append(Item(kind: .duplicate, title: file.input.name, files: file.input.files, bytes: size,
                                  reason: (counted ? "Its reads\(reads) are all in \(name), unmapped ones too"
                                                   : "Probably the same reads as in \(name): not yet counted, so measure its full statistics to be sure")
                                      + "\(bam.verified ? " (MD5 ✓ matches the lab’s)" : ""). Keep the FASTQ if the lab's download link may expire.",
                                  remake: "Run › Make FASTQ from BAM or CRAM, from \(name) (\(minutes(bam.input.size, perGB: 0.35)))",
                                  artifact: nil, suggested: false))
            } else if file.input.isFASTQ, let bam = genomeBAM, file.isOriginal {
                // The lab's BAM lacks reads this FASTQ has: the FASTQ is an original in its own right.
                let name = bam.input.files[0].lastPathComponent
                let why = bam.unmappedReads == 0 ? "\(name) holds no unmapped reads" : "\(name) holds fewer reads than this FASTQ"
                items.append(Item(kind: .original, title: file.input.files[0].lastPathComponent, files: file.input.files, bytes: size,
                                  reason: "The lab’s original: \(why), so its reads can’t be made again from the BAM.",
                                  remake: nil, artifact: nil, suggested: false))
            } else {
                items.append(Item(kind: file.isOriginal ? .original : .kept, title: file.input.files[0].lastPathComponent,
                                  files: file.input.files, bytes: size,
                                  reason: file.isOriginal ? (file.verified ? "The lab’s original, MD5 ✓. It can’t be made again." : "The lab’s original. It can’t be made again; Verify MD5 to know it is whole.")
                                                          : "Your own earlier build.",
                                  remake: nil, artifact: nil, suggested: false))
            }
        }

        let labSources = lab.filter { $0.isOriginal }.map { $0.input.isFASTQ ? "\($0.input.name) FASTQ" : $0.input.files[0].lastPathComponent }
        for artifact in live {
            let files = artifact.allPaths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
            let bytes = files.map(InputScanner.size).reduce(0, +)
            // A pair reads as one: "x.R1/R2.fastq.gz".
            let first = artifact.url.lastPathComponent
            let name = artifact.companions.contains { $0.contains(".R2.") } ? first.replacingOccurrences(of: ".R1.", with: ".R1/R2.") : first
            func add(_ kind: Kind, _ reason: String, _ remake: String?, suggested: Bool) {
                items.append(Item(kind: kind, title: name, files: files, bytes: bytes, reason: reason, remake: remake, artifact: artifact, suggested: suggested))
            }
            // An archive, or a build written as a CRAM: beside a BAM of the same build either holds its reads.
            let isCRAM = artifact.url.isCRAM
            let cram = isCRAM ? nil : live.first { $0.stage == .cram && $0.assembly == artifact.assembly }
                ?? live.first { $0.url.isCRAM && $0.assembly == artifact.assembly }
            // The lab's genome stays (its CRAM, or its BAM): every build of yours on any reference can go, built again from it
            // when needed. Haplogroups and statistics stay in the database. The lab's original comes first.
            let isBuild = [ArtifactStage.bam37, .bamLab, .bamT2T].contains(artifact.stage)
                || (artifact.stage == .cram && !Pipelines.isLabCopy(artifact.url))
            if isBuild, let lab = genomeBAM {
                let again: String = switch artifact.stage {
                case .bamT2T where AssemblyPart.isCandidates(artifact.assembly): "Align Candidates to T2T (bwa-mem4)"
                case .bamT2T: "Build T2T with bwa-mem4 (\(minutes(lab.input.size, perGB: 1.3)))"
                case .cram: "Archive as CRAM again from a build"
                default: "Fast Build \(artifact.assembly) (\(minutes(lab.input.size, perGB: 0.5)))"
                }
                add(.reproducible, "Your \(artifact.assembly) build. The lab’s original \(lab.input.files[0].lastPathComponent) stays, and this can be built again from it; its haplogroups and statistics stay in the database.",
                    again, suggested: true)
                continue
            }
            // A BAM with its index and no CRAM yet: a CRAM takes about half its space. Largest savings first in the list.
            let indexed = FileManager.default.fileExists(atPath: artifact.url.path + ".bai")
            if cram == nil, indexed, [ArtifactStage.bam37, .bamLab, .bamT2T].contains(artifact.stage) {
                items.append(Item(kind: .toCRAM, title: name, files: files, bytes: bytes,
                                  reason: "Make a CRAM from it: the same reads and reference in about half the space. Then the BAM and its index can go.",
                                  remake: "Make CRAM (\(CRAMSpeed.estimate(bytes: bytes)), \(CRAMSpeed.measured ? "measured on this Mac" : "an estimate until one is made here"))",
                                  artifact: artifact, suggested: false, saves: bytes / 2))
                continue
            }
            switch artifact.stage {
            case .fastq, .lanes:
                if !labSources.isEmpty {
                    add(.reproducible, "Made from \(labSources.formatted(.list(type: .and))), which stay.",
                        "Run › Fix FASTQ Pair or Make FASTQ from BAM or CRAM (\(minutes(bytes, perGB: 0.3)))", suggested: true)
                } else { add(.kept, "The lab’s files it came from are gone: it is the only copy.", nil, suggested: false) }
            case .fastqHG:
                // minibwa reads the whole genome again: PersonC's 0.7 GB of candidates took about 55 minutes.
                add(.reproducible, "Haplogroup candidates, picked from the reads, which stay.",
                    "Run › Pick Haplogroup Candidates (\(minutes(bytes, perGB: 80)))", suggested: true)
            case .bam37 where isCRAM, .bamLab where isCRAM, .bamT2T where isCRAM:
                add(.kept, "Your \(artifact.assembly) build: the reads with their reference, in about half a BAM’s space. Exports, haplogroups, and Health Reports are read from it.",
                    "Build CRAM (\(minutes(bytes, perGB: 1.4)))", suggested: false)
            case .bam37, .bamLab:
                if let cram {
                    add(.reproducible, "Kept as \(cram.url.lastPathComponent), which holds the same reads in about half the space.",
                        "Make FASTQ from BAM or CRAM, or use the CRAM as it is", suggested: cram.stage == .cram)
                } else {
                    add(.kept, "The build microarray files and candidates come from. Archive it as CRAM to keep it in half the space.",
                        "Fast Build GRCh37 (\(minutes(bytes, perGB: 0.8)))", suggested: false)
                }
            case .bamT2T:
                if let cram {
                    add(.reproducible, "Kept as \(cram.url.lastPathComponent).", nil, suggested: cram.stage == .cram)
                } else {
                    add(.kept, "The T2T build the haplogroups are read from.", "Align Candidates to T2T (bwa-mem4)", suggested: false)
                }
            case .cram, .export, .yfull:
                add(.kept, artifact.stage == .cram && Pipelines.isLabCopy(artifact.url)
                        ? "The lab’s original reads, checked against its BAM: kept as the lab’s original."
                        : artifact.stage == .cram ? "An archive: the reads with their reference, in about half a BAM’s space."
                                                   : "Small, and what you send on (GEDmatch, YFull).", nil, suggested: false)
            }
        }

        for leftover in leftovers {
            let bytes = (try? FileManager.default.allocatedSizeOfItem(at: leftover)) ?? InputScanner.size(leftover)
            items.append(Item(kind: .leftover, title: leftover.lastPathComponent, files: [leftover], bytes: bytes,
                              reason: "Left by a run that stopped before the end.", remake: nil, artifact: nil, suggested: true))
        }
        return items
    }

    /// Half-written files (x_partial.bam) and work folders (genacgt-…) in a folder.
    public static func leftovers(in folders: [URL]) -> [URL] {
        var result: [URL] = []
        for folder in Set(folders.map(\.standardizedFileURL)) {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            // A cut-off build that can go on is no leftover: Make shows it with its size, to continue or delete.
            result += items.filter { InputScanner.isWorkFolderName($0.lastPathComponent) && CarryOn.read($0) == nil || InputScanner.isPartialFileName($0.lastPathComponent) }
        }
        return result
    }
}

extension FileManager {
    /// Bytes a folder (or file) takes, its contents included.
    func allocatedSizeOfItem(at url: URL) throws -> Int64 {
        var isFolder: ObjCBool = false
        guard fileExists(atPath: url.path, isDirectory: &isFolder) else { return 0 }
        guard isFolder.boolValue else { return Int64((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0) }
        var total: Int64 = 0
        for case let file as URL in enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) ?? FileManager.DirectoryEnumerator() {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
