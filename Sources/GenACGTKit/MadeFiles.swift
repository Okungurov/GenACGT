import Foundation

/// Files GenACGT made that lie in a kit's folder with no record: a kit made before the records, a folder the person
/// moved by hand, a copy from another Mac. Told by name alone, the way GenACGT names what it makes:
/// [Lab]_[KitID]_[Assembly]_[Coverage] and a kind of file after it (PersonI_Nebula_NG00000001_GRCh38_35.2x.bam).
public struct MadeFile: Equatable, Sendable {
    public var stage: ArtifactStage
    public var assembly: String
    public var coverage: Double?
    /// The files that go with it (index, zip, the other mate).
    public var companions: [String]

    private static let exports = [".23andMe_v5.txt", ".GEDmatch.txt", ".GEDmatch.zip", ".panel.vcf", ".genome.vcf.gz", ".genome.g.vcf.gz"]

    /// What `name` is, or nil when it is not GenACGT's naming (a lab's file, a name with no build or no coverage).
    public static func classify(_ name: String) -> MadeFile? {
        let lower = name.lowercased()
        let kind: (ArtifactStage?, [String])
        if lower.hasSuffix(".bam") { kind = (nil, [name + ".bai"]) }
        else if lower.hasSuffix(".cram") { kind = (.cram, [name + ".crai"]) }
        else if lower.hasSuffix(".r1.fastq.gz") {
            kind = (.fastq, [String(name.dropLast("R1.fastq.gz".count)) + "R2.fastq.gz"])
        } else if let ext = exports.first(where: { lower.hasSuffix($0.lowercased()) }) {
            let tail = ext.hasSuffix(".vcf.gz") ? [name + ".tbi"] : ext.hasSuffix("GEDmatch.txt") ? [name + ".zip"] : []
            kind = (.export, tail)
        } else { return nil }
        // A FASTQ GenACGT made from a BAM or CRAM is named FASTQ where a build would stand (Dante_KIT0001_FASTQ_17.5x.R1):
        // after an install made again it was not found, and Build CRAM offered only the BAM (the M1, 26 November 2026).
        let fastqPart = kind.0 == .fastq && name.split(separator: "_").contains("FASTQ") ? "FASTQ" : nil
        guard let assembly = AssemblyPart.assembly(inFileName: name) ?? fastqPart, let coverage = coverage(inFileName: name) else { return nil }
        let stage: ArtifactStage
        if kind.0 == .fastq, assembly.hasSuffix("-hg") { stage = .fastqHG }
        else if let fixed = kind.0 { stage = fixed }
        else if assembly.hasSuffix(AssemblyPart.yAndMT) { stage = .yfull }
        else { stage = assembly.hasPrefix("T2T") ? .bamT2T : .bam37 }
        return MadeFile(stage: stage, assembly: assembly, coverage: coverage.value, companions: kind.1)
    }

    /// "35.2x" in the name: the coverage (nil value for "NAx", where it was not known); nil when the name has no coverage part.
    private static func coverage(inFileName name: String) -> (value: Double?, ())? {
        for part in name.split(separator: "_") {
            if let match = part.firstMatch(of: /^(\d+(?:\.\d+)?|NA)x(?:\.|$)/) { return (Double(match.1), ()) }
        }
        return nil
    }
}
