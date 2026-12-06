import CryptoKit
import Foundation

/// A reference genome labs align to, told by its contigs (`BundledResources/references/known.json`): a BAM's or CRAM's
/// header lists every contig of the reference it was made on, so the same list is the same reference.
public struct KnownReference: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// GenomeBuild's raw value: "GRCh37", "GRCh38", "T2T-CHM13".
    public var build: String
    public var contigs: Int
    /// SHA-256 of the sorted lines "name<TAB>length\n" (`KnownReferences.signature`).
    public var signature: String
    /// The FASTA once unpacked.
    public var fileName: String
    public var source: String
    public var note: String
    /// Where it is downloaded from; none for a reference GenACGT can only name (the GDC's comes as a tar archive).
    public var url: URL?
    public var downloadBytes: Int64?
    /// How the source gives it: "gz" (the default), "plain" (the FASTA itself), or "tar:<the FASTA inside>".
    public var packing: String?
    /// The unpacked FASTA's MD5: every download, from the mirror or the source, is checked against it.
    public var fastaMD5: String?
    /// Its file in GenACGT's mirror (the Zenodo record), gzip: tried before the source.
    public var mirrorFile: String?
    /// The sequence MD5s (as @SQ M5) of the contigs that tell it from a reference with the same names and lengths: T2T-CHM13
    /// v2.0's chrY and chrM against its Y-masked copies.
    public var md5: [String: String]?

    public var genomeBuild: GenomeBuild? { GenomeBuild(rawValue: build) }

    /// The download GenACGT can make of it (gzip unpacked, a plain FASTA moved into place).
    public var download: ReferenceDownload? {
        guard let url, let build = genomeBuild else { return nil }
        var entry = ReferenceDownload(title: title, build: build, fileName: fileName, url: url, source: source,
                                      downloadBytes: downloadBytes ?? 0, diskBytes: 3_300_000_000, note: note)
        entry.packing = packing
        entry.fastaMD5 = fastaMD5
        entry.mirror = mirrorFile.flatMap(KnownReferences.mirrorURL)
        return entry
    }
}

public enum KnownReferences {
    struct File: Codable { var version: Int; var mirror: String?; var references: [KnownReference] }

    /// The list that ships with the app (its resources, else GENACGT_REFERENCES, else the source tree a test runs in).
    public static let shared: [KnownReference] = loadFile()?.references ?? []

    /// GenACGT's mirror of the references (the Zenodo record's files), while it holds RECORD it is not published: none.
    public static let mirror: URL? = loadFile()?.mirror.flatMap { $0.contains("RECORD") ? nil : URL(string: $0) }

    static func mirrorURL(_ file: String) -> URL? { mirror?.appending(path: file) }

    /// The entry GenACGT downloads under this FASTA name (ReferenceCatalog's own, for their mirror and MD5).
    public static func entry(fileName: String) -> KnownReference? { shared.first { $0.fileName == fileName } }

    static func loadFile() -> File? {
        var places: [URL] = []
        if let path = ProcessInfo.processInfo.environment["GENACGT_REFERENCES"] { places.append(URL(fileURLWithPath: path)) }
        if let resources = Bundle.main.resourceURL { places.append(resources.appending(path: "BundledResources/references/known.json")) }
        // The source tree (swift test), in debug builds only: a release would carry the path of the Mac it was built on.
        #if DEBUG
        places.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BundledResources/references/known.json"))
        #endif
        for place in places {
            if let data = try? Data(contentsOf: place), let file = try? JSONDecoder().decode(File.self, from: data) { return file }
        }
        return nil
    }

    /// The contigs' fingerprint: SHA-256 of the sorted lines "name<TAB>length\n".
    public static func signature(_ contigs: [Contig]) -> String {
        let text = contigs.map { "\($0.name)\t\($0.length)\n" }.sorted().joined()
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The known reference with exactly these contigs; of several with the same (T2T-CHM13 and its Y-masked copies), the one
    /// whose telling contigs' MD5s the header gives, else the first.
    public static func identify(_ contigs: [Contig], md5: [String: String] = [:], among known: [KnownReference] = shared) -> KnownReference? {
        guard !contigs.isEmpty else { return nil }
        let signature = signature(contigs)
        let same = known.filter { $0.signature == signature && $0.contigs == contigs.count }
        guard same.count > 1, !md5.isEmpty else { return same.first }
        return same.first { entry in (entry.md5 ?? [:]).allSatisfy { md5[$0.key] == nil || md5[$0.key] == $0.value } } ?? same.first
    }

    /// Whether two sets of contig MD5s disagree on a contig both give.
    public static func conflict(_ a: [String: String], _ b: [String: String]) -> Bool {
        a.contains { name, sum in b[name].map { $0 != sum } ?? false }
    }

    /// The contigs whose MD5 tells a reference from another with the same names and lengths, if `contigs` are such a one.
    public static func tellingContigs(_ contigs: [Contig], among known: [KnownReference] = shared) -> [String] {
        let signature = signature(contigs)
        return Array(Set(known.filter { $0.signature == signature }.flatMap { ($0.md5 ?? [:]).keys })).sorted()
    }

    /// UCSC's hg38 keeps the Y's pseudo-autosomal regions as sequence; every analysis set (NCBI's, 1000 Genomes', the
    /// GDC's) masks them with N. Their contigs have the same names and lengths, but a CRAM slice there decodes only with its
    /// own sequence. Among the analysis sets one holding another's contigs reads its files: checked by MD5 on 22 November
    /// 2026 (the GDC's 2,580 contigs shared with hs38DH have the same sequence; its 199 viral ones are its own).
    static let ownSequence: Set<String> = ["hg38"]

    /// Whether a FASTA with `reference`'s contigs can read a file made on `file`'s: every contig of the file there with its
    /// length, and not across UCSC's hg38 and an analysis set.
    public static func reads(file: [Contig], with reference: [Contig], fileMD5: [String: String] = [:], referenceMD5: [String: String] = [:],
                             among known: [KnownReference] = shared) -> Bool {
        var length: [String: Int] = [:]
        for contig in reference { length[contig.name] = contig.length }
        guard file.allSatisfy({ length[$0.name] == $0.length }), !conflict(fileMD5, referenceMD5) else { return false }
        let a = identify(file, among: known)?.id, b = identify(reference, among: known)?.id
        if a == b { return true }
        return !(a.map(ownSequence.contains) ?? false) && !(b.map(ownSequence.contains) ?? false)
    }
}

/// What a lab's BAM or CRAM needs to be read: the reference it was made on, as far as its header tells.
public struct ReferenceNeed: Sendable, Equatable {
    /// The known reference whose contigs it has, if any.
    public var known: KnownReference?
    public var build: GenomeBuild?
    public var naming: ContigNaming
    public var contigs: Int
    /// "ALT contigs", "decoys", "HLA contigs"…
    public var extras: [String]
    /// The FASTA the lab's header names (@SQ UR), by its file name.
    public var labFileName: String?

    public init(_ forensics: BAMForensics, among known: [KnownReference] = KnownReferences.shared) {
        self.known = KnownReferences.identify(forensics.contigs, md5: forensics.contigMD5, among: known)
        build = forensics.identity.build
        naming = forensics.identity.naming
        contigs = forensics.contigs.count
        extras = forensics.identity.extras
        labFileName = forensics.referencePath.map { URL(fileURLWithPath: $0.replacingOccurrences(of: "file://", with: "")).lastPathComponent }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "GRCh38 with ALT contigs, decoys, and HLA contigs, chromosomes named chr1…, 3,366 contigs".
    public var described: String {
        var text = build.map { $0.rawValue } ?? "a build GenACGT does not recognise"
        if !extras.isEmpty { text += " with " + extras.formatted(.list(type: .and)) }
        if naming == .ucsc { text += ", chromosomes named chr1…" } else if naming == .ensembl { text += ", chromosomes named 1…" }
        text += ", \(contigs.formatted()) contig\(contigs == 1 ? "" : "s")"
        return text
    }
}

/// A contig's MD5 as samtools writes it in @SQ M5: of its bases in capitals, without line breaks, read through the .fai.
public enum ContigMD5 {
    public static func of(_ names: [String], fasta: URL) -> [String: String] {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: fasta.path + ".fai"), encoding: .utf8),
              let handle = try? FileHandle(forReadingFrom: fasta) else { return [:] }
        defer { try? handle.close() }
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t")
            guard f.count >= 5, names.contains(String(f[0])), let length = Int(f[1]), let offset = UInt64(f[2]),
                  let bases = Int(f[3]), let width = Int(f[4]), bases > 0 else { continue }
            let bytes = (length / bases) * width + length % bases
            guard (try? handle.seek(toOffset: offset)) != nil, let data = try? handle.read(upToCount: bytes) else { continue }
            var md5 = Insecure.MD5()
            var chunk = [UInt8](); chunk.reserveCapacity(1 << 20)
            for byte in data where byte != 0x0A && byte != 0x0D {
                chunk.append(byte >= 0x61 && byte <= 0x7A ? byte - 32 : byte)
                if chunk.count == 1 << 20 { md5.update(data: chunk); chunk.removeAll(keepingCapacity: true) }
            }
            md5.update(data: chunk)
            result[String(f[0])] = md5.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return result
    }
}
