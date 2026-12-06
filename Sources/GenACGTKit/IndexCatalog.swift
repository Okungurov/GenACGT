import CryptoKit
import Foundation

/// Aligner indexes GenACGT can download where building one takes most of an hour (or, on a Mac with little memory,
/// longer). An index belongs to one FASTA, byte for byte, and to one aligner: an entry names the FASTA by its size and
/// MD5, and the archive by its size and SHA-256. The list ships with the app (`BundledResources/indexes/catalog.json`,
/// written by `tools/make_index_archives.sh` beside the archives it packs), so it always describes indexes the bundled
/// aligners read. A FASTA that is not in the list, or an archive that does not check, is indexed here as before.
public struct IndexCatalog: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        /// The FASTA as GenACGT downloads it: its name (a person's copy may be named otherwise), size, and MD5.
        public var fasta: String
        public var fastaBytes: Int64
        public var fastaMD5: String
        /// `AlignerEngine`'s raw value.
        public var engine: String
        /// The aligner that built it, as it names itself: "minibwa 0.7-r421".
        public var tool: String
        /// A .tar.xz holding the index files, each named index<suffix>: index.mbw, index.l2b.
        public var url: URL
        public var bytes: Int64
        public var sha256: String
        /// Every file of the index by its suffix (".mbw"), with its size.
        public var files: [String: Int64]

        public var id: String { fasta + "|" + engine }
        /// False while the address still holds RECORD (the Zenodo record is not published): its size and checksum are
        /// known and the same for any copy, but there is nothing to fetch yet.
        public var isPublished: Bool { !url.absoluteString.contains("/RECORD/") }
        public var alignerEngine: AlignerEngine? { AlignerEngine(rawValue: engine) }
        /// What the index takes beside the FASTA once unpacked.
        public var unpackedBytes: Int64 { files.values.reduce(0, +) }

        public init(fasta: String, fastaBytes: Int64, fastaMD5: String, engine: String, tool: String, url: URL, bytes: Int64,
                    sha256: String, files: [String: Int64]) {
            self.fasta = fasta
            self.fastaBytes = fastaBytes
            self.fastaMD5 = fastaMD5
            self.engine = engine
            self.tool = tool
            self.url = url
            self.bytes = bytes
            self.sha256 = sha256
            self.files = files
        }
    }

    public var indexes: [Entry]

    public init(indexes: [Entry] = []) { self.indexes = indexes }

    /// The bundled list; empty when the app ships none. An entry whose address still holds RECORD (the Zenodo record not
    /// published yet) is left out: its index is built here. `published: false` keeps them (the archives' own check).
    public static func load(from file: URL?, published: Bool = true) -> IndexCatalog {
        guard let file, let data = try? Data(contentsOf: file), var catalog = try? JSONDecoder().decode(IndexCatalog.self, from: data) else {
            return IndexCatalog()
        }
        if published { catalog.indexes.removeAll { $0.url.absoluteString.contains("/RECORD/") } }
        return catalog
    }

    /// The index to offer for a FASTA: the same size, for that aligner. Whether it is the same FASTA is settled by its
    /// MD5 before anything is fetched (`IndexInstaller.matches`); reading 3 GB for a menu would be too much.
    public func entry(forFastaOfSize size: Int64, engine: AlignerEngine) -> Entry? {
        indexes.first { $0.fastaBytes == size && $0.engine == engine.rawValue }
    }
}

public enum IndexInstallError: LocalizedError, Equatable {
    case otherFasta(String)
    case damaged(String)
    case unpack(String)
    case incomplete(String)
    case noRoom(needs: Int64, free: Int64)

    public var errorDescription: String? {
        switch self {
        case .otherFasta(let name):
            "\(name) is not the same file as the one this index was built from (its MD5 differs), so the index would not fit. Build the index here instead."
        case .damaged(let name):
            "\(name) did not arrive whole (its SHA-256 differs). Try again, or build the index here."
        case .unpack(let why):
            "The index could not be unpacked: \(why)"
        case .incomplete(let what):
            "The archive does not hold the index it should (\(what)). Build the index here instead."
        case .noRoom(let needs, let free):
            "The index needs \(needs.formatted(.byteCount(style: .file))) in the Reference Genome folder; \(free.formatted(.byteCount(style: .file))) is free."
        }
    }
}

/// Checks a downloaded index and puts it beside its FASTA. Nothing lands there until every check has passed.
public enum IndexInstaller {
    /// The hidden work folder beside the FASTA starts with this; one a crash left is swept at launch and by Clear Cache.
    public static let workPrefix = ".genacgt-index-"
    /// Whether this is the FASTA the index was built from.
    public static func matches(_ fasta: URL, _ entry: IndexCatalog.Entry, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Bool {
        guard InputScanner.size(fasta) == entry.fastaBytes else { return false }
        return try await Checksum.md5(of: fasta, progress: progress) == entry.fastaMD5.lowercased()
    }

    /// SHA-256 in lowercase hex, read in 8 MB chunks. Cancellable.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Checks the archive's SHA-256, unpacks it into a hidden folder beside the FASTA (the same disk, so the files then
    /// move in an instant), checks every file's size, and moves them to <fasta><suffix>. The work folder always goes.
    public static func install(archive: URL, entry: IndexCatalog.Entry, beside fasta: URL) throws {
        guard InputScanner.size(archive) == entry.bytes, try sha256(of: archive) == entry.sha256.lowercased() else {
            throw IndexInstallError.damaged(entry.url.lastPathComponent)
        }
        let fm = FileManager.default
        let work = fasta.deletingLastPathComponent().appending(path: workPrefix + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // On every core (`XZArchive`): /usr/bin/tar -xJf took about 4 minutes for GRCh38's minibwa index on an M1 Pro.
        do { try XZArchive.extract(archive, into: work) } catch {
            throw IndexInstallError.unpack(error.localizedDescription)
        }
        for (suffix, size) in entry.files.sorted(by: { $0.key < $1.key }) {
            guard InputScanner.size(work.appending(path: "index" + suffix)) == size else { throw IndexInstallError.incomplete("index" + suffix) }
        }
        for suffix in entry.files.keys {
            let target = URL(fileURLWithPath: fasta.path + suffix)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: work.appending(path: "index" + suffix), to: target)
        }
    }
}
