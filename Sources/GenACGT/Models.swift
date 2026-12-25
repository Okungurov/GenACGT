import AppKit
import OSLog
import Combine
import Foundation
import GenACGTKit
import SwiftUI

/// The session open in the window. Hardware and tools live in Settings.
enum SidebarSelection: Hashable {
    case session(UUID)
}

extension FolderRole {
    var title: String {
        switch self {
        case .input: "Source"
        case .reference: "Reference Genome"
        case .output: "Results"
        case .scratch: "Temp"
        }
    }

    var detail: String {
        switch self {
        case .input: "The lab’s FASTQ, BAM, or CRAM files: what the kit starts from."
        case .reference: "The reference FASTA and its index files."
        case .output: "Where GenACGT writes BAM, CRAM, FASTQ, and exports when a kit's Source folder can't take them. Each kit's results go into its Source folder's GenACGT subfolder unless you choose another folder for that kit."
        case .scratch: "Temporary files while sorting. On the Mac’s internal disk unless you choose one: internal disks are as a rule much faster. A whole 30x genome needs about 100 GB here."
        }
    }

    var symbol: String {
        switch self {
        case .input: "doc.on.doc"
        case .reference: "books.vertical"
        case .output: "tray.and.arrow.down"
        case .scratch: "internaldrive"
        }
    }

    var menuShortcut: Character {
        switch self {
        case .input: "1"
        case .reference: "2"
        case .output: "3"
        case .scratch: "4"
        }
    }
}

/// Menu state mirrored for SwiftUI Commands, which do not observe @Observable models.
final class MenuState: ObservableObject {
    static let shared = MenuState()
    @Published private(set) var hasSession = false
    @Published private(set) var running = false
    @Published private(set) var paused = false

    /// What the open kit has, for the commands that need it (B3, 21 December 2026: with a FASTQ kit they were on and said
    /// "Something Went Wrong" when chosen); set by `AppModel.updateKitMenu`.
    struct Kit: Equatable { var aligned = false, unalignable = false, mixed = false, bam37 = false, ySource = false, mtSource = false, measured = false }
    @Published private(set) var kit = Kit()

    func update(hasSession: Bool) { if self.hasSession != hasSession { self.hasSession = hasSession } }
    func update(kit: Kit) { if self.kit != kit { self.kit = kit } }
    func update(running: Bool, paused: Bool) {
        if self.running != running { self.running = running }
        if self.paused != paused { self.paused = paused }
    }
}

/// App-wide state that menus, toolbars, and views share.
@Observable
final class AppModel {
    /// The kit ID a run's kit shows in Active, read from its card once (`runKitName`); a card edited during a run keeps
    /// the name it had when the run began.
    @ObservationIgnored var runKitNames: [UUID: String] = [:]
    /// The room the run now starting or going will take on its work's disk (`roomForWork`), shown by the bottom bar's
    /// Disk while a run goes.
    var workReservation: WorkReservation?
    /// Whole-genome builds that were cut off and can go on (`findCutOffBuilds`), the latest first.
    var cutOffBuilds: [CarryOn.Cut] = []
    /// Where the Reference Genome folder is being moved to, while its files move (Settings › Genomes › Move…).
    var referenceMoveTarget: URL?
    /// Replaced when the database moves (Settings › Folders › Database), without a restart.
    private(set) var vault: SessionVault
    let hardware = HardwareMonitor()
    let tools = ToolCatalogModel()
    let runs = RunController()
    /// Files, forensics, and runs of the open kit.
    private(set) var openWorkspace: SessionWorkspace?
    /// The kit a run is being started for when another one is open (`onKit`), read apart from the page. Set only while that
    /// start goes, so `workspace` and `selectedSession` name the kit the run is for everywhere it asks.
    private var workKit: (session: UUID, workspace: SessionWorkspace)?
    /// The kit in work: the open one, or the one a queued or waiting run starts for (`onKit`).
    var workspace: SessionWorkspace? { workKit?.workspace ?? openWorkspace }
    /// Where a session's Source folder seems to have gone (it is not where the session says): found by its files.
    var relocations: [UUID: URL] = [:]
    /// ZIPs of the lab's reads being unpacked now (Problems' Unpack), by path.
    var unpacking: Set<String> = []
    /// The input whose forensics sheet is open.
    var forensicsInput: SequencingInput?
    /// The file Show File Header opens on (a Source row's right-click), else the kit's biggest BAM or CRAM.
    var fileHeaderFile: URL?

    /// Session ▸ Show Reads File Details: the first file in Reads (the Reads tile's … menu has each one).
    func showReadsDetails() {
        forensicsInput = workspace?.inputs.first { workspace?.forensics[$0.id] != nil }
    }
    /// The sheet a Make tile opened: FASTQ, BAM, or Export (Make › Make FASTQ…, Build CRAM…, Export…).
    var makeSheet: MakeSheet?
    /// Edit Session (Command-I) for the open session.
    var showsEditSheet = false
    /// rCRS, the mitochondrion's reference sequence (bundled), for YFull's MTree walk.
    var rCRS: String? {
        if let cachedRCRS { return cachedRCRS }
        guard let url = tools.folder?.appending(path: "haplogroups/rCRS.fa"), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        cachedRCRS = text.split(separator: "\n").filter { !$0.hasPrefix(">") }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return cachedRCRS
    }
    @ObservationIgnored private var cachedRCRS: String?

    /// The background recheck of closed kits on a new YFull tree: which kit, of how many (TreeUpdates.swift).
    var retrace: (done: Int, of: Int, kit: String, id: UUID)?
    @ObservationIgnored var retraceTask: Task<Void, Never>?
    @ObservationIgnored var treeUpdates: Task<Void, Never>?
    /// The hourly offer to free the room of indexes no build used for a day (`IndexSpace`).
    @ObservationIgnored var indexSpaceChecks: Task<Void, Never>?

    /// What the first analysis did once this launch, not at every page read (the MTree asked for).
    @ObservationIgnored var firstAnalysisNoted: Set<String> = []
    /// The paired share of BAMs with no statistics (GenACGT's own BAM of a FASTQ kit), by path: read off the main thread when
    /// the session loads (`readPairedShares`), so Build CRAM's sheet, which asks it while drawing, starts no Process.
    var pairedShares: [String: Double] = [:]
    /// Paths whose paired share is being read now.
    @ObservationIgnored var pairedShareReads: Set<String> = []
    /// Closed kits the recheck on a new tree could not read: their files on a disk not connected. Shown in the bottom bar's
    /// YFull trees help; each is checked when a disk is connected.
    var retraceWaiting: Set<UUID> = []
    /// The main window's width and the session title's (name and haplogroups) in its title bar: Active takes what is
    /// left, so it never pushes itself and + into the title bar's overflow menu (») while GenACGT works.
    var windowWidth: CGFloat = 0
    var titleBarTitleWidth: CGFloat = 0
    /// Bumped when a line of a kit's history is written, so its window reads again.
    var journalVersion = 0
    /// Bumped when a file's problems change, so Source shows them again.
    var fileIssueVersion = 0
    /// Split by Person is going (Y per man, mtDNA profiles).
    var isSplitting = false
    /// Session › Optimize Disk Space.
    var showsOptimize = false
    /// Statistics of the open session's BAM and CRAM files.
    let statsStore = StatsStore()
    let haploStore = HaploStore()
    /// Whose kit is whose, by their DNA (`People.swift`).
    let people = PeopleStore()
    /// Kits found to be one person's while none has a name: the sheet that asks for it.
    var namingPerson: [UUID]?
    let checksums = ChecksumStore()
    let yfull = YFullDownloader()
    /// Whether a newer GenACGT is out (AppUpdates.swift).
    let updater = AppUpdater()
    /// This Mac's speed test and its scores (`SpeedTest.swift`).
    let speedTest = SpeedTest()
    /// ClinVar's lists and each file's health report.
    let health = HealthStore()
    /// Reference genomes being downloaded, and the sheet that starts them.
    /// Reference, Results, and Temp by `FolderRole`'s raw value, as paths: the app's own copy of what the sessions
    /// hold (`sharedFolder`, `rememberSharedFolders`). A test store keeps it in memory only.
    private(set) var appFolders: [String: String] = Store.isOverridden ? [:] : UserDefaults.standard.dictionary(forKey: "folders.shared") as? [String: String] ?? [:] {
        didSet { if !Store.isOverridden, appFolders != oldValue { UserDefaults.standard.set(appFolders, forKey: "folders.shared") } }
    }
    let referenceDownloads = ReferenceDownloader()
    /// Aligner indexes downloaded in place of built (Settings › Folders, a reference's index marks).
    let indexDownloads = IndexDownloader()
    /// The genomes a problem asks for when it opens Download Reference Genomes: listed there and ticked, beside the main ones.
    var wantedReferences: [ReferenceDownload] = []
    /// The requests waiting for a genome, by its id (`offerDownload`), one a kit: each carries on in its own kit when the
    /// genome is in the folder.
    var pendingReferenceActions: [String: [PendingReference]] = [:]
    /// Goes up when a genome is taken back from the Trash, so Settings › Genomes reads its folder again.
    var referencesTakenBack = 0
    /// Genomes `fetchNeededReferences` started this launch, so a failed one is not started again at every look.
    var autoFetchedReferences: Set<String> = []
    /// The look for the Reference folder used before, when none is chosen (`lookForEarlierReferenceFolder`), and its end.
    var referenceSearch: Task<URL?, Never>?
    var referenceSearchDone = false
    /// Run › Export › one file: the Export sheet opens with that item alone ticked (`ExportSheet.Item` raw value).
    var exportOnly: String?
    /// Builds ticked in Build CRAM whose genome and index are being fetched (`prepareBuild`), by `preparingKey`.
    var preparing: [String: PreparingBuild] = [:]
    /// Make › One Click's goal going (`Goals.swift`), and what the last one left to say.
    var goal: GoalState?
    var goalDone: String?
    /// The build that waited at the last quit was started again this launch.
    var resumedWaitingBuild = false
    /// Source folders whose lab files could not be put in a folder this launch, with why: said once in the kit's history,
    /// and not tried again on each refresh (`tuckLabFiles`); Storage › Put the Lab's Files in a Folder… tries again.
    var tuckRefused: [String: String] = [:]
    /// Genomes taken back from the Trash whose MD5 is being checked.
    var takingBack: Set<String> = []
    /// Uninstall GenACGT (Help menu, last).
    var showsUninstall = false
    /// Storage › Export the Kits Table…
    var showsKitsTable = false
    /// A manifest the export sheet opens with (seed data and the self-test).
    var suggestedManifest: URL?

    /// Set by the model and its extensions (kit card, files, runs) only; views read it.
    var sessions: [WGSSession] = []
    var selection: SidebarSelection? {
        didSet {
            MenuState.shared.update(hasSession: openSessionID != nil)
            updateKitMenu()
            // The session that closes keeps its newest facts (haplogroups, Y coverage) for its row in Previous Kits.
            if selection != oldValue, case .session(let closing)? = oldValue, openWorkspace?.sessionID == closing,
               let session = sessions.first(where: { $0.id == closing }) {
                storeKitCard(for: session)
                // Its New badges were seen while it was open.
                clearNew(closing)
            }
            if selection != oldValue { refreshWorkspace(); dropBlankSessions() }
        }
    }
    /// Shown in an alert, then cleared.
    var errorMessage: String?
    /// Optimize is moving files (to the Trash or an archive, off the main thread): a second Free waits for it.
    var isFreeingSpace = false
    /// The files Optimize is moving to an archive now: how far, where, how fast (Active and the Activity window).
    var moving: MovingFiles?
    /// A session waiting for the delete confirmation.
    var pendingDelete: WGSSession?

    /// Set by the main window: opens the Settings window.
    @ObservationIgnored var openSettingsAction: OpenSettingsAction?
    /// Opens a window by its id (Activity), from where no view is at hand (snapshots).
    @ObservationIgnored var openWindowAction: OpenWindowAction?

    func showSettings(_ tab: SettingsTab) {
        settingsTab = tab
        openSettingsAction?()
    }

    /// The Developer window (⌥⌘,) at one of its pages: Hardware or Bundled Tools (C3, 21 December 2026).
    var developerPage: DeveloperWindow.Page = .hardware
    func showDeveloper(_ page: DeveloperWindow.Page) {
        developerPage = page
        openWindowAction?(id: DeveloperWindow.id)
    }

    /// Settings reopens on the last tab. Test and snapshot runs leave it alone.
    var settingsTab: SettingsTab = SettingsTab(rawValue: UserDefaults.standard.string(forKey: "settings.tab") ?? "") ?? .general {
        didSet { if !Store.isOverridden { UserDefaults.standard.set(settingsTab.rawValue, forKey: "settings.tab") } }
    }

    /// Says in the log which tools of an ended GenACGT were stopped.
    static func noteLeftovers(_ found: [OrphanTools.Found]) {
        log.notice("Stopped tools an earlier GenACGT left running: \(found.map(\.text).joined(separator: ", "), privacy: .public)")
    }

    init(vault: SessionVault) {
        self.vault = vault
        // Statistics and haplogroups live in the database, not beside the lab's files; a test store moves only /tmp files.
        FileResults.vault = vault
        let testStore = Store.isOverridden
        FileResults.mayRemoveSidecar = { !testStore || $0.path.hasPrefix("/tmp/") || $0.path.hasPrefix("/private/tmp/") }
        _ = try? vault.markInterruptedRuns()
        // The tools of a run cut off by a crash or Force Quit are still going (launchd is their parent now): stopped, not
        // left holding the Mac's cores and writing into Temp for hours. Those run from an ended launch's own copy were stopped
        // with it (`LaunchTools.snapshot`); here genacgt-bins, which runs from the app, and all of them when no copy could be
        // made. Never with a test store (a real GenACGT may be open).
        if !testStore {
            let orphans = OrphanTools.end(OrphanTools.find(programs: (tools.programs.map(\.url) + [SortBins.locate()].compactMap { $0 } + (tools.port?.programs ?? []))))
            if !orphans.isEmpty { AppModel.noteLeftovers(orphans) }
        }
        reload()
        // The database's own notice (a move to another folder that failed, say).
        if let notice = Store.databaseNotice { errorMessage = notice }
        runs.model = self
        // A new ClinVar release: every kit's report is matched again from the reads kept for it, its files here or not.
        health.onClinVarUpdated = { [weak self] in Task { await self?.updateEveryHealthReport() } }
        indexDownloads.bundledData = tools.folder
        yfull.bundledData = tools.folder
        yfull.seedShipped()
        useDefaultReferenceFolderIfNone()
        if let first = sessions.first { selection = .session(first.id) }
    }

    /// Lab BAMs and CRAMs offered once each per launch: if one was cancelled, it is not started again.
    @ObservationIgnored var offeredIndexes: Set<String> = []
    /// The workspace pass in flight (`refreshWorkspace`), and whether one more was asked for meanwhile.
    @ObservationIgnored private var refreshing: (id: UUID, session: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private var refreshAgain = false

    /// `Pipelines.quickWholeGenomeT2T`; the self-test lowers it to take its tiny kit through the candidates.
    var quickWholeGenomeT2T = Pipelines.quickWholeGenomeT2T
    /// Mark duplicates in every build (Settings).
    var markDuplicates: Bool = UserDefaults.standard.object(forKey: "align.markdup") as? Bool ?? true {
        didSet { if !Store.isOverridden { UserDefaults.standard.set(markDuplicates, forKey: "align.markdup") } }
    }

    // MARK: Workspace

    /// The open kit's facts the menus need (`MenuState.Kit`): asked after each read of its files and each analysis step.
    func updateKitMenu() {
        // A run is being started for a kit that isn't open: the menus are the open one's (`onKit` asks again after).
        guard workKit == nil else { return }
        guard let workspace, let session = selectedSession, workspace.sessionID == session.id else {
            MenuState.shared.update(kit: .init())
            return
        }
        MenuState.shared.update(kit: .init(aligned: !workspace.alignedInputs.isEmpty,
                                           unalignable: !alignedSources(workspace, session: session).isEmpty,
                                           mixed: mixedLabFile != nil, bam37: cramBAM != nil,
                                           ySource: StatsSource.forHaplogroups(workspace) != nil || haploStore.canFindKept(.y, session.id),
                                           mtSource: StatsSource.forMT(workspace) != nil || haploStore.canFindKept(.mt, session.id),
                                           measured: !StatsSource.all(workspace).isEmpty))
    }

    /// Rebuilds the selected session's workspace and reads its files again. One pass at a time: a request while a pass
    /// for the same session goes (a run's end and the folder watcher come together) makes one more pass after it, on what
    /// the session is then; another session's request stops the pass that goes. Two passes at once interleaved at their
    /// awaits: an older read overwrote a newer one, and files told by name could be recorded twice.
    func refreshWorkspace() {
        guard let id = openSessionID, let session = sessions.first(where: { $0.id == id }) else {
            refreshing?.task.cancel()
            refreshing = nil
            openWorkspace = nil
            return
        }
        if let refreshing, refreshing.session == session.id {
            refreshAgain = true
            return
        }
        refreshing?.task.cancel()
        refreshAgain = false
        let workspace = openWorkspace.flatMap { $0.sessionID == session.id ? $0 : nil } ?? SessionWorkspace(sessionID: session.id)
        openWorkspace = workspace
        let pass = UUID()
        // The task starts after this function returns (the main actor), so `refreshing` is set before it reads it.
        let task = Task {
            await refreshPass(session, workspace)
            updateKitMenu()
            guard refreshing?.id == pass else { return }
            refreshing = nil
            if refreshAgain, !Task.isCancelled {
                refreshAgain = false
                refreshWorkspace()
            }
        }
        refreshing = (pass, session.id, task)
    }

    /// What one pass does: the files read, then what follows from them, in order. Stops between steps once another
    /// session's pass has taken over.
    private func refreshPass(_ session: WGSSession, _ workspace: SessionWorkspace) async {
        await workspace.load(session: session, tools: tools, vault: vault)
        guard !Task.isCancelled else { return }
        // Several people's kits loose in Source: no kit yet. Nothing is tucked (all of them into one folder), indexed, stored on
        // the card (twenty people's facts mixed), or analysed until Problems' Split into Kits puts each in its own folder.
        if !workspace.looseKits.isEmpty { return }
        // A kit made since 17 November 2026: the lab's loose files go into a folder of their own, and the page reads it again.
        if session.overrides[Self.tuckKey] == "1", tuckLabFiles(session.id) { refreshAgain = true; return }
        findMovedSource(session)
        dropAppBuildLabHeader(session.id)
        if let current = sessions.first(where: { $0.id == session.id }) { storeKitCard(for: current) }
        rememberLabHeader(session.id)
        syncFileNames(session.id)
        await adoptMadeFiles(session.id)
        guard !Task.isCancelled else { return }
        carryResultsToCRAMs(session.id)
        tidyResults(session.id)
        indexLabFiles(session.id)
        keepIndexes(workspace)
        rememberExistingHealthFile(session.id)
        startFirstAnalysis(session.id)
        // Beside the pass, not in it: the self-test and snapshots wait for the pass alone.
        Task { await readPairedShares(workspace, session: session) }
        await keepSmallFiles(session.id)
    }

    /// Waits for the workspace to finish reading, and for the pass that read it (self-test and snapshots).
    func workspaceLoaded() async {
        try? await Task.sleep(for: .milliseconds(100))
        while openWorkspace?.isLoading == true || refreshing != nil { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Runs `start` for that kit, whichever kit is open: a queued run, or one that waited for a genome or an index, starts long
    /// after it was asked for, and with another kit opened meanwhile it took that kit's reads (found in the code, 23 December
    /// 2026). The kit's files are read again first; when it isn't the open one they are read apart, and the page stays where
    /// the person is. Only what `start` does before it returns sees that kit. False when the kit is gone: nothing started.
    @discardableResult
    func onKit(_ id: UUID, _ start: () -> Void) async -> Bool {
        while let session = sessions.first(where: { $0.id == id }) {
            if openSessionID == id {
                await workspaceLoaded()
                guard openSessionID == id, openWorkspace?.sessionID == id else { continue }
                start()
                return true
            }
            let workspace = SessionWorkspace(sessionID: id)
            await workspace.load(session: session, tools: tools, vault: vault)
            // Opened or deleted while its files were read: looked at again.
            guard openSessionID != id, sessions.contains(where: { $0.id == id }) else { continue }
            workKit = (id, workspace)
            start()
            workKit = nil
            updateKitMenu()
            return true
        }
        return false
    }

    /// Work that waited for a download goes on in its own kit (`onKit`), once no run goes: a run is not started beside
    /// another, so a build whose genome came while the kit's first analysis went was dropped without a word.
    func goOn(in kit: UUID?, _ work: @MainActor () -> Void) async {
        var went = false
        while !went {
            while runs.isRunning || runs.isAdvancing { try? await Task.sleep(for: .seconds(1)) }
            guard let kit else { return work() }
            let here = await onKit(kit) {
                guard !runs.isRunning, !runs.isAdvancing else { return }
                went = true
                work()
            }
            guard here else { return }
        }
    }

    /// The person's answer to a question a run asks before it starts. A run starting for a kit that isn't open asks nothing (the
    /// question would stand over another kit's page): it is not started, and why is said.
    func answersFirstButton(_ alert: NSAlert) -> Bool {
        guard let workKit else { return alert.runModal() == .alertFirstButtonReturn }
        let name = sessions.first { $0.id == workKit.session }?.name ?? "A kit"
        errorMessage = "\(name), not started: \(alert.messageText) \(alert.informativeText) Open that kit and start it there."
        return false
    }

    /// A run is being started for a kit that isn't the open one (`onKit`): no window or sheet of that kit opens over the page.
    var worksOnClosedKit: Bool { workKit != nil }

    // MARK: SNP panels and liftover

    @ObservationIgnored private var cachedChain: ChainFile?

    /// Panels shipped in BundledResources/manifests and panels the person imported.
    func panelEntries() -> [PanelLibrary.Entry] {
        PanelLibrary.entries(bundled: tools.folder?.appending(path: "manifests", directoryHint: .isDirectory),
                             imported: Store.importedPanels)
    }

    /// UCSC hg19ToHg38, bundled in BundledResources/liftover.
    func liftoverChain() async -> ChainFile? {
        if let cachedChain { return cachedChain }
        guard let url = tools.folder?.appending(path: "liftover/hg19ToHg38.over.chain.gz") else { return nil }
        let chain = await Task.detached { ChainFile.load(url) }.value
        cachedChain = chain
        return chain
    }

    enum PanelImportError: LocalizedError {
        case unreadable, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: "GenACGT could not read the file. Use the raw data .txt or .zip as downloaded."
            case .empty: "The file has no rsIDs with chromosome and position. Is it a raw data file?"
            }
        }
    }

    /// Makes a panel from a raw data file the person owns; keeps rsIDs and positions only.
    func importPanel(from url: URL) async throws -> PanelLibrary.Entry {
        let folder = Store.importedPanels
        let panel = await Task.detached { () -> SNPPanel? in
            let text: String?
            if url.pathExtension.lowercased() == "zip" {
                text = ForensicsReaderShim.unzip(url)
            } else if url.pathExtension.lowercased() == "gz" {
                text = Gzip.text(of: url)
            } else {
                text = try? String(contentsOf: url, encoding: .utf8)
            }
            return text.map { SNPPanel.fromRawData($0, name: url.deletingPathExtension().lastPathComponent) }
        }.value
        guard let panel else { throw PanelImportError.unreadable }
        guard !panel.snps.isEmpty else { throw PanelImportError.empty }
        let name = KitIdentity.clean(url.deletingPathExtension().lastPathComponent) + "_" + panel.build.rawValue
        let saved = try PanelLibrary.save(panel, to: folder, fileName: name)
        return PanelLibrary.Entry(url: saved, title: name.replacingOccurrences(of: "_", with: " "), isBuiltIn: false)
    }

    /// Settings › Genomes: builds one index of a reference now. engine nil: the .fai. Runs as a run of the open
    /// (or most recent) session, so it shows in its Run area and history, with Pause and Cancel.
    func indexReference(_ reference: ReferenceStatus, engine: AlignerEngine?) {
        guard !runs.isBusy else {
            errorMessage = "A run is going. Build the index when it has finished."
            return
        }
        if reference.isPlainGzip {
            errorMessage = "\(reference.fasta.lastPathComponent) is packed with plain gzip, which samtools and the aligners can't index. Unpack it (double-click it in Finder, or gunzip), then index the .fa."
            return
        }
        guard let session = selectedSession ?? sessions.max(by: { $0.updatedAt < $1.updatedAt }),
              let tools = toolSet else { return }
        let results = session.kitResultsFolder ?? reference.fasta.deletingLastPathComponent()
        let folders = RunFolders(results: results, scratch: session.tempFolder)
        if selectedSession?.id != session.id { selection = .session(session.id) }
        runs.start(Pipelines.indexReference(reference, engine: engine, folders: folders, tools: tools), session: session.id)
    }

    /// Session ▸ Find Y / mtDNA Haplogroup: the kit's best file for it.
    func findHaplogroup(_ kind: HaploStore.Kind) {
        // The Y from the kit's best file (T2T first), the mtDNA from the same file unless it holds none (`StatsSource.forMT`).
        guard let workspace, let source = kind == .mt ? StatsSource.forMT(workspace) : StatsSource.forHaplogroups(workspace) else {
            // No file here: from what the database kept of the one that is gone.
            guard let session = selectedSession, haploStore.canFindKept(kind, session.id) else {
                errorMessage = "No BAM or CRAM in this session yet, and no reads of one kept in the database."
                return
            }
            let card = kitCard(for: session)
            if kind == .y, card.isFemale || card.yIsFromSplit { return }
            let place: @MainActor @Sendable () -> Void = { [weak self] in
                // The session as it is by then (its card).
                guard let self, let session = sessions.first(where: { $0.id == session.id }) else { return }
                haploStore.findKept(kind, session: session, model: self)
            }
            if kind == .y { yfull.refreshIfNewer(then: place) } else { yfull.refreshMTreeIfNewer(then: place) }
            return
        }
        // A woman has no Y to search (her few Y reads are mismapped); quietly, as searches also start on their own.
        if kind == .y, let session = selectedSession, kitCard(for: session).isFemale {
            return
        }
        // A mixed sample's Y is the split's (each man's own branch): a search of the whole file would give one
        // mixed call and overwrite the men's, so it does not run.
        if kind == .y, let session = selectedSession {
            // The split kept with the file is the proof (it exists from the moment the men were taken apart, at any launch).
            let mixed = personSplit(for: source.url) != nil || statsStore.stats[source.id]?.mixture?.isMixed == true
                || kitCard(for: session).yIsFromSplit
            if mixed { return }
        }
        // On YFull's newest trees (YTree for Y, MTree for mtDNA). A newer one is downloaded first (the check costs a few
        // bytes, every 10 minutes at most).
        if kind == .y {
            yfull.refreshIfNewer { [weak self] in
                guard let self else { return }
                haploStore.find(kind, source: source, model: self)
            }
        } else {
            yfull.refreshMTreeIfNewer { [weak self] in
                guard let self else { return }
                haploStore.find(kind, source: source, model: self)
            }
        }
    }

    /// Full statistics of the file the Statistics section shows.
    func measureFullStatistics() {
        guard let workspace else { return }
        let sources = StatsSource.all(workspace)
        guard let source = sources.first(where: { $0.id == statsStore.selection }) ?? sources.first else {
            errorMessage = "No BAM or CRAM in this session yet."
            return
        }
        statsStore.measure(source, full: true, model: self)
    }

    /// The session's lab file holds DNA of more than one person (Source Health: unusable).
    var isMixedSample: Bool {
        guard let workspace else { return false }
        return workspace.alignedInputs.contains { statsStore.stats[$0.files[0].path]?.mixture?.isMixed == true }
    }

    /// The kit the person has open.
    var openSessionID: UUID? {
        if case .session(let id) = selection { id } else { nil }
    }

    /// The kit in work: the open one, or the one a queued or waiting run starts for (`onKit`).
    var selectedSessionID: UUID? { workKit?.session ?? openSessionID }

    var selectedSession: WGSSession? {
        guard let id = selectedSessionID else { return nil }
        return sessions.first { $0.id == id }
    }

    func reload() {
        perform { sessions = try vault.allSessions() }
        rememberSharedFolders()
        if let id = openSessionID, !sessions.contains(where: { $0.id == id }) {
            selection = sessions.first.map { .session($0.id) }
        }
    }

    // MARK: Sessions

    /// Folders a new session takes from the last one: the same reference and scratch serve every kit.
    /// Reads is the kit's own folder and starts empty; Results follows Reads unless chosen.
    static let sharedFolderRoles: [FolderRole] = [.reference, .output, .scratch]

    /// Folders each session chooses for itself, as a tile on its page. Reference, Results, and Temp are set once in Settings.
    static let sessionFolderRoles: [FolderRole] = [.input]

    /// The folder Settings shows for a shared role: the one the most recent session uses.
    /// Nil for Results means next to the reads; for Temp, the Results folder.
    func sharedFolder(_ role: FolderRole) -> URL? {
        if let url = sessions.sorted(by: { $0.updatedAt > $1.updatedAt }).lazy.compactMap({ $0.folders[role]?.url }).first { return url }
        // No session holds it (a first launch, or every kit deleted): the one kept with the app's settings.
        guard Self.sharedFolderRoles.contains(role), let path = appFolders[role.rawValue] else { return nil }
        // Moved in Finder (to Documents, say): its bookmark finds it, as a session's does.
        if !FileManager.default.fileExists(atPath: path), let moved = Self.followSharedBookmark(role) { return moved }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The shared folders' bookmarks, beside their paths in `appFolders` (UserDefaults folders.sharedBookmarks).
    private static func saveSharedBookmark(_ url: URL?, role: FolderRole) {
        guard !Store.isOverridden else { return }
        var marks = UserDefaults.standard.dictionary(forKey: "folders.sharedBookmarks") as? [String: Data] ?? [:]
        marks[role.rawValue] = url.flatMap { try? $0.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) }
        UserDefaults.standard.set(marks, forKey: "folders.sharedBookmarks")
    }

    private static func followSharedBookmark(_ role: FolderRole) -> URL? {
        guard !Store.isOverridden, let marks = UserDefaults.standard.dictionary(forKey: "folders.sharedBookmarks") as? [String: Data],
              let mark = marks[role.rawValue] else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: mark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The Reference Genome folder a first launch uses: Application Support/GenACGT/Reference, made at once, so the person
    /// is not asked for a folder before the first download. Settings › Folders can change it.
    static var defaultReferenceFolder: URL { Store.supportFolder.appending(path: "Reference", directoryHint: .isDirectory) }

    /// No Reference folder of the person's yet: none, or the default one a first launch made, with no genome in it. Then the
    /// folder used before is looked for (`lookForEarlierReferenceFolder`) before anything is downloaded.
    var referenceFolderUnset: Bool {
        guard let folder = selectedSession?.folders[.reference]?.url ?? sharedFolder(.reference) else { return true }
        return folder.standardizedFileURL == Self.defaultReferenceFolder.standardizedFileURL && ReferenceGuardian.fastaFiles(in: folder).isEmpty
    }

    /// Sets the default Reference Genome folder when the person has none (a first launch), unless a session already holds one.
    func useDefaultReferenceFolderIfNone() {
        guard !Store.isOverridden, appFolders[FolderRole.reference.rawValue] == nil,
              !sessions.contains(where: { $0.folders[.reference] != nil }) else { return }
        let url = Self.defaultReferenceFolder
        guard (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil else { return }
        appFolders[FolderRole.reference.rawValue] = url.path
    }

    /// Settings › Folders › Database › Move…: copies the database into `chosen` (as <chosen>/GenACGT/Kits), checks the copy,
    /// and switches to it at once, with no restart. Refused while a run, a download, or a tree update is going, so nothing
    /// writes to the old file meanwhile. The old files go to the Trash.
    func moveDatabase(to chosen: URL) {
        guard !runs.isBusy, !referenceDownloads.isWorking, !yfull.isWorking else {
            errorMessage = "The kits database can’t move while a run or a download is going. Try again when it has finished."
            return
        }
        let target = DatabaseLocation.folder(in: chosen)
        let source = Store.url
        guard target.appending(path: DatabaseLocation.fileName).standardizedFileURL != source.standardizedFileURL else { return }
        do {
            try DatabaseLocation.copy(from: source, to: target.appending(path: DatabaseLocation.fileName))
            let moved = try SessionVault(url: target.appending(path: DatabaseLocation.fileName))
            vault = moved
            FileResults.vault = moved
            Store.setDatabaseFolder(target)
            for file in DatabaseLocation.files(source) where FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
            }
            reload()
            errorMessage = "The kits database moved to \(target.path). The old files are in the Trash."
        } catch {
            errorMessage = "The database was not moved: \(error.localizedDescription) It stays where it was."
        }
    }

    /// Settings › Folders › Move…: the Reference Genome folder's files go to `new`, then every session points there.
    /// Refused while a download or a run is going, so no file is read or written while it moves.
    /// The files are moved off the main thread (to another disk it is a copy of 20 GB or more: done on the main thread,
    /// the alert stayed on screen until the last file had gone); `referenceMoveTarget` says it is going meanwhile.
    func moveReferenceFolder(to new: URL) async {
        guard let old = sharedFolder(.reference) else { setSharedFolder(new, role: .reference); return }
        guard !referenceDownloads.isWorking, !runs.isBusy, referenceMoveTarget == nil else {
            errorMessage = "The Reference Genome folder can’t move while a reference is downloading or a run is going. Try again when it has finished."
            return
        }
        referenceMoveTarget = new
        defer { referenceMoveTarget = nil }
        do {
            _ = try await Housekeeping.moveReferenceFolder(from: old, to: new)
            setSharedFolder(new, role: .reference)
        } catch {
            errorMessage = "The Reference Genome folder didn’t move: \(error.localizedDescription). Nothing was changed: the files are where they were."
        }
    }

    /// Settings > Folders: one folder for every session (nil goes back to the default).
    func setSharedFolder(_ url: URL?, role: FolderRole) {
        appFolders[role.rawValue] = url?.path
        Self.saveSharedBookmark(url, role: role)
        perform {
            for session in sessions {
                if let url { try vault.setFolder(url, role: role, for: session.id) } else { try vault.clearFolder(role: role, for: session.id) }
            }
            sessions = try vault.allSessions()
        }
        refreshWorkspace()
    }

    /// The shared folders the sessions hold, kept with the app's settings too, so they can be chosen before there is a
    /// session and outlive the sessions: with them only in the sessions' rows, Settings › Folders was greyed out on a
    /// first launch, and deleting the last kit forgot the Reference Genome folder.
    private func rememberSharedFolders() {
        for role in Self.sharedFolderRoles {
            guard let url = sessions.sorted(by: { $0.updatedAt > $1.updatedAt }).lazy.compactMap({ $0.folders[role]?.url }).first,
                  appFolders[role.rawValue] != url.path else { continue }
            appFolders[role.rawValue] = url.path
            Self.saveSharedBookmark(url, role: role)
        }
    }

    /// A blank session waiting for its Source is opened again rather than made twice (a second click on +, say).
    func newSession() {
        if let blank = sessions.first(where: { isBlank($0.id) }) {
            if openSessionID != blank.id { selection = .session(blank.id) }
            return
        }
        perform {
            let session = try makeSession()
            sessions = try vault.allSessions()
            selection = .session(session.id)
        }
    }

    /// Blank sessions (no Source, nothing made, nothing run) other than the open one go: at launch, and when one is left
    /// for another session. They hold nothing to keep.
    func dropBlankSessions() {
        let blanks = sessions.filter { $0.id != openSessionID && isBlank($0.id) }
        guard !blanks.isEmpty else { return }
        perform {
            for session in blanks { try vault.delete(session.id) }
            sessions = try vault.allSessions()
        }
    }

    /// A session with the shared folders (Reference, Results, Temp) of the most recent one, and no Reads yet.
    func makeSession() throws -> WGSSession {
        let previous = sessions.sorted { $0.updatedAt > $1.updatedAt }
        let session = try vault.createSession(name: SessionNaming.nextName(existing: sessions.map(\.name)))
        note(.session, "Kit added", session: session.id)
        // Its results go beside the lab's files (<Source>/GenACGT) unless the person chooses another folder for this kit.
        try vault.setOverride(session.id, key: WGSSession.resultsPlaceKey, value: WGSSession.besideSource)
        try vault.setOverride(session.id, key: Self.tuckKey, value: "1")
        for role in Self.sharedFolderRoles {
            let kept = appFolders[role.rawValue].map { URL(fileURLWithPath: $0, isDirectory: true) }
            if let url = (previous.lazy.compactMap({ $0.folders[role]?.url }) + [kept].compactMap { $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                try vault.setFolder(url, role: role, for: session.id)
            }
        }
        return session
    }

    /// The panel for Results, when a run has nowhere to write. Starts in the Reads folder.
    func askForResultsFolder(_ session: WGSSession) {
        Task {
            if let url = await FolderPicker.choose(role: .output, current: session.folders[.input]?.url ?? lastFolder(.output, for: session),
                                                   message: session.folders[.input] == nil
                                                       ? "Where should GenACGT save the results?"
                                                       : "GenACGT can’t write into the Source folder. Where should it save the results?") {
                setResultsFolder(url, for: session.id)
            }
        }
    }

    /// Where the folder panel opens: this session's folder, else the one chosen last in any session.
    func lastFolder(_ role: FolderRole, for session: WGSSession) -> URL? {
        session.folders[role]?.url ?? sessions.sorted { $0.updatedAt > $1.updatedAt }.lazy.compactMap { $0.folders[role]?.url }.first
    }

    /// An override just written to the vault, mirrored in memory without reading every session again.
    func cacheOverride(_ id: UUID, key: String, value: String) {
        if let index = sessions.firstIndex(where: { $0.id == id }) { sessions[index].overrides[key] = value }
    }

    /// byHand: typed by the person (the title bar, a Previous Kits row, Edit Session); GenACGT never names that session
    /// again. Clearing the name ("New Session") hands it back: the Source folder's name.
    func rename(_ id: UUID, to name: String, byHand: Bool = false) {
        // A session that is gone (a blank one dropped while its name field still saved) has nothing to rename.
        guard sessions.contains(where: { $0.id == id }) else { return }
        let old = sessions.first { $0.id == id }?.name
        perform {
            if byHand { try vault.setOverride(id, key: Self.typedNameKey, value: name == SessionNaming.base ? nil : "1") }
            try vault.rename(id, to: name)
            sessions = try vault.allSessions()
        }
        if let old, old != name { note(.edit, "Renamed to \(name)", "Was \(old)" + (byHand ? "" : "; named after its Source folder"), session: id) }
        if byHand, name == SessionNaming.base, let session = sessions.first(where: { $0.id == id }) { storeKitCard(for: session) }
    }

    static let typedNameKey = "name.typed"

    func setNotes(_ id: UUID, to notes: String) {
        perform {
            try vault.setNotes(id, to: notes)
            sessions = try vault.allSessions()
        }
        note(.edit, notes.isEmpty ? "Notes cleared" : "Notes", notes, session: id)
    }

    /// Asks first when Settings > General says so.
    func requestDelete(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if UserDefaults.standard.object(forKey: "confirmDelete") as? Bool ?? true {
            pendingDelete = session
        } else {
            delete(id)
        }
    }

    func delete(_ id: UUID, results: Bool = false) {
        pendingDelete = nil
        perform { try vault.delete(id, results: results) }
        reload()
    }

    // MARK: Folders

    /// Another session that holds this kit: its Reads is this folder, inside it, or around it, or holds the same read files (name and size).
    func sessionUsingReads(_ url: URL, except id: UUID?) -> WGSSession? {
        let others = sessions.filter { $0.id != id }
        if let same = others.first(where: { $0.folders[.input].map { Self.sameKit(url, $0.url) } ?? false }) { return same }
        return others.first { Self.sameKit(url, $0.folders[.input]?.url, byFiles: true) }
    }

    /// A session whose Source is gone and whose recorded files lie in `url` (`KitRelocation.movedRoot`), with its old folder.
    func sessionMovedHere(_ url: URL, except id: UUID?) -> (WGSSession, String)? {
        for session in sessions where session.id != id {
            if let reads = session.folders[.input]?.url, FileManager.default.fileExists(atPath: reads.path) { continue }
            let records = ((try? vault.artifacts(for: session.id)) ?? []).map { (path: $0.path, size: $0.size) }
            if let old = KitRelocation.movedRoot(records: records, in: url) { return (session, old) }
        }
        return nil
    }

    /// Two Reads folders of one kit: the same folder, one inside the other, or (byFiles) the same read files.
    static func sameKit(_ a: URL, _ b: URL?, byFiles: Bool = false) -> Bool {
        guard let b else { return false }
        let pa = canonicalPath(a), pb = canonicalPath(b)
        if pa == pb || pa.hasPrefix(pb + "/") || pb.hasPrefix(pa + "/") { return true }
        guard byFiles, FileManager.default.fileExists(atPath: b.path) else { return false }
        let files = readFiles(a)
        return !files.isEmpty && !files.isDisjoint(with: readFiles(b))
    }

    private static func canonicalPath(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
    private static func readFiles(_ url: URL) -> Set<String> {
        Set(InputScanner.scan(url).flatMap(\.files).map { "\($0.lastPathComponent)|\(InputScanner.size($0))" })
    }

    /// Nothing in the session yet but its name: no Reads, no files made, no runs.
    private func isBlank(_ id: UUID) -> Bool {
        sessions.first { $0.id == id }?.folders[.input] == nil
            && ((try? vault.artifacts(for: id)) ?? []).isEmpty && ((try? vault.runs(for: id)) ?? []).isEmpty
    }

    /// One session per kit. Reads chosen in a session:
    /// - a kit loaded before opens its own session again (with its files and history); a blank session it was chosen in goes;
    /// - a new kit, in a session that already holds another one, gets a new session; the old one closes into Previous Kits;
    /// - otherwise the session takes the folder (a blank session, or its own folder moved).
    func loadReads(_ url: URL, from id: UUID?) {
        // A kit moved by hand to another place whose session lost its Source: that session takes the folder, its records
        // following (14 December 2026: a kit moved between disks in the Finder and opened again made a second session).
        if sessionUsingReads(url, except: id) == nil, let (moved, old) = sessionMovedHere(url, except: id) {
            let blank = id.map(isBlank) ?? false
            followRecords(of: moved, from: old, to: url.standardizedFileURL.path)
            setFolder(url, role: .input, for: moved.id)
            note(.moved, "Kit found in its new place", "From \(old) to \(url.path)", session: moved.id)
            selection = .session(moved.id)
            if blank, let id, sessions.contains(where: { $0.id == id }) {
                perform { try vault.delete(id) }
                reload()
            }
            return
        }
        if let existing = sessionUsingReads(url, except: id) {
            let blank = id.map(isBlank) ?? false
            selection = .session(existing.id)
            // Leaving a blank session already drops it (`dropBlankSessions`); it is deleted here only when still there.
            if blank, let id, sessions.contains(where: { $0.id == id }) {
                perform { try vault.delete(id) }
                reload()
            }
            return
        }
        let current = id.flatMap { id in sessions.first { $0.id == id } }
        if let current, let reads = current.folders[.input]?.url {
            // The same folder chosen again: its bookmark is made anew and the kit read again (a folder deleted and made again
            // at the same path, 27 November 2026, stayed "gone" while the old bookmark named the deleted one).
            if Self.canonicalPath(reads) == Self.canonicalPath(url) { setFolder(url, role: .input, for: current.id); return }
            // The kit's own folder for the lab's files (<Source>/<kit>, `LabFolder`), chosen or narrowed to: the kit stays at its
            // Source, read again. Taken as Source, it left the lab's files loose in it, and the next tuck put them one folder
            // deeper, each time the kit was chosen in Open Kit again (13 December 2026).
            if let tucked = LabFolder.folder(in: reads, name: current.name), Self.canonicalPath(tucked) == Self.canonicalPath(url) {
                setFolder(reads, role: .input, for: current.id)
                return
            }
            // A different kit while the old folder is still there. The same kit (a folder around or inside it, the same
            // read files) or a folder that is gone (the kit moved) stays in this session with the new folder.
            if FileManager.default.fileExists(atPath: reads.path), !Self.sameKit(url, reads, byFiles: true) {
                perform {
                    let session = try makeSession()
                    try vault.setFolder(url, role: .input, for: session.id)
                    sessions = try vault.allSessions()
                    selection = .session(session.id)
                }
                return
            }
        }
        if let current {
            setFolder(url, role: .input, for: current.id)
        } else {
            perform {
                let session = try makeSession()
                try vault.setFolder(url, role: .input, for: session.id)
                sessions = try vault.allSessions()
                selection = .session(session.id)
            }
        }
    }

    /// File › Open Kit…: the Reads folder of a kit, from any page. Same rules as the Reads tile.
    func openKit() {
        Task {
            let start = selectedSession.flatMap { lastFolder(.input, for: $0) } ?? sharedFolder(.input)
            guard let url = await FolderPicker.choose(role: .input, current: start, message: "Choose a kit’s folder, or the lab’s CRAM, BAM, or FASTQ file. A kit loaded before opens its session again.", files: true) else { return }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                loadReads(SourceFolder.narrowed(url), from: selectedSessionID)
            } else {
                openKit(file: url, from: selectedSessionID)
            }
        }
    }

    /// One file of reads opened as a kit (Open Kit…, Open With, the Dock icon, a drop on Source; #9): its folder when that is
    /// the kit's own, else, once the person agrees, a folder made beside it for the file and the files named after it
    /// (`SingleFileKit`). Never in iCloud: there the person makes the folder.
    func openKit(file url: URL, from session: UUID?) {
        switch SingleFileKit.plan(for: url) {
        case .folder(let folder):
            loadReads(folder, from: session)
        case .notReads:
            errorMessage = "\(url.lastPathComponent) is not a file of reads. Open Kit takes a kit’s folder, or the lab’s CRAM, BAM, or FASTQ file."
        case .separate(let folder, let moves):
            let names = moves.map(\.from.lastPathComponent)
            if KitRelocation.isCloud(url) {
                errorMessage = "\(url.lastPathComponent) lies beside other files in \(url.deletingLastPathComponent().lastPathComponent). Make a folder for it, move it there with its index, and open that folder."
                return
            }
            let alert = NSAlert()
            alert.messageText = "Put \(url.lastPathComponent) in a folder of its own?"
            alert.informativeText = "A kit is a folder: GenACGT reads it and writes what it makes beside the lab’s files. \(url.deletingLastPathComponent().lastPathComponent) holds other files too, so GenACGT can make the folder \(folder.lastPathComponent) there and move \(names.count == 1 ? "the file" : names.joined(separator: ", ")) into it. A rename on the same disk: nothing is copied or changed."
            alert.addButton(withTitle: "Make Folder and Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do {
                try SingleFileKit.separate(folder: folder, moves: moves)
            } catch {
                errorMessage = "\(url.lastPathComponent) could not be moved into \(folder.lastPathComponent): \(error.localizedDescription) Nothing was moved."
                return
            }
            loadReads(folder, from: session)
        }
    }

    func setFolder(_ url: URL, role: FolderRole, for id: UUID) {
        perform {
            try vault.setFolder(url, role: role, for: id)
            sessions = try vault.allSessions()
        }
        refreshWorkspace()
    }

    func clearFolder(_ role: FolderRole, for id: UUID) {
        perform {
            try vault.clearFolder(role: role, for: id)
            sessions = try vault.allSessions()
        }
        refreshWorkspace()
    }

    /// Opens the folder panel for the selected session; Results and Temp go to every session.
    func chooseFolder(_ role: FolderRole) {
        if !Self.sessionFolderRoles.contains(role) {
            Task {
                if let url = await FolderPicker.choose(role: role, current: sharedFolder(role)),
                   role != .reference || CloudFolder.confirmForReferences(url) { setSharedFolder(url, role: role) }
            }
            return
        }
        guard let session = selectedSession else { return }
        Task {
            if let url = await FolderPicker.choose(role: role, current: lastFolder(role, for: session)) {
                if role == .input { loadReads(url, from: session.id) } else { setFolder(url, role: role, for: session.id) }
            }
        }
    }

    /// Follows moved folders (bookmarks) and saves their new paths.
    func refreshFolderLocations(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        let before = session.folders.mapValues(\.path)
        perform {
            for ref in session.folders.values { try vault.refreshLocation(of: ref, in: id) }
            let updated = try vault.session(id: id)
            if updated.folders.mapValues(\.path) != before { sessions = try vault.allSessions() }
        }
    }

    /// Runs a database change. A session that is gone (deleted, or a blank one dropped while its name field still saved)
    /// needs no alert: there is nothing left to change. Every error goes into the system log (Console: com.genacgt.app).
    func perform(_ body: () throws -> Void, file: String = #fileID, line: Int = #line) {
        do { try body() } catch {
            Self.log.error("\(file, privacy: .public):\(line, privacy: .public) \(String(describing: error), privacy: .private)")
            if case VaultError.notFound = error { reload(); return }
            errorMessage = error.localizedDescription
        }
    }

    static let log = Logger(subsystem: "com.genacgt.app", category: "errors")
}

/// unzip -p for raw data downloads.
enum ForensicsReaderShim {
    nonisolated static func unzip(_ url: URL) -> String? {
        SystemTool.output("/usr/bin/unzip", ["-p", url.path]).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// A build ticked in Build CRAM while what it needs comes.
struct PreparingBuild {
    var target: AppModel.BuildTarget
    var input: BuildInput
    var engine: AlignerEngine
}

/// A run's work on one disk: about how much it will write there, and the disk's free room when it began.
struct WorkReservation: Equatable {
    var folder: URL
    var bytes: Int64
    var freeAtStart: Int64

    /// How much of it is written by now, from the disk's free room (never more than the room planned).
    func written(freeNow: Int64) -> Int64 { min(bytes, max(0, freeAtStart - freeNow)) }
}

