import Foundation

/// Whether a CRAM can be read with no FASTA of its own. A CRAM made with its reference embedded (`embed_ref=1`, what GenACGT
/// writes when it archives a BAM) carries the sequence it needs; a CRAM without one needs the FASTA it was made on, and
/// samtools fails to decode its SEQ without it (it would fetch the reference from the network if allowed, so it is not allowed).
public enum CRAMEmbedding {
    /// True when samtools decodes the first reads with no FASTA from the Reference Genome folder or elsewhere. Reads only the
    /// first few records. A CRAM whose header names a FASTA that is on this Mac and matches it decodes too: then no download is needed.
    public static func decodesWithoutFASTA(_ cram: URL, samtools: URL, environment: [String: String]) -> Bool {
        guard cram.isCRAM else { return false }
        var env = environment
        // htslib would otherwise look in its cache and fetch from the EBI: a FASTA that is not here must not be fetched.
        env["REF_PATH"] = "/nonexistent/%s"
        let out = ForensicsReader.output(samtools, ["view", cram.path], environment: env, limit: 1 << 20, lines: 5, failureAnswers: true)
        // A SAM line is tab-separated; a decode that failed prints nothing on stdout (its message is on stderr).
        return out.text.contains("\t")
    }
}
