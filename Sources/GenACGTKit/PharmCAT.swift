import Foundation

/// Medicines: how a person's genes change how medicines work, by PharmCAT (PharmGKB/ClinPGx, MPL-2.0) from CPIC's and
/// DPWG's guidelines. GenACGT makes PharmCAT's input itself, without its Python preprocessor: the genotype at each of
/// PharmCAT's 1,226 positions on GRCh38 (bcftools mpileup there only, and call constrained to PharmCAT's own alleles, so
/// each variant is written the way PharmCAT's definitions write it), every position present (a reference one as 0/0, a
/// thin one, under 10 reads, as ./.), X and the mitochondrion haploid in a man. CYP2D6, HLA, and MT-RNR1 are not called
/// from a VCF (PharmCAT needs another tool's call for them): CYP2D6 is Cyrius's when it is installed, the report says so of the rest.
/// Eclipse Temurin's Java runtime (Adoptium, GPL-2.0 with the Classpath Exception) for Apple silicon, the one PharmCAT
/// runs on: fetched from Adoptium's GitHub release, checked by its SHA-256, unpacked into PharmCAT's folder.
public enum PrivateJava {
    public static let version = "21.0.13.1+2"
    public static let url = URL(string: "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_aarch64_mac_hotspot_21.0.13.1_2.tar.gz")!
    public static let sha256 = "848feb1906c7de79de4f8391636042193fbd46eff86e26299506c4656f62c260"
    /// The folder the archive unpacks to.
    public static let home = "jdk-21.0.13.1+2-jre/Contents/Home"

    /// Its java, when it is unpacked in `folder` and says it is 17 or newer.
    public static func executable(in folder: URL) -> URL? {
        let home = folder.appending(path: Self.home)
        let java = home.appending(path: "bin/java")
        guard FileManager.default.isExecutableFile(atPath: java.path), (PharmCAT.majorVersion(home: home) ?? 0) >= 17 else { return nil }
        return java
    }
}

public enum PharmCAT {
    public static let version = "3.4.0"
    public static let jar = "pharmcat-\(version)-all.jar"
    public static let positions = "pharmcat_positions_\(version).vcf"
    /// The release's files: the jar, and its positions (plain, and bgzipped with its index for mpileup -R).
    public static let files = [jar, positions, positions + ".bgz", positions + ".bgz.csi"]
    /// Each file's SHA-256, as GitHub's release lists it (checked 3 December 2026 against the copies in use): the jar is
    /// run, so a download that differs is refused before it is put in place.
    public static let sha256: [String: String] = [
        jar: "9317ef632bf6c9786ff0d9d455d4c9f6d2882ebd66ad7256b4ae958ddf454741",
        positions: "63f49b9004b6a5ca921deebe8ec59f8e45f6990543e07b7890c0d6201f5e69fc",
        positions + ".bgz": "01a28fe31675c9e8a8b18bcab4afb82a62abdfea6606856aeca0e0378e7d6b58",
        positions + ".bgz.csi": "eb536edd898613977e7429469e4a8fceb31afc85a839f98423272f90a9491ac4",
    ]
    public static func url(_ file: String) -> URL {
        URL(string: "https://github.com/PharmGKB/PharmCAT/releases/download/v\(version)/\(file)")!
    }

    /// Where GenACGT keeps them (Application Support/GenACGT/pharmcat).
    public static func isInstalled(in folder: URL) -> Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    /// The Java PharmCAT runs on: GenACGT's own (`PrivateJava`), downloaded with PharmCAT into its folder, never the
    /// Mac's (26 November 2026, the person's rule: nobody is asked to install Java; the M1's Java 11, which java_home gave
    /// for "17+", stopped PharmCAT). Nil until it is downloaded.
    public static func java(in folder: URL) -> URL? { PrivateJava.executable(in: folder) }

    /// A Java home's major version from its release file (JAVA_VERSION="11.0.33", "1.8.0_512" is 8).
    static func majorVersion(home: URL) -> Int? {
        guard let text = try? String(contentsOf: home.appending(path: "release"), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("JAVA_VERSION=") }) else { return nil }
        let version = line.dropFirst("JAVA_VERSION=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let first = parts.first else { return nil }
        return first == 1 ? parts.dropFirst().first : first
    }

    /// bcftools call -C alleles' targets: CHROM, POS, REF,ALT per position.
    public static func alleles(fromPositions vcf: String) -> String {
        vcf.split(separator: "\n").compactMap { line -> String? in
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", maxSplits: 5)
            guard f.count >= 5 else { return nil }
            return "\(f[0])\t\(f[1])\t\(f[3]),\(f[4])"
        }.joined(separator: "\n") + "\n"
    }

    /// A position where nothing was found gets PharmCAT's own ALT back (bcftools writes "."), so an indel position reads
    /// "looked at, reference" rather than one PharmCAT can't validate.
    public static func keepingPositionsALT(calls: String, positions: String) -> String {
        var alt: [String: Substring] = [:]
        for line in positions.split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: "\t", maxSplits: 5)
            if f.count >= 5 { alt["\(f[0]):\(f[1]):\(f[3])"] = f[4] }
        }
        return calls.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard !line.hasPrefix("#"), !line.isEmpty else { return String(line) }
            var f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count > 4, f[4] == ".", let given = alt["\(f[0]):\(f[1]):\(f[3])"] else { return String(line) }
            f[4] = given
            return f.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    /// The run: genotypes at PharmCAT's positions, its input, PharmCAT, and its report read into a `MedicinesReport`
    /// kept with the file (file_results kind pharmcat).
    public static func plan(file: URL, reference: URL, sample: String?, male: Bool?, data folder: URL, java: URL,
                            folders: RunFolders, tools: ToolSet, cyrius: URL? = nil, threads: Int = 4, runID: UUID = UUID()) throws -> PipelinePlan {
        let work = Pipelines.workFolder(folders, runID)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let positionsText = try String(contentsOf: folder.appending(path: positions), encoding: .utf8)
        let allelesFile = work.appending(path: "alleles.tsv"), ploidy = work.appending(path: "ploidy.txt"), samples = work.appending(path: "samples.txt")
        try alleles(fromPositions: positionsText).write(to: allelesFile, atomically: true, encoding: .utf8)
        // X and the mitochondrion haploid in a man: bcftools needs the sample's name as the file's @RG SM gives it.
        let sexed = try MicroarrayExport.writePloidy(ploidy, samples: samples, sample: sample, male: male, reference: reference)
        let calls = work.appending(path: "calls.vcf"), prepared = work.appending(path: "sample.vcf")
        let base = "pharmcat"
        var steps: [PipelineStep] = []
        steps.append(PipelineStep("Read the genotype at PharmCAT’s 1,226 positions", .chains([CommandChain([
            ToolCommand(tools.bcftools, ["mpileup", "-f", reference.path, "-R", folder.appending(path: positions + ".bgz").path,
                                         "-a", "FORMAT/AD,FORMAT/DP", "-q", "20", "-Q", "20", "-d", "10000", "-Ou", Self.input(file)]),
            ToolCommand(tools.bcftools, ["call", "-m", "-C", "alleles", "-T", allelesFile.path]
                        + (sexed ? ["--ploidy-file", ploidy.path, "-S", samples.path] : ["--ploidy", "GRCh38"]) + ["-Ou"]),
            ToolCommand(tools.bcftools, ["filter", "-S", ".", "-e", "FMT/DP<\(HealthFinding.fewestReads)", "-Ov", "-o", calls.path]),
        ])], parallel: 1), weight: 20))
        steps.append(PipelineStep("Write PharmCAT’s input", .task { _ in
            let text = try String(contentsOf: calls, encoding: .utf8)
            try keepingPositionsALT(calls: text, positions: positionsText).write(to: prepared, atomically: true, encoding: .utf8)
        }, weight: 1))
        // CYP2D6 by Cyrius (Illumina), when it is installed: its copies and fusions with CYP2D7 can't be read from a VCF.
        let outside = work.appending(path: "outside.tsv"), cyriusOut = work.appending(path: "cyrius", directoryHint: .isDirectory)
        if let cyrius {
            let manifest = work.appending(path: "manifest.txt")
            try (file.path + "\n").write(to: manifest, atomically: true, encoding: .utf8)
            steps.append(PipelineStep("Call CYP2D6 with Cyrius", .chains([CommandChain([
                ToolCommand(cyrius, ["--manifest", manifest.path, "--genome", "38", "--prefix", "cyp2d6", "--outDir", cyriusOut.path,
                                     "--threads", String(max(1, min(threads, 8)))] + (file.isCRAM ? ["--reference", reference.path] : [])),
            ])], parallel: 1), weight: 20))
            steps.append(PipelineStep("Hand CYP2D6 to PharmCAT", .task { _ in
                let call = Cyrius.call(tsv: (try? String(contentsOf: cyriusOut.appending(path: "cyp2d6.tsv"), encoding: .utf8)) ?? "")
                try (call?.isConfident == true ? "CYP2D6\t\(call!.genotype)\n" : "").write(to: outside, atomically: true, encoding: .utf8)
            }, weight: 1))
        }
        steps.append(PipelineStep("Match the genes to CPIC’s and DPWG’s guidelines (PharmCAT \(version))", .task { context in
            let calls = (try? String(contentsOf: outside, encoding: .utf8)).map { !$0.isEmpty } ?? false
            try await context.run([CommandChain([
                ToolCommand(java, ["-jar", folder.appending(path: jar).path, "-vcf", prepared.path, "-o", work.path, "-bf", base, "-reporterJson"]
                            + (calls ? ["-po", outside.path] : [])),
            ])], parallel: 1)
        }, weight: 10))
        steps.append(PipelineStep("Keep the medicines report with \(file.lastPathComponent)", .task { _ in
            let data = try Data(contentsOf: work.appending(path: "\(base).report.json"))
            guard var report = MedicinesReport.parse(data) else { throw PipelineError.message("PharmCAT’s report could not be read.") }
            if cyrius != nil {
                report.cyp2d6 = Cyrius.call(tsv: (try? String(contentsOf: cyriusOut.appending(path: "cyp2d6.tsv"), encoding: .utf8)) ?? "")
                    ?? Cyrius.Call(genotype: "None", filter: "no call")
            }
            report.save(for: file)
        }, weight: 1))
        var plan = PipelinePlan(kind: .health, title: "Medicines of \(file.lastPathComponent) (PharmCAT)", steps: steps + [Pipelines.cleanup(work)],
                                outputs: [], environment: tools.environment, workingDirectory: work, logURL: Pipelines.logURL(folders, .health, runID))
        plan.threads = 1
        return plan
    }

    /// The index beside the file, else GenACGT's cached one (the lab's folder stays untouched).
    static func input(_ file: URL) -> String {
        HaplogroupFinder.hasIndex(file) ? file.path : HaplogroupFinder.cachedIndex(for: file).map { file.path + "##idx##" + $0.path } ?? file.path
    }
}

/// What PharmCAT found: each gene's call, and each guideline's advice for this person's genotype.
public struct MedicinesReport: Sendable, Equatable, Codable {
    public struct Gene: Sendable, Equatable, Codable, Identifiable {
        public var gene: String
        /// "*17/*17", "rs9923231 reference (C)/rs9923231 variant (T)".
        public var diplotype: String
        /// "Ultrarapid Metabolizer"; empty when the gene has no phenotype of its own (VKORC1).
        public var phenotypes: [String]
        /// Called from the genome (false: CYP2D6, HLA, MT-RNR1 need another tool).
        public var called: Bool
        /// Allele-defining positions not read (too few reads).
        public var uncalledPositions: Int
        public var id: String { gene }

        public init(gene: String, diplotype: String, phenotypes: [String], called: Bool, uncalledPositions: Int) {
            self.gene = gene; self.diplotype = diplotype; self.phenotypes = phenotypes; self.called = called; self.uncalledPositions = uncalledPositions
        }

        /// Normal, or no finding PharmCAT acts on (RYR1's and CACNA1S's no known variant, CFTR's no ivacaftor variant).
        public var isUsual: Bool {
            phenotypes.allSatisfy { ["Normal Metabolizer", "Normal Function", "Normal", "Uncertain Susceptibility", "ivacaftor non-responsive in CF patients"].contains($0) }
        }
        public var phenotypeText: String { phenotypes.isEmpty ? diplotype : phenotypes.joined(separator: ", ") }
    }

    public struct Advice: Sendable, Equatable, Codable, Identifiable {
        public var drug: String
        /// "CPIC" or "DPWG".
        public var source: String
        /// The genes it rests on, with the person's phenotype: ["SLCO1B1": "Decreased Function"].
        public var genes: [String: String]
        public var recommendation: String
        /// CPIC's strength ("Strong", "Moderate", "Optional"); DPWG gives none ("").
        public var classification: String
        public var implications: [String]
        public var population: String?
        public var url: String?
        /// PubMed IDs of the guideline, newest first.
        public var pmids: [String]
        public var id: String { "\(source)|\(drug)|\(genes.keys.sorted().joined(separator: "+"))" }

        /// The advice as plain text: DPWG writes HTML lists (<ul><li>…) and links, which become lines and bullets.
        public var text: String { MedicinesReport.plainText(recommendation) }

        /// Whether it changes anything: "No action is needed", "Initiate therapy with recommended starting dose", and the
        /// like say the usual prescribing stands (listed for a gene would only bury the advice that matters).
        public var changesPrescribing: Bool {
            let said = text.lowercased()
            return !["no action is needed", "no action is required", "no action required", "initiate therapy with recommended starting dose",
                     "initiate therapy with standard recommended dose", "use at standard dose", "there is no need to avoid",
                     "no adjustments needed", "no dose adjustment is needed", "no dose adjustment needed"]
                .contains { said.hasPrefix($0) || said.hasPrefix("if considering") && said.contains($0) }
        }

        public init(drug: String, source: String, genes: [String: String], recommendation: String, classification: String,
                    implications: [String], population: String?, url: String?, pmids: [String]) {
            self.drug = drug; self.source = source; self.genes = genes; self.recommendation = recommendation
            self.classification = classification; self.implications = implications; self.population = population; self.url = url; self.pmids = pmids
        }
    }

    public var pharmcatVersion: String
    public var dataVersion: String
    public var genes: [Gene]
    public var advice: [Advice]
    public var madeAt: Date
    /// Cyrius's CYP2D6 call, when it ran (handed to PharmCAT when confident).
    public var cyp2d6: Cyrius.Call?

    public init(pharmcatVersion: String, dataVersion: String, genes: [Gene], advice: [Advice], madeAt: Date = .now) {
        self.pharmcatVersion = pharmcatVersion; self.dataVersion = dataVersion; self.genes = genes; self.advice = advice; self.madeAt = madeAt
    }

    /// Genes whose result changes a medicine's use, by name: an unusual result with advice that changes something.
    public var notable: [Gene] { genes.filter { $0.called && !$0.isUsual && !advice(for: $0.gene).isEmpty }.sorted { $0.gene < $1.gene } }
    /// The rest of the called genes: a usual result, or one whose guidelines leave prescribing as it is.
    public var usual: [Gene] { genes.filter { $0.called && ($0.isUsual || advice(for: $0.gene).isEmpty) }.sorted { $0.gene < $1.gene } }
    public var notCalled: [Gene] { genes.filter { !$0.called }.sorted { $0.gene < $1.gene } }

    /// A gene's advice that changes prescribing, CPIC first, strongest first, by drug.
    public func advice(for gene: String) -> [Advice] {
        let strength = ["Strong": 0, "Moderate": 1, "Optional": 2, "": 3]
        return advice.filter { $0.genes.keys.contains(gene) && $0.changesPrescribing }.sorted {
            ($0.source != "CPIC" ? 1 : 0, strength[$0.classification] ?? 3, $0.drug) < ($1.source != "CPIC" ? 1 : 0, strength[$1.classification] ?? 3, $1.drug)
        }
    }

    // MARK: PharmCAT's report.json

    public static func parse(_ data: Data) -> MedicinesReport? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let genes = root["genes"] as? [String: Any] else { return nil }
        var calls: [Gene] = []
        for (name, value) in genes {
            guard let gene = value as? [String: Any] else { continue }
            // Unphased reads can fit several diplotypes (two variants on one copy or one on each): every one PharmCAT gives
            // is kept, "*1/*4 or *4/*10", with each one's phenotypes, not the first alone.
            let diplotypes = gene["sourceDiplotypes"] as? [[String: Any]] ?? []
            let labels = diplotypes.compactMap { $0["label"] as? String }
            let label = labels.isEmpty ? "Unknown" : labels.joined(separator: " or ")
            var phenotypes: [String] = []
            for phenotype in diplotypes.flatMap({ $0["phenotypes"] as? [String] ?? [] }) where phenotype != "No Result" && !phenotypes.contains(phenotype) {
                phenotypes.append(phenotype)
            }
            let called = (gene["callSource"] as? String ?? "NONE") != "NONE" && !label.contains("Unknown")
            calls.append(Gene(gene: name, diplotype: label, phenotypes: phenotypes, called: called,
                              uncalledPositions: (gene["uncalledHaplotypes"] as? [Any])?.count ?? 0))
        }
        var advice: [Advice] = []
        let sources = root["drugs"] as? [String: Any] ?? [:]
        for (sourceName, drugs) in sources {
            let source = sourceName.hasPrefix("CPIC") ? "CPIC" : sourceName.hasPrefix("DPWG") ? "DPWG" : nil
            guard let source, let drugs = drugs as? [String: Any] else { continue }
            for (drugName, value) in drugs {
                guard let drug = value as? [String: Any] else { continue }
                let pmids = (drug["citations"] as? [[String: Any]] ?? [])
                    .sorted { ($0["year"] as? Int ?? 0) > ($1["year"] as? Int ?? 0) }
                    .compactMap { $0["pmid"] as? String }
                for guideline in drug["guidelines"] as? [[String: Any]] ?? [] {
                    for annotation in guideline["annotations"] as? [[String: Any]] ?? [] {
                        let classification = annotation["classification"] as? String ?? ""
                        guard let text = annotation["drugRecommendation"] as? String, !text.isEmpty,
                              classification.lowercased() != "no recommendation" else { continue }
                        var involved: [String: String] = [:]
                        for key in annotation["lookupKey"] as? [Any] ?? [] {
                            if let pair = key as? [String: String] { involved.merge(pair) { a, _ in a } }
                        }
                        guard !involved.isEmpty else { continue }
                        advice.append(Advice(drug: drug["name"] as? String ?? drugName, source: source, genes: involved,
                                             recommendation: unescaped(text), classification: classification == "Unspecified" ? "" : classification,
                                             implications: (annotation["implications"] as? [String] ?? []).map(unescaped),
                                             population: (annotation["population"] as? String).flatMap { $0 == "general" ? nil : $0 },
                                             url: guideline["url"] as? String, pmids: pmids))
                    }
                }
            }
        }
        return MedicinesReport(pharmcatVersion: root["pharmcatVersion"] as? String ?? PharmCAT.version,
                               dataVersion: root["dataVersion"] as? String ?? "", genes: calls.sorted { $0.gene < $1.gene },
                               advice: advice.sorted { ($0.drug, $0.source) < ($1.drug, $1.source) })
    }

    /// HTML to plain text: list items as bullets (indented by depth), links as their words, other tags gone.
    public static func plainText(_ html: String) -> String {
        guard html.contains("<") else { return unescaped(html).trimmingCharacters(in: .whitespacesAndNewlines) }
        // As a browser reads HTML: a line break in the source is a space; lists, items, and paragraphs break lines.
        let html = html.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: " ")
        var out = "", depth = 0, index = html.startIndex
        while index < html.endIndex {
            if html[index] == "<", let close = html[index...].firstIndex(of: ">") {
                let tag = html[html.index(after: index)..<close].lowercased().trimmingCharacters(in: .whitespaces)
                let name = tag.split(whereSeparator: { $0 == " " || $0 == "/" }).first.map(String.init) ?? ""
                switch name {
                case "ul", "ol":
                    depth = max(0, depth + (tag.hasPrefix("/") ? -1 : 1))
                    out += "\n"   // text after a list starts a line of its own
                case "li" where !tag.hasPrefix("/"): out += "\n" + String(repeating: "   ", count: max(0, depth - 1)) + "• "
                case "br", "p": out += "\n"
                default: break
                }
                index = html.index(after: close)
            } else {
                out.append(html[index])
                index = html.index(after: index)
            }
        }
        // A bullet keeps the indent its depth gave it; any other line loses the HTML's own spacing.
        let lines = unescaped(out).split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = raw.replacingOccurrences(of: "\t", with: " ")
            let content = line.trimmingCharacters(in: .whitespaces)
            guard content.hasPrefix("•") else { return content }
            return String(line.prefix { $0 == " " }) + content
        }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.trimmingCharacters(in: .whitespaces) != "•" }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
    }

    public static func cached(for file: URL) -> MedicinesReport? {
        FileResults.read("pharmcat", for: file).flatMap { try? JSONDecoder().decode(MedicinesReport.self, from: $0) }
    }

    public func save(for file: URL) {
        if let data = try? JSONEncoder().encode(self) { FileResults.write("pharmcat", data, for: file) }
    }
}

/// CYP2D6 by Cyrius (Illumina, PolyForm Strict 1.0.0: noncommercial use, never shipped with the app or changed; Chen et al., Pharmacogenomics J 2021): a WGS BAM's copies of CYP2D6 and its
/// pseudogene CYP2D7, fusions, and star alleles, which a VCF can't tell. Installed with pip into GenACGT's Python
/// (Application Support/GenACGT/python); its 30x-tuned call goes to PharmCAT as an outside call when it passes.
public enum Cyrius {
    public static let version = "1.1.1"
    /// What pip installs: Cyrius and every package under it, each at the version installed and run on 3 December 2026
    /// (/usr/bin/python3 3.9.6), so a later release of one of them is never taken in unseen.
    public static let requirements = ["cyrius==\(version)", "numpy==2.0.2", "packaging==26.3", "pandas==2.3.3", "patsy==1.0.3",
                                      "pysam==0.24.1", "python-dateutil==3.0.0", "pytz==2026.6", "scipy==1.13.1", "six==1.17.0",
                                      "statsmodels==0.14.6", "tzdata==2026.6"]

    public struct Call: Sendable, Equatable, Codable {
        /// "*1/*2", "*4/*41", "*1/*2x2"; "None" for a no-call.
        public var genotype: String
        /// "PASS", "More_than_one_possible_genotype", "Not_assigned_to_haplotypes", "LowQ_high_CN".
        public var filter: String
        public var isConfident: Bool { filter == "PASS" && genotype != "None" && !genotype.contains(";") }

        public init(genotype: String, filter: String) { self.genotype = genotype; self.filter = filter }

        /// "*1/*2 (Cyrius 1.1.1, passed)", "no call (Cyrius 1.1.1: More_than_one_possible_genotype)".
        public var text: String {
            isConfident ? "\(genotype) (Cyrius \(Cyrius.version), passed)"
                : "no confident call (Cyrius \(Cyrius.version): \(genotype == "None" ? "none" : genotype), \(filter.replacingOccurrences(of: "_", with: " ")))"
        }
    }

    /// The executable in GenACGT's Python, when installed.
    public static func executable(in python: URL) -> URL? {
        let url = python.appending(path: "bin/cyrius")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Cyrius's TSV: a header (Sample, Genotype, Filter), then one line per sample.
    public static func call(tsv: String) -> Call? {
        let lines = tsv.split(separator: "\n")
        guard lines.count >= 2 else { return nil }
        let header = lines[0].split(separator: "\t").map(String.init), values = lines[1].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let g = header.firstIndex(of: "Genotype"), let f = header.firstIndex(of: "Filter"), g < values.count, f < values.count else { return nil }
        return Call(genotype: values[g], filter: values[f])
    }
}
