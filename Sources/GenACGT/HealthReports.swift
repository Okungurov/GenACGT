import CryptoKit
import GenACGTKit
import SwiftUI

/// Health reports, part (b): known disease variants from ClinVar (Kit `ClinVar`). The lists for GRCh37 and GRCh38 are
/// downloaded in Settings › Health (about 400 MB, kept as 15 MB), the reports are kept with each file (file_results
/// kind health), and the kit's Health Report window shows them (HealthReportWindow).
@Observable
final class HealthStore {
    enum State: Equatable {
        case idle
        case downloading(String)
        case preparing(String)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// How much of ClinVar's file has come while it downloads.
    private(set) var downloadProgress: RetryingDownload.Progress?
    /// How far the list being kept from ClinVar's VCF is (0…1).
    private(set) var prepareProgress: Double?
    private(set) var reports: [String: HealthReport] = [:]
    private(set) var running: Set<String> = []
    private(set) var errors: [String: String] = [:]
    /// Bumped when new lists are ready.
    private(set) var revision = 0
    @ObservationIgnored private var cache: [GenomeBuild: (sites: [ClinVarSite], release: String)] = [:]

    static var folder: URL { Store.supportFolder.appending(path: "clinvar", directoryHint: .isDirectory) }
    static func list(_ build: GenomeBuild) -> URL { folder.appending(path: "clinvar_\(build.rawValue).tsv.lzfse") }
    static func releaseFile(_ build: GenomeBuild) -> URL { folder.appending(path: "release_\(build.rawValue).txt") }
    static let builds: [GenomeBuild] = [.grch37, .grch38]
    static let sources: [GenomeBuild: URL] = [
        .grch37: URL(string: "https://ftp.ncbi.nlm.nih.gov/pub/clinvar/vcf_GRCh37/clinvar.vcf.gz")!,
        .grch38: URL(string: "https://ftp.ncbi.nlm.nih.gov/pub/clinvar/vcf_GRCh38/clinvar.vcf.gz")!,
    ]

    var isReady: Bool { Self.builds.allSatisfy { FileManager.default.fileExists(atPath: Self.list($0).path) } }
    /// Read once per ClinVar download (`revision`), not at every redraw of the windows that show it.
    var release: String? {
        if let releaseCache, releaseCache.revision == revision { return releaseCache.text }
        let text = (try? String(contentsOf: Self.releaseFile(.grch38), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        releaseCache = (revision, text)
        return text
    }
    @ObservationIgnored private var releaseCache: (revision: Int, text: String?)?
    var isWorking: Bool { switch state { case .downloading, .preparing: true; default: false } }

    func isRunning(_ file: URL) -> Bool { running.contains(file.path) }
    func error(_ file: URL) -> String? { errors[file.path] }

    func load(_ file: URL) {
        if reports[file.path] == nil, let kept = HealthReport.cached(for: file) {
            reports[file.path] = kept
            if kept.isOlderRule { rematch(file, kept) }
        }
        if medicines[file.path] == nil, let kept = MedicinesReport.cached(for: file) { medicines[file.path] = kept }
        if predictions[file.path] == nil, let kept = PredictionsReport.cached(for: file) { predictions[file.path] = kept }
    }

    /// A genome's report matched to ClinVar by an older rule (rule 1 missed nine in ten indels) is made again from the reads
    /// kept with it, against the same ClinVar list: seconds, no file read, nothing run. Without kept reads it stays as it was.
    private func rematch(_ file: URL, _ old: HealthReport) {
        guard !running.contains(file.path), let build = GenomeBuild(rawValue: old.build) else { return }
        Task {
            // No kept reads (a report read from the lab's VCF, or one from before reads were kept): nothing to match again, so
            // ClinVar's list is not read at all (6 December 2026: a kit page holding such a report kept 100 MB of sites for nothing).
            guard let kept = await Task.detached(operation: { HealthReads.cached(for: file) }).value,
                  let clinvar = await sites(build) else { return }
            let report = await Task.detached { () -> HealthReport? in
                let found = ClinVar.findings(reads: kept.reads, sites: clinvar.sites)
                let report = HealthReport(clinvar: clinvar.release, build: old.build, checked: clinvar.sites.count, read: found.read,
                                          findings: found.findings, fromChip: false, keptReadsFrom: kept.madeAt)
                report.save(for: file)
                return report
            }.value
            if let report, !running.contains(file.path) { reports[file.path] = report }
        }
    }

    /// ClinVar's sites for a build (1–2 seconds to read, about 100 MB in memory). Kept while they are asked for (several kits
    /// matched one after another read them once), and let go two minutes after the last asking, not held until GenACGT quits.
    func sites(_ build: GenomeBuild) async -> (sites: [ClinVarSite], release: String)? {
        defer { releaseSitesLater() }
        if let cached = cache[build] { return cached }
        let url = Self.list(build)
        guard let loaded = await Task.detached(operation: { ClinVar.load(url) }).value else { return nil }
        cache[build] = loaded
        return loaded
    }

    @ObservationIgnored private var cacheRelease: Task<Void, Never>?
    private func releaseSitesLater() {
        cacheRelease?.cancel()
        cacheRelease = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, !cache.isEmpty else { return }
            cache = [:]
            MemoryRelief.now()
        }
    }

    /// Both builds from NCBI, then GenACGT's lists (a couple of minutes each).
    func download() {
        guard !isWorking else { return }
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                for (index, build) in Self.builds.enumerated() {
                    state = .downloading("\(build.rawValue) (\(index + 1) of \(Self.builds.count))")
                    downloadProgress = nil
                    let file = try await RetryingDownload.fetch(Self.sources[build]!, from: "NCBI", what: "ClinVar \(build.rawValue)") { self.downloadProgress = $0 }
                    downloadProgress = nil
                    state = .preparing(build.rawValue)
                    prepareProgress = 0
                    let list = Self.list(build)
                    let made = try await Task.detached { () throws -> (count: Int, release: String) in
                        defer { try? FileManager.default.removeItem(at: file) }
                        return try ClinVar.prepare(file, to: list) { fraction in Task { @MainActor in self.prepareProgress = fraction } }
                    }.value
                    prepareProgress = nil
                    try made.release.write(to: Self.releaseFile(build), atomically: true, encoding: .utf8)
                    cache[build] = nil
                    benignTable = nil
                    MemoryRelief.now()
                }
                // Orphanet's inheritance, which Carrier Status reads with ClinVar's findings.
                state = .downloading("Orphanet's inheritance")
                try await makeInheritance()
                state = .idle
                revision += 1
                onClinVarUpdated?()
            } catch {
                downloadProgress = nil
                prepareProgress = nil
                let what = if case .downloading(let build) = state { "Unable to download ClinVar \(build.components(separatedBy: " (").first ?? build)" } else { "Unable to prepare ClinVar" }
                state = .failed("\(what): \(error.localizedDescription) Update tries again.")
            }
        }
    }

    // MARK: Medicines (PharmCAT)

    static var pharmcatFolder: URL { Store.supportFolder.appending(path: "pharmcat", directoryHint: .isDirectory) }
    private(set) var medicines: [String: MedicinesReport] = [:]
    private(set) var medicinesRunning: Set<String> = []
    private(set) var medicinesErrors: [String: String] = [:]
    private(set) var pharmcatState: State = .idle
    /// How much of PharmCAT's file or its Java has come while it downloads.
    private(set) var pharmcatProgress: RetryingDownload.Progress?
    /// PharmCAT's files and GenACGT's own Java for it (`PrivateJava`), both in its folder.
    var isPharmCATReady: Bool { let _ = revision; return PharmCAT.isInstalled(in: Self.pharmcatFolder) && javaURL() != nil }

    /// GenACGT's own Java, in PharmCAT's folder: the Mac's Java is never used.
    func javaURL() -> URL? { PharmCAT.java(in: Self.pharmcatFolder) }

    /// PharmCAT's jar and positions from its GitHub release (about 32 MB).
    func downloadPharmCAT() {
        guard pharmcatState == .idle || { if case .failed = pharmcatState { true } else { false } }() else { return }
        // Downloading from the first moment, so a look between the call and its task never finds it idle and starts it again.
        pharmcatState = .downloading("PharmCAT")
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.pharmcatFolder, withIntermediateDirectories: true)
                // What is here already stays: a PharmCAT from before its own Java needs only the Java.
                for file in PharmCAT.files where !FileManager.default.fileExists(atPath: Self.pharmcatFolder.appending(path: file).path) {
                    pharmcatState = .downloading(file)
                    pharmcatProgress = nil
                    let temp = try await RetryingDownload.fetch(PharmCAT.url(file), from: "GitHub", what: file) { self.pharmcatProgress = $0 }
                    // Moved into place below; removed here when the move fails.
                    defer { try? FileManager.default.removeItem(at: temp) }
                    let target = Self.pharmcatFolder.appending(path: file)
                    let sum = try await Task.detached {
                        SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
                    }.value
                    guard sum == PharmCAT.sha256[file] else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The PharmCAT download \(file) is not the one expected (its SHA-256 differs)."])
                    }
                    try? FileManager.default.removeItem(at: target)
                    try FileManager.default.moveItem(at: temp, to: target)
                }
                if javaURL() == nil {
                    pharmcatState = .downloading("its Java (Temurin \(PrivateJava.version))")
                    pharmcatProgress = nil
                    let archive = try await RetryingDownload.fetch(PrivateJava.url, from: "Adoptium", what: "Java for PharmCAT") { self.pharmcatProgress = $0 }
                    defer { try? FileManager.default.removeItem(at: archive) }
                    pharmcatProgress = nil
                    pharmcatState = .preparing("its Java")
                    let folder = Self.pharmcatFolder
                    try await Task.detached {
                        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
                        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                        guard sum == PrivateJava.sha256 else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "The Java download is not the one expected (its SHA-256 differs)."]) }
                        let tar = Process()
                        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                        tar.arguments = ["-xzf", archive.path, "-C", folder.path]
                        try tar.run()
                        tar.waitUntilExit()
                        guard tar.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "The Java download could not be unpacked."]) }
                    }.value
                    guard javaURL() != nil else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "The Java unpacked for PharmCAT does not run."]) }
                }
                pharmcatProgress = nil
                pharmcatState = .idle
                revision += 1
            } catch {
                pharmcatProgress = nil
                pharmcatState = .failed(error.localizedDescription)
            }
        }
    }

    func medicinesBegan(_ file: URL) { medicinesRunning.insert(file.path); medicinesErrors[file.path] = nil }
    func medicinesEnded(_ file: URL, report: MedicinesReport?, error: String?) {
        medicinesRunning.remove(file.path)
        if let report { medicines[file.path] = report }
        medicinesErrors[file.path] = error
    }
    func isMedicinesRunning(_ file: URL) -> Bool { medicinesRunning.contains(file.path) }

    // MARK: CYP2D6 (Cyrius)

    /// GenACGT's own Python (a venv from macOS's python3), for Cyrius.
    static var pythonFolder: URL { Store.supportFolder.appending(path: "python", directoryHint: .isDirectory) }
    private(set) var cyriusState: State = .idle
    var cyrius: URL? { let _ = revision; return Cyrius.executable(in: Self.pythonFolder) }

    /// Settings › Health › Install: a venv, then pip install cyrius (with pysam, numpy, scipy, statsmodels; a few minutes).
    func installCyrius() {
        if case .preparing = cyriusState { return }
        cyriusState = .preparing("Cyrius")
        let folder = Self.pythonFolder
        Task {
            let failure = await Task.detached { () -> String? in
                let python = URL(fileURLWithPath: "/usr/bin/python3")
                // /usr/bin/python3 is there on every Mac, but without Apple's developer tools it is only a stub that
                // asks to install them and fails: ask the system first whether they are there.
                let developerTools = ForensicsReader.output(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], environment: [:], limit: 4_096)
                guard developerTools.status == 0, FileManager.default.isExecutableFile(atPath: python.path) else {
                    return "Cyrius runs on Python, which comes with Apple’s Command Line Tools, and this Mac has none yet. Install them (in Terminal: xcode-select --install, about 1 GB), then press Install again."
                }
                if !FileManager.default.fileExists(atPath: folder.appending(path: "bin/pip").path) {
                    let venv = ForensicsReader.output(python, ["-m", "venv", folder.path], environment: [:], limit: 1 << 16)
                    if venv.status != 0 { return "Unable to make GenACGT’s Python: \(venv.text.suffix(300))" }
                }
                let pip = ForensicsReader.output(folder.appending(path: "bin/pip"), ["install", "--quiet", "--disable-pip-version-check", "--no-cache-dir", "--no-deps"] + Cyrius.requirements,
                                                 environment: ["HOME": NSHomeDirectory()], limit: 1 << 16)
                return pip.status == 0 ? nil : "pip couldn’t install Cyrius: \(pip.text.suffix(300))"
            }.value
            cyriusState = failure.map { .failed($0) } ?? .idle
            revision += 1
        }
    }

    // MARK: AI predictions (AlphaMissense)

    static var alphaMissenseFolder: URL { Store.supportFolder.appending(path: "alphamissense", directoryHint: .isDirectory) }
    private(set) var predictions: [String: PredictionsReport] = [:]
    private(set) var predictionsRunning: Set<String> = []
    private(set) var predictionsErrors: [String: String] = [:]
    private(set) var alphaMissenseState: State = .idle
    /// How much of AlphaMissense's table has come while it downloads (640 MB: minutes with nothing to show, otherwise).
    private(set) var alphaMissenseProgress: RetryingDownload.Progress?
    var isAlphaMissenseReady: Bool { let _ = revision; return AlphaMissense.isInstalled(in: Self.alphaMissenseFolder) }

    /// AlphaMissense's GRCh38 table from Zenodo (about 640 MB), kept as it comes.
    func downloadAlphaMissense() {
        if case .downloading = alphaMissenseState { return }
        alphaMissenseState = .downloading("AlphaMissense")
        alphaMissenseProgress = nil
        Task {
            do {
                try FileManager.default.createDirectory(at: Self.alphaMissenseFolder, withIntermediateDirectories: true)
                let temp = try await RetryingDownload.fetch(AlphaMissense.url, from: "Zenodo", what: "AlphaMissense") { self.alphaMissenseProgress = $0 }
                defer { try? FileManager.default.removeItem(at: temp) }
                let target = Self.alphaMissenseFolder.appending(path: AlphaMissense.table)
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: temp, to: target)
                alphaMissenseProgress = nil
                // UniProt's gene names: AlphaMissense names proteins, the report names genes.
                alphaMissenseState = .downloading("UniProt's gene names")
                try await makeGeneNames()
                alphaMissenseState = .idle
                revision += 1
            } catch {
                alphaMissenseProgress = nil
                alphaMissenseState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: What a report reads with, as it stands

    /// One thing a health report reads with, as it stands now: the Health Report window lists them while any is on its
    /// way, the kit's Health Report row and Active say the one coming. Before 27 November 2026 a first report showed a
    /// greyed "Downloading ClinVar…" for six minutes on the M1, and the person took the app for hung.
    struct Part: Identifiable, Equatable {
        enum Stage: Equatable { case missing, working, ready, failed }
        var id: String
        var title: String
        var stage: Stage
        var fraction: Double?
        /// "Downloading GRCh38 (2 of 2) from NCBI · 120 MB of 180 MB", "Ready · release 2026-11-16".
        var detail: String
    }

    var parts: [Part] {
        func download(_ progress: RetryingDownload.Progress?) -> String { progress.map { " · \($0.text)" } ?? "" }
        let clinvar: Part = switch state {
        case .downloading(let what):
            Part(id: "clinvar", title: "ClinVar", stage: .working, fraction: downloadProgress?.fraction,
                 detail: "Downloading \(what) from \(what.hasPrefix("Orphanet") ? "Orphanet" : "NCBI")" + download(downloadProgress))
        case .preparing(let build):
            Part(id: "clinvar", title: "ClinVar", stage: .working, fraction: prepareProgress,
                 detail: "Keeping \(build)’s pathogenic variants" + (prepareProgress.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""))
        case .failed(let why): Part(id: "clinvar", title: "ClinVar", stage: .failed, detail: why)
        case .idle:
            isReady ? Part(id: "clinvar", title: "ClinVar", stage: .ready, detail: "Ready" + (release.map { " · release \($0)" } ?? ""))
                : Part(id: "clinvar", title: "ClinVar", stage: .missing, detail: "Not downloaded yet: about 400 MB from NCBI, kept as 15 MB")
        }
        let pharmcat: Part = switch pharmcatState {
        case .downloading(let what):
            Part(id: "pharmcat", title: "Medicines (PharmCAT)", stage: .working, fraction: pharmcatProgress?.fraction,
                 detail: "Downloading \(what)" + (what.hasPrefix("its Java") ? " from Adoptium" : " from GitHub") + download(pharmcatProgress))
        case .preparing(let what):
            Part(id: "pharmcat", title: "Medicines (PharmCAT)", stage: .working, detail: "Checking and unpacking \(what)")
        case .failed(let why): Part(id: "pharmcat", title: "Medicines (PharmCAT)", stage: .failed, detail: why)
        case .idle:
            Part(id: "pharmcat", title: "Medicines (PharmCAT)", stage: isPharmCATReady ? .ready : .missing,
                 detail: isPharmCATReady ? "Ready · PharmCAT \(PharmCAT.version) and its own Java" : "Not downloaded yet: about 80 MB with its Java")
        }
        let cyriusPart: Part = switch cyriusState {
        case .preparing, .downloading:
            Part(id: "cyrius", title: "CYP2D6 (Cyrius)", stage: .working, detail: "Installing Cyrius into GenACGT’s own Python: a few minutes")
        case .failed(let why): Part(id: "cyrius", title: "CYP2D6 (Cyrius)", stage: .failed, detail: why)
        case .idle:
            Part(id: "cyrius", title: "CYP2D6 (Cyrius)", stage: cyrius == nil ? .missing : .ready,
                 detail: cyrius == nil ? "Not installed yet" : "Ready · Cyrius \(Cyrius.version)")
        }
        let alphaMissense: Part = switch alphaMissenseState {
        case .downloading(let what) where what.hasPrefix("UniProt"):
            Part(id: "alphamissense", title: "AI predictions (AlphaMissense)", stage: .working, detail: "Downloading \(what) from UniProt · about 5 MB")
        case .downloading, .preparing:
            Part(id: "alphamissense", title: "AI predictions (AlphaMissense)", stage: .working, fraction: alphaMissenseProgress?.fraction,
                 detail: "Downloading from Zenodo" + (alphaMissenseProgress.map { " · \($0.text)" } ?? " · about 640 MB"))
        case .failed(let why): Part(id: "alphamissense", title: "AI predictions (AlphaMissense)", stage: .failed, detail: why)
        case .idle:
            Part(id: "alphamissense", title: "AI predictions (AlphaMissense)", stage: isAlphaMissenseReady ? .ready : .missing,
                 detail: isAlphaMissenseReady ? "Ready" : "Not downloaded yet: about 640 MB from Zenodo")
        }
        return [clinvar, pharmcat, cyriusPart, alphaMissense]
    }

    /// Something a report reads with is on its way: told by the states alone (Active asks every second; `parts` looks at files).
    var isPreparing: Bool {
        func working(_ state: State) -> Bool { switch state { case .downloading, .preparing: true; default: false } }
        return working(state) || working(pharmcatState) || working(cyriusState) || working(alphaMissenseState)
    }

    /// The first part on its way, nil when none is.
    var workingPart: Part? { isPreparing ? parts.first { $0.stage == .working } : nil }

    /// Snapshots only (a /tmp store): the Health Report window as it looks while ClinVar and AlphaMissense come.
    func showPreparing(_ on: Bool) {
        guard Store.isOverridden else { return }
        state = on ? .downloading("GRCh38 (2 of 2)") : .idle
        downloadProgress = on ? RetryingDownload.Progress(received: 121_000_000, total: 181_000_000, attempt: 1) : nil
        alphaMissenseState = on ? .downloading("AlphaMissense") : .idle
        alphaMissenseProgress = on ? RetryingDownload.Progress(received: 222_000_000, total: 643_000_000, attempt: 1) : nil
    }

    func predictionsBegan(_ file: URL) { predictionsRunning.insert(file.path); predictionsErrors[file.path] = nil }
    func predictionsEnded(_ file: URL, report: PredictionsReport?, error: String?) {
        predictionsRunning.remove(file.path)
        if let report { predictions[file.path] = report }
        predictionsErrors[file.path] = error
    }
    func isPredictionsRunning(_ file: URL) -> Bool { predictionsRunning.contains(file.path) }

    // MARK: The two tables made from their sources (Kit `HealthTables`)

    /// Called after a ClinVar release is downloaded and prepared: the model matches every kit's kept reads to it.
    @ObservationIgnored var onClinVarUpdated: (@MainActor () -> Void)?

    /// Orphanet's inheritance and UniProt's gene names, made on this Mac when ClinVar and AlphaMissense are downloaded: GenACGT
    /// comes without health data (2 December 2026; they shipped in BundledResources/health before).
    static var tablesFolder: URL { Store.supportFolder.appending(path: "health", directoryHint: .isDirectory) }
    @ObservationIgnored private var proteinGenesTable: ProteinGenes??
    @ObservationIgnored private var tablesAsked: Set<String> = []

    /// ClinVar's benign and common single-base changes on GRCh38 (AlphaMissense's build), made with its list; nil until a
    /// ClinVar list is made by a version that writes it.
    @ObservationIgnored private var benignTable: ClinVarBenign??
    func benign() -> ClinVarBenign? {
        if let benignTable { return benignTable }
        let table = ClinVarBenign.load(ClinVarBenign.file(beside: Self.list(.grch38)))
        benignTable = .some(table)
        return table
    }

    /// The gene name of each protein AlphaMissense scores (UniProt); read once. When missing (a module downloaded before the
    /// tables were made here) it is made once a launch, in the background.
    func proteinGenes() -> ProteinGenes? {
        if let proteinGenesTable { return proteinGenesTable }
        var table = ProteinGenes.load(Self.tablesFolder.appending(path: HealthTables.geneNamesFile))
        if table == nil, isAlphaMissenseReady || Store.isOverridden {
            makeTableOnce(HealthTables.geneNamesFile) { try await self.makeGeneNames() }
            table = ProteinGenes.load(Self.tablesFolder.appending(path: HealthTables.geneNamesFile))
        }
        if table != nil { proteinGenesTable = .some(table) }
        return table
    }

    /// How each gene's diseases are inherited (Orphanet); read once, made like the gene names when missing.
    @ObservationIgnored private var inheritanceTable: HealthInheritance??
    func inheritance() -> HealthInheritance? {
        if let inheritanceTable { return inheritanceTable }
        var table = HealthInheritance.load(Self.tablesFolder.appending(path: HealthTables.inheritanceFile))
        if table == nil, isReady || Store.isOverridden {
            makeTableOnce(HealthTables.inheritanceFile) { try await self.makeInheritance() }
            table = HealthInheritance.load(Self.tablesFolder.appending(path: HealthTables.inheritanceFile))
        }
        if table != nil { inheritanceTable = .some(table) }
        return table
    }

    /// A test or snapshot store (APP_STORE) downloads nothing: its sample report reads with these lines, the real tables' own
    /// for the sample's genes (Orphanet 2026-06-23, UniProt 2 December 2026).
    static let sampleTables = [HealthTables.inheritanceFile: "# Orphanet 2026-06-23 (www.orpha.net), CC BY 4.0: a sample\nCFTR\tAR\nGJB2\tAR,AD,MT\nHBB\tAR,AD\nKMT2C\tAD\n",
                               HealthTables.geneNamesFile: "# UniProt (www.uniprot.org), CC BY 4.0: a sample\nQ8NEZ4\tKMT2C\nQ96BD0\tSLCO4A1\n"]

    private func makeTableOnce(_ name: String, _ make: @escaping @MainActor () async throws -> Void) {
        if Store.isOverridden, tablesAsked.insert(name).inserted, let sample = Self.sampleTables[name] {
            try? FileManager.default.createDirectory(at: Self.tablesFolder, withIntermediateDirectories: true)
            try? sample.write(to: Self.tablesFolder.appending(path: name), atomically: true, encoding: .utf8)
            return
        }
        guard !Store.isOverridden, tablesAsked.insert(name).inserted else { return }
        Task { @MainActor in
            do { try await make() } catch { AppModel.log.error("The \(name, privacy: .public) table could not be made: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Orphanet's two XML files (about 30 MB) read into the inheritance table, beside ClinVar's lists.
    func makeInheritance() async throws {
        let genes = try await RetryingDownload.fetch(HealthTables.orphanetGenes, from: "Orphanet", what: "Orphanet's genes of rare diseases") { _ in }
        defer { try? FileManager.default.removeItem(at: genes) }
        let modes = try await RetryingDownload.fetch(HealthTables.orphanetInheritance, from: "Orphanet", what: "Orphanet's types of inheritance") { _ in }
        defer { try? FileManager.default.removeItem(at: modes) }
        let made = try await Task.detached { () throws -> String? in
            HealthTables.inheritanceTable(product6: try Data(contentsOf: genes), product9: try Data(contentsOf: modes))?.text
        }.value
        guard let made else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: Self.tablesFolder, withIntermediateDirectories: true)
        try made.write(to: Self.tablesFolder.appending(path: HealthTables.inheritanceFile), atomically: true, encoding: .utf8)
        inheritanceTable = nil
        revision += 1
    }

    /// UniProt's human proteins and their gene names (about 5 MB), beside AlphaMissense's table.
    func makeGeneNames() async throws {
        let file = try await RetryingDownload.fetch(HealthTables.uniprot, from: "UniProt", what: "UniProt's gene names") { _ in }
        defer { try? FileManager.default.removeItem(at: file) }
        let made = try await Task.detached { () throws -> String? in
            HealthTables.geneNamesTable(uniprotTSV: String(decoding: try Data(contentsOf: file), as: UTF8.self))?.text
        }.value
        guard let made else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: Self.tablesFolder, withIntermediateDirectories: true)
        try made.write(to: Self.tablesFolder.appending(path: HealthTables.geneNamesFile), atomically: true, encoding: .utf8)
        proteinGenesTable = nil
        revision += 1
    }

    func began(_ file: URL) { running.insert(file.path); errors[file.path] = nil }
    /// A report withdrawn with its consent.
    func forget(_ file: URL) {
        reports[file.path] = nil; errors[file.path] = nil; medicines[file.path] = nil; medicinesErrors[file.path] = nil
        predictions[file.path] = nil; predictionsErrors[file.path] = nil
    }
    func ended(_ file: URL, report: HealthReport?, error: String?) {
        running.remove(file.path)
        if let report { reports[file.path] = report; report.save(for: file) }
        errors[file.path] = error
        // ClinVar's sites (about 100 MB a build) are read again in a second or two when next needed; held, they kept the app
        // at 574 MB on the M1 after a report (26 November 2026). The pages freed go back to macOS.
        if running.isEmpty {
            cache.removeAll()
            MemoryRelief.now()
        }
    }
}

/// Gives the memory freed after heavy work back to macOS: malloc keeps freed pages for reuse, and the app's footprint stayed
/// at its peak (2.2 GB while ClinVar's list was made) long after.
enum MemoryRelief {
    static func now() { _ = malloc_zone_pressure_relief(nil, 0) }
}

extension AppModel {
    /// The file a report reads: the lab's whole genome (or GenACGT's build of it) on GRCh37 or GRCh38; a chip's raw data.
    func healthSource(_ workspace: SessionWorkspace) -> (url: URL, build: GenomeBuild?, isChip: Bool)? {
        // A chip's VCF first: its genotypes are against the reference, a raw-data text file's say no strand.
        if workspace.isChipSession, let chip = workspace.chips.first(where: \.isVCF) ?? workspace.chip?.file { return (chip.url, .grch37, true) }
        // The lab's own VCF of the whole genome first: its calls, from its pipeline, on GRCh38 or GRCh37.
        if let vcf = workspace.labGenomeVCF { return (vcf.url, vcf.build, false) }
        let sources = StatsSource.all(workspace)
        if let source = sources.first(where: { $0.build == .grch38 || $0.build == .grch37 }) ?? sources.first { return (source.url, source.build, false) }
        // None here (the kit's files in cold storage, or on a disk not connected): the file the kit's last report was made from,
        // whose report and kept reads the database holds by its name, so the report opens and updates without it.
        return keptHealthFile(workspace.sessionID)
    }

    /// The file a kit's health report was made from, kept with the session (override health.file: "build|path").
    static let healthFileKey = "health.file"

    func keptHealthFile(_ session: UUID) -> (url: URL, build: GenomeBuild?, isChip: Bool)? {
        guard let value = sessions.first(where: { $0.id == session })?.overrides[Self.healthFileKey] else { return nil }
        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return (URL(fileURLWithPath: parts[1]), GenomeBuild(rawValue: parts[0]), false)
    }

    /// A report made before the file was kept with the session (before 3 December 2026): kept when the kit opens with its file.
    func rememberExistingHealthFile(_ id: UUID) {
        guard let workspace, workspace.sessionID == id, sessions.first(where: { $0.id == id })?.overrides[Self.healthFileKey] == nil,
              let source = healthSource(workspace), !source.isChip, FileManager.default.fileExists(atPath: source.url.path),
              let report = HealthReport.cached(for: source.url) else { return }
        rememberHealthFile(source.url, build: report.build, session: id)
    }

    /// Kept when a report is made: the file and its build, so the report outlives the file (Optimize, cold storage).
    func rememberHealthFile(_ file: URL, build: String, session id: UUID) {
        let value = build + "|" + file.path
        guard sessions.first(where: { $0.id == id })?.overrides[Self.healthFileKey] != value else { return }
        perform { try vault.setOverride(id, key: Self.healthFileKey, value: value) }
        cacheOverride(id, key: Self.healthFileKey, value: value)
    }

    /// A genome only on a build ClinVar has no positions for (T2T): the reads must be built on GRCh38 first. Nil when
    /// the kit has a GRCh37 or GRCh38 genome, is a chip, or holds nothing to build from; else the file that is in the way.
    func healthNeedsBuild(_ workspace: SessionWorkspace, session: WGSSession) -> URL? {
        guard !workspace.isChipSession, !kitCard(for: session).isYTest, let source = healthSource(workspace), !source.isChip,
              source.build != .grch37, source.build != .grch38, source.build != nil,
              buildInputs(workspace, session: session).contains(where: { !$0.isCandidates }) else { return nil }
        return source.url
    }

    /// "Build GRCh38 with minibwa · ~20 min": the button's title wherever health reports wait for that build. The aligner
    /// is named, since the time is that aligner's on this Mac.
    func healthBuildTitle() -> String {
        let build = "Build GRCh38 with \(engine(for: .grch38).title)" + (wholeGenomeTime(.grch38).map { " · \($0)" } ?? "")
        guard let first = downloadsBefore(.grch38) else { return build }
        return "Download \(first.what) · \(DownloadSpeed.text(first.bytes)), then " + build.prefix(1).lowercased() + build.dropFirst()
    }

    /// A reading refused: without consent the Health Report window opens, where it is asked for; else the reason.
    private func refuseHealth(_ why: String, session id: UUID) {
        if HealthModule.isOn, let session = sessions.first(where: { $0.id == id }), healthConsent(session) == nil {
            openWindowAction?(id: HealthReportWindow.id, value: id)
        } else {
            errorMessage = why
        }
    }

    /// Health › Analyze Health (Control-Option-Command-D), and the Health Report's button.
    func findKnownDiseaseVariants() { findKnownDiseaseVariants(on: nil, build: nil) }

    /// The same on a chosen genome (a GRCh38 build named by an export), else the session's best source.
    func findKnownDiseaseVariants(on file: URL?, build chosen: GenomeBuild?) {
        guard let workspace, let session = selectedSession,
              let source = file.map({ ($0, chosen, false) }) ?? healthSource(workspace) else {
            errorMessage = "No genome or chip file in this session yet."
            return
        }
        if let blocked = healthBlocked(session.id) { refuseHealth(blocked, session: session.id); return }
        guard health.isReady else {
            errorMessage = "Download ClinVar first: Settings › Health › Known Disease Variants."
            return
        }
        guard let build = source.build, build == .grch37 || build == .grch38 else {
            errorMessage = "ClinVar gives positions on GRCh37 and GRCh38 only. \(source.url.lastPathComponent) is on \(source.build?.short ?? "an unknown build"): build GRCh38 from it first (Make › Build CRAM…)."
            return
        }
        let file = source.url
        // The kit's genome in cold storage or on a disk not connected (the file its last report was made from): nothing to
        // read. 13 December 2026: PersonP's CRAM gone to Google Drive ran three readings of a missing file, and an
        // empty report of 0 sites took the place of none.
        guard FileManager.default.fileExists(atPath: file.path) else {
            errorMessage = "\(file.lastPathComponent) is not on this Mac now. Bring it back (or connect its disk) to read it; Health › Update from Kept Reads works without it."
            return
        }
        health.began(file)
        Task {
            guard let clinvar = await health.sites(build) else {
                health.ended(file, report: nil, error: "The ClinVar list could not be read: download it again in Settings.")
                return
            }
            if source.isChip { await chipReport(file, workspace: workspace, clinvar: clinvar, session: session.id) }
            else if let vcf = workspace.labGenomeVCF, vcf.url == file { vcfReport(vcf, workspace: workspace, clinvar: clinvar, session: session) }
            else { genomeReport(file, build: build, workspace: workspace, clinvar: clinvar, session: session) }
        }
    }

    /// Health › Update from Kept Reads: the report again on the ClinVar list now downloaded, from the reads kept when the genome
    /// was read: seconds, no run and no file read. Sites the release added since then stay unread (Analyze Health reads them).
    func updateHealthFromKeptReads() {
        guard let workspace, let session = selectedSession, let source = healthSource(workspace) else {
            errorMessage = "No genome in this session yet."
            return
        }
        if let blocked = healthBlocked(session.id) { refuseHealth(blocked, session: session.id); return }
        guard !source.isChip, let build = source.build, build == .grch37 || build == .grch38 else {
            errorMessage = "Kept reads are a genome’s on GRCh37 or GRCh38. A chip’s file is read again in seconds: Analyze Health."
            return
        }
        guard health.isReady else {
            errorMessage = "Download ClinVar first: Settings › Health › Known Disease Variants."
            return
        }
        let file = source.url
        health.began(file)
        Task {
            guard let clinvar = await health.sites(build) else {
                health.ended(file, report: nil, error: "The ClinVar list could not be read: download it again in Settings.")
                return
            }
            let result = await Task.detached { () -> (report: HealthReport, found: Int)? in
                guard let kept = HealthReads.cached(for: file) else { return nil }
                let found = ClinVar.findings(reads: kept.reads, sites: clinvar.sites)
                return (HealthReport(clinvar: clinvar.release, build: build.rawValue, checked: clinvar.sites.count, read: found.read,
                                     findings: found.findings, fromChip: false, keptReadsFrom: kept.madeAt), found.read)
            }.value
            guard let result else {
                health.ended(file, report: nil, error: "No reads were kept for \(file.lastPathComponent): Analyze Health reads the genome once.")
                return
            }
            guard keepsHealthResult(session.id, file: file) else { health.ended(file, report: nil, error: nil); return }
            health.ended(file, report: result.report, error: nil)
            rememberHealthFile(file, build: result.report.build, session: session.id)
            // What was read, never what was found.
            note(.health, "Health updated from kept reads", "\(file.lastPathComponent): \(result.found.formatted()) of \(clinvar.sites.count.formatted()) ClinVar sites in the reads kept earlier (release \(clinvar.release)).",
                 session: session.id)
        }
    }

    /// Every kit with a health report and the person's consent, matched again from the reads kept for it when its report is
    /// of an older ClinVar release: its files in cold storage, on a disk not connected, or here (3 December 2026, the person's
    /// concept: after Optimize the person still gets health updates). No run and no file read; the kit's history says so.
    func updateEveryHealthReport() async {
        guard !Store.isOverridden, health.isReady else { return }
        for session in sessions where healthConsent(session) != nil {
            guard let kept = keptHealthFile(session.id), let build = kept.build, build == .grch37 || build == .grch38 else { continue }
            let file = kept.url
            guard let clinvar = await health.sites(build) else { continue }
            if let current = HealthReport.cached(for: file), current.clinvar == clinvar.release { continue }
            let made = await Task.detached { () -> (report: HealthReport, read: Int)? in
                guard let reads = HealthReads.cached(for: file) else { return nil }
                let found = ClinVar.findings(reads: reads.reads, sites: clinvar.sites)
                return (HealthReport(clinvar: clinvar.release, build: build.rawValue, checked: clinvar.sites.count, read: found.read,
                                     findings: found.findings, fromChip: false, keptReadsFrom: reads.madeAt), found.read)
            }.value
            guard let made else { continue }
            health.ended(file, report: made.report, error: nil)
            // What was read, never what was found.
            note(.health, "Health updated to ClinVar \(clinvar.release) from kept reads",
                 "\(file.lastPathComponent)" + (FileManager.default.fileExists(atPath: file.path) ? "" : " (not on this Mac now)")
                 + ": \(made.read.formatted()) of \(clinvar.sites.count.formatted()) ClinVar sites read; no file read", session: session.id)
        }
    }

    /// A chip: its genotypes at ClinVar's single-base sites, by position (its build checked by position first).
    private func chipReport(_ file: URL, workspace: SessionWorkspace, clinvar: (sites: [ClinVarSite], release: String), session: UUID) async {
        guard let chip = workspace.chips.first(where: { $0.url == file }) else { health.ended(file, report: nil, error: nil); return }
        let manifest = tools.chipManifest
        let result = await Task.detached { () -> (report: HealthReport?, build: String) in
            guard let genotypes = ChipTest.genotypes(chip) else { return (nil, "") }
            var build = "GRCh37"
            if let manifest, let text = Gzip.text(of: manifest),
               let check = ChipTest.buildByPositions(genotypes.positions, panel: SNPPanel.parse(text, name: "23andMe v5")) {
                build = check.onPanelBuild ? "GRCh37 (\(check.matching.formatted()) of \(check.compared.formatted()) positions)" : "not GRCh37"
                if !check.onPanelBuild { return (nil, build) }
            }
            let found = ClinVar.findings(genotypes: genotypes.byPosition, sites: clinvar.sites, isVCF: chip.isVCF)
            return (HealthReport(clinvar: clinvar.release, build: build, checked: clinvar.sites.filter(\.isSNV).count, read: found.read,
                                 findings: found.findings, fromChip: true), build)
        }.value
        guard keepsHealthResult(session, file: file) else { health.ended(file, report: nil, error: nil); return }
        if let report = result.report {
            health.ended(file, report: report, error: nil)
            rememberHealthFile(file, build: report.build, session: session)
            // What was read, never what was found: the findings are the Health Report's (and go when consent is withdrawn).
            note(.health, "Health analyzed", "\(file.lastPathComponent), a chip on \(result.build): \(report.read.formatted()) of \(report.checked.formatted()) ClinVar sites read (release \(clinvar.release)).",
                 session: session)
        } else {
            health.ended(file, report: nil, error: result.build == "not GRCh37"
                         ? "The chip’s positions are not on GRCh37 (checked against 23andMe v5’s): ClinVar’s GRCh37 sites would not line up."
                         : "The chip’s raw data could not be read.")
        }
    }

    /// The lab's VCF of the whole genome: a run reads its records at ClinVar's sites; they become the report as a BAM's calls do.
    private func vcfReport(_ vcf: LabGenomeVCF, workspace: SessionWorkspace, clinvar: (sites: [ClinVarSite], release: String), session: WGSSession) {
        let file = vcf.url
        guard !runs.isRunning, let folders = workspace.folders(for: session), let tools = toolSet else {
            health.ended(file, report: nil, error: runs.isRunning ? "Wait for the run to finish." : "No Results folder or no bundled tools.")
            return
        }
        do {
            let made = try Pipelines.healthReport(vcf: file, sites: clinvar.sites, contigs: vcf.contigs, folders: folders, tools: tools)
            runs.start(made.plan, session: session.id) { [weak self] status in
                guard let self else { return }
                defer { try? FileManager.default.removeItem(at: made.work) }
                guard status == .succeeded, let text = try? String(contentsOf: made.calls, encoding: .utf8) else {
                    health.ended(file, report: nil, error: status == .cancelled ? nil : "The lab’s VCF could not be read: see the run’s log.")
                    return
                }
                guard keepsHealthResult(session.id, file: file) else { health.ended(file, report: nil, error: nil); return }
                // The reads at the sites are kept with the file: a new ClinVar release is applied to them without the file.
                let reads = HealthReads.parse(text)
                let found = ClinVar.findings(reads: reads, sites: clinvar.sites)
                // As for a genome: nothing read is no report.
                guard found.read > 0 else {
                    health.ended(file, report: nil, error: "No ClinVar site was read in \(file.lastPathComponent): see the run’s log.")
                    return
                }
                HealthReads.save(reads, for: file)
                let report = HealthReport(clinvar: clinvar.release, build: vcf.build.rawValue, checked: clinvar.sites.count, read: found.read,
                                          findings: found.findings, fromChip: false)
                health.ended(file, report: report, error: nil)
                rememberHealthFile(file, build: report.build, session: session.id)
                // What was read, never what was found (the Health Report's).
                note(.health, "Health analyzed", "\(file.lastPathComponent), the lab’s VCF on \(vcf.build.short): \(found.read.formatted()) of \(clinvar.sites.count.formatted()) ClinVar sites in it (release \(clinvar.release)).",
                     session: session.id)
            }
        } catch {
            health.ended(file, report: nil, error: error.localizedDescription)
        }
    }

    /// A genome: a run (Run window: Pause, Cancel) reads the genotype at each site; its calls become the report.
    private func genomeReport(_ file: URL, build: GenomeBuild, workspace: SessionWorkspace, clinvar: (sites: [ClinVarSite], release: String), session: WGSSession) {
        guard let source = StatsSource.all(workspace).first(where: { $0.url == file }), let reference = source.reference else {
            health.ended(file, report: nil, error: "The reference FASTA of \(file.lastPathComponent) wasn’t found: put it in the Reference Genome folder.")
            return
        }
        guard !runs.isRunning, let folders = workspace.folders(for: session), let tools = toolSet else {
            health.ended(file, report: nil, error: runs.isRunning ? "Wait for the run to finish." : "No Results folder or no bundled tools.")
            return
        }
        let contigs = workspace.inputs.first { $0.files.first == file }.flatMap(workspace.bamForensics)?.contigs.map(\.name)
            ?? workspace.outputForensics[file.path]?.contigs.map(\.name) ?? []
        do {
            let card = kitCard(for: session)
            let forensics = workspace.inputs.first { $0.files.first == file }.flatMap(workspace.bamForensics) ?? workspace.outputForensics[file.path]
            let made = try Pipelines.healthReport(file, reference: reference, sites: clinvar.sites, contigs: contigs, folders: folders,
                                                  tools: tools, threads: hardware.plan.threads,
                                                  sample: forensics?.readGroups.compactMap(\.sample).first,
                                                  male: card.isFemale ? false : card[.sex]?.hasPrefix("Male") == true ? true : nil)
            runs.start(made.plan, session: session.id) { [weak self] status in
                guard let self else { return }
                defer { try? FileManager.default.removeItem(at: made.work) }
                guard status == .succeeded, let text = try? String(contentsOf: made.calls, encoding: .utf8) else {
                    health.ended(file, report: nil, error: status == .cancelled ? nil : "The genotypes could not be read: see the run’s log.")
                    return
                }
                guard keepsHealthResult(session.id, file: file) else { health.ended(file, report: nil, error: nil); return }
                // The reads at the sites are kept with the file: a new ClinVar release is applied to them without the file.
                let reads = HealthReads.parse(text)
                let found = ClinVar.findings(reads: reads, sites: clinvar.sites)
                // No site read at all is a reading that did not happen (no contig of the file matched, the file went):
                // never kept as a report, which would stand in for the real one and its kept reads.
                guard found.read > 0 else {
                    health.ended(file, report: nil, error: "No ClinVar site was read in \(file.lastPathComponent): see the run’s log.")
                    return
                }
                HealthReads.save(reads, for: file)
                let report = HealthReport(clinvar: clinvar.release, build: build.rawValue, checked: clinvar.sites.count, read: found.read,
                                          findings: found.findings, fromChip: false)
                health.ended(file, report: report, error: nil)
                rememberHealthFile(file, build: report.build, session: session.id)
                // The kit's history: what was read, never what was found (that is the Health Report's).
                note(.health, "Health analyzed", "\(file.lastPathComponent): \(found.read.formatted()) of \(clinvar.sites.count.formatted()) ClinVar sites read (release \(clinvar.release)).",
                     session: session.id)
                // Medicines, then AI predictions, one run after the other (GRCh38 only, like their data).
                if build == .grch38 {
                    analyzeMedicines(file, reference: reference, workspace: workspace, session: session) { [weak self] in
                        self?.analyzePredictions(file, reference: reference, workspace: workspace, session: session)
                    }
                }
            }
        } catch {
            health.ended(file, report: nil, error: error.localizedDescription)
        }
    }
}

/// Settings › Health: ClinVar, what the Health Report reads.
struct ClinVarSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.health
        Section {
            LabeledContent("ClinVar") {
                HStack(spacing: Space.sm) {
                    switch store.state {
                    case .downloading(let build):
                        if let fraction = store.downloadProgress?.fraction {
                            DNAProgressBar(fraction).frame(width: 80)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text("Downloading \(build)" + (store.downloadProgress.map { " · \($0.text)" } ?? "…"))
                            .foregroundStyle(.secondary).monospacedDigit()
                    case .preparing(let build):
                        if let fraction = store.prepareProgress {
                            DNAProgressBar(fraction).frame(width: 80)
                            Text("Keeping \(build)’s pathogenic variants · \(Int((fraction * 100).rounded()))%").foregroundStyle(.secondary).monospacedDigit()
                        } else {
                            ProgressView().controlSize(.small); Text("Keeping \(build)’s pathogenic variants…").foregroundStyle(.secondary)
                        }
                    default:
                        Text(store.release.map { "Release \($0)" } ?? "Not downloaded").foregroundStyle(.secondary)
                        Button(store.isReady ? "Update" : "Download") { store.download() }
                            .help("ClinVar for GRCh37 and GRCh38 from NCBI, about 400 MB; GenACGT keeps its pathogenic variants, 15 MB")
                    }
                }
            }
            if case .failed(let message) = store.state {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
        } header: {
            Heading("Known Disease Variants")
        } note: {
            MoreText("ClinVar (NCBI, public domain): variants that labs have linked to disease.",
                     more: "ClinVar (NCBI, public domain): variants labs report with their clinical meaning. GenACGT looks for the pathogenic and likely pathogenic ones in each kit, in its Health Report. Nothing about your files leaves this Mac.")
        }
    }
}
