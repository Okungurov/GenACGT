import AppKit
import GenACGTKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Health Reports are a module a person turns on in Settings › Health: GenACGT is a genealogy app first, and a health
/// reading of someone's genome is a choice. Off, nothing about health shows (no Health Report row, no Problem asking
/// for a GRCh38 build for it, no Health reports use in Source Quality); on, Settings › Health downloads what it reads
/// with (ClinVar today; medicines, AlphaMissense, and the rest as they come).
enum HealthModule {
    static let key = "health.enabled"
    /// When the person last turned the module on, having read that it is at their own risk.
    static let acceptedKey = "health.riskAccepted"
    /// Snapshots, seed data, and the self-test see it on, so its pages are checked, unless started with `-health.enabled NO`
    /// (the README's picture shows the app as it comes).
    static var isOn: Bool {
        UserDefaults.standard.bool(forKey: key)
            || Store.isOverridden && UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key] == nil
    }

    static let riskTitle = "Turn On Health Reports?"
    static let riskText = "GenACGT is a tool for research and education, not a medical device, and it comes without health data. "
        + "Turning this on lets you download public databases (ClinVar, PharmCAT, AlphaMissense) and run them on your own genome, "
        + "on your own Mac. What they report may be wrong or incomplete, and it is not a diagnosis. You use it at your own risk: "
        + "GenACGT and its authors give no warranty and take no responsibility for what you decide from it. Confirm anything that "
        + "matters with an NHS clinical test through your GP."

    /// Turns the module on only once the person has read that it is at their own risk (2 December 2026, the person's rule),
    /// every time it is turned on, from Settings, the switch under In one click, or a Health Report in one click. True: on.
    @discardableResult
    static func turnOn() -> Bool {
        if isOn { return true }
        let alert = NSAlert()
        alert.messageText = riskTitle
        alert.informativeText = riskText
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Turn On at My Own Risk")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: acceptedKey)
        UserDefaults.standard.set(true, forKey: key)
        return true
    }

}

/// The module's switch, in Settings › Health and under In one click: on asks first (`HealthModule.turnOn`), off turns it
/// off at once; it is drawn again after the question, so a Cancel leaves it off on screen too.
struct HealthModuleToggle: View {
    @AppStorage(HealthModule.key) private var enabled = false
    @State private var asked = 0

    var body: some View {
        Toggle("Health Reports", isOn: Binding(get: { HealthModule.isOn }, set: { on in
            if on { HealthModule.turnOn() } else { enabled = false }
            asked += 1
        }))
        .id("\(enabled)-\(asked)")
    }
}

/// The person's agreement to a health reading of their kit, kept with the session (override health.consent).
struct HealthConsent: Codable, Equatable {
    var at: Date
    var person: String
    var traitsAndRisks: Bool
}

extension AppModel {
    static let healthConsentKey = "health.consent"

    func healthConsent(_ session: WGSSession) -> HealthConsent? {
        session.overrides[Self.healthConsentKey].flatMap { try? JSONDecoder().decode(HealthConsent.self, from: Data($0.utf8)) }
    }

    func recordHealthConsent(_ id: UUID, person: String, traitsAndRisks: Bool = false) {
        let consent = HealthConsent(at: .now, person: person, traitsAndRisks: traitsAndRisks)
        guard let text = (try? JSONEncoder().encode(consent)).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        perform { try vault.setOverride(id, key: Self.healthConsentKey, value: text) }
        cacheOverride(id, key: Self.healthConsentKey, value: text)
        note(.health, "Consent to a health reading", "\(person) agreed to a health reading of this kit\(traitsAndRisks ? ", Traits and Risks included" : "").", session: id)
        goalConsentGiven(id)
    }

    /// Why a health reading of this kit may not start now, or nil: the module off, no consent (the Health Report window asks
    /// for it), or a sample of more than one person. Asked wherever a reading starts (the menu, its shortcut, the window, a goal).
    func healthBlocked(_ id: UUID) -> String? {
        guard HealthModule.isOn else { return "Health reports are off: turn them on in Settings › Health." }
        guard let session = sessions.first(where: { $0.id == id }), healthConsent(session) != nil else {
            return "The person’s consent comes first: give it in the Health Report window."
        }
        if workspace?.sessionID == id, statsStore.stats.values.contains(where: { $0.mixture?.isMixed == true }) {
            return "This sample holds more than one person’s DNA: a Health Report would mix them."
        }
        return nil
    }

    /// A reading that ended after its consent was withdrawn: what it wrote goes, and it is not shown.
    func keepsHealthResult(_ id: UUID, file: URL) -> Bool {
        if let session = sessions.first(where: { $0.id == id }), healthConsent(session) != nil { return true }
        for kind in SessionVault.healthKinds { FileResults.remove(kind, for: file) }
        health.forget(file)
        return false
    }

    /// Consent withdrawn: the kit's health findings leave the database, and its history says so (not what they were).
    func withdrawHealthConsent(_ id: UUID) {
        // A reading going for this kit stops; one that ends meanwhile keeps nothing (`keepsHealthResult`).
        if runs.runningSession == id, runs.runningKind == .health { runs.cancel() }
        if let workspace, workspace.sessionID == id, let source = healthSource(workspace) {
            FileResults.remove("health", for: source.url)
            FileResults.remove(HealthReads.kind, for: source.url)
            FileResults.remove("pharmcat", for: source.url)
            FileResults.remove("alphamissense", for: source.url)
            health.forget(source.url)
        }
        // Every file under the kit's folders, not only the one open: a result kept for a file that was moved or copied counts too.
        perform { try vault.removeHealthResults(for: id) }
        perform { try vault.setOverride(id, key: Self.healthConsentKey, value: nil) }
        if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].overrides[Self.healthConsentKey] = nil }
        note(.health, "Consent to a health reading withdrawn", "The kit's health findings were removed from this Mac.", session: id)
    }

    /// The person's name for the report: as named at consent, else the kit card's Person, else the session's name.
    func healthPerson(_ session: WGSSession) -> String {
        healthConsent(session)?.person ?? kitCard(for: session)[.person].flatMap { $0.isEmpty ? nil : $0 } ?? session.name
    }

    /// What the PDF says, from the open session's report and what the session knows of its file.
    func healthDocument(_ workspace: SessionWorkspace, session: WGSSession) -> HealthReportDocument? {
        guard let source = healthSource(workspace), let report = health.reports[source.url.path] else { return nil }
        let card = kitCard(for: session)
        let coverage = statsStore.stats[source.url.path]?.meanDepth ?? card.coverage
        let test = source.isChip ? "Microarray" : "Whole genome" + (coverage.map { String(format: " · %.1fx", $0) } ?? "")
        let forensics = workspace.inputs.first { $0.files.first == source.url }.flatMap(workspace.bamForensics) ?? workspace.outputForensics[source.url.path]
        let aligner = forensics?.aligner.map { record in
            record.version.map { record.label.contains($0) ? record.label : "\(record.label) \($0)" } ?? record.label
        }
        let bcftools = tools.versions["bcftools"] ?? "bcftools"
        // Whose calls the report reads: the lab's own VCF, a chip's genotypes, or GenACGT's reading of the genome.
        let caller = workspace.labGenomeVCF?.url == source.url ? "The lab’s own calls (\(source.url.lastPathComponent)), their records at ClinVar’s sites"
            : source.isChip ? "The chip’s genotypes at ClinVar’s single-base sites"
            : "\(bcftools): mpileup at ClinVar's sites (-q 20 -Q 20 -d 500, allele depths), call -m, a man’s X and Y with one copy"
        let version = AppUpdater.shownText
        var document = HealthReportDocument(person: healthPerson(session), lab: card.knownLab, kitID: card[.kitID], test: test, coverage: source.isChip ? nil : coverage,
                                    file: source.url.lastPathComponent, report: report, quality: card[.health], aligner: aligner, caller: caller,
                                    appVersion: version, medicines: health.medicines[source.url.path], inheritance: health.inheritance(),
                                    male: card.isFemale ? false : card[.sex]?.hasPrefix("Male") == true ? true : nil,
                                    predictions: health.predictions[source.url.path], proteinGenes: health.proteinGenes())
        document.benign = health.benign()
        return document
    }

    /// Medicines: PharmCAT on a GRCh38 genome, after its ClinVar reading (Analyze Health does both). Needs PharmCAT
    /// (Settings › Health) and Java 17 or newer.
    func analyzeMedicines(_ file: URL, reference: URL, workspace: SessionWorkspace, session: WGSSession, then next: @escaping () -> Void = {}) {
        guard healthBlocked(session.id) == nil, health.isPharmCATReady, let folders = workspace.folders(for: session), let tools = toolSet else { next(); return }
        let card = kitCard(for: session)
        let forensics = workspace.inputs.first { $0.files.first == file }.flatMap(workspace.bamForensics) ?? workspace.outputForensics[file.path]
        let sample = forensics?.readGroups.compactMap(\.sample).first
        let male: Bool? = card.isFemale ? false : card[.sex]?.hasPrefix("Male") == true ? true : nil
        health.medicinesBegan(file)
        Task {
            guard let java = health.javaURL() else {
                health.medicinesEnded(file, report: nil, error: "PharmCAT’s Java is not downloaded yet: Settings › Health › PharmCAT › Download, then Analyze Again.")
                next()
                return
            }
            guard !runs.isRunning else {
                health.medicinesEnded(file, report: nil, error: "Another run started meanwhile. Analyze Again when it ends.")
                return
            }
            do {
                let plan = try PharmCAT.plan(file: file, reference: reference, sample: sample, male: male, data: HealthStore.pharmcatFolder,
                                             java: java, folders: folders, tools: tools, cyrius: health.cyrius, threads: hardware.plan.threads)
                runs.start(plan, session: session.id) { [self] status in
                    guard keepsHealthResult(session.id, file: file) else { health.medicinesEnded(file, report: nil, error: nil); return }
                    let report = status == .succeeded ? MedicinesReport.cached(for: file) : nil
                    health.medicinesEnded(file, report: report, error: report == nil && status != .cancelled ? "PharmCAT didn’t finish: see the run’s log." : nil)
                    if report != nil { note(.health, "Medicines analyzed", "PharmCAT \(PharmCAT.version) on \(file.lastPathComponent).", session: session.id) }
                    if status != .cancelled { next() }
                }
            } catch {
                health.medicinesEnded(file, report: nil, error: error.localizedDescription)
            }
        }
    }

    /// AI predictions: AlphaMissense on a GRCh38 genome, after its medicines (Analyze Health does all three).
    func analyzePredictions(_ file: URL, reference: URL, workspace: SessionWorkspace, session: WGSSession) {
        guard healthBlocked(session.id) == nil, health.isAlphaMissenseReady, !runs.isRunning, let folders = workspace.folders(for: session), let tools = toolSet else { return }
        let card = kitCard(for: session)
        let forensics = workspace.inputs.first { $0.files.first == file }.flatMap(workspace.bamForensics) ?? workspace.outputForensics[file.path]
        let sample = forensics?.readGroups.compactMap(\.sample).first
        let male: Bool? = card.isFemale ? false : card[.sex]?.hasPrefix("Male") == true ? true : nil
        do {
            let plan = try AlphaMissense.plan(file: file, reference: reference, sample: sample, male: male, data: HealthStore.alphaMissenseFolder,
                                              folders: folders, tools: tools, threads: hardware.plan.threads)
            health.predictionsBegan(file)
            runs.start(plan, session: session.id) { [self] status in
                guard keepsHealthResult(session.id, file: file) else { health.predictionsEnded(file, report: nil, error: nil); return }
                let report = status == .succeeded ? PredictionsReport.cached(for: file) : nil
                health.predictionsEnded(file, report: report, error: report == nil && status != .cancelled ? "AlphaMissense’s lookup didn’t finish: see the run’s log." : nil)
                if report != nil { note(.health, "AI predictions made", "AlphaMissense on \(file.lastPathComponent).", session: session.id) }
            }
        } catch {
            health.predictionsEnded(file, report: nil, error: error.localizedDescription)
        }
    }

    /// Health › Health Report…: the open kit's window, or Settings › Health while the module is off.
    func openHealthReport() {
        guard HealthModule.isOn else { showSettings(.health); return }
        guard let id = selectedSessionID else { return }
        openWindowAction?(id: HealthReportWindow.id, value: id)
    }
}

/// The kit's Health Report: what its genome says about health, by the person's question, each finding in one place,
/// and the PDF for their GP. A window of its own: long, kept open beside the kit while its sources are read, and
/// private (no finding shows on the kit's page, in Previous Kits, or in their snapshots).
struct HealthReportWindow: View {
    static let id = "health-report"
    @Environment(AppModel.self) private var model
    let sessionID: UUID
    @State private var consentPerson = ""
    @State private var consentGiven = false
    @State private var exporting = false
    @State private var exported: URL?
    @State private var withdrawing = false

    var body: some View {
        Group {
            if let session = model.sessions.first(where: { $0.id == sessionID }) {
                content(session)
                    .navigationTitle("Health Report — \(model.healthPerson(session))")
            } else {
                NothingHere("Kit Not Found", systemImage: "questionmark.folder", description: Text("This kit’s session is gone."))
            }
        }
        .frame(minWidth: 560, idealWidth: 680, minHeight: 480, idealHeight: 720)
        .noInitialFocus()
    }

    @ViewBuilder
    private func content(_ session: WGSSession) -> some View {
        if model.selectedSessionID != sessionID {
            ContentUnavailableView {
                NothingHereTitle("Open the Kit First", systemImage: "folder")
            } description: {
                Text("The Health Report reads the open kit’s files.").ownLabel()
            } actions: {
                Button("Open \(session.name)") { model.selection = .session(sessionID) }
            }
        } else if let workspace = model.workspace, workspace.sessionID == sessionID {
            if model.healthConsent(session) == nil {
                consent(session)
            } else {
                report(workspace, session: session)
            }
        } else {
            ProgressView("Reading the kit…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Consent

    private func consent(_ session: WGSSession) -> some View {
        Form {
            Section {
                Text("A Health Report reads this kit’s genome for variants known to cause disease (ClinVar), and makes a PDF for the person to take to their GP. Genetic data is special category data under UK GDPR: read it only with the person’s agreement.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Person", text: $consentPerson, prompt: Text(model.kitCard(for: session)[.person] ?? session.name))
                Toggle("\(consentPerson.isEmpty ? (model.kitCard(for: session)[.person] ?? session.name) : consentPerson) agreed to a health reading of this kit", isOn: $consentGiven)
            } header: {
                Heading("Consent")
            } note: {
                Text("Kept with the kit and noted in its history. Withdrawing it later removes the kit’s findings from this Mac.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Record Consent") {
                        model.recordHealthConsent(sessionID, person: consentPerson.isEmpty ? (model.kitCard(for: session)[.person] ?? session.name) : consentPerson)
                    }
                    .buttonStyle(OwnButton(prominent: true))
                    .disabled(!consentGiven)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Report

    @ViewBuilder
    private func report(_ workspace: SessionWorkspace, session: WGSSession) -> some View {
        let store = model.health
        let source = model.healthSource(workspace)
        let document = model.healthDocument(workspace, session: session)
        VStack(spacing: 0) {
            HStack(spacing: Space.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.healthPerson(session)).ownTitle(system: .headline)
                    Text([document?.test, source?.url.lastPathComponent, document.map { "ClinVar \($0.report.clinvar)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.own(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Space.sm)
                actions(workspace, session: session, document: document)
            }
            .padding(Space.md)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.md) {
                    // What goes on now, each in a view of its own: their progress redraws them alone, not the findings.
                    HealthPreparing(sessionID: sessionID)
                    HealthRunProgress(sessionID: sessionID, onGRCh38: source?.build == .grch38 && source?.isChip == false)
                    state(workspace, session: session, source: source)
                    if let document {
                        Text(document.summary).font(.own(.callout))
                        if document.isThin, let coverage = document.coverage {
                            Label(String(format: "This genome was read at %.1fx: most positions have few reads, so most findings are uncertain.", coverage),
                                  systemImage: "exclamationmark.triangle")
                                .warning()
                        }
                        // No sections: the line after the list shows it (an empty report showed Medicines twice).
                        if let first = document.sections.first, first.section != .discuss { MedicinesSection(workspace: workspace, document: document) }
                        ForEach(document.sections, id: \.section) { group in
                            VStack(alignment: .leading, spacing: Space.sm) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Palette.bases(in: group.section.title)).ownTitle()
                                    Text(group.section.subtitle).font(.own(.caption)).foregroundStyle(.secondary)
                                }
                                ForEach(group.findings) { HealthFindingRow(finding: $0, build: document.report.build, meaning: document.meaning(of: $0), nextStep: document.nextStep(of: $0)) }
                            }
                            if group.section == .discuss { MedicinesSection(workspace: workspace, document: document) }
                        }
                        if document.sections.isEmpty { MedicinesSection(workspace: workspace, document: document) }
                        PredictionsSection(workspace: workspace, document: document)
                    }
                    Text(HealthReportDocument.purpose + " " + HealthReportDocument.yourChoice + " " + HealthReportDocument.notADiagnosis).font(.own(.caption)).foregroundStyle(.secondary)
                }
                .padding(Space.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: source?.url.path) { if let source { store.load(source.url) } }
        .sheet(isPresented: $exporting) {
            if let document {
                ExportHealthReportSheet(document: document, sessionID: sessionID, folder: Self.defaultFolder(session)) { exported = $0 }
                    .themed()
            }
        }
        .confirmationDialog("Withdraw consent for \(model.healthPerson(session))?", isPresented: $withdrawing, titleVisibility: .visible) {
            Button("Withdraw and Remove Findings", role: .destructive) { model.withdrawHealthConsent(sessionID) }
        } message: {
            Text("The kit’s health findings are removed from this Mac. PDFs already exported stay where they were saved.")
        }
    }

    /// Where Save… opens: the kit's own folder (its results, beside the lab's files as a rule), else its Source.
    static func defaultFolder(_ session: WGSSession) -> URL? {
        [session.kitResultsFolder, session.folders[.input]?.url].compactMap { $0 }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @ViewBuilder
    private func actions(_ workspace: SessionWorkspace, session: WGSSession, document: HealthReportDocument?) -> some View {
        let store = model.health
        let source = model.healthSource(workspace)
        let mixed = model.statsStore.stats.values.contains { $0.mixture?.isMixed == true }
        // Reading the genome again needs its file here; a report kept for a file in cold storage still opens, exports, and updates.
        if let source, FileManager.default.fileExists(atPath: source.url.path), !store.isRunning(source.url), store.isReady,
           model.healthNeedsBuild(workspace, session: session) == nil, !mixed {
            Button(document == nil ? "Analyze Health" : "Analyze Again") { model.findKnownDiseaseVariants() }
                .disabled(model.runs.isBusy)
                .help("Read this kit’s genome at ClinVar’s pathogenic variants (Control-Option-Command-D)")
        }
        if document != nil {
            Button("Export PDF…") { exporting = true }
                .buttonStyle(OwnButton(prominent: true))
                .help("See the report as a PDF, then save it for the person to take to their GP")
        }
        if let exported {
            ShareButton(url: exported)
        }
        Menu("More", systemImage: "ellipsis.circle") {
            Button("Withdraw Consent…") { withdrawing = true }
        }
        .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Withdraw the person’s consent and remove the kit’s findings")
    }

    /// What stands between the kit and a report, said once, with its fix.
    @ViewBuilder
    private func state(_ workspace: SessionWorkspace, session: WGSSession, source: (url: URL, build: GenomeBuild?, isChip: Bool)?) -> some View {
        let store = model.health
        if model.statsStore.stats.values.contains(where: { $0.mixture?.isMixed == true }) {
            Label("This sample holds more than one person’s DNA: a Health Report would mix them.", systemImage: "xmark.octagon")
                .failure()
        } else if source == nil {
            NothingHere("No Genome or Chip", systemImage: "doc.questionmark",
                                   description: Text("The Health Report reads a whole-genome BAM or CRAM on GRCh37 or GRCh38, a lab’s VCF, or a chip’s raw data."))
        } else if !store.isReady, let source, store.reports[source.url.path] == nil {
            // On its way: HealthPreparing above says how far.
            if !store.isWorking {
                HStack {
                    Label("The Health Report reads ClinVar, which is not downloaded yet (about 400 MB, kept as 15 MB).", systemImage: "arrow.down.circle")
                    Spacer()
                    Button("Download ClinVar") { store.download() }
                }
            }
        } else if model.healthNeedsBuild(workspace, session: session) != nil, let source, store.reports[source.url.path] == nil {
            HStack {
                Label("Health reports read GRCh37 or GRCh38; this kit’s genome is on \(source.build?.short ?? "another build").", systemImage: "exclamationmark.triangle")
                    .warning(.body)
                Spacer()
                Button(model.healthBuildTitle()) { model.buildWholeGenome(.grch38) }.disabled(model.runs.isBusy)
            }
        } else if let source, store.isRunning(source.url) {
            // A genome's reading is a run, which HealthRunProgress above shows; before it starts ClinVar's list is read.
            if source.isChip || !model.runs.isRunning(session: sessionID) {
                HStack(spacing: Space.sm) {
                    ProgressView().controlSize(.small)
                    Text(source.isChip ? "Reading the chip at ClinVar’s positions…" : "Reading ClinVar’s list…")
                        .foregroundStyle(.secondary)
                }
            }
        } else if let source, let error = store.error(source.url) {
            Label(error, systemImage: "exclamationmark.triangle").warning(.body)
        } else if let source, store.reports[source.url.path] == nil {
            ContentUnavailableView {
                NothingHereTitle("Not Analyzed Yet", sign: .file(.report))
            } actions: {
                Button("Analyze Health") { model.findKnownDiseaseVariants() }.disabled(model.runs.isBusy)
                    .help("Reads \(source.url.lastPathComponent) at ClinVar’s known disease variants: minutes for a genome, seconds for a chip")
            }
        } else if let source, let release = store.release, let report = store.reports[source.url.path], release > report.clinvar {
            HStack {
                Label("ClinVar has a newer release (\(release)) than this reading (\(report.clinvar)).", systemImage: "arrow.clockwise")
                Spacer()
                Button("Analyze Again") { model.findKnownDiseaseVariants() }.disabled(model.runs.isBusy)
            }
        }
    }
}

/// One finding, the way the PDF says it.
private struct HealthFindingRow: View {
    let finding: HealthFinding
    let build: String
    let meaning: String
    let nextStep: String

    var body: some View {
        let site = finding.site
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Text(Palette.bases(in: site.gene ?? "Gene not named")).font(.strong(.body))
                Text(finding.conditionText).font(.own(.callout)).lineLimit(2)
            }
            Text([finding.copiesText, finding.readsText, "\(site.significance) · \(finding.starsText)"].compactMap { $0 }.joined(separator: " · "))
                .font(.own(.caption)).foregroundStyle(.secondary)
            HStack(spacing: Space.sm) {
                Text("\(finding.positionText) (\(build))")
                    .font(.own(.caption)).textSelection(.enabled)
                if let url = finding.clinVarURL { Link("ClinVar \(site.variation)", destination: url).font(.own(.caption)) }
                if let rsid = site.rsid, let url = finding.dbSNPURL { Link(rsid, destination: url).font(.own(.caption)) }
                if finding.doubt == nil, let url = finding.geneReviewsURL { Link("GeneReviews", destination: url).font(.own(.caption)) }
            }
            if let doubt = finding.doubt {
                Label("Uncertain: \(said(doubt))", systemImage: "questionmark.circle").warning(.caption)
            }
            Text(meaning).font(.own(.callout)).fixedSize(horizontal: false, vertical: true)
            Text(nextStep).font(.own(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
        .accessibilityElement(children: .combine)
    }
}

/// Export PDF…: the PDF as it will print, its options beside it (a password, AI predictions), then Save… into the kit's
/// folder unless another is chosen. The preview lives in memory only: nothing is written until Save.
struct ExportHealthReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let document: HealthReportDocument
    let sessionID: UUID
    let folder: URL?
    let saved: (URL) -> Void
    @State private var protect = true
    @State private var password = ""
    @State private var predictions = false
    @State private var preview: PDFDocument?

    var body: some View {
        HStack(spacing: 0) {
            PDFPreview(document: preview)
                .frame(minWidth: 520, minHeight: 640)
            Divider()
            options.frame(width: 320)
        }
        .frame(idealWidth: 880, idealHeight: 760)
        .task(id: predictions) { preview = PDFDocument(data: HealthReportPDF.render(document, predictions: predictions)) }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save…") { export() }.disabled(protect && password.count < 4)
            }
        }
        .noInitialFocus()
    }

    private var options: some View {
        Form {
            Section {
                Toggle("Protect with a Password", isOn: $protect)
                if protect {
                    SecureField("Password", text: $password)
                }
                if !document.shownPredictions.isEmpty {
                    Toggle("Include AI Predictions (AlphaMissense)", isOn: $predictions)
                        .help("A model’s predictions are for a clinical geneticist more than a GP; the window always shows them")
                }
            } header: {
                Heading("Export Health Report")
            } note: {
                Text((protect ? "Send the password apart from the file: by a call or a text message, not in the same email." : "Anyone who has the file can read it.")
                     + (folder.map { " Save… opens in this kit’s folder (\($0.lastPathComponent)); you can choose another." } ?? ""))
            }
        }
        .formStyle(.grouped)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = document.fileName
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try HealthReportPDF.render(document, password: protect ? password : nil, predictions: predictions).write(to: url, options: .atomic)
            model.note(.health, "Health Report exported", "\(url.lastPathComponent)\(protect ? ", protected with a password" : "")", session: sessionID)
            saved(url)
            dismiss()
        } catch {
            model.errorMessage = "Unable to save the Health Report: \(error.localizedDescription)"
        }
    }
}

/// The PDF as Preview shows it: pages one under another, scaled to the width.
struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument?

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}

/// Share…: the exported PDF through macOS (Mail, Messages, AirDrop). GenACGT itself sends nothing.
private struct ShareButton: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share…", target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.bezelStyle = .push
        button.toolTip = said("Send the exported PDF with Mail, Messages, or AirDrop")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.url = url }
    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject {
        var url: URL
        init(url: URL) { self.url = url }
        @objc func share(_ sender: NSButton) {
            NSSharingServicePicker(items: [url]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
    }
}

/// The kit page's one line about health: whether a report exists and where it opens. No finding, no count: the page
/// is seen by anyone at the screen.
struct HealthReportRow: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let session: WGSSession

    var body: some View {
        // A Big Y reads the Y alone, which no health report reads; a Y capture's genome is too thin for one.
        if !model.kitCard(for: session).isYTest, hasSomething { row }
    }

    /// Files in Source, a build of GenACGT's that is still there (its record alone is history), or a report kept from before.
    private var hasSomething: Bool {
        !workspace.inputs.isEmpty || model.keptHealthFile(session.id) != nil
            || model.healthSource(workspace).map { FileManager.default.fileExists(atPath: $0.url.path) } == true
    }

    @ViewBuilder
    private var row: some View {
        let store = model.health
        let source = model.healthSource(workspace)
        let status: String = {
            if model.healthConsent(session) == nil { return "Needs the person’s consent" }
            if let source, let report = store.reports[source.url.path] { return "Analyzed \(report.madeAt.formatted(date: .abbreviated, time: .omitted)) · ClinVar \(report.clinvar)" }
            if model.healthNeedsBuild(workspace, session: session) != nil { return "Needs a GRCh38 build" }
            return "Not analyzed yet"
        }()
        HStack(spacing: Space.sm) {
            SignView(sign: .file(.report), side: 18)
            Text(Palette.bases(in: "Health Report")).font(.strong(.subheadline))
            HealthRowWork(sessionID: session.id)
            Spacer(minLength: 0)
            Button("Open Health Report…") { model.openHealthReport() }
                .smallControls()
                .help("Open this kit’s Health Report in its own window (Control-Command-H)")
        }
        // Where the report stands is said on hover, not on the page (23 December 2026, the person).
        .help(status)
        .accessibilityHint(status)
        .padding(Space.sm)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .gridProbe("health-report", area: "session", edge: "lead")  // one left edge with Source (21 December 2026, the person: the set-in step read as crooked)
        .task(id: source?.url.path) { if let source { store.load(source.url) } }
    }
}

/// The Health Report row's line: what goes on for the report now (a download, the reading), else nothing. A view of its own,
/// so the downloads' progress redraws it alone.
private struct HealthRowWork: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID

    var body: some View {
        if let part = model.health.workingPart {
            HStack(spacing: Space.xs) {
                if let fraction = part.fraction { DNAProgressBar(fraction).frame(width: 60) } else { ProgressView().controlSize(.mini) }
                Text("\(part.title): \(part.detail)").font(.own(.caption)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        } else if let active = model.runs.active, active.record.sessionID == sessionID, active.plan.kind == .health {
            HStack(spacing: Space.xs) {
                DNAProgressBar(active.estimate().fraction).frame(width: 60)
                Text(active.plan.title).font(.own(.caption)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

/// What a health report reads with, while any of it is on its way (or the Health Report goal waits for it): one line each,
/// how far, from where, and what starts once they are here, so nobody takes the wait for a hang.
private struct HealthPreparing: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID

    var body: some View {
        let store = model.health
        // The goal's reading itself is shown by HealthRunProgress.
        let goal = model.goal.flatMap { $0.kind == .health && $0.session == sessionID && $0.last != "analyze" ? $0 : nil }
        if store.isPreparing || goal != nil {
            VStack(alignment: .leading, spacing: Space.sm) {
                HeadingLabel(goal?.step ?? "Getting what the Health Report reads with", systemImage: goal == nil ? "arrow.down.circle" : "gearshape.2")
                    .font(.strong(.callout))
                Text(goal != nil ? "GenACGT goes on by itself: each step starts when the one before ends, and Analyze Health once these are here. You can close this window meanwhile; Active in the title bar shows how far."
                                 : "Analyze Health once ClinVar is here. Active in the title bar shows how far.")
                    .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(store.parts) { part in
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Group {
                            switch part.stage {
                            case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            case .failed: Image(systemName: "exclamationmark.triangle.fill").modifier(WarningSign())
                            case .missing: Image(systemName: "circle").foregroundStyle(.tertiary)
                            case .working: Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                            }
                        }
                        .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(part.title).font(.own(.callout))
                            Text(part.detail).font(.own(.caption)).foregroundStyle(part.stage == .failed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            if part.stage == .working {
                                if let fraction = part.fraction { DNAProgressBar(fraction) } else { ProgressView().progressViewStyle(.linear) }
                            }
                        }
                    }
                }
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
        }
    }
}

/// The kit's health reading while it runs: ClinVar's sites, then (on GRCh38) medicines and AI predictions, each a run of its
/// own; how far the one going is and its time left. A view of its own: a run's log lines redraw it alone.
private struct HealthRunProgress: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID
    let onGRCh38: Bool

    var body: some View {
        if let active = model.runs.active, active.record.sessionID == sessionID, active.plan.kind == .health {
            let title = active.plan.title
            let part = title.hasPrefix("Medicines") ? 2 : title.hasPrefix("AI predictions") ? 3 : 1
            let parts = onGRCh38 ? 3 : 1
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Palette.bases(in: parts > 1 ? "Reading the genome · part \(part) of \(parts)" : "Reading the genome"))
                        .font(.strong(.callout))
                    Spacer()
                    TimelineView(.periodic(from: active.record.startedAt, by: 1)) { context in
                        Text(remaining(active.estimate(at: context.date).total)).font(.own(.caption)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                DNAProgressBar(active.progress.fraction ?? active.estimate().fraction)
                Text(title + " · step \(active.stepIndex + 1) of \(active.stepCount): \(active.stepTitle)"
                     + (active.progress.detail.map { " · \($0)" } ?? ""))
                    .font(.own(.caption)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                if part < parts {
                    Text(part == 1 ? "Then medicines (PharmCAT) and AI predictions (AlphaMissense), each by itself." : "Then AI predictions (AlphaMissense), by itself.")
                        .font(.own(.caption)).foregroundStyle(.tertiary)
                }
            }
            .padding(Space.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
        }
    }
}

/// Settings › Health: the module, off until turned on, and what it reads with.
struct HealthSettings: View {
    @AppStorage(HealthModule.key) private var enabled = false

    var body: some View {
        Section {
            HealthModuleToggle()
        } note: {
            Text("Reads a genome for variants known to cause disease, on this Mac only, and makes a PDF for the person’s GP. Off, GenACGT shows nothing about health. " + HealthReportDocument.yourChoice + " " + HealthReportDocument.purpose)
        }
        if enabled || Store.isOverridden {
            ClinVarSettings()
            PharmCATSettings()
            AlphaMissenseSettings()
        }
    }
}

/// The Health Report's Medicines: genes that change how medicines work, each with its guidelines' advice; the usual
/// results in one line; what this genome can't tell.
private struct MedicinesSection: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let document: HealthReportDocument

    var body: some View {
        let store = model.health
        let source = model.healthSource(workspace)
        VStack(alignment: .leading, spacing: Space.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Palette.bases(in: HealthReportSection.medicines.title)).ownTitle()
                Text(HealthReportSection.medicines.subtitle).font(.own(.caption)).foregroundStyle(.secondary)
            }
            if let medicines = document.medicines {
                ForEach(medicines.notable) { gene in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Text(Palette.bases(in: gene.gene)).font(.strong(.body))
                            Text("\(gene.diplotype) · \(gene.phenotypeText)").font(.own(.callout))
                        }
                        ForEach(medicines.advice(for: gene.gene)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: Space.sm) {
                                    Text(Palette.bases(in: item.drug.capitalized)).font(.own(.callout))
                                    Text(item.classification.isEmpty ? "\(item.source) guideline" : "\(item.source) guideline · \(said(item.classification))")
                                        .font(.own(.caption)).foregroundStyle(.secondary)
                                    if let url = item.url.flatMap(URL.init(string:)) { Link("Guideline", destination: url).font(.own(.caption)) }
                                    if let pmid = item.pmids.first, let url = URL(string: "https://pubmed.ncbi.nlm.nih.gov/\(pmid)/") {
                                        Link("PMID \(pmid)", destination: url).font(.own(.caption))
                                    }
                                }
                                Text(item.text).font(.own(.callout)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text("The guidelines’ words, not GenACGT’s advice. Don’t start, stop, or change a medicine yourself: show this to your GP or pharmacist.")
                            .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Space.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
                }
                if !medicines.usual.isEmpty {
                    Text("Usual results: " + medicines.usual.map { "\($0.gene) \($0.diplotype)" }.joined(separator: ", "))
                        .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !medicines.notCalled.isEmpty {
                    Text("Not determined from this genome: " + medicines.notCalled.map(\.gene).joined(separator: ", "))
                        .font(.own(.caption)).foregroundStyle(.secondary)
                }
            } else if let source, store.isMedicinesRunning(source.url) {
                HStack(spacing: Space.sm) { ProgressView().controlSize(.small); Text("PharmCAT is reading the genes…").foregroundStyle(.secondary) }
            } else if let source, let error = store.medicinesErrors[source.url.path] {
                Label(error, systemImage: "exclamationmark.triangle").warning()
            } else if document.report.build != "GRCh38" {
                Text("Medicines read a genome on GRCh38 (PharmCAT’s positions); this one is on \(document.report.build).").font(.own(.callout)).foregroundStyle(.secondary)
            } else if !store.isPharmCATReady {
                HStack {
                    Text("Medicines need PharmCAT (about 80 MB with its Java).").font(.own(.callout)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Settings › Health") { model.showSettings(.health) }
                }
            } else {
                Text("Analyze Again reads the medicines too.").font(.own(.callout)).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings › Health: PharmCAT, what the Medicines section reads.
struct PharmCATSettings: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let store = model.health
        Section {
            LabeledContent("PharmCAT \(PharmCAT.version)") {
                HStack(spacing: Space.sm) {
                    switch store.pharmcatState {
                    case .downloading(let file):
                        if let fraction = store.pharmcatProgress?.fraction { DNAProgressBar(fraction).frame(width: 80) } else { ProgressView().controlSize(.small) }
                        Text("Downloading \(file)" + (store.pharmcatProgress.map { " · \($0.text)" } ?? "…")).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    case .preparing(let what): ProgressView().controlSize(.small); Text("Checking and unpacking \(said(what))…").foregroundStyle(.secondary).lineLimit(1)
                    default:
                        Text(store.isPharmCATReady ? "Ready" : "Not downloaded").foregroundStyle(.secondary)
                        if !store.isPharmCATReady {
                            Button("Download") { store.downloadPharmCAT() }
                                .help("PharmCAT’s program and positions from its GitHub release (about 32 MB), and its own Java from Adoptium (Temurin, about 48 MB): the Mac’s Java is never used")
                        }
                    }
                }
            }
            if case .failed(let message) = store.pharmcatState {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
            LabeledContent("CYP2D6 (Cyrius \(Cyrius.version))") {
                HStack(spacing: Space.sm) {
                    switch store.cyriusState {
                    case .preparing: ProgressView().controlSize(.small); Text("Installing…").foregroundStyle(.secondary)
                    default:
                        Text(store.cyrius == nil ? "Not installed" : "Ready").foregroundStyle(.secondary)
                        if store.cyrius == nil {
                            Button("Install") { store.installCyrius() }
                                .help("Make GenACGT’s own Python and install Cyrius (Illumina) and what it needs from PyPI, a few minutes")
                        }
                    }
                }
            }
            if case .failed(let message) = store.cyriusState {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
        } header: {
            Heading("Medicines")
        } note: {
            MoreText("PharmCAT matches genes to the CPIC and DPWG prescribing guidelines; Cyrius reads CYP2D6. Both work on this Mac.",
                     more: "PharmCAT (PharmGKB and ClinPGx, Mozilla Public License 2.0) matches a genome’s genes to CPIC’s and DPWG’s prescribing guidelines. It reads a genome on GRCh38 and runs on its own Java (Eclipse Temurin, GPL-2.0 with the Classpath Exception), downloaded with it: nothing to install. CYP2D6, which a VCF can’t tell because of its copies and its look-alike CYP2D7, is called by Cyrius (Illumina, PolyForm Strict License 1.0.0: free for noncommercial use) from the BAM; Install downloads it from PyPI. Nothing about your files leaves this Mac.")
        }
    }
}

/// The Health Report's AI predictions: AlphaMissense's, marked as a model's, below the classified findings.
private struct PredictionsSection: View {
    @Environment(AppModel.self) private var model
    let workspace: SessionWorkspace
    let document: HealthReportDocument

    var body: some View {
        let store = model.health
        let source = model.healthSource(workspace)
        let shown = document.shownPredictions
        if !shown.isEmpty || source.map({ store.isPredictionsRunning($0.url) || store.predictionsErrors[$0.url.path] != nil }) == true {
            VStack(alignment: .leading, spacing: Space.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HeadingLabel(HealthReportSection.predicted.title, systemImage: "sparkles").ownTitle()
                    Text(HealthReportSection.predicted.subtitle).font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let source, store.isPredictionsRunning(source.url) {
                    HStack(spacing: Space.sm) { ProgressView().controlSize(.small); Text("AlphaMissense is looking up the coding variants…").foregroundStyle(.secondary) }
                } else if let source, let error = store.predictionsErrors[source.url.path] {
                    Label(error, systemImage: "exclamationmark.triangle").warning()
                }
                ForEach(shown, id: \.hit.id) { item in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Text(Palette.bases(in: item.gene)).font(.strong(.body))
                            Text("\(item.hit.protein) · \(String(format: "%.3f", item.hit.score))").font(.own(.callout))
                            Text("AI prediction").font(.own(.caption)).foregroundStyle(.secondary)
                        }
                        HStack(spacing: Space.sm) {
                            Text("\(item.hit.chrom):\(item.hit.position) \(item.hit.ref)>\(item.hit.alt) (GRCh38) · \(item.hit.altReads) of \(item.hit.depth) reads")
                                .font(.own(.caption)).textSelection(.enabled)
                            if let url = item.hit.uniProtURL { Link("UniProt", destination: url).font(.own(.caption)) }
                            if let url = item.hit.alphaFoldURL { Link("AlphaFold", destination: url).font(.own(.caption)) }
                        }
                        Text(document.meaning(of: item.hit, gene: item.gene)).font(.own(.callout)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Space.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quinary))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Settings › Health: AlphaMissense, what the AI predictions read.
struct AlphaMissenseSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.health
        Section {
            LabeledContent("AlphaMissense") {
                HStack(spacing: Space.sm) {
                    switch store.alphaMissenseState {
                    case .downloading:
                        if let fraction = store.alphaMissenseProgress?.fraction { DNAProgressBar(fraction).frame(width: 80) } else { ProgressView().controlSize(.small) }
                        Text("Downloading" + (store.alphaMissenseProgress.map { " · \($0.text)" } ?? " about 640 MB…")).foregroundStyle(.secondary).monospacedDigit()
                    default:
                        Text(store.isAlphaMissenseReady ? "Ready" : "Not downloaded").foregroundStyle(.secondary)
                        if !store.isAlphaMissenseReady {
                            Button("Download") { store.downloadAlphaMissense() }
                                .help("AlphaMissense’s GRCh38 predictions from Zenodo, about 640 MB")
                        }
                    }
                }
            }
            if case .failed(let message) = store.alphaMissenseState {
                Label(message, systemImage: "exclamationmark.triangle").warning(.body)
            }
        } header: {
            Heading("AI Predictions")
        } note: {
            MoreText("AlphaMissense (Google DeepMind, CC BY 4.0): a model’s guess at which protein changes do harm.",
                     more: "AlphaMissense (Google DeepMind, CC BY 4.0) predicts how likely each change to a protein is to harm it. GenACGT looks up a genome’s coding variants in it on this Mac; the Health Report shows them as a model’s predictions, below ClinVar’s classified findings. Nothing about your files leaves this Mac.")
        }
    }
}
