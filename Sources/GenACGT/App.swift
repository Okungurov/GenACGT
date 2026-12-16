import AppKit
import GenACGTKit
import SwiftUI

// GenACGT
//   GenACGT                      the app
//   APP_STORE=<file> GenACGT     use another session database (tests, experiments)
//   APP_SNAPSHOT=<dir> GenACGT   save a PNG of every sidebar page and Settings tab in light and dark mode, then quit
//   APP_SEED=1 GenACGT           fill an empty /tmp store with sample sessions (tools/snap.sh)
//   GenACGT --selftest           run the self-test on a /tmp store and quit with 0 or 1 (tools/selftest.sh)
//   GENACGT_BIN_DIR=<dir> GenACGT use bundled tools from another folder
//   APP_ACCENT=<id> GenACGT      run with another accent from Theme.all (UI/Theme.swift)
//   APP_GRID=1 GenACGT           draw the 8 pt grid and the layout probes over the window

@main
struct GenACGTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @ObservedObject private var menu = MenuState.shared

    init() {
        // Launched with malloc's large cache off (Info.plist LSEnvironment): that stays this process's, its tools start
        // without it (`MallocLargeCache`).
        let off = MallocLargeCache.isOffForThisProcess
        MallocLargeCache.keepToThisProcess()
        AppModel.log.notice("malloc's large cache \(off ? "off" : "on", privacy: .public) for GenACGT itself")
        // One copy per database, then the database itself, both before SwiftUI builds the window (13 December 2026).
        // A second copy downloaded into the same files as the first (#23). And `openVault`'s alert for a database that
        // doesn't open needs a run loop of its own: run from a lazy @State during SwiftUI's first update, it aborted in
        // AttributeGraph and was never seen (#22).
        Store.claimDatabase()
        // This launch's tools, cloned out of the app before anything finds them: a `brew upgrade` that swaps GenACGT.app
        // under a run no longer changes the tools its later steps start (#25).
        if ProcessInfo.processInfo.environment[BinaryCatalog.overrideKey]?.isEmpty != false,
           let bundled = BinaryCatalog.locate(resourceURL: Bundle.main.resourceURL),
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
           let copy = LaunchTools.snapshot(of: bundled, into: caches.appending(path: "com.genacgt.app/tools", directoryHint: .isDirectory)) {
            setenv(BinaryCatalog.overrideKey, copy.path, 1)
        }
        _model = State(initialValue: AppModel(vault: Store.openVault()))
    }

    var body: some Scene {
        Window("GenACGT", id: "main") {
            ContentView()
                .environment(model)
                .themed()
                .overlay { if GridOverlay.enabled { GridOverlay() } }
                .frame(minWidth: 760, minHeight: 480)
                .remembersFrame("GenACGT.main")
        }
        .defaultSize(width: 1100, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            ToolbarCommands()
            // The standard About panel, with who made GenACGT and what it carries under whose licence.
            CommandGroup(replacing: .appInfo) {
                Button("About GenACGT") { AboutPanel.show() }
                // Asks GitHub for the newest release and says how to update (Homebrew); nothing is installed by itself.
                Button("Check for Updates…") { Task { await model.updater.check(announce: true) } }
                    .keyboardShortcut("u", modifiers: [.command, .option])
            }
            // Uninstall lives at the end of the Help menu, far from Settings and Quit, so no one picks it by mistake.
            CommandGroup(after: .help) {
                Button("Licences and Notices") { AboutPanel.showLicences() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
                    .help("The licence texts GenACGT ships, and the list of the programs and data it carries")
                Button("Make Problem Report…") { model.makeProblemReport() }
                    .keyboardShortcut("/", modifiers: [.command, .option])
                Divider()
                Button("Uninstall GenACGT…") { model.showsUninstall = true }
                    .keyboardShortcut(.delete, modifiers: [.command, .option, .shift])
            }
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }
                    .keyboardShortcut("n")
                Button("Open Kit…") { model.openKit() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Session") {
                ForEach(FolderRole.allCases) { role in
                    Button("Choose \(role.title) Folder…") { model.chooseFolder(role) }
                        .keyboardShortcut(KeyEquivalent(role.menuShortcut), modifiers: [.command, .option])
                        .disabled(AppModel.sessionFolderRoles.contains(role) && !menu.hasSession)
                }
                Button("Choose This Kit’s Results Folder…") { model.chooseKitResultsFolder() }
                    .keyboardShortcut("3", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession)
                Button("Save This Kit’s Results Beside Source") {
                    if let session = model.selectedSession, session.overrides[WGSSession.resultsPlaceKey] != WGSSession.besideSource { model.setResultsFolder(nil, for: session.id) }
                }
                .keyboardShortcut("4", modifiers: [.command, .option, .control])
                .disabled(!menu.hasSession)
                Button("Download Reference Genomes…") { model.showSettings(.references) }
                    .keyboardShortcut("d", modifiers: [.command, .option])
                    .disabled(!menu.hasSession)
                Divider()
                Button("Show Hidden Header Facts") { HeaderFacts.setHidden(nil, false) }
                    .keyboardShortcut("h", modifiers: [.command, .option, .shift])
                Button("Show Hidden Previous Kits Columns") { DrawerColumn.setHidden(nil, false) }
                    .keyboardShortcut("e", modifiers: [.command, .option, .shift])
                Button("Show or Hide Previous Kits") {
                    NotificationCenter.default.post(name: .toggleEarlierSessions, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                Button("Write Kit Card into Files…") { model.showsEditSheet = true }
                    .keyboardShortcut("i")
                    .disabled(!menu.hasSession)
                Button("Show Source File Details…") { model.showReadsDetails() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(!menu.hasSession)
                Button("Show Source Quality") { model.revealSourceHealth() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(!menu.hasSession)
                // The kit's history in a window of its own (20 November 2026: the Journal menu and its filters went with
                // the journal's noise; a few dozen lines need no filter).
                Button("Show Kit History") { model.showHistory() }
                    .keyboardShortcut("y")
                    .disabled(!menu.hasSession)
                Button("Find Y Haplogroup") { model.findHaplogroup(.y) }
                    .keyboardShortcut("g", modifiers: [.command, .option])
                    .disabled(!menu.hasSession)
                Button("Find mtDNA Haplogroup") { model.findHaplogroup(.mt) }
                    .keyboardShortcut("g", modifiers: [.command, .option, .shift])
                    .disabled(!menu.hasSession)
                Button("Show Statistics per Chromosome…") { model.statsStore.showsTable = true }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                    .disabled(!menu.hasSession)
                Button("Measure Statistics Again") {
                    if let workspace = model.workspace, let source = model.statsStore.current(workspace) { model.statsStore.remeasure(source, model: model) }
                }
                .keyboardShortcut("s", modifiers: [.command, .control, .option])
                .disabled(!menu.hasSession)
                Button("Measure Full Statistics") { model.measureFullStatistics() }
                    .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                    .disabled(!menu.hasSession)
                Divider()
                Button("Delete Session…") {
                    if let id = model.selectedSessionID { model.requestDelete(id) }
                }
                .disabled(!menu.hasSession)
            }
            // Make: the page's three tiles, each opening its sheet, where the choice is made with this Mac's times.
            CommandMenu("Make") {
                ForEach(MakeSheet.allCases) { sheet in
                    Button(sheet.task + "…") { model.openMake(sheet) }
                        .keyboardShortcut(KeyEquivalent(sheet.shortcut), modifiers: .command)
                        .disabled(!menu.hasSession)
                }
            }
            // Run: the same work started at once, grouped by what it is for; every item keeps its shortcut.
            CommandMenu("Run") {
                let idle = menu.hasSession && !menu.running
                Button("Convert Chip VCF to 23andMe v5") { model.convertChipVCFToV5() }
                    .keyboardShortcut("v", modifiers: [.command, .option, .control])
                    .disabled(model.convertibleChipVCF == nil || model.runs.isBusy)
                Button("Copy Error Report of the Last Run") { model.copyErrorReport() }
                    .keyboardShortcut("e", modifiers: [.command, .option, .control])
                    .disabled(model.runs.lastFailure == nil)
                Button("Make Error Report…") { model.makeErrorReport() }
                    .keyboardShortcut("e", modifiers: [.command, .shift, .control])
                    .disabled(model.runs.lastFailedRecord == nil)
                Divider()
                // The same builds at once, with the aligner chosen for each in Build BAM (minibwa when none was).
                Section("Whole Genome") {
                    Button("Build GRCh38") { model.buildWholeGenome(.grch38) }
                        .keyboardShortcut("8", modifiers: [.command, .option])
                    Button("Build T2T") { model.buildWholeGenome(.t2t) }
                        .keyboardShortcut("t", modifiers: [.command, .option, .shift])
                    Button("Use the Lab’s BAM (Check, Sort, Index)") { model.startPrepare() }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                }
                .disabled(!idle)
                // Haplogroups, Export, YFull: the person's order (26 November 2026).
                Section("Haplogroups") {
                    Button("Pick Haplogroup from T2T (minibwa)") { model.startExtract() }
                        .keyboardShortcut("k", modifiers: [.command, .shift])
                    // ⇧⌥⌘K beside Pick's ⇧⌘K: ⌥⌘T sat one key from Build T2T's ⇧⌥⌘T, and the whole build started instead.
                    Button("Align Haplogroup with bwa mem") { model.startAlignT2T(from: .candidates) }
                        .keyboardShortcut("k", modifiers: [.command, .option, .shift])
                    Button("Split Mixed Sample by Person") { model.splitByPerson() }
                        .keyboardShortcut("m", modifiers: [.command, .option, .control])
                }
                .disabled(!idle)
                // Each opens Export with that file alone ticked: the panel is prepared there and the sheet says what it is for.
                Section("Export") {
                    Button("Whole-Genome gVCF (the Base, for Keeping)…") { model.openExport(only: "genomeGVCF") }
                        .keyboardShortcut("1", modifiers: [.command, .option, .control])
                    Button("Whole-Genome VCF for Health Services…") { model.openExport(only: "genomeVCF") }
                        .keyboardShortcut("2", modifiers: [.command, .option, .control])
                    Button("23andMe v5 (GRCh37 Positions)…") { model.openExport(only: "twentyThreeAndMeV5") }
                        .keyboardShortcut("5", modifiers: [.command, .option, .control])
                    Button("GEDmatch (GRCh37 Positions)…") { model.openExport(only: "gedmatch") }
                        .keyboardShortcut("6", modifiers: [.command, .option, .control])
                    Button("Panel VCF (Chip, Y, and MT)…") { model.openExport(only: "panelVCF") }
                        .keyboardShortcut("7", modifiers: [.command, .option, .control])
                }
                .disabled(!idle)
                // The cut YFull takes, from T2T only: another build's cut reads a shorter Y line. A woman's kit is cut too
                // (its MT).
                Section("YFull") {
                    Button("Haplogroup Cut (Y and MT from T2T)") { model.startHaplogroupCut() }
                        .keyboardShortcut("y", modifiers: [.command, .option])
                        .disabled(model.haplogroupCutSource == nil)
                    Button("File for YFull, Every Step") { model.startGoal(.yfull) }
                        .keyboardShortcut("y", modifiers: [.command, .option, .control])
                        .disabled(!menu.hasSession || model.goal != nil)
                }
                .disabled(!idle)
                Section("FASTQ") {
                    Button("Fix FASTQ Pair") { model.startRepairPair() }
                        .keyboardShortcut("j", modifiers: [.command, .option])
                    Button("Make FASTQ from BAM or CRAM") { model.startUnalignFromMenu() }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("Pack the Lab’s FASTQ (CRAM 3.1, No Loss)") { model.startPackFASTQ() }
                        .keyboardShortcut("p", modifiers: [.command, .option, .control])
                    Button("Join FASTQ Lanes") { model.startMergeLanes() }
                        .keyboardShortcut("l", modifiers: [.command, .option, .shift])
                }
                .disabled(!idle)
                Section("Files") {
                    Button("Archive BAM-37 as CRAM") {
                        model.archiveCRAM()
                    }
                    .keyboardShortcut("c", modifiers: [.command, .option, .control])
                    // A CRAM against its lab BAM, read again: the reads, their counts; the BAM stays.
                    Menu("Check CRAM Against BAM") {
                        ForEach(Array(model.cramChecks.enumerated()), id: \.element.cram) { index, pair in
                            // The first pair, the newest, has the shortcut: every action has one.
                            if index == 0 {
                                Button("\(pair.cram.lastPathComponent) against \(pair.bam.lastPathComponent)") { model.startCRAMCheck(bam: pair.bam, cram: pair.cram) }
                                    .keyboardShortcut("c", modifiers: [.command, .shift, .control])
                            } else {
                                Button("\(pair.cram.lastPathComponent) against \(pair.bam.lastPathComponent)") { model.startCRAMCheck(bam: pair.bam, cram: pair.cram) }
                            }
                        }
                    }
                    .disabled(model.runs.isBusy || model.cramChecks.isEmpty)
                    // A lab BAM in Source: its CRAM beside the reference, the BAM stays.
                    Menu("Archive Lab BAM as CRAM") {
                        ForEach(model.workspace?.alignedInputs.filter { $0.files[0].pathExtension.lowercased() == "bam" } ?? [], id: \.files[0]) { input in
                            Button(input.files[0].lastPathComponent) { model.startCRAM(lab: input.files[0]) }
                        }
                    }
                    .disabled(model.runs.isBusy || (model.workspace?.alignedInputs.contains { $0.files[0].pathExtension.lowercased() == "bam" } != true))
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                }
                .disabled(!idle)
                Section("This Run") {
                    Button(menu.paused ? "Resume Run" : "Pause Run") { model.runs.togglePause() }
                        .keyboardShortcut("p", modifiers: [.command, .option])
                    Button("Cancel Run") { model.runs.cancel() }
                        .keyboardShortcut(".")
                }
                .disabled(!menu.running)
            }
            // Health: the person's report and the run that reads the genome for it; off until the module is set up.
            CommandMenu("Health") {
                Button("Analyze Health") { model.findKnownDiseaseVariants() }
                    .keyboardShortcut("d", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running || !HealthModule.isOn)
                Button("Health Report, Every Step") { model.startGoal(.health) }
                    .keyboardShortcut("h", modifiers: [.command, .shift, .control])
                    .disabled(!menu.hasSession || menu.running || model.goal != nil)
                Button("Update from Kept Reads") { model.updateHealthFromKeptReads() }
                    .keyboardShortcut("u", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running || !HealthModule.isOn)
                    .help("The report again on the ClinVar list now downloaded, from the reads kept when the genome was read: seconds, no file read")
                Button(HealthModule.isOn ? "Health Report…" : "Set Up Health Reports…") { model.openHealthReport() }
                    .keyboardShortcut("h", modifiers: [.command, .control])
                    .disabled(HealthModule.isOn && !menu.hasSession)
                Divider()
                Button("Health Settings…") { model.showSettings(.health) }
                    .keyboardShortcut("h", modifiers: [.command, .option, .control])
            }
            // Storage: what takes room and what can go, for the open kit and for the app.
            CommandMenu("Storage") {
                Button("Optimize This Kit’s Disk Space…") { model.showsOptimize = true }
                    .keyboardShortcut("o", modifiers: [.command, .option])
                    .disabled(!menu.hasSession || menu.running)
                Button("Move Whole Kit…") { model.chooseWholeKitArchive() }
                    .keyboardShortcut("k", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Cancel Move") { model.cancelMove() }
                    .keyboardShortcut(".", modifiers: [.command, .option])
                    .disabled(model.moving == nil)
                Button("Export the Kits Table…") { model.showsKitsTable = true }
                    .keyboardShortcut("t", modifiers: [.command, .option, .control])
                Divider()
                Button("Use GenACGT-… Folders for This Kit…") { model.useNewResultsFolders() }
                    .keyboardShortcut("g", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Put the Lab’s Files in a Folder…") { model.tuckLabFilesFromMenu() }
                    .keyboardShortcut("f", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Split Folder into Kits…") { model.splitIntoKitsFromMenu() }
                    .keyboardShortcut("l", modifiers: [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Divider()
                Button("Cache and Uninstall…") { model.showSettings(.storage) }
                    .keyboardShortcut("x", modifiers: [.command, .option, .control])
                Button("Folders…") { model.showSettings(.folders) }
                    .keyboardShortcut("o", modifiers: [.command, .option, .control])
            }
            CommandMenu("Performance") {
                Button("Show Hardware…") { model.showSettings(.performance) }
                    .keyboardShortcut("h", modifiers: [.command, .option])
                Button("Show Bundled Tools…") { model.showSettings(.tools) }
                    .keyboardShortcut("b", modifiers: [.command, .option])
                Divider()
                Button("Measure This Mac’s Speed") { model.startSpeedTest() }
                    .keyboardShortcut("m", modifiers: [.command, .shift, .control])
                    .disabled(model.speedTest.isRunning || model.runs.isBusy)
                Toggle("Keep Running With the Lid Closed", isOn: Binding(get: { LidSleepState.shared.isOn }, set: { LidSleepState.shared.set($0) }))
                    .help("Keeps this Mac awake when its lid is shut, so a build goes on. Asks for the administrator password each time. Off again when you turn it off; it stays as you set it when GenACGT quits.")
            }
        }

        // One per kit: its history (Session › Show Kit History ⌘Y, a Previous Kits row's clock).
        WindowGroup("History", id: KitHistoryWindow.id, for: UUID.self) { $id in
            if let id {
                KitHistoryWindow(sessionID: id)
                    .environment(model)
                    .themed()
            }
        }
        .defaultSize(width: 460, height: 680)

        // One per kit: its Health Report, opened from the kit (Health › Health Report…).
        WindowGroup("Health Report", id: HealthReportWindow.id, for: UUID.self) { $id in
            if let id {
                HealthReportWindow(sessionID: id)
                    .environment(model)
                    .themed()
            }
        }
        .defaultSize(width: 680, height: 760)

        // One per kit: its Source Quality (View › Show Source Quality ⇧⌘I, its line on the kit's page).
        WindowGroup("Source Quality", id: SourceQualityWindow.id, for: UUID.self) { $id in
            if let id {
                SourceQualityWindow(sessionID: id)
                    .environment(model)
                    .themed()
            }
        }
        .defaultSize(width: 760, height: 640)

        // Listed in the Window menu by itself.
        Window("Activity", id: ActivityWindow.id) {
            ActivityWindow()
                .environment(model)
                .themed()
                .noInitialFocus()
        }
        .defaultSize(width: 680, height: 560)
        .keyboardShortcut("a", modifiers: [.command, .option])

        Settings {
            SettingsView()
                .environment(model)
                .themed()
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NetworkPath.start()
        // Started from a terminal, the process is not a foreground app yet.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // GenACGT's own type for its name (the About panel, the health report PDF's title), from the app's own resources.
        BrandFont.register(bundledResources: Bundle.main.resourceURL?.appending(path: "BundledResources", directoryHint: .isDirectory))
        LidSleepState.shared.refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LidSleepState.shared.refresh() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// A kit folder dropped on the Dock icon or opened with GenACGT (open -a GenACGT folder): its session, made or reopened.
    static var openFolder: ((URL) -> Void)?
    /// A genacgt:// address (`AppModel.runAddress`): a build started from outside, when the person allowed it.
    static var address: ((URL) -> Void)?
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "genacgt" { AppDelegate.address?(url) }
        // A folder, or one file of reads (a lab's CRAM in Downloads, #9): `AppModel.openKit(file:)` finds or makes its folder.
        for url in urls where url.isFileURL { AppDelegate.openFolder?(url) }
    }

    /// The running run's title, and how to stop it: set by the main window.
    static var activeRun: (() -> String?)?
    static var stopRun: (() -> Void)?

    /// Quitting during a run asks first: the run would stop and have to start over. Quitting anyway stops its
    /// tools too, so nothing keeps working (or writing) with no one watching.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Store.isOverridden, let title = Self.activeRun?() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "“\(title)” is still running"
        alert.informativeText = "Quitting stops it, and it starts over from the beginning next time (finished indexes are kept). Keep GenACGT open until it ends, or pause it."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit and Stop the Run")
        alert.buttons[1].hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Self.stopRun?()
        // Give the tools a moment to stop before the app goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// The self-test's result becomes the exit code, after a normal quit.
    func applicationWillTerminate(_ notification: Notification) {
        if SelfTest.requested { exit(SelfTest.exitCode) }
    }
}

/// Where the data lives: ~/Library/Application Support/GenACGT/GenACGTAllkitsinfo.sqlite, or the folder chosen in Settings › Folders › Database
enum Store {
    /// A file under /tmp (or /private/tmp): the only files a test or snapshot store may move, index, or copy in.
    static func isTemporary(_ url: URL) -> Bool {
        [url.path, url.standardizedFileURL.path, url.resolvingSymlinksInPath().path].contains { $0.hasPrefix("/tmp/") || $0.hasPrefix("/private/tmp/") }
    }

    /// True when APP_STORE points somewhere else (tests, snapshots, seed data).
    /// Read once: views ask it while drawing, and building the whole environment each time was a sixth of the bottom
    /// bar's cost at rest (15 December 2026).
    static let isOverridden: Bool = !(ProcessInfo.processInfo.environment["APP_STORE"] ?? "").isEmpty

    private static var homeSupport: URL {
        URL.applicationSupportDirectory.appending(path: "GenACGT", directoryHint: .isDirectory)
    }

    /// The folder the person chose for the kits database (Settings › Folders › Database), else Application Support/GenACGT/Kits.
    static let databaseFolderKey = "database.folder"
    /// A move asked for by an earlier version (it quit and copied at the next launch): done at launch, as before.
    static let databaseMoveKey = "database.moveTo"
    /// What the launch did or could not do about the database, said to the person once.
    nonisolated(unsafe) static var databaseNotice: String?

    /// The default place: Application Support/GenACGT/Kits.
    static var defaultDatabaseFolder: URL { homeSupport.appending(path: DatabaseLocation.folderName, directoryHint: .isDirectory) }

    static var databaseFolder: URL {
        if let path = UserDefaults.standard.string(forKey: databaseFolderKey), !path.isEmpty {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { return URL(fileURLWithPath: path, isDirectory: true) }
            // The disk is not connected: work from the default place, and say so.
            databaseNotice = "The database folder \(path) is not available (a disk that is not connected?). GenACGT is using a new database in its own folder meanwhile; connect the disk and open GenACGT again to see your kits."
        }
        return defaultDatabaseFolder
    }

    /// Remembers where the database is (nil-free: the default place forgets the choice).
    static func setDatabaseFolder(_ folder: URL) {
        if folder.standardizedFileURL == defaultDatabaseFolder.standardizedFileURL { UserDefaults.standard.removeObject(forKey: databaseFolderKey) }
        else { UserDefaults.standard.set(folder.path, forKey: databaseFolderKey) }
    }

    static var url: URL {
        if let path = ProcessInfo.processInfo.environment["APP_STORE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return databaseFolder.appending(path: DatabaseLocation.fileName)
    }

    /// The database's earlier file name becomes GenACGTAllkitsinfo.sqlite; the database that sat beside the other files in
    /// Application Support/GenACGT moves into Kits; a move from an earlier version (asked for, done at launch) is done as
    /// before: copied as one file, checked, the choice kept, and the old files to the Trash.
    static func prepareDatabase() {
        guard !isOverridden else { return }
        let defaults = UserDefaults.standard
        let fm = FileManager.default
        // The earlier layout kept the database in Application Support/GenACGT itself (its name then, too).
        DatabaseLocation.renameEarlier(in: homeSupport)
        let flat = homeSupport.appending(path: DatabaseLocation.fileName)
        if fm.fileExists(atPath: flat.path), !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: defaultDatabaseFolder, withIntermediateDirectories: true)
                for (from, to) in zip(DatabaseLocation.files(flat), DatabaseLocation.files(url)) where fm.fileExists(atPath: from.path) {
                    try fm.moveItem(at: from, to: to)
                }
                AppModel.log.info("the database moved into \(DatabaseLocation.folderName, privacy: .public)")
            } catch {
                databaseNotice = "The database could not move into its own folder: \(error.localizedDescription) It stays where it was."
                AppModel.log.error("database layout move failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if DatabaseLocation.renameEarlier(in: databaseFolder) { AppModel.log.info("the database file was renamed to \(DatabaseLocation.fileName, privacy: .public)") }
        guard let destination = defaults.string(forKey: databaseMoveKey), !destination.isEmpty else { return }
        defaults.removeObject(forKey: databaseMoveKey)
        let folder = DatabaseLocation.folder(in: URL(fileURLWithPath: destination, isDirectory: true))
        let source = url, target = folder.appending(path: DatabaseLocation.fileName)
        guard source.standardizedFileURL != target.standardizedFileURL else { return }
        do {
            try DatabaseLocation.copy(from: source, to: target)
            setDatabaseFolder(folder)
            for file in DatabaseLocation.files(source) where fm.fileExists(atPath: file.path) {
                try? fm.trashItem(at: file, resultingItemURL: nil)
            }
            databaseNotice = "The database moved to \(folder.path). The old files are in the Trash."
            AppModel.log.info("the database moved to \(destination, privacy: .public)")
        } catch {
            databaseNotice = "The database was not moved: \(error.localizedDescription) It stays where it was."
            AppModel.log.error("database move failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Application Support/GenACGT. In tests (APP_STORE) a folder of its own next to the store,
    /// never the store's parent folder (that is /tmp).
    static var supportFolder: URL {
        if isOverridden {
            return url.deletingLastPathComponent().appending(path: url.deletingPathExtension().lastPathComponent + "-support", directoryHint: .isDirectory)
        }
        return homeSupport
    }
    /// Panels made from raw data files.
    static var importedPanels: URL { supportFolder.appending(path: "manifests", directoryHint: .isDirectory) }


    /// The lock this copy holds on its database (`claimDatabase`): kept open until the process ends.
    nonisolated(unsafe) private static var databaseLock: Int32?

    /// One copy of GenACGT per database (`InstanceLock`). A second copy (another GenACGT.app, `open -n`, the binary run in
    /// Terminal) brings the first forward and quits before it touches anything; one with a test store (APP_STORE) says so
    /// and quits with 1. A disk that takes no locks runs without one, as before.
    static func claimDatabase() {
        // A test store's lock lies beside it; the person's in Application Support/GenACGT, which a database move at this
        // launch (`prepareDatabase`, after the lock) or a chosen database folder never changes.
        let file = isOverridden ? InstanceLock.file(for: url) : homeSupport.appending(path: ".GenACGT.lock")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch InstanceLock.acquire(file) {
        case .held(let fd):
            databaseLock = fd
        case .unavailable(let why):
            AppModel.log.error("no lock on \(file.path, privacy: .public): \(why, privacy: .public); running without one")
        case .taken:
            AppModel.log.notice("another GenACGT has \(url.path, privacy: .public) open: it comes forward and this copy quits")
            if isOverridden {
                FileHandle.standardError.write(Data("Another GenACGT has \(url.path) open.\n".utf8))
                exit(1)
            }
            let me = ProcessInfo.processInfo.processIdentifier
            NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.genacgt.app")
                .first { $0.processIdentifier != me }?.activate()
            exit(0)
        }
    }

    static func openVault() -> SessionVault {
        prepareDatabase()
        do {
            return try SessionVault(url: url)
        } catch {
            // Said to the person, not a crash: the file is left as it is, and a copy from before any schema change is in Backups.
            AppModel.log.fault("the kits database did not open: \(error.localizedDescription, privacy: .public)")
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "GenACGT could not open its kits database"
            alert.informativeText = "\(url.path)\n\n\(error.localizedDescription)\n\nNothing in the file was changed. Connect the disk it is on if it is not connected, then open GenACGT again."
            NSApplication.shared.setActivationPolicy(.regular)
            alert.runModal()
            exit(1)
        }
    }
}
