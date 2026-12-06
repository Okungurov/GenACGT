import Foundation

/// Reference genomes GenACGT can download, from their official sources.
/// Each is a gzip FASTA; GenACGT unpacks it into the Reference Genome folder, and the
/// first run that needs it builds the .fai and aligner indexes.
public struct ReferenceDownload: Sendable, Identifiable, Hashable {
    public var id: String { fileName }
    public var title: String
    public var build: GenomeBuild
    /// The FASTA once unpacked: what the Reference Guardian finds.
    public var fileName: String
    public var url: URL
    public var source: String
    /// About, for the disk-space check and the sheet.
    public var downloadBytes: Int64
    public var diskBytes: Int64
    public var note: String

    /// How the source gives it: "gz", "plain" (the FASTA itself, 1000 Genomes' hs38DH), "tar:<the FASTA inside>" (the GDC's).
    public var packing: String?
    /// The unpacked FASTA's MD5, when known: a download that unpacks to another is refused.
    public var fastaMD5: String?
    /// GenACGT's mirror of it (gzip), tried before the source.
    public var mirror: URL?

    /// What the source sends, by `packing`, else by the address's extension.
    public var sourcePacking: String { packing ?? (url.pathExtension.lowercased() == "gz" ? "gz" : "plain") }

    /// How GenACGT's mirror packs it: a .tar.xz holding the FASTA (from version 2 of the record, 17% smaller), else gzip.
    public var mirrorPacking: String {
        guard let mirror, mirror.lastPathComponent.lowercased().hasSuffix(".tar.xz") else { return "gz" }
        return "tar:" + fileName
    }

    /// The entry with what the shipped list knows of its FASTA: the mirror and the MD5 (the catalog's own entries too).
    public var withMirror: ReferenceDownload {
        guard mirror == nil, let known = KnownReferences.entry(fileName: fileName) else { return self }
        var entry = self
        entry.fastaMD5 = entry.fastaMD5 ?? known.fastaMD5
        entry.mirror = known.mirrorFile.flatMap(KnownReferences.mirrorURL)
        return entry
    }
}

public enum ReferenceCatalog {
    public static let all: [ReferenceDownload] = [
        ReferenceDownload(
            title: "GRCh37 (hs37d5)", build: .grch37, fileName: "hs37d5.fa",
            url: URL(string: "https://ftp.1000genomes.ebi.ac.uk/vol1/ftp/technical/reference/phase2_reference_assembly_sequence/hs37d5.fa.gz")!,
            source: "1000 Genomes (EBI)", downloadBytes: 892_326_179, diskBytes: 3_200_000_000,
            note: "Fast builds for GEDmatch, 23andMe, and Ancestry exports. Chromosomes named 1, 2, … X, Y, MT."),
        ReferenceDownload(
            title: "hg19 (UCSC)", build: .grch37, fileName: "hg19.fa",
            url: URL(string: "https://hgdownload.soe.ucsc.edu/goldenPath/hg19/bigZips/hg19.fa.gz")!,
            source: "UCSC Genome Browser", downloadBytes: 948_731_419, diskBytes: 3_200_000_000,
            note: "GRCh37 with chr names (chr1, chrM). Only when a lab's BAM uses hg19."),
        ReferenceDownload(
            title: "GRCh38 (analysis set)", build: .grch38,
            fileName: "GCA_000001405.15_GRCh38_no_alt_analysis_set.fna",
            url: URL(string: "https://ftp.ncbi.nlm.nih.gov/genomes/all/GCA/000/001/405/GCA_000001405.15_GRCh38/seqs_for_alignment_pipelines.ucsc_ids/GCA_000001405.15_GRCh38_no_alt_analysis_set.fna.gz")!,
            source: "NCBI", downloadBytes: 872_949_833, diskBytes: 3_200_000_000,
            note: "GRCh38 without alt contigs, made for aligners. For labs that deliver GRCh38."),
        ReferenceDownload(
            title: "T2T-CHM13 v2.0", build: .t2t, fileName: "chm13v2.0.fa",
            url: URL(string: "https://s3-us-west-2.amazonaws.com/human-pangenomics/T2T/CHM13/assemblies/analysis_set/chm13v2.0.fa.gz")!,
            source: "T2T Consortium (Human Pangenome Reference)", downloadBytes: 981_185_361, diskBytes: 3_200_000_000,
            note: "The complete genome with HG002 Y. BAM-T2T for Y and MT haplogroups."),
    ]

    /// The genomes the window offers: GRCh38 (health reports and the main build) and T2T-CHM13 (the genealogy chain).
    /// GRCh37 and hg19 are not offered here; `ReferenceOffer` asks for one only when a lab's file is on that build.
    public static var main: [ReferenceDownload] { all.filter { suggested.contains($0.fileName) } }

    /// Every genome GenACGT can download: the catalog's, then each known reference with a source (hs38DH, UCSC hg38, the
    /// GDC's, T2T's Y-masked copies…), so Settings › References lists them all, ready to download, before a lab's file asks.
    public static var downloadable: [ReferenceDownload] {
        var seen = Set(all.map(\.fileName))
        return all + KnownReferences.shared.compactMap(\.download).filter { seen.insert($0.fileName).inserted }
    }

    /// What a person needs by default: GRCh38 for health reports and the main build, and T2T for the genealogy chain.
    /// GRCh37 and hg19 are downloaded only when a lab's BAM or CRAM is on that build (`ReferenceNeed`).
    public static let suggested: Set<String> = ["GCA_000001405.15_GRCh38_no_alt_analysis_set.fna", "chm13v2.0.fa"]

}
