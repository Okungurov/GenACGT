import Darwin
import Foundation

/// A whole-genome build cut off (a crash, a restart, a quit, a full disk) goes on from what it has aligned (23 December 2026).
/// The aligning is most of a build's time, and what it leaves is whole after each unit: a FASTQ lane, or a part of a lab BAM
/// streamed into its own aligner, lies in its bins (`SortBins`). After each unit its files go to the disk for good and the
/// record in the work folder names them with their sizes. Asked to go on, the build is planned as the first time, the units done
/// are left out, and in a CRAM build the bins already packed and read back are kept too. Never by itself: the person says so.
public struct CarryOn: Codable, Sendable, Equatable {
    public static let fileName = "carry-on.json"
    /// Another number: a record this version can't go on from.
    static let currentFormat = 1

    /// What the app needs to ask for the same build again (as `noteWaitingBuild` writes it).
    public struct Words: Codable, Sendable, Equatable {
        public var session: UUID
        public var target: String
        public var input: String
        public var engine: String
        public var format: String
        public init(session: UUID, target: String, input: String, engine: String, format: String) {
            (self.session, self.target, self.input, self.engine, self.format) = (session, target, input, engine, format)
        }
    }

    /// A file as it was when the build started.
    public struct Stamp: Codable, Sendable, Equatable {
        public var path: String
        public var size: Int64
        /// Seconds since 1970, whole: a copy to another file system keeps no more.
        public var date: Int
        init(_ url: URL) {
            path = url.path
            let now = FileStamp(url)
            (size, date) = (now?.size ?? -1, now?.seconds ?? 0)
        }
        var isAsItWas: Bool { Stamp(URL(fileURLWithPath: path)) == self }
        var name: String { (path as NSString).lastPathComponent }
    }

    /// What has to be the same for the rest of the build to fit what is done.
    public struct Same: Codable, Sendable, Equatable {
        public var sources: [Stamp]
        public var reference: Stamp
        public var sourceReference: Stamp?
        public var engine: String
        public var assembly: String
        public var stage: String
        public var marksDuplicates: Bool
        public var cram: Bool
        /// The read groups' own words (the kit's ID, the sequencer, the lab's fields): written into every record aligned.
        public var readGroup: String
        /// The programs by their sizes: another version of the aligner between two units would mix two aligners in one file.
        public var tools: [String: Int64]

        init(_ request: Pipelines.AlignRequest, tools set: ToolSet) {
            switch request.source {
            case .fastq(let lanes): sources = lanes.flatMap(\.input.files).map(Stamp.init)
            case .bam(let url, _): sources = [Stamp(url)]
            }
            reference = Stamp(request.reference.fasta)
            sourceReference = request.sourceReference.map(Stamp.init)
            (engine, assembly, stage) = (request.engine.rawValue, request.assembly, request.stage.rawValue)
            (marksDuplicates, cram) = (request.markDuplicates, request.writesCRAMAlone(set))
            readGroup = ([request.kit.kitID, request.sourcePlatform] + request.readGroupFields).joined(separator: "\t")
            tools = Self.sizes(set, engine: request.engine)
        }

        private static func sizes(_ set: ToolSet, engine: AlignerEngine) -> [String: Int64] {
            var sizes: [String: Int64] = [:]
            for tool in [set.samtools, engine == .minibwa ? set.mapper : set.mem4, set.bins].compactMap({ $0 }) {
                sizes[tool.lastPathComponent] = InputScanner.size(tool)
            }
            return sizes
        }

        /// Why what is done does not fit the build asked for now; nil when it does.
        public func difference(from now: Same) -> String? {
            if sources != now.sources { return "the source files are not the ones it began with" }
            if reference != now.reference || sourceReference != now.sourceReference { return "the reference genome is not the one it began with" }
            if engine != now.engine { return "it was aligned with another aligner" }
            if (assembly, stage) != (now.assembly, now.stage) || (marksDuplicates, cram) != (now.marksDuplicates, now.cram) { return "it was started with other settings" }
            if readGroup != now.readGroup { return "the kit’s ID, sequencer, or lab facts changed since" }
            if tools != now.tools { return "GenACGT’s tools were updated since" }
            return nil
        }

        /// Why the build can't go on, as far as its files and GenACGT's tools say, asked without planning it (a row in the
        /// window); nil when it can.
        public func changed(tools set: ToolSet) -> String? {
            if let changedFile { return "\(changedFile) has changed or is not there" }
            guard let engine = AlignerEngine(rawValue: engine), tools == Self.sizes(set, engine: engine) else { return "GenACGT’s tools were updated since" }
            return nil
        }

        /// The first of its files that is not as it was.
        public var changedFile: String? { (sources + [reference] + (sourceReference.map { [$0] } ?? [])).first { !$0.isAsItWas }?.name }
    }

    /// An aligned unit: its files by their path in the work folder, with their sizes.
    public struct Unit: Codable, Sendable, Equatable {
        public var index: Int
        public var files: [String: Int64]
    }

    public var format = CarryOn.currentFormat
    public var words: Words
    public var same: Same
    /// How many units the build has: its lanes, or its parts.
    public var units: Int
    /// The parts' edges on the pair key (`Pipelines.unpackEdges`); nil when the units are lanes, or the one pipe.
    public var edges: [Int]?
    public var bins: Int
    public var halo: Int
    public var done: [Unit] = []
    public var started: Date
    public var updated: Date

    /// The record in a run's work folder, when a build can go on from it.
    public static func read(_ work: URL) -> CarryOn? {
        guard let data = try? Data(contentsOf: work.appending(path: fileName)), let record = try? JSONDecoder().decode(CarryOn.self, from: data),
              record.format == currentFormat, !record.done.isEmpty else { return nil }
        return record
    }

    /// A build that goes on: its work folder and its record.
    public struct Cut: Sendable, Equatable {
        public var folder: URL
        public var record: CarryOn
        public init(folder: URL, record: CarryOn) { (self.folder, self.record) = (folder, record) }
    }

    // MARK: What is there

    /// A bin at the resume: made already (its piece of the CRAM is packed, was read back, and its bin went after), or still to do.
    struct Bin: Equatable {
        var k: Int
        var bins: [String]
        var context: [String]
        var size: Int64
        var isPacked: Bool
    }

    /// The bins of the units done, in the genome's order. Throws when a file is missing with nothing in its place.
    func binsLeft(in work: URL) throws -> [Bin] {
        var records: [Int: [String]] = [:], contexts: [Int: [String]] = [:], sizes: [String: Int64] = [:]
        for unit in done {
            for (path, size) in unit.files {
                guard let k = Self.bin(of: path) else { continue }
                if path.hasSuffix(".bin") { records[k, default: []].append(path) } else { contexts[k, default: []].append(path) }
                sizes[path] = size
            }
        }
        let files = SortBins.Files(work: work)
        return try records.keys.sorted().map { k in
            let own = Self.byUnit(records[k] ?? []), around = Self.byUnit(contexts[k] ?? [])
            let whole = (own + around).allSatisfy { InputScanner.size(work.appending(path: $0)) == sizes[$0] && FileManager.default.fileExists(atPath: work.appending(path: $0).path) }
            // A bin goes only after its piece was read back and held its records (`sums --expect --remove`).
            if !whole {
                guard same.cram, Pipelines.recordCount(files.sums(k)) != nil, InputScanner.size(files.cramPiece(k)) > 0 else {
                    throw PipelineError.message("What this build had aligned is not whole any more (\(own.first ?? "a bin") is missing or cut short): it has to start over.")
                }
            }
            return Bin(k: k, bins: own, context: around, size: (own + around).reduce(0) { $0 + (sizes[$1] ?? 0) }, isPacked: !whole)
        }
    }

    /// "bins/u3_0017.bin" is bin 17; nil for a file that is no bin's.
    static func bin(of path: String) -> Int? {
        guard let match = path.wholeMatch(of: /bins\/u[0-9]+_([0-9]+)\.(bin|ctx)/) else { return nil }
        return Int(match.1)
    }

    /// The units in their order, u10 after u9.
    private static func byUnit(_ paths: [String]) -> [String] { paths.sorted { $0.compare($1, options: .numeric) == .orderedAscending } }

    /// Leaves in the work folder what the build goes on from and removes the rest (a unit cut off in the middle, the sorts' and
    /// markdup's own files, pipes), then looks whether everything the record names is there. Returns the bytes freed.
    @discardableResult
    func tidy(_ work: URL) throws -> Int64 {
        let fm = FileManager.default
        var keep: Set<String> = [Self.fileName, "header.txt"]
        for unit in done { keep.formUnion(unit.files.keys) }
        var freed: Int64 = 0
        func sweep(_ folder: URL, _ prefix: String) {
            for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                let name = prefix + item.lastPathComponent
                if name == "bins", (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { sweep(item, "bins/"); continue }
                if keep.contains(name) || name.wholeMatch(of: /bins\/p[0-9]+\.(cram|sums)/) != nil { continue }
                freed += InputScanner.size(item)
                try? fm.removeItem(at: item)
            }
        }
        sweep(work, "")
        for unit in done {
            for (path, size) in unit.files where Self.bin(of: path) == nil {
                guard InputScanner.size(work.appending(path: path)) == size, fm.fileExists(atPath: work.appending(path: path).path) else {
                    throw PipelineError.message("What this build had aligned is not whole any more (\(path) is missing or cut short): it has to start over.")
                }
            }
        }
        _ = try binsLeft(in: work)
        return freed
    }
}

/// The record of one build as it goes (`CarryOn`): written after each unit, read by the clean-up at the end.
final class CarryOnJournal: @unchecked Sendable {
    let work: URL
    private let lock = NSLock()
    private var record: CarryOn
    private var dropped = false

    init(work: URL, record: CarryOn) { (self.work, self.record) = (work, record) }

    var current: CarryOn { lock.withLock { record } }
    /// Whether the build could go on from here if it stopped now.
    var holdsWork: Bool { lock.withLock { !dropped && !record.done.isEmpty } }

    /// A unit is aligned: its files go to the disk for good, then the record names them.
    func finished(unit: Int, extra: [URL] = []) throws {
        let fm = FileManager.default
        let bins = work.appending(path: "bins", directoryHint: .isDirectory)
        let prefix = "u\(unit)_"
        let own = ((try? fm.contentsOfDirectory(atPath: bins.path)) ?? []).filter { $0.hasPrefix(prefix) || $0 == "hdr\(unit).bam" }.map { "bins/" + $0 }
        guard own.contains("bins/hdr\(unit).bam") else { throw PipelineError.message("The aligned reads' bins are missing.") }
        var files: [String: Int64] = [:]
        for path in own + extra.filter({ fm.fileExists(atPath: $0.path) }).map(\.lastPathComponent) {
            let url = work.appending(path: path)
            Self.flush(url)
            files[path] = InputScanner.size(url)
        }
        try lock.withLock {
            guard !dropped else { return }
            record.done.removeAll { $0.index == unit }
            record.done.append(CarryOn.Unit(index: unit, files: files))
            record.updated = .now
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let file = work.appending(path: CarryOn.fileName), next = work.appending(path: CarryOn.fileName + ".new")
            try encoder.encode(record).write(to: next)
            // Everything written before this goes out of the drive's own memory with it.
            Self.flush(next, whole: true)
            guard rename(next.path, file.path) == 0 else { throw PipelineError.message("Could not write \(CarryOn.fileName) (errno \(errno)).") }
            Self.flush(work, whole: true)
        }
    }

    /// Nothing to go on from any more: the bins are being used up (a BAM build's last step), or are not whole.
    func drop() {
        lock.withLock {
            dropped = true
            try? FileManager.default.removeItem(at: work.appending(path: CarryOn.fileName))
        }
    }

    private static func flush(_ url: URL, whole: Bool = false) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        if !whole || fcntl(fd, F_FULLFSYNC) != 0 { fsync(fd) }
        close(fd)
    }
}
