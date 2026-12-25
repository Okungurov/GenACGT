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
//   APP_TYPE=system|jost GenACGT  run in the Mac's own type or in Jost, whatever Settings says (UI/OwnType.swift)
//   APP_GRID=1 GenACGT           draw the 8 pt grid and the layout probes over the window

@main
struct GenACGTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    /// Window › Live Activities, the same switch as Settings › General (`WorkLiveActivity.enabledKey`).
    @AppStorage(WorkLiveActivity.enabledKey) private var liveActivityOn = true
    @ObservedObject private var menu = MenuState.shared
    /// The person's own keys (`menuKey`): a change writes the menus anew.
    @ObservedObject private var keys = MenuKeys.shared
    @Environment(\.openWindow) private var openWindow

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
           let copy = LaunchTools.snapshot(of: bundled, into: caches.appending(path: "com.genacgt.app/tools", directoryHint: .isDirectory), leftovers: AppModel.noteLeftovers) {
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
            // One group: the macOS 26 SDK takes ten entries here at most.
            Group {
                ToolbarCommands()
                // What Active shows, in the menu bar as a Live Activity (macOS 27.3 and later); on by default. macOS's own switch
                // (System Settings › Menu Bar › Live Activities) turns it off too.
                CommandGroup(before: .windowList) {
                    Toggle("Live Activities", isOn: $liveActivityOn)
                        .menuKey("Live Activities", "b", [.command, .option, .control])
                    Divider()
                }
                // The standard About panel, with who made GenACGT and what it carries under whose licence.
                CommandGroup(replacing: .appInfo) {
                    Button("About GenACGT") { AboutPanel.show() }
                    // Asks GitHub for the newest release and says how to update (Homebrew); nothing is installed by itself.
                    Button("Check for Updates…") { Task { await model.updater.check(announce: true) } }
                        .menuKey("Check for Updates…", "u", [.command, .option])
                }
                // Developer… beside Settings…, ⌥⌘, (C3, 21 December 2026): this Mac's hardware and the bundled tools.
                CommandGroup(after: .appSettings) {
                    Button("Developer…") { openWindow(id: DeveloperWindow.id) }
                        .menuKey("Developer…", ",", [.command, .option])
                        .menuHelp("Developer…", "This Mac's hardware and the tools GenACGT carries, with their versions")
                }
                // Uninstall lives at the end of the Help menu, far from Settings and Quit, so no one picks it by mistake.
                CommandGroup(after: .help) {
                    Button("Keyboard Shortcuts…") { openWindow(id: ShortcutsWindow.id) }
                        .menuKey("Keyboard Shortcuts…", "/")
                        .menuHelp("Keyboard Shortcuts…", "Every shortcut of the menus in one list, searchable; double-click one to run it")
                    Button("Licences and Notices") { AboutPanel.showLicences() }
                        .menuKey("Licences and Notices", "l", [.command, .option])
                        .menuHelp("Licences and Notices", "The licence texts GenACGT ships, and the list of the programs and data it carries")
                    Button("Make Problem Report…") { model.makeProblemReport() }
                        .menuKey("Make Problem Report…", "/", [.command, .option])
                    Divider()
                    Button("Uninstall GenACGT…") { model.showsUninstall = true }
                        .menuKey("Uninstall GenACGT…", .delete, [.command, .option, .shift])
                }
                // No View › Show/Hide Toolbar (⌥⌘T): the title bar holds Active and +, and ⌥⌘T is Build T2T (21 December 2026, the
                // person's choice: builds ⌥⌘8 and ⌥⌘T).
                CommandGroup(replacing: .toolbar) {}
                CommandGroup(replacing: .newItem) {
                    Button("New Session") { model.newSession() }
                        .menuKey("New Session", "n")
                    Button("Open Kit…") { model.openKit() }
                        .menuKey("Open Kit…", "o")
                }
            }
            CommandMenu("Session") {
                ForEach(FolderRole.allCases) { role in
                    Button("Choose \(said(role.title)) Folder…") { model.chooseFolder(role) }
                        .menuHelp("Choose \(role.title) Folder…", AppModel.sessionFolderRoles.contains(role) ? "The open kit's \(role.title) folder; off until a kit is open"
                                                                          : "The \(role.title) folder every kit uses (Settings › Folders)")
                        .menuKey("Choose \(role.title) Folder…", KeyEquivalent(role.menuShortcut), [.command, .option])
                        .disabled(AppModel.sessionFolderRoles.contains(role) && !menu.hasSession)
                }
                Button("Choose This Kit’s Results Folder…") { model.chooseKitResultsFolder() }
                    .menuHelp("Choose This Kit’s Results Folder…", "Where this kit's results go; off until a kit is open")
                    .menuKey("Choose This Kit’s Results Folder…", "r", [.command, .option, .control])
                    .disabled(!menu.hasSession)
                Button("Save This Kit’s Results Beside Source") {
                    if let session = model.selectedSession, session.overrides[WGSSession.resultsPlaceKey] != WGSSession.besideSource { model.setResultsFolder(nil, for: session.id) }
                }
                .menuHelp("Save This Kit’s Results Beside Source", "This kit's results in the folder of its source files; off until a kit is open")
                .menuKey("Save This Kit’s Results Beside Source", "r", [.command, .option, .shift, .control])
                .disabled(!menu.hasSession)
                Button("Download Reference Genomes…") { model.showSettings(.genomes) }
                    .menuHelp("Download Reference Genomes…", "Opens Settings › Genomes to download GRCh38, T2T and the others; off until a kit is open")
                    .menuKey("Download Reference Genomes…", "r", [.command, .option])
                    .disabled(!menu.hasSession)
                Divider()
                Button("Show Hidden Header Facts") { HeaderFacts.setHidden(nil, false) }
                    .menuKey("Show Hidden Header Facts", "h", [.command, .option, .shift])
                Button("Show Hidden Previous Kits Columns") { DrawerColumn.setHidden(nil, false) }
                    .menuKey("Show Hidden Previous Kits Columns", "e", [.command, .option, .shift])
                Button("Show or Hide Previous Kits") {
                    NotificationCenter.default.post(name: .toggleEarlierSessions, object: nil)
                }
                .menuKey("Show or Hide Previous Kits", "e", [.command, .option])
                Button("Write Kit Card into Files…") { model.showsEditSheet = true }
                    .menuHelp("Write Kit Card into Files…", "The kit's card written into its files; off until a kit is open")
                    .menuKey("Write Kit Card into Files…", "i")
                    .disabled(!menu.hasSession)
                Button("Show Source File Details…") { model.showReadsDetails() }
                    .menuHelp("Show Source File Details…", "The source files: reads, sizes, what the lab wrote; off until a kit is open")
                    .menuKey("Show Source File Details…", "i", [.command, .option])
                    .disabled(!menu.hasSession)
                Button("Show Source Quality") { model.revealSourceHealth() }
                    .menuHelp("Show Source Quality", "How good the source reads are; off until a kit is open")
                    .menuKey("Show Source Quality", "i", [.command, .shift])
                    .disabled(!menu.hasSession)
                // The kit's history in a window of its own (20 November 2026: the Journal menu and its filters went with
                // the journal's noise; a few dozen lines need no filter).
                Button("Show Kit History") { model.showHistory() }
                    .menuHelp("Show Kit History", "Everything done with this kit, in its own window; off until a kit is open")
                    .menuKey("Show Kit History", "y")
                    .disabled(!menu.hasSession)
                Button("Show File Header") { model.showFileHeader() }
                    .menuHelp("Show File Header", "A BAM's or CRAM's header by whose hand each line is: the lab, WGS Extract or your own tools, GenACGT; off until a kit is open")
                    .menuKey("Show File Header", "d")
                    .disabled(!menu.hasSession)
                Button("Find Y Haplogroup") { model.findHaplogroup(.y) }
                    .menuHelp("Find Y Haplogroup", "The Y haplogroup from the kit's reads, or from those the database kept when its file is gone; off until the kit has a BAM or CRAM")
                    .menuKey("Find Y Haplogroup", "g", [.command, .option])
                    .disabled(!menu.hasSession || !menu.kit.ySource)
                Button("Find mtDNA Haplogroup") { model.findHaplogroup(.mt) }
                    .menuHelp("Find mtDNA Haplogroup", "The mtDNA haplogroup from the kit's reads, or from the variants the database kept when its file is gone; off until the kit has a BAM or CRAM")
                    .menuKey("Find mtDNA Haplogroup", "g", [.command, .option, .shift])
                    .disabled(!menu.hasSession || !menu.kit.mtSource)
                Button("Show Statistics per Chromosome…") { model.statsStore.showsTable = true }
                    .menuHelp("Show Statistics per Chromosome…", "Reads and coverage per chromosome; off until the kit has a BAM or CRAM")
                    .menuKey("Show Statistics per Chromosome…", "s", [.command, .option])
                    .disabled(!menu.hasSession || !menu.kit.measured)
                Button("Measure Statistics Again") {
                    if let workspace = model.workspace, let source = model.statsStore.current(workspace) { model.statsStore.remeasure(source, model: model) }
                }
                .menuHelp("Measure Statistics Again", "The quick statistics measured again; off until the kit has a BAM or CRAM")
                .menuKey("Measure Statistics Again", "s", [.command, .control, .option])
                .disabled(!menu.hasSession || !menu.kit.measured)
                Button("Measure Full Statistics") { model.measureFullStatistics() }
                    .menuHelp("Measure Full Statistics", "Statistics from every read, not a sample; off until the kit has a BAM or CRAM")
                    .menuKey("Measure Full Statistics", "s", [.command, .option, .shift])
                    .disabled(!menu.hasSession || !menu.kit.measured)
                Divider()
                Button("Forget Session…") {
                    if let id = model.selectedSessionID { model.requestDelete(id) }
                }
                .menuHelp("Forget Session…", "Takes the kit off the list; its files stay; off until a kit is open")
                .disabled(!menu.hasSession)
            }
            // Make: the page's three tiles, each opening its sheet, where the choice is made with this Mac's times.
            CommandMenu("Make") {
                ForEach(MakeSheet.allCases) { sheet in
                    Button(sheet.task + "…") { model.openMake(sheet) }
                        .menuHelp(sheet.task + "…", "Opens the sheet with the choices and this Mac's times; off until a kit is open")
                        .menuKey(sheet.task + "…", KeyEquivalent(sheet.shortcut))
                        .disabled(!menu.hasSession)
                }
            }
            // Run: the same work started at once, grouped by what it is for; every item keeps its shortcut.
            CommandMenu("Run") {
                let idle = menu.hasSession && !menu.running
                Button("Convert Chip VCF to 23andMe v5") { model.convertChipVCFToV5() }
                    .menuHelp("Convert Chip VCF to 23andMe v5", "Off until the open kit has a chip VCF to convert, and while a run goes")
                    .menuKey("Convert Chip VCF to 23andMe v5", "v", [.command, .option, .control])
                    .disabled(model.convertibleChipVCF == nil || model.runs.isBusy)
                Button("Copy Error Report of the Last Run") { model.copyErrorReport() }
                    .menuHelp("Copy Error Report of the Last Run", "Off until a run has failed")
                    .menuKey("Copy Error Report of the Last Run", "e", [.command, .option, .control])
                    .disabled(model.runs.lastFailure == nil)
                Divider()
                // The same builds at once, with the aligner chosen for each in Build CRAM (minibwa when none was).
                Section("Whole Genome") {
                    Button("Build GRCh38") { model.buildWholeGenome(.grch38) }
                        .menuHelp("Build GRCh38", "The whole genome on GRCh38 at once; off with no kit open or while a run goes")
                        .menuKey("Build GRCh38", "8", [.command, .option])
                    Button("Build T2T") { model.buildWholeGenome(.t2t) }
                        .menuHelp("Build T2T", "The whole genome on T2T at once; off with no kit open or while a run goes")
                        .menuKey("Build T2T", "t", [.command, .option])
                    Button("Use the Lab’s BAM (Check, Sort, Index)") { model.startPrepare() }
                        .menuHelp("Use the Lab’s BAM (Check, Sort, Index)", "The lab's BAM checked, sorted and indexed, no aligning; off while a run goes or when the kit has no lab BAM or CRAM")
                        .menuKey("Use the Lab’s BAM (Check, Sort, Index)", "r", [.command, .shift])
                        .disabled(!menu.kit.aligned)
                }
                .disabled(!idle)
                // Haplogroups, Export, Haplogroup Data: the person's order (26 November 2026).
                Section("Haplogroups") {
                    Button("Pick Haplogroup from T2T (minibwa)") { model.startExtract() }
                        .menuHelp("Pick Haplogroup from T2T (minibwa)", "Y and MT reads picked and aligned to T2T with minibwa; off with no kit open or while a run goes")
                        .menuKey("Pick Haplogroup from T2T (minibwa)", "k", [.command, .shift])
                    // ⇧⌥⌘K beside Pick's ⇧⌘K: ⌥⌘T sat one key from Build T2T's ⇧⌥⌘T, and the whole build started instead.
                    Button("Align Haplogroup with bwa-mem4") { model.startAlignT2T(from: .candidates) }
                        .menuHelp("Align Haplogroup with bwa-mem4", "The picked Y and MT reads aligned with bwa-mem4; off with no kit open or while a run goes")
                        .menuKey("Align Haplogroup with bwa-mem4", "k", [.command, .option, .shift])
                    Button("Split Mixed Sample by Person") { model.splitByPerson() }
                        .menuHelp("Split Mixed Sample by Person", "Reads of a mixed sample split by person; off while a run goes or unless Source Quality found more than one person's DNA")
                        .menuKey("Split Mixed Sample by Person", "m", [.command, .option, .control])
                        .disabled(!menu.kit.mixed)
                }
                .disabled(!idle)
                // Each opens Export with that file alone ticked: the panel is prepared there and the sheet says what it is for.
                Section("Export") {
                    Button("Whole-Genome gVCF (the Base, for Keeping)…") { model.openExport(only: "genomeGVCF") }
                        .menuHelp("Whole-Genome gVCF (the Base, for Keeping)…", "Opens Export with this file ticked; off with no kit open or while a run goes")
                        .menuKey("Whole-Genome gVCF (the Base, for Keeping)…", "1", [.command, .option, .control])
                    Button("Whole-Genome VCF for Health Services…") { model.openExport(only: "genomeVCF") }
                        .menuHelp("Whole-Genome VCF for Health Services…", "Opens Export with this file ticked; off with no kit open or while a run goes")
                        .menuKey("Whole-Genome VCF for Health Services…", "2", [.command, .option, .control])
                    Button("23andMe v5 (GRCh37 Positions)…") { model.openExport(only: "twentyThreeAndMeV5") }
                        .menuHelp("23andMe v5 (GRCh37 Positions)…", "Opens Export with this file ticked; off with no kit open or while a run goes")
                        .menuKey("23andMe v5 (GRCh37 Positions)…", "3", [.command, .option, .control])
                    Button("GEDmatch (GRCh37 Positions)…") { model.openExport(only: "gedmatch") }
                        .menuHelp("GEDmatch (GRCh37 Positions)…", "Opens Export with this file ticked; off with no kit open or while a run goes")
                        .menuKey("GEDmatch (GRCh37 Positions)…", "4", [.command, .option, .control])
                    Button("Panel VCF (Chip, Y, and MT)…") { model.openExport(only: "panelVCF") }
                        .menuHelp("Panel VCF (Chip, Y, and MT)…", "Opens Export with this file ticked; off with no kit open or while a run goes")
                        .menuKey("Panel VCF (Chip, Y, and MT)…", "5", [.command, .option, .control])
                }
                .disabled(!idle)
                // The cut YFull takes, from T2T only: another build's cut reads a shorter Y line. A woman's kit is cut too
                // (its MT).
                Section("Haplogroup Data") {
                    Button("Haplogroup Cut (Y and MT from T2T)") { model.startHaplogroupCut() }
                        .menuHelp("Haplogroup Cut (Y and MT from T2T)", "Off until the kit has a T2T BAM (Build T2T first), and while a run goes")
                        .menuKey("Haplogroup Cut (Y and MT from T2T)", "y", [.command, .option])
                        .disabled(model.haplogroupCutSource == nil)
                    Button("Haplogroup Data, Every Step") { model.startGoal(.yfull) }
                        .menuHelp("Haplogroup Data, Every Step", "Every step to the Y and MT file for YFull and sites like it; off with no kit open, while a run or another every-step goal goes")
                        .menuKey("Haplogroup Data, Every Step", "y", [.command, .option, .control])
                        .disabled(!menu.hasSession || model.goal != nil)
                }
                .disabled(!idle)
                Section("FASTQ") {
                    Button("Fix FASTQ Pair") { model.startRepairPair() }
                        .menuHelp("Fix FASTQ Pair", "A broken FASTQ pair put back in order; off with no kit open or while a run goes")
                        .menuKey("Fix FASTQ Pair", "j", [.command, .option])
                    Button("Make FASTQ from BAM or CRAM") { model.startUnalignFromMenu() }
                        .menuHelp("Make FASTQ from BAM or CRAM", "The reads back as FASTQ; off while a run goes or when the kit has no BAM or CRAM")
                        .menuKey("Make FASTQ from BAM or CRAM", "f", [.command, .option])
                        .disabled(!menu.kit.unalignable)
                    Button("Pack the Lab’s FASTQ (CRAM 3.1, No Loss)") { model.startPackFASTQ() }
                        .menuHelp("Pack the Lab’s FASTQ (CRAM 3.1, No Loss)", "The lab's FASTQ packed as unaligned CRAM, every read kept; off with no kit open or while a run goes")
                        .menuKey("Pack the Lab’s FASTQ (CRAM 3.1, No Loss)", "p", [.command, .option, .control])
                    Button("Join FASTQ Lanes") { model.startMergeLanes() }
                        .menuHelp("Join FASTQ Lanes", "The lanes' FASTQ joined into one pair; off with no kit open or while a run goes")
                        .menuKey("Join FASTQ Lanes", "l", [.command, .option, .shift])
                }
                .disabled(!idle)
                Section("Files") {
                    Button("Archive BAM-37 as CRAM") {
                        model.archiveCRAM()
                    }
                    .menuHelp("Archive BAM-37 as CRAM", "The GRCh37 BAM kept as CRAM; off while a run goes or when the kit has no GRCh37 BAM")
                    .menuKey("Archive BAM-37 as CRAM", "c", [.command, .option, .control])
                    .disabled(!menu.kit.bam37)
                    // A CRAM against its lab BAM, read again: the reads, their counts; the BAM stays.
                    // A Menu's .disabled reaches no menu item (B3b, 21 December 2026: both showed on, empty, with no kit
                    // open): with nothing to offer, a plain item off in its place.
                    let checkTitle = "Check CRAM Against BAM", checkWhy = "Off until a CRAM and its lab BAM are both there, and while a run goes"
                    if model.runs.isBusy || model.cramChecks.isEmpty {
                        Button(checkTitle) {}.menuHelp(checkTitle, checkWhy).disabled(true)
                    } else {
                        Menu(checkTitle) {
                            ForEach(Array(model.cramChecks.enumerated()), id: \.element.cram) { index, pair in
                                // The first pair, the newest, has the shortcut: every action has one.
                                if index == 0 {
                                    Button("\(pair.cram.lastPathComponent) against \(pair.bam.lastPathComponent)") { model.startCRAMCheck(bam: pair.bam, cram: pair.cram) }
                                        .menuKey("Check CRAM Against BAM", "c", [.command, .shift, .control])
                                } else {
                                    Button("\(pair.cram.lastPathComponent) against \(pair.bam.lastPathComponent)") { model.startCRAMCheck(bam: pair.bam, cram: pair.cram) }
                                }
                            }
                        }
                        .menuHelp(checkTitle, checkWhy)
                    }
                    // A lab BAM in Source: its CRAM beside the reference, the BAM stays.
                    let labBAMs = model.workspace?.alignedInputs.filter { $0.files[0].pathExtension.lowercased() == "bam" } ?? []
                    let archiveTitle = "Archive Lab BAM as CRAM", archiveWhy = "Off until the kit's source holds a lab BAM, and while a run goes"
                    if model.runs.isBusy || labBAMs.isEmpty {
                        Button(archiveTitle) {}.menuHelp(archiveTitle, archiveWhy).disabled(true)
                    } else {
                        Menu(archiveTitle) {
                            ForEach(labBAMs, id: \.files[0]) { input in
                                Button(input.files[0].lastPathComponent) { model.startCRAM(lab: input.files[0]) }
                            }
                        }
                        .menuHelp(archiveTitle, archiveWhy)
                        .menuKey(archiveTitle, "a", [.command, .shift])
                    }
                }
                .disabled(!idle)
                Section("This Run") {
                    Button(menu.paused ? "Resume Run" : "Pause Run") { model.runs.togglePause() }
                        .menuHelp(menu.paused ? "Resume Run" : "Pause Run", "Off when no run goes")
                        .menuKey("Pause Run", "p", [.command, .option])
                    Button("Cancel Run") { model.runs.cancel() }
                        .menuHelp("Cancel Run", "Off when no run goes")
                        .menuKey("Cancel Run", ".")
                }
                .disabled(!menu.running)
            }
            // Health: the person's report and the run that reads the genome for it; off until the module is set up.
            CommandMenu("Health") {
                Button("Analyze Health") { model.findKnownDiseaseVariants() }
                    .menuHelp("Analyze Health", "Off until Health is set up (Set Up Health Reports…), a kit is open and no run goes")
                    .menuKey("Analyze Health", "d", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running || !HealthModule.isOn)
                Button("Health Report, Every Step") { model.startGoal(.health) }
                    .menuHelp("Health Report, Every Step", "Every step to the health report; off with no kit open, while a run or another every-step goal goes")
                    .menuKey("Health Report, Every Step", "h", [.command, .shift, .control])
                    .disabled(!menu.hasSession || menu.running || model.goal != nil)
                Button("Update from Kept Reads") { model.updateHealthFromKeptReads() }
                    .menuKey("Update from Kept Reads", "u", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running || !HealthModule.isOn)
                    .menuHelp("Update from Kept Reads", "The report again on the ClinVar list now downloaded, from the reads kept when the genome was read: seconds, no file read")
                Button(HealthModule.isOn ? "Health Report…" : "Set Up Health Reports…") { model.openHealthReport() }
                    .menuHelp(HealthModule.isOn ? "Health Report…" : "Set Up Health Reports…", "The kit's health report, or setting Health up the first time")
                    .menuKey("Health Report…", "h", [.command, .control])
                    .disabled(HealthModule.isOn && !menu.hasSession)
                Divider()
                Button("Health Settings…") { model.showSettings(.health) }
                    .menuKey("Health Settings…", "h", [.command, .option, .control])
            }
            // Storage: what takes room and what can go, for the open kit and for the app.
            CommandMenu("Storage") {
                Button("Optimize This Kit’s Disk Space…") { model.showsOptimize = true }
                    .menuHelp("Optimize This Kit’s Disk Space…", "What of this kit can go and what must stay; off with no kit open or while a run goes")
                    .menuKey("Optimize This Kit’s Disk Space…", "o", [.command, .option])
                    .disabled(!menu.hasSession || menu.running)
                Button("Move Whole Kit…") { model.chooseWholeKitArchive() }
                    .menuHelp("Move Whole Kit…", "The kit's files moved to another disk or folder; off with no kit open or while a run goes")
                    .menuKey("Move Whole Kit…", "k", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Cancel Move") { model.cancelMove() }
                    .menuHelp("Cancel Move", "Off when no move goes")
                    .menuKey("Cancel Move", ".", [.command, .option])
                    .disabled(model.moving == nil)
                Button("Export the Kits Table…") { model.showsKitsTable = true }
                    .menuKey("Export the Kits Table…", "t", [.command, .option, .control])
                Divider()
                Button("Use GenACGT-… Folders for This Kit…") { model.useNewResultsFolders() }
                    .menuHelp("Use GenACGT-… Folders for This Kit…", "This kit's results in GenACGT-… folders; off with no kit open or while a run goes")
                    .menuKey("Use GenACGT-… Folders for This Kit…", "g", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Put the Lab’s Files in a Folder…") { model.tuckLabFilesFromMenu() }
                    .menuHelp("Put the Lab’s Files in a Folder…", "The lab's files gathered into one folder; off with no kit open or while a run goes")
                    .menuKey("Put the Lab’s Files in a Folder…", "f", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Button("Split Folder into Kits…") { model.splitIntoKitsFromMenu() }
                    .menuHelp("Split Folder into Kits…", "A folder with several kits split, one folder each; off with no kit open or while a run goes")
                    .menuKey("Split Folder into Kits…", "l", [.command, .option, .control])
                    .disabled(!menu.hasSession || menu.running)
                Divider()
                Button("Cache and Uninstall…") { model.showSettings(.advanced) }
                    .menuKey("Cache and Uninstall…", "x", [.command, .option, .control])
                Button("Folder Settings…") { model.showSettings(.folders) }
                    .menuKey("Folder Settings…", "o", [.command, .option, .control])
            }
            CommandMenu("Performance") {
                Button("Show Hardware…") { model.showDeveloper(.hardware) }
                    .menuKey("Show Hardware…", "p", [.command, .shift])
                Button("Show Bundled Tools…") { model.showDeveloper(.tools) }
                    .menuKey("Show Bundled Tools…", "b", [.command, .option])
                Divider()
                Button("Measure This Mac’s Speed") { model.startSpeedTest() }
                    .menuHelp("Measure This Mac’s Speed", "Off while a run or a speed test goes")
                    .menuKey("Measure This Mac’s Speed", "m", [.command, .shift, .control])
                    .disabled(model.speedTest.isRunning || model.runs.isBusy)
                Toggle("Keep Running With the Lid Closed", isOn: Binding(get: { LidSleepState.shared.isOn }, set: { LidSleepState.shared.set($0) }))
                    .menuHelp("Keep Running With the Lid Closed", "Keeps this Mac awake when its lid is shut, so a build goes on. Asks for the administrator password each time. Off again when you turn it off; it stays as you set it when GenACGT quits.")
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

        // One per kit: a file's header by hand (Session › Show File Header ⌘D).
        WindowGroup("File Header", id: FileHeaderWindow.id, for: UUID.self) { $id in
            if let id {
                FileHeaderWindow(sessionID: id)
                    .environment(model)
                    .themed()
            }
        }
        .defaultSize(width: 820, height: 680)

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
        Window("Keyboard Shortcuts", id: ShortcutsWindow.id) {
            ShortcutsWindow()
                .themed()
                .noInitialFocus()
        }
        .defaultSize(width: 680, height: 560)

        Window("Activity", id: ActivityWindow.id) {
            ActivityWindow()
                .environment(model)
                .themed()
                .noInitialFocus()
        }
        .defaultSize(width: 680, height: 560)
        .menuKey("Activity", "a", [.command, .option])

        // Hardware and the bundled tools, out of Settings (C3, 21 December 2026): GenACGT › Developer… ⌥⌘,.
        Window("Developer", id: DeveloperWindow.id) {
            DeveloperWindow()
                .environment(model)
                .themed()
        }
        .windowResizability(.contentSize)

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
        MenuHelp.install()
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
    static var openFolder: ((URL) -> Void)? {
        didSet {
            guard let openFolder else { return }
            let urls = waiting
            waiting = []
            urls.forEach(openFolder)
        }
    }
    /// Opened with GenACGT while it was closed (a double-click on a CRAM): macOS hands them over before the window is there.
    private static var waiting: [URL] = []
    /// A genacgt:// address (`AppModel.runAddress`): a build started from outside, when the person allowed it.
    static var address: ((URL) -> Void)?
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "genacgt" { AppDelegate.address?(url) }
        // A folder, or one file of reads (a lab's CRAM in Downloads, #9): `AppModel.openKit(file:)` finds or makes its folder.
        for url in urls where url.isFileURL {
            if let open = AppDelegate.openFolder { open(url) } else { AppDelegate.waiting.append(url) }
        }
    }

    /// The running run's title, and how to stop it: set by the main window.
    static var activeRun: (() -> String?)?
    static var stopRun: (() -> Void)?
    /// Whether the run could go on later from what it has done (`CarryOn`).
    static var runGoesOn: (() -> Bool)?

    /// Quitting during a run asks first: the run would stop and have to start over, or go on later from what it had aligned. Quitting anyway stops its
    /// tools too, so nothing keeps working (or writing) with no one watching.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Store.isOverridden, let title = Self.activeRun?() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "“\(title)” is still running"
        alert.informativeText = Self.runGoesOn?() == true
            ? "Quitting stops it. What it has aligned is kept: Continue in the kit’s Make goes on from there."
            : "Quitting stops it, and it starts over from the beginning next time (finished indexes are kept). Keep GenACGT open until it ends, or pause it."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit and Stop the Run")
        alert.buttons[1].hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Self.stopRun?()
        // Give the tools a moment to stop before the app goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// The Live Activity goes with the app; the self-test's result becomes the exit code, after a normal quit.
    func applicationWillTerminate(_ notification: Notification) {
        WorkLiveActivity.shared.endAtQuit()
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

    /// GENACGT_DATABASE=<file>: an experiment's own kits database, and nothing else different (19 December 2026, the person's
    /// rule: a test copy must work as the app does for the person, or each test finds another difference instead of a bug).
    /// Unlike APP_STORE (snapshots, self-test, seed data: sample tables, no downloads, files outside /tmp left alone, no Live
    /// Activity, a support folder of its own), this copy is the real app in every way: Settings' folders (Reference, Results,
    /// Temp), the speed books and the calibration it learns into, Live Activities, the instance lock (so the person's own copy
    /// is closed meanwhile). Only the sessions, files and runs it records go into this file.
    static let experimentDatabase: URL? = {
        guard !isOverridden, let path = ProcessInfo.processInfo.environment["GENACGT_DATABASE"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }()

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
        if let experimentDatabase { return experimentDatabase }
        return databaseFolder.appending(path: DatabaseLocation.fileName)
    }

    /// The database's earlier file name becomes GenACGTAllkitsinfo.sqlite; the database that sat beside the other files in
    /// Application Support/GenACGT moves into Kits; a move from an earlier version (asked for, done at launch) is done as
    /// before: copied as one file, checked, the choice kept, and the old files to the Trash.
    static func prepareDatabase() {
        // An experiment's database is never moved, renamed, or taken for the person's.
        guard !isOverridden, experimentDatabase == nil else { return }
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
