import Foundation

/// bwa-mem4 (IPNP-BIPN, MIT; Rust), with GenACGT's changes: bwa mem's own records, byte for byte, 2.5 to 3 times sooner. It is the
/// program behind `AlignerEngine.bwaMem`; bwa itself (GPL) is no longer carried (25 December 2026).
public enum BWAMem4 {
    public static let toolName = "bwa-mem4"

    /// Its index beside the FASTA: bwa-mem2's format. `.amb`, `.ann` and `.pac` are the files bwa's own index has.
    public static let indexSuffixes = [".bwt.2bit.64", ".pac", ".ann", ".amb"]

    /// What may lie beside the index and goes with it: the suffix array bwa-mem4 lays out by itself at its first run (2.3 GB), the
    /// `.0123` that `bwa-mem4 index` writes and nothing reads, and bwa's own two files from before 25 December 2026 (4.7 GB).
    public static let sideSuffixes = [".bwa4tsa16", ".0123", ".bwt", ".sa"]

    /// Whether its index is built on this Mac: only of a small genome. A human one takes far more memory than most Macs
    /// have, so GenACGT made those once and they are downloaded (`IndexCatalog`).
    public static func indexesHere(_ fasta: URL) -> Bool { InputScanner.size(fasta) < 500_000_000 }

    public static func hasIndex(_ fasta: URL) -> Bool {
        indexSuffixes.allSatisfy { FileManager.default.fileExists(atPath: fasta.path + $0) }
    }

    /// The option of GenACGT's bwa-mem4 that writes uncompressed BAM with the mates fixed: `mem … | samtools fixmate -m -u - -` in one
    /// process, as `--rs-fixmate` of samtools-rs' minibwa.
    static let fixmateOption = "--fixmate-bam"

    /// Whether an aligner's command writes its mates fixed, so that no `samtools fixmate` follows it.
    static func fixesMates(_ command: ToolCommand?) -> Bool {
        guard let command else { return false }
        return command.arguments.contains("--rs-fixmate") || command.arguments.contains(fixmateOption)
    }
}
