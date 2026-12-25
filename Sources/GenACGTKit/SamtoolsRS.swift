import Foundation

/// samtools-rs (George Gaál, https://github.com/gecube/samtools-rs, MIT): samtools and bcftools 1.25 and minibwa r429 written in
/// Rust, with the same output. It runs GenACGT's commands in place of the C programs unless the person turns it off; the few it
/// lacks go to the C programs (`runnable`). How it is built, bundled and checked: docs/TOOLS.md.
public enum SamtoolsRS {
    public static let folderName = "samtools-rs"

    /// The port as one copy of GenACGT carries it. Its programs bear the stock ones' names, so they live in a folder of their
    /// own, BundledResources/samtools-rs/bin, which `BinaryCatalog.scan` leaves out.
    public struct Port: Sendable, Equatable {
        public let samtools: URL
        public let bcftools: URL
        /// nil in a copy bundled without it.
        public let minibwa: URL?

        /// What `resources` (BundledResources) carries; nil when samtools or bcftools is not there to run.
        public init?(in resources: URL) {
            let programs = ["samtools", "bcftools", "minibwa"].map { name -> URL? in
                let program = resources.appending(path: "\(folderName)/bin/\(name)")
                return FileManager.default.isExecutableFile(atPath: program.path) ? program : nil
            }
            guard let samtools = programs[0], let bcftools = programs[1] else { return nil }
            self.samtools = samtools
            self.bcftools = bcftools
            minibwa = programs[2]
        }

        public var programs: [URL] { [samtools, bcftools] + [minibwa].compactMap { $0 } }

        /// The port as one line in a list of tools: samtools for its version, the size of all its programs.
        public var line: BundledTool {
            let sizes = programs.map { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
            return BundledTool(url: samtools, kind: .program, size: Int64(sizes.reduce(0, +)), isExecutable: true)
        }
    }

    /// Developer › Bundled Tools' switch for samtools and bcftools, on until the person turns it off (their decision of 19 December
    /// 2026: 39 of 39 commands and whole builds with the same output, 23-24% faster on the M5 and the M1).
    public static let key = "experimental.samtoolsRS"
    /// Settles it for tests and checks, whatever the switch says: 0 is off, anything else on.
    public static let overrideKey = "GENACGT_SAMTOOLS_RS"
    /// The port's faster ways (NEON and threads), which leave its output as it is. Without them it is hardly faster than the C.
    public static let accelerations = ["SAMTOOLS_RS_ACCEL": "all"]

    public static func isOn(defaults: UserDefaults = .standard,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        switched(key, override: overrideKey, defaults, environment)
    }

    private static func switched(_ key: String, override: String, _ defaults: UserDefaults, _ environment: [String: String]) -> Bool {
        switch environment[override] {
        case nil, "": defaults.object(forKey: key) as? Bool ?? true
        case let value: value != "0"
        }
    }

    /// The second switch (17 December 2026, the person's wish: the port's minibwa tried on real kits): `minibwa map` from
    /// samtools-rs (a port of minibwa r429, the same SAM byte for byte) in place of minibwa's own. The port builds
    /// the index either way (`IndexTime`). On unless turned off; GENACGT_MINIBWA_RS=1 or 0 overrides it.
    public static let minibwaKey = "experimental.minibwaRS"
    public static let minibwaOverrideKey = "GENACGT_MINIBWA_RS"

    public static func minibwaIsOn(defaults: UserDefaults = .standard,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        switched(minibwaKey, override: minibwaOverrideKey, defaults, environment)
    }

    /// The tools' environment with the port's accelerations when it runs the commands.
    public static func environment(_ base: [String: String], port: Port?) -> [String: String] {
        port == nil ? base : base.merging(accelerations) { _, new in new }
    }

    /// The commands samtools-rs does not have (each answers "unrecognized command"; 0.1.8 lacked `bcftools consensus` too, and
    /// the mtDNA haplogroup failed on it; 0.2.0 has it, checked 21 December 2026): they run on the stock tool.
    static let missing: [String: Set<String>] = [
        "bcftools": ["annotate", "head", "isec", "merge", "norm", "plugin", "reheader", "cnv", "csq", "gtcheck",
                     "roh", "stats"],
        "samtools": ["stats", "depth", "dict", "split", "consensus"],
    ]

    /// Options of a command it has that it refuses ("option not supported by this port"): none that GenACGT passes since 0.2.2
    /// (0.1.8 refused `view -M -L`, the mixed sample's Y reads; 0.2.0 `cat -r`, a contig cut from a CRAM without decoding it).
    static let missingOptions: [String: [String: Set<String>]] = [:]

    /// Commands it has for a BAM only (0.2.3: "CRAM input is not supported by this port"). The kit card could not be written
    /// into a CRAM from 19 December 2026, when every command went to the port, until the self-test said so on the 23rd.
    static let bamOnly: [String: Set<String>] = ["samtools": ["reheader", "merge"]]

    /// The program a command really runs: the stock samtools or bcftools (BundledResources/bin, beside the port's folder) when
    /// `tool` is the port's and it lacks the command, one of its options, or the command for a CRAM, else `tool` itself.
    public static func runnable(_ tool: URL, _ arguments: [String]) -> URL {
        let name = tool.lastPathComponent
        guard let command = arguments.first,
              missing[name]?.contains(command) == true
                || !(missingOptions[name]?[command] ?? []).isDisjoint(with: arguments.dropFirst())
                || (bamOnly[name]?.contains(command) == true && arguments.dropFirst().contains { $0.lowercased().hasSuffix(".cram") }),
              tool.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == folderName else { return tool }
        let stock = tool.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "bin").appending(path: name)
        return FileManager.default.isExecutableFile(atPath: stock.path) ? stock : tool
    }

    /// Its samtools when it writes a second output from markdup (`markdup --rs-also-output`, 0.1.7 and later, said by its
    /// `--version`'s Extensions line): the BAM and its CRAM in one pass (19 December 2026). Asked once per tool.
    public static func alsoOutputSamtools(_ port: Port?) -> URL? {
        guard let port, AlsoOutput.shared.supports(port.samtools) else { return nil }
        return port.samtools
    }

    /// The aligner's command with fixmate inside it, when it is samtools-rs' minibwa that can (0.1.8, `--rs-fixmate`, said by
    /// `minibwa version`'s Extensions line; 20 December 2026, George's item 2): minibwa, `fixmate -m` and the BAM writing in one
    /// process, the same records as `minibwa map | samtools fixmate -m -u - -`. nil: keep the chain.
    public static func fusingFixmate(_ aligner: ToolCommand) -> ToolCommand? {
        fusingFixmate(aligner, settings: MinibwaSettings.here)
    }

    /// With this Mac's settings (`MinibwaSettings`: a GPU mode, less memory); GENACGT_MINIBWA_ACCEL takes their place.
    static func fusingFixmate(_ aligner: ToolCommand, settings: MinibwaSettings) -> ToolCommand? {
        guard aligner.arguments.first == "map", aligner.executable.deletingLastPathComponent().lastPathComponent == "bin",
              aligner.executable.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == folderName,
              AlsoOutput.shared.fuses(aligner.executable) else { return nil }
        var fused = aligner
        let forced = minibwaAcceleration()
        fused.arguments = ["map", "--rs-fixmate", "--rs-output-fmt", "bam,level=0"] + (forced == nil ? settings.arguments : [])
            + aligner.arguments.dropFirst()
        if let accel = forced ?? settings.acceleration { fused.environment["SAMTOOLS_RS_ACCEL"] = accel }
        return fused
    }

    /// A command line as it starts: minibwa's GPU mode stays only when the memory it asks for is free now, else this part runs
    /// with the mode that takes less, or on the CPU (`MinibwaSettings.fitting`); the records are the same, and `note` says which in
    /// the run's log. Asked as each part starts, not when the run is planned: the parts still waiting in collate and other apps
    /// take memory and give it back during a build. A mode forced by GENACGT_MINIBWA_ACCEL stays.
    static func fitting(_ chain: CommandChain, memory: @autoclosure () -> MemorySnapshot?,
                        forced: Bool = minibwaAcceleration() != nil) -> (chain: CommandChain, note: String?) {
        guard !forced, let i = chain.commands.firstIndex(where: { $0.arguments.contains("--rs-fixmate") }),
              let mode = chain.commands[i].environment["SAMTOOLS_RS_ACCEL"], mode.hasPrefix("gpu") else { return (chain, nil) }
        let now = memory(), fits = MinibwaSettings.fitting(mode, memory: now)
        var chain = chain
        chain.commands[i].environment["SAMTOOLS_RS_ACCEL"] = fits
        // The settings' own, chosen for a GPU mode.
        if fits == nil { chain.commands[i].arguments.removeAll { $0.hasPrefix("--mem=") || $0.hasPrefix("--inflight=") } }
        let free = now.map { "\(StepGauge.gigabytes($0.unused)) of memory free" } ?? "free memory unknown"
        return (chain, "minibwa: \(fits ?? "the CPU")\(fits == mode ? "" : " in place of \(mode)"), \(free).")
    }

    /// GENACGT_MINIBWA_ACCEL (tests only, 21 December 2026, plan A5): the port's minibwa with its GPU modes, which `all`
    /// leaves out (0.1.9: `gpu-extd2`, `gpu-rescue`, `gpu`; the same SAM). Set, it is minibwa's SAMTOOLS_RS_ACCEL alone.
    public static func minibwaAcceleration(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        guard let value = environment["GENACGT_MINIBWA_ACCEL"], !value.isEmpty else { return nil }
        return value
    }

    private final class AlsoOutput: @unchecked Sendable {
        static let shared = AlsoOutput()
        private let lock = NSLock()
        private var known: [String: Bool] = [:]
        private var fusing: [String: Bool] = [:]
        func fuses(_ minibwa: URL) -> Bool {
            if let answer = lock.withLock({ fusing[minibwa.path] }) { return answer }
            let text = ForensicsReader.output(minibwa, ["version"], environment: [:], limit: 1 << 16).text
            let answer = text.contains("rs-fixmate")
            lock.withLock { fusing[minibwa.path] = answer }
            return answer
        }
        func supports(_ tool: URL) -> Bool {
            if let answer = lock.withLock({ known[tool.path] }) { return answer }
            let text = ForensicsReader.output(tool, ["--version"], environment: [:], limit: 1 << 16).text
            // "Extensions: markdup --rs-also-output" (0.1.7), "Extensions: markdup sort --rs-also-output" (0.1.8 on): the
            // line names the commands, then the option (21 December 2026: 0.1.8's line was read as no, so no CRAM was written).
            let line = text.split(separator: "\n").first { $0.hasPrefix("Extensions:") } ?? ""
            let answer = line.contains("--rs-also-output") && line.split(separator: " ").contains("markdup")
            lock.withLock { known[tool.path] = answer }
            return answer
        }
    }
}

extension Pipelines {
    /// One region of the genome read and called, with the settings checked on GIAB's HG002 (docs/VALIDATION.md): bases and
    /// reads of quality 20 and up, at most 500 deep; the VCF keeps the variants, the gVCF every base read. While samtools-rs
    /// runs the commands, a gVCF's region is one process of it, `mpileup-call`, which takes the two commands' arguments with
    /// `--` between them and writes the same records as the pipe.
    static func genomePiece(_ genome: ExportOutput, region: String, reference: URL, groups: URL, input: URL, ploidy: URL,
                            samples: URL, piece: URL, tools: ToolSet) -> CommandChain {
        let reading = ["-f", reference.path, "-r", region, "-G", groups.path, "-q", "20", "-Q", "20", "-d", "500",
                       "-a", "FORMAT/AD,FORMAT/DP", "-Ou", input.path]
        let calling = ["-m"] + genome.callArguments + ["--ploidy-file", ploidy.path, "-S", samples.path, "-Oz", "-o", piece.path]
        guard genome == .genomeGVCF, let port = tools.port else {
            return CommandChain([ToolCommand(tools.bcftools, ["mpileup"] + reading), ToolCommand(tools.bcftools, ["call"] + calling)])
        }
        return CommandChain([ToolCommand(port.bcftools, ["mpileup-call"] + reading + ["--"] + calling)])
    }
}
