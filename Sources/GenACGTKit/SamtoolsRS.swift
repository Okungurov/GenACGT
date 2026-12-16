import Foundation

/// samtools-rs (https://github.com/gecube/samtools-rs, MIT), experimental and off by default: a Rust port of samtools and
/// bcftools 1.25 whose output, on the commands and arguments it covers, is theirs byte for byte (checked against them by
/// https://github.com/gecube/hts-conformance). Turned on, each piece of the whole-genome gVCF runs as one process of its own,
/// `bcftools mpileup-call <mpileup's arguments> -- <call's arguments>`, in place of `bcftools mpileup | bcftools call`: the
/// same file, with less CPU. It reads a BAM or a CRAM (with the export's reference), and every other call stays with
/// samtools and bcftools. How it is bundled and checked: docs/TOOLS.md.
public enum SamtoolsRS {
    /// BundledResources/samtools-rs/bin holds its `samtools` and `bcftools`: one program that acts as the name it is run by,
    /// in a folder of its own, so it is never taken for the stock tools of the same names (`BinaryCatalog.scan` skips it).
    public static let folderName = "samtools-rs"
    /// The switch in Settings › Tools: off unless the person turns it on.
    public static let key = "experimental.samtoolsRS"
    /// GENACGT_SAMTOOLS_RS=1 turns it on and 0 off, whatever the switch says: for tests and the checks in docs/TOOLS.md.
    public static let overrideKey = "GENACGT_SAMTOOLS_RS"
    /// Its accelerations (NEON BAQ; a position where every base is the reference's goes straight into the gVCF's block). The
    /// output is the same with them and without: its release runs the mpileup and call checks both ways.
    public static let accelerations = ["SAMTOOLS_RS_ACCEL": "all"]

    public static func isOn(defaults: UserDefaults = .standard,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let value = environment[overrideKey], !value.isEmpty { return value != "0" }
        return defaults.bool(forKey: key)
    }

    /// Its bcftools in a BundledResources folder, or nil when that copy of GenACGT carries none.
    public static func bcftools(in folder: URL) -> URL? {
        let tool = folder.appending(path: "\(folderName)/bin/bcftools")
        return FileManager.default.isExecutableFile(atPath: tool.path) ? tool : nil
    }

    /// What makes the pieces of a whole-genome `genome` of `input`: samtools-rs' bcftools (the gVCF of a BAM or a CRAM, when
    /// turned on), or nil for the stock bcftools; and what the run's log says of it (nothing while it is off).
    static func gvcfTool(_ genome: Pipelines.ExportOutput, tools: ToolSet, input: URL) -> (tool: URL?, note: String?) {
        guard tools.useSamtoolsRS, genome == .genomeGVCF else { return (nil, nil) }
        guard let tool = tools.samtoolsRS else {
            return (nil, "samtools-rs is turned on, but this copy of GenACGT does not carry it (BundledResources/\(folderName)): bcftools makes the gVCF")
        }
        guard ["bam", "cram"].contains(input.pathExtension.lowercased()) else {
            return (nil, "samtools-rs is turned on, but it reads only a BAM or a CRAM: bcftools makes the gVCF of \(input.lastPathComponent)")
        }
        return (tool, "samtools-rs (experimental) makes the gVCF's pieces: bcftools mpileup-call, one process a piece")
    }
}

extension Pipelines {
    /// One piece of the whole genome, as the validation against GIAB's HG002 calls it (docs/VALIDATION.md): mpileup -q 20
    /// -Q 20 | call -m, variants only or (gVCF) every base read. With samtools-rs' bcftools (`SamtoolsRS.gvcfTool`), one
    /// process with the same arguments, mpileup's and call's either side of `--`: the same file.
    static func genomePiece(_ genome: ExportOutput, region: String, reference: URL, groups: URL, input: URL, ploidy: URL,
                            samples: URL, piece: URL, tools: ToolSet, samtoolsRS: URL? = nil) -> CommandChain {
        let mpileup = ["-f", reference.path, "-r", region, "-G", groups.path,
                       "-q", "20", "-Q", "20", "-d", "500", "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input.path]
        let call = ["-m"] + genome.callArguments + ["--ploidy-file", ploidy.path, "-S", samples.path, "-Oz", "-o", piece.path]
        if let samtoolsRS {
            return CommandChain([ToolCommand(samtoolsRS, ["mpileup-call"] + mpileup + ["--"] + call, environment: SamtoolsRS.accelerations)])
        }
        return CommandChain([ToolCommand(tools.bcftools, ["mpileup"] + mpileup), ToolCommand(tools.bcftools, ["call"] + call)])
    }
}
