import AppKit
import GenACGTKit
import Foundation

/// Self-test for agents: runs the app's real functions on a test store,
/// prints PASS or FAIL per check, and quits with exit code 0 or 1.
///   APP_STORE=/tmp/GenACGT-self.sqlite /Applications/GenACGT.app/Contents/MacOS/GenACGT --selftest
/// (tools/selftest.sh does this.) Add a check for every story with logic.
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    /// Read by AppDelegate.applicationWillTerminate.
    static var exitCode: Int32 = 0
    private static var failures = 0
    private static var count = 0

    static func runIfRequested(model: AppModel) {
        guard requested else { return }
        // Print each line at once, so a crash keeps the lines before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        guard Store.isOverridden else {
            print("SELFTEST refused: set APP_STORE to a file in /tmp")
            finish(code: 1)
            return
        }
        Task {
            try? await Task.sleep(for: .seconds(0.5))
            hardware(model)
            sessions(model)
            kitMove()
            await menuKeys()
            await unreachableDownload()
            await tools(model)
            await builtInPanel(model)
            await severalKits(model)
            await pipelines(model)
            await runControls(model)
            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
    }

    // MARK: Menu keys

    /// The person's own keys (Help › Keyboard Shortcuts…), in the real menu bar: chosen, refused, working, and back.
    private static func menuKeys() async {
        let command = "Keyboard Shortcuts…"
        func shown() -> MenuKey? { ShortcutRow.all().first { $0.title == command }?.key }
        func type(_ character: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                               characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        let recorder = KeyRecorder.shared, keys = MenuKeys.shared
        check("every command of GenACGT's with keys is one that can take others",
              ShortcutRow.all().contains { $0.command == "Show File Header" } && shown() == MenuKey("/"), shown()?.glyphs ?? "none")
        let taken = Dictionary(grouping: ShortcutRow.all().filter { $0.key != nil }, by: \.keys).filter { $0.value.count > 1 }
        check("no two commands have the same keys", taken.isEmpty, taken.map { "\($0.key): \($0.value.map(\.title))" }.joined(separator: "; "))

        recorder.start(command)
        type("o", 31, .command)
        await settle { recorder.problem != nil }
        check("another command's keys are refused by its name", recorder.problem?.contains("Open Kit…") == true && recorder.command == command, recorder.problem ?? "nothing said")
        type("\u{1B}", 53)
        await settle { recorder.command == nil }
        check("Esc keeps the old keys", recorder.command == nil && keys.book.own.isEmpty)

        recorder.start(command)
        type("j", 38, .command)
        await settle { shown() == MenuKey("j") }
        check("the keys typed are the command's, in the menu at once", shown() == MenuKey("j"), shown()?.glyphs ?? "none")
        func window() -> NSWindow? { NSApp.windows.first { $0.title == "Keyboard Shortcuts" && $0.isVisible } }
        type("j", 38, .command)
        await settle { window() != nil }
        check("the new keys run the command", window() != nil)
        window()?.close()

        keys.reset(command)
        await settle { shown() == MenuKey("/") }
        check("a command gets GenACGT's keys back", shown() == MenuKey("/") && keys.book.own.isEmpty, shown()?.glyphs ?? "none")
    }

    // MARK: HardwareProfiler

    private static func hardware(_ model: AppModel) {
        let hardware = model.hardware
        let profile = hardware.profile
        print("INFO \(profile.chip): \(profile.coreSummary) cores, \(Int64(profile.physicalMemory).formatted(.byteCount(style: .memory)))")
        check("the profile reads cores and memory", profile.totalCores > 0 && profile.physicalMemory > 0)
        check("live memory is read", hardware.memory != nil)

        hardware.simulate(memory: MemorySnapshot(physical: profile.physicalMemory, used: profile.physicalMemory / 10))
        let calm = hardware.plan
        print("INFO plan: \(calm.threads) of \(calm.totalCores) threads, budget \(Int64(calm.memoryBudget).formatted(.byteCount(style: .memory))), sort -m \(calm.sortMemoryArgument)")
        check("a run uses every core", calm.threads == profile.totalCores || calm.limits.contains { if case .memory = $0 { true } else { false } },
              "\(calm.threads) of \(profile.totalCores)")

        hardware.simulate(memory: MemorySnapshot(physical: profile.physicalMemory, used: profile.physicalMemory / 100 * 95))
        let guarded = hardware.plan
        check("the RAM guard cuts threads when memory is full", guarded.threads < calm.threads || profile.totalCores <= 2, "\(guarded.threads)")
        check("the RAM guard keeps the reserve free", guarded.memoryBudget <= profile.physicalMemory - guarded.memoryReserve)

        hardware.simulate(memory: nil, thermal: .serious)
        check("heat does not limit the threads (left to the fans and macOS)", hardware.plan.threads == ResourcePlanner.plan(profile: profile).threads)
        hardware.simulate(memory: nil)
    }

    // MARK: Downloads with no internet

    /// A server not reached from here (a name that never resolves, as on a Mac cabled to another with no internet) makes a
    /// download wait for the internet, its line saying so, instead of failing at once.
    private static func unreachableDownload() async {
        let url = URL(string: "https://genacgt-selftest.invalid/file.bin")!
        let download = Task { try await RetryingDownload.file(from: url) }
        try? await Task.sleep(for: .seconds(4))
        let waiting = NetworkState.shared.waitsForInternet > 0 && NetworkState.shared.isCutOff
        download.cancel()
        let result = await download.result
        check("a download from a server not reached waits for the internet, and stops when cancelled",
              waiting && { if case .failure = result { true } else { false } }(), "waiting \(waiting)")
        try? await Task.sleep(for: .seconds(0.5))
        check("nothing waits for the internet once it is cancelled", NetworkState.shared.waitsForInternet == 0)
    }

    // MARK: Archive and Move Whole Kit

    private static func kitMove() {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: "/tmp/GenACGT-selftest/kitmove", isDirectory: true)
        try? fm.removeItem(at: base)
        let kit = base.appending(path: "PersonA-NG1", directoryHint: .isDirectory)
        let cram = kit.appending(path: "PersonA-NG1-GenACGT-CRAM/a.cram")
        try? fm.createDirectory(at: cram.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: cram.path, contents: Data(repeating: 1, count: 1000))
        fm.createFile(atPath: kit.appending(path: "lab.bam").path, contents: Data(repeating: 2, count: 500))
        let archive = base.appending(path: "Cold/PersonA-NG1", directoryHint: .isDirectory)
        check("an archive keeps the kit's folders (GenACGT-CRAM/a.cram stays in GenACGT-CRAM)",
              AppModel.archivePlace(of: cram, under: [kit], in: archive).path == archive.path + "/PersonA-NG1-GenACGT-CRAM/a.cram")
        check("a file outside the kit goes to the archive's top",
              AppModel.archivePlace(of: URL(fileURLWithPath: "/x/b.vcf"), under: [kit], in: archive).path == archive.path + "/b.vcf")
        check("a moved kit's paths follow it, its neighbours' do not",
              AppModel.rebased(cram.path, from: kit.path, to: archive.path) == archive.path + "/PersonA-NG1-GenACGT-CRAM/a.cram"
              && AppModel.rebased(kit.path + "-2/x", from: kit.path, to: archive.path) == kit.path + "-2/x")
        try? fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        let moved = (try? moveFolder(kit, to: archive, canceller: MoveCanceller())) != nil
        check("Move Whole Kit moves the folder as it lies", moved && !fm.fileExists(atPath: kit.path)
              && AppModel.folderSize(archive) == 1500 && fm.fileExists(atPath: archive.path + "/PersonA-NG1-GenACGT-CRAM/a.cram"))
        let copy = base.appending(path: "copy.bam")
        try? copyFile(archive.appending(path: "lab.bam"), to: copy, canceller: MoveCanceller())
        check("a copy across disks keeps every byte", InputScanner.size(copy) == 500)
        try? fm.removeItem(at: base)
    }

    // MARK: SessionVault

    private static func sessions(_ model: AppModel) {
        // A first launch: no session yet. Settings › Folders still takes a folder, the first session gets it, and it
        // outlives that session (it used to live in the sessions' rows only).
        if model.sessions.isEmpty {
            let kept = URL(fileURLWithPath: "/tmp/GenACGT-selftest/kept-temp", isDirectory: true)
            try? FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
            model.setSharedFolder(kept, role: .scratch)
            check("Settings › Folders takes a folder before any session exists", model.sharedFolder(.scratch)?.path == kept.path)
            model.newSession()
            let first = model.selectedSession
            check("the first session takes the folders chosen before it", first?.folders[.scratch]?.url.path == kept.path)
            if let first { try? model.vault.delete(first.id) }
            model.reload()
            check("the shared folders outlive the last session", model.sessions.isEmpty && model.sharedFolder(.scratch)?.path == kept.path)
            model.setSharedFolder(nil, role: .scratch)
            check("a shared folder cleared with no session is cleared", model.sharedFolder(.scratch) == nil)
        }
        let before = model.sessions.count
        model.newSession()
        check("New Session adds one session", model.sessions.count == before + 1)
        // Previous Kits columns in a dragged order; a column the saved order lacks (added later) follows its old neighbour.
        let dragged = "test,name,y,mt,person,lab,kitID,coverage,yCoverage,health,added"
        check("Previous Kits columns keep a dragged order", DrawerColumn.ordered(dragged).map(\.rawValue).joined(separator: ",")
              == "test,name,y,mt,person,lab,kitID,from,readOn,coverage,yCoverage,health,added", DrawerColumn.ordered(dragged).map(\.rawValue).joined(separator: ","))
        // A second click on + opens the same blank session, not another one.
        let made = model.selectedSessionID
        model.newSession()
        check("New Session twice makes one blank session", model.sessions.count == before + 1 && model.selectedSessionID == made)
        // A gone session's name field saving late (a blank one dropped as another opened) shows no alert.
        if let gone = try? model.vault.createSession(name: "Gone") {
            try? model.vault.delete(gone.id)
            model.rename(gone.id, to: "Late save", byHand: true)
            check("a gone session's late save shows no alert", model.errorMessage == nil, model.errorMessage ?? "")
            model.errorMessage = nil
        }
        guard let id = model.selectedSessionID else {
            check("the new session is selected", false)
            return
        }
        check("the new session is selected", true)
        check("the Session menu is enabled", MenuState.shared.hasSession)

        let folder = URL(fileURLWithPath: "/tmp/GenACGT-selftest/reads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.appending(path: "S1_R1.fastq.gz").path, contents: Data())
        model.setFolder(folder, role: .input, for: id)
        model.setFolder(URL(fileURLWithPath: "/tmp"), role: .output, for: id)
        model.rename(id, to: "Self test")

        // A second connection sees what the app saved.
        let saved = try? SessionVault(url: Store.url).session(id: id)
        check("the session is saved in SQLite", saved?.name == "Self test")
        check("the reads folder is saved", saved?.folders[.input]?.path == folder.path)
        check("the reads folder holds reads", FolderInspector.inspect(folder, role: .input).readFiles == 1)
        check("the session still needs a reference", saved?.hasRequiredFolders == false)


        model.clearFolder(.output, for: id)
        check("clearing a folder forgets it", model.selectedSession?.folders[.output] == nil)

        UserDefaults.standard.set(false, forKey: "confirmDelete")
        model.requestDelete(id)
        UserDefaults.standard.removeObject(forKey: "confirmDelete")
        check("deleting the session removes it", model.sessions.count == before && model.pendingDelete == nil)
        check("deleting moves the selection away", model.selectedSessionID != id)
    }

    // MARK: Bundled tools

    private static func tools(_ model: AppModel) async {
        let catalog = model.tools
        catalog.rescan()
        guard let folder = catalog.folder else {
            print("INFO no BundledResources folder in the app; skipping tool checks")
            return
        }
        print("INFO tools folder: \(folder.path), \(catalog.programs.count) tools, \(catalog.libraries.count) libraries")
        check("every bundled tool can run", catalog.programs.allSatisfy(\.isExecutable),
              catalog.programs.filter { !$0.isExecutable }.map(\.name).joined(separator: ", "))
        await catalog.probeVersions()
        // The Y's marker list ships with the app (docs/YQUALITY.md): IJ's PF3504, derived in men of every clade, is set aside.
        let quality = YMarkerQuality.load(YMarkerQuality.url(besideHaplogroups: folder.appending(path: "haplogroups")))
        let pf3504 = YFullMarker(node: 0, name: "PF3504", position: 3_383_013, ancestral: "G", derived: "C")
        check("Y markers that mislead are set aside, by build", quality.count(build: GenomeBuild.grch38.rawValue) > 1_000
              && quality.reasons(pf3504, build: GenomeBuild.t2t.rawValue) == [.polarity],
              "GRCh38 \(quality.count(build: GenomeBuild.grch38.rawValue)), PF3504 on T2T \(quality.reasons(pf3504, build: GenomeBuild.t2t.rawValue))")
        for tool in catalog.programs {
            print("INFO \(tool.name): \(catalog.versions[tool.id] ?? "no version")")
        }
        check("every bundled tool answers", catalog.programs.allSatisfy { catalog.versions[$0.id] != nil })
    }

    // MARK: Milestone 2: inputs, forensics, Guardian, align, export

    private static func waitForRun(_ model: AppModel, seconds: Double = 120) async {
        try? await Task.sleep(for: .milliseconds(200))
        let deadline = Date.now.addingTimeInterval(seconds)
        while model.runs.isBusy, Date.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Starts a run once the runner is free (opening a session can start one of its own: a lab file's index), waits for
    /// it, and says what happened when it did not start or did not succeed: the alert's text, or the run's message.
    private static func runAlone(_ model: AppModel, session: UUID, seconds: Double = 120, _ start: () -> Void) async -> String {
        await waitForRun(model, seconds: seconds)
        let before = Set(((try? model.vault.runs(for: session)) ?? []).map(\.id))
        model.errorMessage = nil
        start()
        await waitForRun(model, seconds: seconds)
        // The session page reads the files made, and their headers, again when a run ends (onChange of the run
        // history); a self-test has no page on screen, so it does the same, or `latest` still names the file made before.
        model.workspace?.reloadRecords(vault: model.vault)
        model.refreshWorkspace()
        await model.workspaceLoaded()
        guard let run = ((try? model.vault.runs(for: session)) ?? []).first(where: { !before.contains($0.id) }) else {
            return "did not start: \(model.errorMessage ?? "no alert")"
        }
        return run.status == .succeeded ? "" : "\(run.status.rawValue): \(run.message)"
    }

    /// Waits until a condition holds, five seconds at most: a pause or a resume passes through the runner's own task,
    /// which a busy Mac (a build on every core) starts late.
    private static func settle(seconds: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !condition(), Date.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private static func pipelines(_ model: AppModel) async {
        guard ToolSet.from(model.tools.tools, environment: model.tools.environment).isSuccess else {
            print("INFO samtools, bcftools, or bwa-mem4 not bundled; skipping pipeline checks")
            return
        }
        let root = URL(fileURLWithPath: "/tmp/GenACGT-selftest/m3", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        guard let genome = try? SyntheticGenome.write(to: root) else {
            check("the synthetic genome is written", false)
            return
        }
        // A second reference in a subfolder, named like T2T-CHM13.
        let t2tFolder = genome.reference.deletingLastPathComponent().appending(path: "t2t", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: t2tFolder, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: genome.reference, to: t2tFolder.appending(path: "chm13v2.0.fa"))
        let results = root.appending(path: "results", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)

        model.newSession()
        guard let id = model.selectedSessionID else { return }
        model.rename(id, to: "Synthetic HG")
        model.setFolder(genome.reads[0].deletingLastPathComponent(), role: .input, for: id)
        model.setFolder(genome.reference.deletingLastPathComponent(), role: .reference, for: id)
        model.setFolder(results, role: .output, for: id)
        await model.workspaceLoaded()
        guard let workspace = model.workspace, var session = model.selectedSession else { return }

        check("S-010 the FASTQ pair is found", workspace.inputs.map(\.kind) == [.fastqPair])
        let readsFolder = genome.reads[0].deletingLastPathComponent()
        // A file copied into Source later shows up without reopening the session.
        let inputsBefore = model.workspace?.inputs.count ?? 0
        try? FileManager.default.removeItem(at: readsFolder.appending(path: "late.bam"))
        FileManager.default.createFile(atPath: readsFolder.appending(path: "late.bam").path, contents: Data("not really a BAM".utf8))
        let watchStart = Date.now
        while (model.workspace?.inputs.count ?? 0) == inputsBefore, Date.now.timeIntervalSince(watchStart) < 15 {
            try? await Task.sleep(for: .milliseconds(250))
        }
        check("a file added to Source later shows without a restart", (model.workspace?.inputs.count ?? 0) == inputsBefore + 1,
              "\(model.workspace?.inputs.count ?? 0) inputs after \(Int(Date.now.timeIntervalSince(watchStart))) s")
        try? FileManager.default.removeItem(at: readsFolder.appending(path: "late.bam"))
        let goneStart = Date.now
        while (model.workspace?.inputs.count ?? 0) != inputsBefore, Date.now.timeIntervalSince(goneStart) < 15 {
            try? await Task.sleep(for: .milliseconds(250))
        }
        check("a file removed from Source goes without a restart", (model.workspace?.inputs.count ?? 0) == inputsBefore)

        // Verify MD5: the lab's sum is kept, the file's is read, and they are compared.
        let sumFile = FileManager.default.temporaryDirectory.appending(path: "genacgt-md5-\(UUID().uuidString).bam")
        try? Data("The quick brown fox jumps over the lazy dog".utf8).write(to: sumFile)
        if let sessionID = model.selectedSessionID {
            model.checksums.verify(sumFile, expected: "9e107d9d372bb6826bd81d3542a419d6", session: sessionID, model: model)
            for _ in 0..<50 where model.checksums.progress[sumFile.path] != nil { try? await Task.sleep(for: .milliseconds(100)) }
            let result = model.selectedSession.flatMap { model.checksums.result(sumFile, in: $0) }
            check("Verify MD5 compares a file with the lab's checksum", result?.matches == true, result?.actual ?? "no result")
        }
        try? FileManager.default.removeItem(at: sumFile)

        // A haplogroup a new YFull tree changed: New with what it was, put away when asked (or when its session closes).
        model.markNew(id, .yHaplogroup, was: "R-Y4364")
        check("a changed haplogroup shows New with what it was", model.selectedSession?.wasBefore(.yHaplogroup) == "R-Y4364")
        model.clearNew(id)
        check("New goes once seen", model.selectedSession?.wasBefore(.yHaplogroup) == nil)
        // The open session is checked by its page, not by the background recheck.
        check("the background recheck leaves the open session to its page", !model.sessionsOnOlderTrees().contains { $0.id == id })

        // A 23andMe file an export run made before 22 November 2026 (its summary has no rule): a Problem with Export Again;
        // the same file written by the rule of now is none.
        let oldExport = results.appending(path: "Synthetic_GRCh37.23andMe_v5.txt")
        try? Data("# rsid\tchromosome\tposition\tgenotype\nrs1\t1\t100\tAG\n".utf8).write(to: oldExport)
        try? model.vault.addArtifact(ArtifactRecord(sessionID: id, runID: UUID(), stage: .export, assembly: "GRCh37", path: oldExport.path,
                                                    size: InputScanner.size(oldExport)))
        FileResults.write("export", Data(#"{"sites":1,"called":1,"noCalls":0,"heterozygous":1,"sex":"M","outputBuild":"GRCh37","output":"x"}"#.utf8), for: oldExport)
        workspace.reloadRecords(vault: model.vault)
        let olderProblem = model.problems(workspace, session: session).first { $0.id.hasPrefix("older-chip-export|") }
        check("a 23andMe file made before the indel fix is a Problem with Export Again", olderProblem?.fix?.title == "Export Again…",
              olderProblem?.title ?? "no problem")
        if let data = try? JSONEncoder().encode(ExportSummary(sites: 1, called: 1, noCalls: 0, heterozygous: 1, sex: .male, outputBuild: "GRCh37", output: oldExport.path)) {
            FileResults.write("export", data, for: oldExport)
        }
        workspace.reloadRecords(vault: model.vault)
        check("the same file made by the rule of now is no Problem",
              !model.problems(workspace, session: session).contains { $0.id.hasPrefix("older-chip-export|") })

        check("S-012 FASTQ forensics name the sequencer", workspace.inputs.first.flatMap(workspace.fastqForensics)?.reads.instrument?.model == "NovaSeq 6000")
        check("S-024 GRCh37 and T2T references are told apart",
              workspace.reference(for: .t2t)?.fasta.lastPathComponent == "chm13v2.0.fa" && workspace.reference(for: .grch37)?.fasta.lastPathComponent == "genome.fa")
        check("S-026 the read count of the FASTQ is estimated", (workspace.readEstimates.values.first ?? 0) > 1_000)

        // A new session takes Reference, Scratch, and Results from the last one; Reads starts empty.
        model.newSession()
        if let fresh = model.selectedSession, fresh.id != id {
            let sharedResults = model.sharedFolder(.output)
            check("a new session keeps the Reference and Results folders, not Reads", fresh.folders[.reference]?.url.standardizedFileURL == genome.reference.deletingLastPathComponent().standardizedFileURL
                  && fresh.folders[.output]?.url == sharedResults && fresh.folders[.input] == nil)
            // Settings > Folders > Results > Use Reads: results go next to each kit's reads.
            model.setSharedFolder(nil, role: .output)
            // One session per kit: Reads that another session holds open that session again; the blank one goes.
            let reads = genome.reads[0].deletingLastPathComponent()
            model.loadReads(reads, from: fresh.id)
            check("loading a kit loaded before opens its session again", model.selectedSessionID == id && !model.sessions.contains { $0.id == fresh.id })
            // A new kit in a session that holds one: a new session, the old one stays.
            let otherKit = FileManager.default.temporaryDirectory.appending(path: "genacgt-selftest-kit-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: otherKit, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: otherKit.appending(path: "K2_R1.fastq.gz").path, contents: Data("@r\nA\n+\nI\n".utf8))
            let before = model.sessions.count
            model.loadReads(otherKit, from: id)
            let kit2 = model.selectedSessionID
            check("a new kit gets its own session and the old one closes into the list", kit2 != id && model.sessions.count == before + 1
                  && model.sessions.first { $0.id == id }?.folders[.input]?.url.standardizedFileURL == reads.standardizedFileURL
                  && model.selectedSession?.folders[.input]?.url.standardizedFileURL == otherKit.standardizedFileURL)
            // The same kit from a folder inside it, chosen in its own session: no new session.
            let lanes = otherKit.appending(path: "lanes")
            try? FileManager.default.createDirectory(at: lanes, withIntermediateDirectories: true)
            model.loadReads(lanes, from: kit2)
            check("the same kit from a folder inside it stays in its session", model.sessions.count == before + 1 && model.selectedSessionID == kit2)
            model.loadReads(reads, from: kit2)
            check("going back to the first kit restores its session and keeps the second", model.selectedSessionID == id && model.sessions.count == before + 1)
            // A kit moved by hand to another place (its Source gone) and opened again: its own session, records following.
            let fm = FileManager.default
            let movedBase = fm.temporaryDirectory.appending(path: "genacgt-selftest-moved-\(UUID().uuidString.prefix(8))")
            let oldKit = movedBase.appending(path: "Disk1/PersonM-NG9"), newKit = movedBase.appending(path: "Disk2/PersonM-NG9")
            let oldCram = oldKit.appending(path: "PersonM-NG9-GenACGT-CRAM/PersonM_NG9_GRCh38_30x.cram")
            try? fm.createDirectory(at: oldCram.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.createDirectory(at: newKit.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: oldKit.appending(path: "M_R1.fastq.gz").path, contents: Data("@r\nA\n+\nI\n".utf8))
            fm.createFile(atPath: oldCram.path, contents: nil)
            if let handle = try? FileHandle(forWritingTo: oldCram) { try? handle.truncate(atOffset: UInt64(KitRelocation.bigFile) + 3); try? handle.close() }
            model.loadReads(oldKit, from: kit2)
            let movedID = model.selectedSessionID
            if let movedID {
                try? model.vault.addArtifact(ArtifactRecord(sessionID: movedID, runID: nil, stage: .cram, assembly: "GRCh38", path: oldCram.path,
                                                            companions: [], coverage: 30, size: InputScanner.size(oldCram)))
            }
            try? fm.moveItem(at: oldKit, to: newKit)
            model.newSession()
            let blankID = model.selectedSessionID
            let count = model.sessions.count
            model.loadReads(newKit, from: blankID)
            let followed = movedID.flatMap { try? model.vault.artifacts(for: $0) }?.first?.path
            check("a kit moved by hand opens its own session again, its records following",
                  model.selectedSessionID == movedID && model.sessions.count == count - 1
                  && followed == newKit.standardizedFileURL.path + "/PersonM-NG9-GenACGT-CRAM/PersonM_NG9_GRCh38_30x.cram", followed ?? "no record")
            if let movedID { model.delete(movedID) }
            try? fm.removeItem(at: movedBase)
            if let kit2 { model.delete(kit2) }
            try? FileManager.default.removeItem(at: otherKit)
            model.newSession()
            guard let fresh = model.selectedSession, fresh.id != id else { return }
            model.setFolder(reads, role: .input, for: fresh.id)
            check("each kit gets its own folder in Results", {
                guard var probe = model.sessions.first(where: { $0.id == fresh.id }) else { return false }
                probe.overrides[WGSSession.resultsPlaceKey] = nil  // a kit made before results went beside Source
                let root = URL(fileURLWithPath: "/tmp/genacgt-kits", isDirectory: true)
                probe.folders[.output] = FolderRef(role: .output, path: root.path)
                probe.folders[.input] = FolderRef(role: .input, path: root.appending(path: "PersonA-GFX0000001/GFX0000001_fastqs").path)
                let inside = probe.kitResultsFolder?.path == root.appending(path: "PersonA-GFX0000001").path && probe.resultsLayout?.plainNames == false
                probe.folders[.input] = FolderRef(role: .input, path: "/Volumes/Lab/K1")
                return inside && probe.kitResultsFolder?.path == root.appending(path: "K1").path
            }())
            check("results default to the Source folder", model.sessions.first { $0.id == fresh.id }?.resultsFolder?.url.standardizedFileURL
                  == genome.reads[0].deletingLastPathComponent().standardizedFileURL)
            let besideSource = genome.reads[0].deletingLastPathComponent().resolvingSymlinksInPath()
            check("a new kit's results go beside its Source, in GenACGT-FASTQ, GenACGT-BAM…, even with a Results folder",
                  model.sessions.first { $0.id == fresh.id }?.kitResultsFolder?.resolvingSymlinksInPath().path == besideSource.path,
                  (model.sessions.first { $0.id == fresh.id }?.kitResultsFolder?.path ?? "none") + " vs " + besideSource.path)
            let chosen = FileManager.default.temporaryDirectory.appending(path: "genacgt-selftest-results-\(UUID().uuidString)")
            model.setResultsFolder(chosen, for: fresh.id)
            check("a folder chosen for a kit takes its results", model.sessions.first { $0.id == fresh.id }?.kitResultsFolder?.resolvingSymlinksInPath().path == chosen.resolvingSymlinksInPath().path)
            model.setResultsFolder(nil, for: fresh.id)
            check("Save Beside Source puts them back", model.sessions.first { $0.id == fresh.id }?.kitResultsFolder?.resolvingSymlinksInPath().path == besideSource.path)
            check("a read-only Source sends results to Results", {
                guard var probe = model.sessions.first(where: { $0.id == fresh.id }) else { return false }
                probe.folders[.input] = FolderRef(role: .input, path: "/System")
                probe.folders[.output] = FolderRef(role: .output, path: "/tmp/genacgt-kits")
                return probe.kitResultsFolder?.path == "/tmp/genacgt-kits/System"
            }())
            // Settings > Folders: one Temp folder for every session, then back to the Results folder.
            let temp = FileManager.default.temporaryDirectory.appending(path: "genacgt-selftest-temp-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            model.setSharedFolder(temp, role: .scratch)
            check("Settings sets the Temp folder for every session", model.sessions.allSatisfy { $0.folders[.scratch]?.url.standardizedFileURL == temp.standardizedFileURL }
                  && model.sharedFolder(.scratch)?.standardizedFileURL == temp.standardizedFileURL)
            model.setSharedFolder(nil, role: .scratch)
            check("Temp goes back to the internal disk", model.sessions.allSatisfy { $0.folders[.scratch] == nil }
                  && model.sessions.first { $0.id == fresh.id }?.tempFolder == WGSSession.internalTemp)
            try? FileManager.default.removeItem(at: temp)
            model.setSharedFolder(sharedResults, role: .output)
            model.setKit(lab: "Nebula", kitID: "NB9", for: fresh.id)
            // Named after its Source folder (the one above a generic "reads"), not after lab and kit.
            let folder = genome.reads[0].deletingLastPathComponent()
            let expected = ["reads", "fastq", "bam"].contains(folder.lastPathComponent.lowercased()) ? folder.deletingLastPathComponent().lastPathComponent : folder.lastPathComponent
            check("a session GenACGT named takes its Source folder's name",
                  model.sessions.first { $0.id == fresh.id }?.name == SessionNaming.clean(expected), model.sessions.first { $0.id == fresh.id }?.name ?? "")
            model.rename(fresh.id, to: "Mine", byHand: true)
            model.setKit(lab: "Nebula", kitID: "NB8", for: fresh.id)
            check("a name typed by hand stays", model.sessions.first { $0.id == fresh.id }?.name == "Mine")
            model.delete(fresh.id)
        }
        model.selection = .session(id)
        await model.workspaceLoaded()

        model.setKit(lab: "Dante", kitID: "DN000001", for: id)
        session = model.selectedSession ?? session
        check("S-027 Lab and Kit ID are saved", session.lab == "Dante" && session.kitID == "DN000001")

        // A kit bwa-mem4 reads whole in under 20 minutes builds the whole T2T for YFull; a big one takes the candidates.
        if let workspace = model.workspace {
            check("S-034 a quick kit's T2T for the haplogroup data is the whole genome", model.yfullT2TSteps(workspace).map(\.title) == ["Build T2T from every read"])
            model.quickWholeGenomeT2T = 0
            check("S-034 a long one's comes from minibwa's candidates",
                  model.yfullT2TSteps(workspace).map(\.title) == ["Haplogroup data, step 1 of 2: find the Y and MT reads", "Haplogroup data, step 2 of 2: align them to T2T"])
        }
        // A build (minibwa) -> candidates -> T2T (bwa-mem4) -> CRAM, as a queue. The synthetic genome is GRCh37.
        model.markDuplicates = true
        if let workspace = model.workspace {
            model.buildWholeGenome(.grch37, asBAM: true)   // a BAM: the chain archives it as a CRAM after
            for step in model.yfullT2TSteps(workspace) { model.runs.enqueue(step.title, session: id) { step.start(model) } }
            model.runs.enqueue("Archive BAM-37 as CRAM", session: id) { if let bam = model.workspace?.latest(.bam37) { model.startCRAM(bam) } }
        }
        check("S-034 a build starts and the haplogroup data steps and the CRAM queue behind it",
              model.runs.active?.record.kind == .align && model.runs.queue.map(\.title) == ["Haplogroup data, step 1 of 2: find the Y and MT reads", "Haplogroup data, step 2 of 2: align them to T2T", "Archive BAM-37 as CRAM"],
              model.runs.queue.map(\.title).joined(separator: ", "))
        // Another kit opened while they go: the queued runs stay this kit's (they started on the open one, 23 December 2026).
        model.newSession()
        let other = model.openSessionID
        let chainStart = Date.now
        while model.runs.isBusy, Date.now.timeIntervalSince(chainStart) < 300 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        check("S-034 a kit opened while a queue goes stays open and gets none of its runs", other != nil && other != id && model.openSessionID == other
              && model.workspace?.sessionID == other && other.flatMap { try? model.vault.runs(for: $0) }?.isEmpty == true)
        model.selection = .session(id)
        await model.workspaceLoaded()
        print("INFO the chain took \(Date.now.timeIntervalSince(chainStart).formatted(.number.precision(.fractionLength(1)))) s")
        let runs = (try? model.vault.runs(for: id)) ?? []
        check("S-034 the chain ran four runs, all finished", runs.count == 4 && runs.allSatisfy { $0.status == .succeeded },
              runs.map { "\($0.kind.rawValue):\($0.status.rawValue) \($0.message)" }.joined(separator: "; "))
        let bam37 = model.workspace?.latest(.bam37)
        let name37 = bam37?.url.lastPathComponent ?? ""
        // The session's name comes first when it says more than the kit ID (KitIdentity.prefix).
        check("S-027 BAM-37 is named Lab_Kit_GRCh37_coverage.bam", name37.contains("Dante_DN000001_GRCh37_") && name37.hasSuffix("x.bam"), name37)
        guard let bam37 else { return }
        // Each kind of file in its own GenACGT-… folder, beside the lab's files (the new layout, 16 November 2026).
        check("the BAM is in GenACGT-BAM beside the lab's files", bam37.url.deletingLastPathComponent().lastPathComponent.hasSuffix("GenACGT-BAM")
              && model.selectedSession?.resultsLayout?.plainNames == false, bam37.url.deletingLastPathComponent().path)
        // GenACGT's own BAM has no statistics: its paired share is read beside the page's load, so Build CRAM's sheet, which
        // asks it while drawing, reads no file (and a realign of it unpacks in parts).
        do {
            let asked = Date.now
            while model.pairedShare(of: bam37.url) == nil, Date.now.timeIntervalSince(asked) < 10 { try? await Task.sleep(for: .milliseconds(100)) }
            let from = model.statsStore.stats[bam37.path]?.sample != nil ? "statistics" : model.pairedShares[bam37.path] != nil ? "read beside the load" : "nowhere"
            check("Build CRAM knows the paired share of GenACGT's BAM without reading it while drawing", (model.pairedShare(of: bam37.url) ?? 0) > 0.98,
                  "\(model.pairedShare(of: bam37.url).map { "\($0)" } ?? "none") from \(from)")
        }
        let header37 = model.workspace?.outputForensics[bam37.path]
        check("S-032 the fast build ran minibwa", header37?.aligner?.label.hasPrefix(model.engine(for: .grch37).title) == true, header37?.aligner?.label ?? "none")
        check("S-033 BAM-37 carries the kit card", header37.flatMap { KitCard.fromHeader(comments: $0.comments) }?[.instrument] == "Illumina NovaSeq 6000")
        if let samtools = model.tools.samtools {
            let stats = try? await AlignmentStats.measure(bam37.url, samtools: samtools, environment: model.tools.environment, full: true)
            check("statistics read reads, depth, and breadth of BAM-37", (stats?.mappedReads ?? 0) > 0 && stats?.hasCoverageRows == true
                  && (stats?.breadth ?? 0) > 0 && (stats?.meanDepth ?? 0) > 0
                  && stats?.sample?.medianInsertSize != nil && !(stats?.primary.isEmpty ?? true),
                  stats.map { "\($0.mappedReads) mapped, depth \($0.meanDepth ?? -1), breadth \($0.breadth ?? -1)" } ?? "failed")
        }
        let fastqHG = model.workspace?.latest(.fastqHG)
        let pairs = fastqHG.flatMap { Gzip.text(of: $0.url) }.map { $0.split(separator: "\n").count / 4 } ?? 0
        check("S-022 FASTQ-hg holds every candidate pair", pairs == genome.candidatePairs, "\(pairs) of \(genome.candidatePairs)")
        let t2t = model.workspace?.latest(.bamT2T)
        let headerT2T = t2t.flatMap { model.workspace?.outputForensics[$0.path] }
        check("S-023 BAM-T2T is made from FASTQ-hg with bwa-mem4", t2t?.url.lastPathComponent.contains("_T2T-hg_") == true
              && headerT2T?.aligner?.label.hasPrefix("BWA-MEM") == true, t2t?.url.lastPathComponent ?? "none")
        let cram = model.workspace?.latest(.cram)
        check("S-025 the CRAM, made last, has its .crai", cram.map { FileManager.default.fileExists(atPath: $0.path + ".crai") } ?? false)
        check("the CRAM is in GenACGT-CRAM", cram?.url.deletingLastPathComponent().lastPathComponent.hasSuffix("GenACGT-CRAM") == true, cram?.path ?? "none")
        // A CRAM is read only with a FASTA holding every one of its contigs: its own reference is found, one of its build
        // missing a contig is not taken for it, and a reference no list knows is said to be one.
        if let cram, let header = model.workspace?.outputForensics[cram.path], let workspace = model.workspace {
            let own = workspace.reference(matching: header)
            var short = own
            short?.contigs = own?.contigs.map { Array($0.dropLast()) }
            short?.fasta = URL(fileURLWithPath: "/tmp/GenACGT-selftest/other-same-build.fa")
            check("a CRAM's forensics know it is a CRAM, and its own reference reads it", header.isCRAM && own != nil)
            check("a FASTA lacking one of a CRAM's contigs is not taken for its reference",
                  short.map { ReferenceGuardian.reference(matching: header, among: [$0]) == nil } ?? false)
            let need = ReferenceNeed(header)
            check("a CRAM on a reference no list knows is said to need one GenACGT doesn't know", need.known == nil && need.contigs == header.contigs.count,
                  need.described)
        }
        if let kitFolder = model.selectedSession?.resultsLayout?.root {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: kitFolder.path)) ?? []).filter { ResultsLayout.isPrefixedName($0) }.sorted()
            check("the kit's folder holds one GenACGT-… folder per kind of file made", names.contains { $0.hasSuffix("GenACGT-BAM") } && names.contains { $0.hasSuffix("GenACGT-CRAM") }
                  && !names.contains(where: { !ResultsLayout.isPrefixedName($0) }), names.joined(separator: ", "))
        }
        // Run logs live in the database, not in a logs folder beside the kit; the kit's history holds what else happened.
        if let session = model.selectedSession, let workspace = model.workspace {
            let logged = workspace.runs.filter { (try? model.vault.runLog($0.id))?.contains("$ ") == true }
            let logsFolder = session.kitResultsFolder?.appending(path: "logs").path ?? "/nonexistent"
            check("run logs are kept in the database, with no logs folder in the kit", !logged.isEmpty && !FileManager.default.fileExists(atPath: logsFolder),
                  "\(logged.count) of \(workspace.runs.count) runs logged")
            let oldLog = URL(fileURLWithPath: "/tmp/genacgt-selftest-old/logs/old.log")
            try? FileManager.default.createDirectory(at: oldLog.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "# Old run\n$ samtools index x.bam".write(to: oldLog, atomically: true, encoding: .utf8)
            let old = RunRecord(sessionID: session.id, kind: .index, title: "Index old.bam", status: .succeeded, logPath: oldLog.path)
            try? model.vault.addRun(old)
            model.importLogFiles()
            check("the log of a run cut off goes into the database, and its file to the Trash",
                  (try? model.vault.runLog(old.id))?.contains("samtools index") == true && !FileManager.default.fileExists(atPath: oldLog.path))
            let events = (try? model.vault.events(for: session.id)) ?? []
            check("the kit's history keeps what happened besides runs", events.contains { $0.kind == .session } && events.contains { $0.kind == .added },
                  events.map(\.title).prefix(4).joined(separator: "; "))
            // S-038: GenACGT's own decisions and failed tries are no history, and a line said again is not written.
            let decisions = ["First analysis", "Statistics not read", "Haplogroups not ", "CRAM of a lab BAM", "Make CRAM"]
            check("S-038 the first analysis writes no line of the kit's history",
                  !events.contains { event in decisions.contains(where: event.title.hasPrefix) }, events.map(\.title).joined(separator: "; "))
            let before = events.count
            model.note(.edit, "Self-test line", "said twice", session: session.id)
            model.note(.edit, "Self-test line", "said twice", session: session.id)
            let after = ((try? model.vault.events(for: session.id)) ?? []).count
            check("S-038 a line said again is not written", after == before + 1, "\(before) then \(after)")
        }
        if let session = model.selectedSession {
            check("S-033 the kit card is kept in the session", session.kitCard?[.flowcells] == "HSYNTHXX")
        }
        // Statistics go up into the session: coverage and sex in the kit card.
        if let session = model.selectedSession, let workspace = model.workspace, let source = StatsSource.forHaplogroups(workspace) {
            // A Y and MT cut of a T2T build outranks a whole GRCh37 file; at one build a whole file outranks its cut.
            check("haplogroups: a T2T cut before a whole GRCh37 file, a whole file before a cut of the same build",
                  HaploRank(t2t: false, coverage: 30, file: "a") < HaploRank(t2t: true, coverage: 2, file: "b", part: true)
                  && HaploRank(t2t: false, coverage: 30, file: "c", part: true) < HaploRank(t2t: false, coverage: 30, file: "d"))
            // A run is checked against Temp's room before it starts: a small one goes as planned, one too big is refused.
            if let folders = workspace.folders(for: session) {
                check("a run that fits Temp keeps its folders", model.roomForWork(1 << 20, in: folders, session: session)?.scratch == folders.scratch)
                model.errorMessage = nil
                check("a run Temp has no room for is refused, saying so", model.roomForWork(Int64.max / 2, in: folders, session: session) == nil
                      && model.errorMessage?.hasPrefix("Not enough room") == true, model.errorMessage ?? "no message")
                model.errorMessage = nil
            }
            // A whole T2T build first; the candidates' T2T-hg never counts (part of the reads).
            check("haplogroups are read from the T2T build when there is one",
                  source.build == .t2t || !StatsSource.all(workspace).contains { $0.build == .t2t && !$0.isPartBuild },
                  source.url.lastPathComponent)
            model.statsStore.load(source, model: model)
            for _ in 0..<100 where model.statsStore.stats[source.id] == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let card = model.foundCard(for: session)
            check("statistics put coverage and sex into the session", card[.coverage] != nil && card[.sex] != nil,
                  "\(card[.coverage] ?? "no coverage"), \(card[.sex] ?? "no sex")")
            // Haplogroups stay hidden until found; a found call goes up into the session too.
            check("haplogroups are hidden until asked", model.foundCard(for: session)[.yHaplogroup] == nil)
            func onTree(_ path: [String]) -> YFullHaplogroup {
                YFullHaplogroup(branch: path.last ?? "", path: path, derived: 5, ancestral: 0, pathAgreement: 1, notIn: [], unread: 0, treeVersion: "14.06.0")
            }
            HaplogroupResults(yfull: onTree(["R-Z2103"]), mt: MTHaplogroup(haplogroup: "H1c3", quality: 0.93, variants: 12)).save(for: source.url)
            model.haploStore.load(source)
            let found = model.foundCard(for: session)
            check("a found haplogroup shows in the session", found[.yHaplogroup] == "R-Z2103" && found[.mtHaplogroup] == "H1c3",
                  "\(found[.yHaplogroup] ?? "no Y"), \(found[.mtHaplogroup] ?? "no mt")")
            // A deeper call found later takes its place.
            let withTree = HaplogroupResults(yfull: onTree(["R-Z2103", "R-Y4364"]))
            withTree.save(for: source.url)
            model.haploStore.forget(source)
            model.haploStore.load(source)
            check("the deeper branch is the session's Y haplogroup", model.foundCard(for: session)[.yHaplogroup] == "R-Y4364",
                  model.foundCard(for: session)[.yHaplogroup] ?? "no Y")
            // An index next to a lab file: the lab's unless built here; right-click changes it.
            let labBAM = source.url.deletingLastPathComponent().appending(path: "selftest_lab.bam")
            let labIndex = URL(fileURLWithPath: labBAM.path + ".bai")
            try? Data("x".utf8).write(to: labBAM); try? Data("x".utf8).write(to: labIndex)
            let sentByLab = model.indexIsLab(labIndex, of: labBAM, in: workspace, session: session)
            model.setOrigin(of: labIndex, personal: true, for: session.id)
            let marked = model.sessions.first { $0.id == session.id }.map { model.indexIsLab(labIndex, of: labBAM, in: workspace, session: $0) }
            check("an index is the lab's until marked as made here", sentByLab && marked == false)
            try? FileManager.default.removeItem(at: labBAM); try? FileManager.default.removeItem(at: labIndex)
            // A lab's ZIP of FASTQ (Dante: GFX…_fastqs.zip) is told from a WGS Extract microarray ZIP by what it holds.
            let zipFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "genacgt-selftest-zip")
            try? FileManager.default.createDirectory(at: zipFolder, withIntermediateDirectories: true)
            for name in ["K_R1.fastq.gz", "K_R2.fastq.gz", "K_23andMe_V5.txt"] { try? Data("x".utf8).write(to: zipFolder.appending(path: name)) }
            func zip(_ name: String, _ files: [String]) -> URL {
                let out = zipFolder.appending(path: name)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                process.currentDirectoryURL = zipFolder
                process.arguments = ["-q", out.path] + files
                try? process.run(); process.waitUntilExit()
                return out
            }
            let reads = LabArchive.list(zip("K_fastqs.zip", ["K_R1.fastq.gz", "K_R2.fastq.gz"]))
            let export = LabArchive.list(zip("K_23andMe_V5.zip", ["K_23andMe_V5.txt"]))
            check("a lab's ZIP of FASTQ is Original, a microarray ZIP is yours", reads?.isLab == true && reads?.summary == "FASTQ R1 and R2 inside" && export?.isLab == false,
                  "\(reads?.summary ?? "unread"), \(export?.summary ?? "unread")")
            // Problems offers to unpack a ZIP of reads (FTDNA's 0026.bam.zip), never a microarray export's.
            let packed = LabArchive.packedReads(in: zipFolder)
            check("a ZIP of the lab's reads is offered to unpack, a microarray ZIP is not",
                  packed.keys.map(\.lastPathComponent) == ["K_fastqs.zip"], packed.keys.map(\.lastPathComponent).sorted().joined(separator: ", "))
            // FTDNA's free Big Y VCF is told by its caller; Big Y-700 from Y-500 by the BED's size when no BAM tells.
            let bigYFile = zipFolder.appending(path: "variants.vcf")
            try? Data("##fileformat=VCFv4.1\n##reference=ucsc.hg38.fasta\n##source=aengine\n".utf8).write(to: bigYFile)
            check("FTDNA's Big Y VCF is told, Y-700 from Y-500 by its regions", BigYVCF.isBigY(bigYFile)
                  && BigYVCF.test(regionBases: 14_868_491) == "Big Y-700" && BigYVCF.test(regionBases: 11_000_000) == "Big Y-500" && BigYVCF.test(regionBases: nil) == "Big Y")
            try? FileManager.default.removeItem(at: zipFolder)
            // Each reference has its color: the text a file or fact shows names its build.
            let named = ["T2T-CHM13", "chm13v2.0.fa", "GRCh37 · hs37d5.fa", "hg19", "BAM-38 (GRCh38)", "T2T-hg · 0.7x · bwa mem"].map { ReferenceBuild(text: $0) }
            check("every build is told by its name, for its color", named == [.t2t, .t2t, .grch37, .hg19, .grch38, .t2t]
                  && ReferenceBuild.all(in: "BAM-37, BAM-38, T2T").count == 3 && Set(ReferenceBuild.allCases.map(\.color)).count == 5,
                  named.map { $0?.short ?? "none" }.joined(separator: ", "))
            // A file whose haplogroups were found goes (deleted in Finder): the session keeps showing them from the database.
            let gone = source.url.deletingLastPathComponent().appending(path: "selftest_chrYM.bam")
            try? Data("x".utf8).write(to: gone)
            var cut = withTree
            cut.yfull?.branch = "R-Y533439"
            cut.save(for: gone)
            // Source held it once (the journal's list of Source); the result is in the database, not beside the file.
            check("haplogroups are kept in the database, not beside the file",
                  (try? model.vault.fileResult("haplogroups", for: gone)) != nil && !FileManager.default.fileExists(atPath: gone.path + ".haplogroups.json"))
            // WGS Extract's Stats reports beside an alignment: into the database with it, and the CSV goes.
            let report = gone.deletingPathExtension().appendingPathExtension("csv")
                .deletingLastPathComponent().appending(path: "selftest_chrYM_idxstats.csv")
            try? Data("chrY\t57227415\t1200\t0\n".utf8).write(to: report)
            if let kept = WGSExtractReport.keep(report) { try? FileManager.default.trashItem(at: report, resultingItemURL: nil); _ = kept }
            check("WGS Extract's idxstats.csv is kept in the database with its alignment, not beside it",
                  (try? model.vault.fileResult("wgse.idxstats", for: gone)).map { String(decoding: $0, as: UTF8.self).hasPrefix("chrY") } == true
                  && !FileManager.default.fileExists(atPath: report.path))
            let listed = (session.sourceList ?? [:])
                .merging(["selftest_chrYM.bam": 1]) { a, _ in a }
            if let text = (try? JSONEncoder().encode(listed)).flatMap({ String(data: $0, encoding: .utf8) }) {
                try? model.vault.setOverride(session.id, key: WGSSession.sourceListKey, value: text)
                model.cacheOverride(session.id, key: WGSSession.sourceListKey, value: text)
            }
            try? FileManager.default.removeItem(at: gone)
            FileResults.remove("haplogroups", for: source.url)
            model.haploStore.forget(source)
            await model.haploStore.loadKept(session.id, vault: model.vault)
            check("haplogroups of a deleted file stay in the session", model.foundCard(for: session)[.yHaplogroup] == "R-Y533439",
                  model.foundCard(for: session)[.yHaplogroup] ?? "no Y")
            withTree.save(for: source.url)
            model.haploStore.load(source)
            check("a file's own results come before kept ones", model.foundCard(for: session)[.yHaplogroup] == "R-Y4364",
                  model.foundCard(for: session)[.yHaplogroup] ?? "no Y")
        }

        // Level 2 and 3 of the pipeline: BAM back to FASTQ, and the Y + MT cut for YFull.
        if let session = model.selectedSession, let workspace = model.workspace,
           let source = model.alignedSources(workspace, session: session).first(where: { $0.url == bam37.url }) {
            model.startUnalign(source)
            await waitForRun(model)
            await model.workspaceLoaded()
            let fastq = model.workspace?.latest(.fastq)
            let unaligned = fastq.flatMap { Gzip.text(of: $0.url) }.map { $0.split(separator: "\n").count / 4 } ?? 0
            check("BAM-37 turns back into paired FASTQ", unaligned > 0 && fastq?.companions.first.map { FileManager.default.fileExists(atPath: $0) } == true,
                  "\(unaligned) pairs")
            model.startYFull(source)
            await waitForRun(model)
            await model.workspaceLoaded()
            let yfull = model.workspace?.latest(.yfull)
            let yStats = yfull.flatMap { file in
                BinaryCatalog.tool(named: "samtools", in: model.tools.tools).map { ForensicsReader.output($0.url, ["idxstats", file.path], environment: model.tools.environment, limit: 1 << 20).text }
            }.map { AlignmentStats.parse(idxstats: $0).contigs } ?? []
            let kept = yStats.filter { $0.mapped > 0 }.map { BuildDetector.canonical($0.name) }
            check("the haplogroup data holds only Y and MT, indexed", !kept.isEmpty && Set(kept).isSubset(of: ["Y", "MT"])
                  && yfull.map { FileManager.default.fileExists(atPath: $0.path + ".bai") } == true, kept.joined(separator: ","))
        }
        // Any source to any target: FASTQ straight to T2T, and the CRAM realigned to GRCh37.
        if let session = model.selectedSession, let workspace = model.workspace {
            let inputs = model.buildInputs(workspace, session: session)
            if let fastq = inputs.first(where: { $0.id == "fastq" }) {
                let outcome = await runAlone(model, session: session.id) { model.startBuild(.t2t, from: fastq) }
                let whole = model.workspace?.latest(.bamT2T)
                // Written as a CRAM straight away (23 December 2026): no BAM beside it, its index and its reference with it.
                check("a build is a CRAM with no BAM, in GenACGT-CRAM, indexed, and carries its reference", whole.map { made in
                    made.url.isCRAM && made.url.deletingLastPathComponent().lastPathComponent.hasSuffix("GenACGT-CRAM")
                        && FileManager.default.fileExists(atPath: made.path + ".crai") && model.workspace?.cramEmbeds[made.path] == true
                        && model.workspace?.liveArtifacts(.bamT2T).contains { !$0.url.isCRAM && $0.url.lastPathComponent.contains("_T2T_") } == false
                } ?? false, whole?.path ?? "none")
                let header = whole.flatMap { model.workspace?.outputForensics[$0.path] }
                check("FASTQ builds T2T directly with the aligner picked for it (minibwa)", whole?.url.lastPathComponent.contains("_T2T_") == true
                      && model.engine(for: .t2t) == .bwaMem && header?.aligner?.label.hasPrefix(model.engine(for: .t2t).title) == true, (whole?.url.lastPathComponent ?? "none") + " " + outcome)
            }
            // Health reports read GRCh37 or GRCh38: with a GRCh37 genome here, no GRCh38 build is asked for.
            if let session = model.selectedSession, let workspace = model.workspace {
                let source = model.healthSource(workspace)
                check("health reads the GRCh37 genome and asks for no GRCh38 build",
                      source?.build == .grch37 && model.healthNeedsBuild(workspace, session: session) == nil,
                      source.map { "\($0.url.lastPathComponent) on \($0.build?.short ?? "?")" } ?? "none")
            }
            if let session = model.selectedSession, let workspace = model.workspace,
               let cram = model.buildInputs(workspace, session: session).first(where: { $0.reference != nil }) {
                let before = model.workspace?.liveArtifacts(.bam37).count ?? 0
                model.startBuild(.grch37, from: cram)
                await waitForRun(model)
                await model.workspaceLoaded()
                let runs = (try? model.vault.runs(for: session.id)) ?? []
                check("a CRAM is realigned to GRCh37, read with its reference", runs.first?.status == .succeeded
                      && (model.workspace?.liveArtifacts(.bam37).count ?? 0) >= before, "\(cram.title): \(runs.first?.message ?? "")")
            }
        }
        // Make (S-037): what its three sheets work out and start.
        if let session = model.selectedSession, let workspace = model.workspace {
            let state = model.fastqState(workspace, session: session)
            check("S-037 Make FASTQ offers the reads back out of a whole genome, never out of a part build",
                  state.actions.contains(.unalign) && !state.sources.isEmpty && state.sources.allSatisfy { !AssemblyPart.isPart($0.assembly) },
                  state.actions.map(\.rawValue).joined(separator: ",") + " from " + state.sources.map(\.assembly).joined(separator: ","))
            check("S-037 GRCh38 is built with minibwa, T2T with bwa-mem4",
                  model.engine(for: .grch38) == .minibwa && model.engine(for: .t2t) == .bwaMem,
                  "\(model.engine(for: .grch38).title), \(model.engine(for: .t2t).title)")
            check("S-037 a time reads as an estimate: to five minutes, hours when long",
                  AppModel.timeText(5_640) == "about 1 h 35 min" && AppModel.timeText(40) == "about 5 min" && AppModel.timeText(7_200) == "about 2 h")
            if let fastq = model.buildInputs(workspace, session: session).first(where: { $0.id == "fastq" }) {
                let picks = [AppModel.BuildPick(target: .grch37, engine: .bwaMem), AppModel.BuildPick(target: .t2t, engine: .bwaMem)]
                let estimate = model.buildEstimate(picks[0], from: fastq.source, in: workspace)
                check("S-037 Build CRAM says what a build takes on this Mac", (estimate?.seconds ?? 0) > 0 && (estimate?.threads ?? 0) > 0,
                      estimate.map { "\($0.seconds) s on \($0.threads) threads" } ?? "no estimate")
                await waitForRun(model)
                let before = Set(((try? model.vault.runs(for: session.id)) ?? []).map(\.id))
                model.startBuilds(picks, from: fastq, asBAM: true)   // as with ⌥: Export archives the BAM below
                let waiting = model.runs.queue.map(\.title)
                await waitForRun(model, seconds: 300)
                model.workspace?.reloadRecords(vault: model.vault)
                model.refreshWorkspace()
                await model.workspaceLoaded()
                let made = ((try? model.vault.runs(for: session.id)) ?? []).filter { !before.contains($0.id) }
                let header = model.workspace?.latest(.bam37).flatMap { model.workspace?.outputForensics[$0.path] }
                check("S-037 Build CRAM builds several, one after another, each with the aligner chosen for it",
                      waiting == ["Build T2T with bwa-mem4"] && made.count == 2 && made.allSatisfy { $0.status == .succeeded }
                      && header?.aligner?.label.hasPrefix("BWA-MEM") == true,
                      "queue \(waiting); " + made.map { "\($0.title): \($0.status.rawValue) \($0.message)" }.joined(separator: "; ") + "; \(header?.aligner?.label ?? "no header")")
            }
        }
        // Export: runs of different kinds (the cut for YFull, a CRAM) go one after another from one click.
        if let session = model.selectedSession, let workspace = model.workspace,
           let bam = workspace.latest(.bam37), let source = model.alignedSources(workspace, session: session).first(where: { $0.url == bam.url }) {
            await waitForRun(model)
            let before = Set(((try? model.vault.runs(for: session.id)) ?? []).map(\.id))
            model.startExportJobs([.init(title: "Cut Haplogroup Data (Y and MT)") { $0.startYFull(source) },
                                   .init(title: "Archive as CRAM") { $0.startCRAM(bam) }])
            await waitForRun(model, seconds: 300)
            model.workspace?.reloadRecords(vault: model.vault)
            model.refreshWorkspace()
            await model.workspaceLoaded()
            let made = ((try? model.vault.runs(for: session.id)) ?? []).filter { !before.contains($0.id) }
            check("S-037 Export makes files of several kinds from one click, one run after another",
                  made.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.cram, .yfull] && made.allSatisfy { $0.status == .succeeded },
                  made.map { "\($0.kind.rawValue): \($0.status.rawValue) \($0.message)" }.joined(separator: "; "))
        }
        // An index is downloaded in place of built: the reference's own minibwa index, packed as GenACGT's archives
        // are, is taken away, offered by a list, fetched, checked, and put back byte for byte.
        if let reference = model.workspace?.reference(for: .grch37), reference.hasMinibwaIndex {
            await waitForRun(model)
            let fasta = reference.fasta, fm = FileManager.default
            let pack = fm.temporaryDirectory.appending(path: "genacgt-selftest-index-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            try? fm.createDirectory(at: pack, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: pack) }
            var files: [String: Int64] = [:]
            for suffix in [".mbw", ".l2b"] {
                try? fm.moveItem(atPath: fasta.path + suffix, toPath: pack.appending(path: "index" + suffix).path)
                files[suffix] = InputScanner.size(pack.appending(path: "index" + suffix))
            }
            let archive = pack.appending(path: "index.tar.xz")
            await Task.detached {
                let tar = Process()
                tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                tar.arguments = ["-cJf", archive.path, "-C", pack.path, "index.mbw", "index.l2b"]
                try? tar.run()
                tar.waitUntilExit()
            }.value
            let entry = IndexCatalog.Entry(fasta: fasta.lastPathComponent, fastaBytes: InputScanner.size(fasta),
                                           fastaMD5: (try? await Checksum.md5(of: fasta)) ?? "", engine: AlignerEngine.minibwa.rawValue,
                                           tool: "minibwa", url: archive, bytes: InputScanner.size(archive),
                                           sha256: (try? IndexInstaller.sha256(of: archive)) ?? "", files: files)
            model.indexDownloads.override = IndexCatalog(indexes: [entry])
            let bare = ReferenceGuardian.inspect(fasta: fasta), wasBare = !bare.hasMinibwaIndex
            let offered = model.indexDownloads.entry(for: bare, engine: .minibwa)
            if let offered { model.indexDownloads.start(offered, for: fasta) }
            for _ in 0..<200 where model.indexDownloads.isWorking { try? await Task.sleep(for: .milliseconds(100)) }
            let back = ReferenceGuardian.inspect(fasta: fasta)
            check("An index the list offers is downloaded, checked, and put beside its FASTA in place of a build",
                  wasBare && offered == entry && back.hasMinibwaIndex && model.indexDownloads.state(fasta, .minibwa) == nil
                  && [".mbw", ".l2b"].allSatisfy { InputScanner.size(URL(fileURLWithPath: fasta.path + $0)) == files[$0] },
                  "offered \(offered != nil), taken away \(wasBare), back \(back.hasMinibwaIndex), state \(String(describing: model.indexDownloads.state(fasta, .minibwa)))")
            // Whatever happened, the reference keeps its index for the checks that follow.
            for suffix in [".mbw", ".l2b"] where !fm.fileExists(atPath: fasta.path + suffix) {
                try? fm.moveItem(atPath: pack.appending(path: "index" + suffix).path, toPath: fasta.path + suffix)
            }
            model.indexDownloads.override = nil
        }
        // Optimize: small files are kept in the database; what can be made again is offered, originals stay.
        await model.keepSmallFiles(id)
        let kept = (try? model.vault.keepsakes(for: id)) ?? []
        check("only keepsakes are kept: no index, reads, alignment, or kitcard.json",
              !kept.contains { !SessionVault.isKeepsake(URL(fileURLWithPath: $0.path)) || $0.name.hasSuffix("kitcard.json") },
              kept.map(\.name).joined(separator: ", "))
        if let workspace = model.workspace, let session = model.selectedSession {
            let plan = await model.storagePlan(workspace, session: session)
            check("Optimize keeps the lab's files and offers what can be made again",
                  plan.contains { $0.kind == .original } && plan.contains { $0.canGo && $0.artifact?.stage == .fastqHG },
                  plan.map { "\($0.kind.rawValue):\($0.title)" }.joined(separator: ", "))
        }
        let speed = SpeedBook.read(RunController.localSpeedBook).count
        print("INFO speed book on this Mac: \(speed == 0 ? "no runs yet (test runs are too small to learn from)" : "\(speed) runs")")

        // Export through the app, from BAM-37
        guard let made = model.workspace?.outputForensics[bam37.path], let reference = model.workspace?.reference(for: .grch37) else {
            check("BAM-37 forensics are read", false)
            return
        }
        let manifestText = (try? String(contentsOf: genome.manifest, encoding: .utf8)) ?? ""
        let request = Pipelines.ExportRequest(bam: bam37.url, contigs: made.contigs, build: made.identity.build, reference: reference,
                                              manifest: MicroarrayManifest.parse(manifestText), manifestName: "manifest.bed",
                                              format: .twentyThreeAndMeV5, sex: nil, kit: model.kit(for: session), coverage: bam37.coverage)
        let exportOutcome = await runAlone(model, session: session.id) { model.startExport(request) }
        let export = model.workspace?.latest(.export)
        let text = export.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) } ?? ""
        var got: [String: String] = [:]
        for row in text.split(separator: "\n") where !row.hasPrefix("#") {
            let f = row.split(separator: "\t").map(String.init)
            if f.count == 4 { got[f[0]] = f[3] }
        }
        let wrong = genome.expected.filter { got[$0.key] != $0.value }.map { "\($0.key) \(got[$0.key] ?? "missing") ≠ \($0.value)" }
        check("S-019 every genotype matches the synthetic genome", wrong.isEmpty, exportOutcome + " " + wrong.prefix(3).joined(separator: ", "))
        // The synthetic BED states no build, so the file says "unknown" where a GRCh37 panel says GRCh37.
        let exportName = export?.url.lastPathComponent ?? ""
        check("S-027 the export is named Lab_Kit_Assembly_coverage.23andMe_v5.txt",
              exportName.contains("Dante_DN000001_unknown_") && exportName.hasSuffix("x.23andMe_v5.txt"), exportName)

        // The export goes into the database under its first name; the rename below must not keep it twice.
        await model.keepSmallFiles(id)

        // Rename the kit: every file moves.
        let before = (model.workspace?.artifacts ?? []).filter { !$0.isDeleted }
        model.setKit(lab: "Nebula", kitID: "NB1", for: id)
        await model.workspaceLoaded()
        let after = (model.workspace?.artifacts ?? []).filter { !$0.isDeleted }
        let moved = after.allSatisfy { a in a.url.lastPathComponent.contains("Nebula_NB1_") && a.allPaths.allSatisfy { FileManager.default.fileExists(atPath: $0) } }
        let oldGone = before.allSatisfy { a in a.allPaths.allSatisfy { !FileManager.default.fileExists(atPath: $0) } }
        check("S-027 changing Lab and Kit ID renames every file on disk", moved && oldGone && after.count == before.count)

        // An export is made again from the alignment, so the database never keeps a copy of it.
        await model.keepSmallFiles(id)
        let keptExports = ((try? model.vault.keepsakes(for: id)) ?? []).filter { SessionVault.isMadeExport($0.name.lowercased()) }
        check("no export is copied into the database", keptExports.isEmpty, keptExports.map(\.name).joined(separator: ", "))

        // A file made under an older name (before Lab and Kit ID were set) follows the session when it opens.
        if let bam = after.first(where: { $0.stage == .bam37 }) {
            let oldName = bam.url.deletingLastPathComponent().appending(path: bam.url.lastPathComponent.replacingOccurrences(of: "Nebula_NB1_", with: "Lab_Old_")).path
            try? FileManager.default.moveItem(atPath: bam.path, toPath: oldName)
            try? model.vault.updateArtifactPaths(bam.id, path: oldName, companions: bam.companions)
            model.syncFileNames(session.id)
            let synced = ((try? model.vault.artifacts(for: session.id)) ?? []).first { $0.id == bam.id }
            check("files made under an old name take the session's Lab and Kit ID", synced?.path == bam.path
                  && FileManager.default.fileExists(atPath: bam.path) && !FileManager.default.fileExists(atPath: oldName), synced?.path ?? "none")
        }

        // Edit mode: a corrected fact goes into the BAM and CRAM headers; the indexes keep working.
        if let session = model.selectedSession, let workspace = model.workspace,
           let samtools = model.tools.samtools {
            model.setFact(.instrument, "Corrected Sequencer", for: session.id)
            let targets = model.kitCardTargets(workspace, session: model.selectedSession ?? session)
                .filter { $0.origin == .made && ["bam", "cram"].contains($0.url.pathExtension) }
            model.writeKitCard(into: targets)
            await waitForRun(model)
            let ok = targets.allSatisfy { target in
                let header = ForensicsReader.output(samtools, ["view", "-H", target.url.path], environment: model.tools.environment, limit: 32 << 20).text
                let comments = header.split(separator: "\n").filter { $0.hasPrefix("@CO\t") }.map { String($0.dropFirst(4)) }
                let card = KitCard.fromHeader(comments: comments)
                let indexed = ForensicsReader.output(samtools, ["idxstats", target.url.path], environment: model.tools.environment, limit: 1 << 20).status == 0
                return card?[.instrument] == "Corrected Sequencer" && comments.filter(KitCard.isCardComment).count == 1 && indexed
            }
            check("edits are written into the BAM and CRAM headers, indexes still work", ok && targets.contains { $0.url.pathExtension == "cram" },
                  targets.map(\.url.lastPathComponent).joined(separator: ", "))
            model.setFact(.instrument, nil, for: session.id)
        }

        // Delete the CRAM from disk; the record and history stay.
        if let cram = model.workspace?.latest(.cram) {
            let runCount = ((try? model.vault.runs(for: id)) ?? []).count
            model.deleteArtifact(cram)
            let record = model.workspace?.artifacts.first { $0.id == cram.id }
            check("S-028 Delete from Disk removes the CRAM and its index", cram.allPaths.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
            check("S-028 the file's record and the run history stay", record?.isDeleted == true && ((try? model.vault.runs(for: id)) ?? []).count == runCount)
        }

        // Cache and Self-Destruct (never really run here).
        let leftover = results.appending(path: "genacgt-deadbeef", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        let cache = Housekeeping.cacheItems(sessions: model.sessions)
        func same(_ a: URL, _ b: URL) -> Bool { a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }
        check("S-029 the cache lists leftovers of runs", cache.contains { same($0, leftover) })
        Housekeeping.clear(cache.filter { same($0, leftover) })
        check("S-029 Clear Cache deletes them", !FileManager.default.fileExists(atPath: leftover.path))
        let targets = Housekeeping.selfDestructTargets(sessions: model.sessions)
        check("S-030 Self-Destruct in a test run spares the app and /tmp",
              targets.app == nil && !targets.appData.contains { $0.path == "/tmp" || $0.path == "/private/tmp" } && targets.appData.contains(Store.url))
        // Uninstall never touches a file of a kit: not one of the files GenACGT made (BAM, FASTQ, CRAM, exports, with their
        // indexes), and not a folder that holds them. What it may take from a kit's folders is its own work: genacgt-… and *_partial.
        let madePaths = ((try? model.vault.allSessions()) ?? []).flatMap { session in ((try? model.vault.artifacts(for: session.id)) ?? []).flatMap(\.allPaths) }
        let removing = Set(targets.appData.map { $0.standardizedFileURL.path })
        check("S-030 Uninstall lists none of the files GenACGT made, nor a folder holding them",
              !madePaths.isEmpty && madePaths.allSatisfy { path in !removing.contains { $0 == path || path.hasPrefix($0 + "/") } },
              madePaths.first { path in removing.contains { $0 == path || path.hasPrefix($0 + "/") } } ?? "\(madePaths.count) files")
        let keeping = Housekeeping.selfDestructTargets(sessions: model.sessions, keepSessions: true)
        check("Uninstall can keep the session database", !keeping.appData.contains(Store.url) && Housekeeping.sessionDatabaseBytes > 0,
              Housekeeping.sessionDatabaseBytes.formatted(.byteCount(style: .file)))
        // Uninstall: only references GenACGT downloaded are offered for deletion, with their indexes.
        let refFolder = URL(fileURLWithPath: "/tmp/GenACGT-selftest/downloaded-ref", isDirectory: true)
        try? FileManager.default.createDirectory(at: refFolder, withIntermediateDirectories: true)
        let fasta = refFolder.appending(path: "chm13v2.0.fa")
        for suffix in ["", ".fai", ".bwt", ".mbw"] { FileManager.default.createFile(atPath: fasta.path + suffix, contents: Data("x".utf8)) }
        Housekeeping.recordDownload(fasta)
        check("Uninstall lists downloaded references only", Housekeeping.downloadedReferences() == [fasta])
        check("Uninstall removes a downloaded reference with its indexes", Housekeeping.referenceFiles(fasta).count == 4)
        // The Reference folder moved in Finder (to Documents, say): the downloaded genome is still found, by its bookmark.
        let movedFolder = URL(fileURLWithPath: "/tmp/GenACGT-selftest/moved-ref", isDirectory: true)
        try? FileManager.default.removeItem(at: movedFolder)
        let folderMoved = (try? FileManager.default.moveItem(at: refFolder, to: movedFolder)) != nil
        let movedFasta = movedFolder.appending(path: "chm13v2.0.fa")
        check("A downloaded reference is found after its folder was moved in Finder",
              folderMoved && Housekeeping.downloadedReferences().map(\.standardizedFileURL.path) == [movedFasta.standardizedFileURL.path],
              Housekeeping.downloadedReferences().map(\.path).joined(separator: ", "))
        // A copy elsewhere (the bookmark lost): found by name and size in the Reference folder.
        let copyFolder = URL(fileURLWithPath: "/tmp/GenACGT-selftest/copied-ref", isDirectory: true)
        try? FileManager.default.removeItem(at: copyFolder)
        try? FileManager.default.copyItem(at: movedFolder, to: copyFolder)
        try? FileManager.default.removeItem(at: movedFolder)
        let copyFasta = copyFolder.appending(path: "chm13v2.0.fa")
        check("A downloaded reference copied to another folder is found there by name and size",
              Housekeeping.downloadedReferences(in: copyFolder).map(\.standardizedFileURL.path) == [copyFasta.standardizedFileURL.path]
                && Housekeeping.downloadedReferences().isEmpty,
              Housekeeping.downloadedReferences(in: copyFolder).map(\.path).joined(separator: ", "))
        // The kits table: a workbook of the database that opens, with no one named unless asked for.
        let table = URL(fileURLWithPath: "/tmp/GenACGT-selftest/kits-table.xlsx")
        try? FileManager.default.createDirectory(at: table.deletingLastPathComponent(), withIntermediateDirectories: true)
        let wrote = (try? KitsTable.write(vault: model.vault, to: table)) != nil
        func sheetNames(of file: URL) -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", file.path, "xl/workbook.xml"]
            let pipe = Pipe()
            process.standardOutput = pipe
            guard (try? process.run()) != nil else { return [] }
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return text.matches(of: /<sheet name="([^"]*)"/).map { String($0.1) }
        }
        check("the kits table is written as a workbook with its sheets", wrote && sheetNames(of: table) == ["Kits", "Facts", "Lanes", "Files", "Runs", "Haplogroups", "Branches", "Relatives", "About"], sheetNames(of: table).joined(separator: ", "))
        let withNames = URL(fileURLWithPath: "/tmp/GenACGT-selftest/kits-table-names.xlsx")
        check("S-038 with names it adds each kit's history", (try? KitsTable.write(vault: model.vault, to: withNames, options: .init(includeNames: true))) != nil
              && sheetNames(of: withNames).contains("History"))
    }

    // MARK: S-020 built-in panel and liftover

    private static func builtInPanel(_ model: AppModel) async {
        guard let entry = model.panelEntries().first(where: { $0.isBuiltIn && $0.title.hasPrefix("23andMe v5") }) else {
            print("INFO no built-in 23andMe v5 panel (scripts/build_manifest.sh --wgsextract); skipping panel checks")
            return
        }
        check("S-020 the 23andMe v5 panel is built into the app", entry.url.path.contains("/BundledResources/manifests/"))
        let started = Date.now
        guard let panel = await Task.detached(operation: { PanelLibrary.load(entry) }).value else {
            check("S-020 the built-in panel loads", false)
            return
        }
        print("INFO panel \(entry.title): \(panel.snps.count.formatted()) SNPs, \(panel.build.rawValue), loaded in \(Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))) s")
        check("S-020 the panel holds the v5 chip (about 638,000 SNPs, GRCh37)", panel.snps.count > 600_000 && panel.build == .grch37)
        let chain = await model.liftoverChain()
        check("S-020 the UCSC hg19ToHg38 chain is bundled", chain != nil)
        let liftStart = Date.now
        guard let result = await Task.detached(operation: { panel.manifest(for: .grch38, chain: chain) }).value else {
            check("S-020 the panel lifts onto GRCh38", false)
            return
        }
        let share = Double(result.unlifted) / Double(panel.snps.count)
        print("INFO liftover GRCh37 -> GRCh38: \(result.unlifted.formatted()) of \(panel.snps.count.formatted()) do not lift (\(share.formatted(.percent.precision(.fractionLength(2))))), \(Date.now.timeIntervalSince(liftStart).formatted(.number.precision(.fractionLength(1)))) s")
        check("S-020 almost every SNP lifts onto GRCh38", share < 0.01)
        let first = result.manifest.sites.first { $0.rsid == "rs548049170" }
        check("S-020 lifted sites keep their GRCh37 output position", first?.outputPosition == 69_869 && first?.position == 69_869 && result.manifest.outputBuild == .grch37)
    }

    // MARK: Several people's kits in one folder

    /// Three people's BAMs loose in one folder: no kit, nothing analysed or stored; Split into Kits gives each a folder
    /// and a session.
    private static func severalKits(_ model: AppModel) async {
        guard let samtools = model.tools.samtools else {
            print("INFO samtools not bundled; skipping the several-kits check")
            return
        }
        let root = URL(fileURLWithPath: "/tmp/GenACGT-selftest/several", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let kits = ["NG11111111", "NG22222222", "NG33333333"]
        for kit in kits {
            let sam = root.appending(path: "\(kit).sam")
            let text = "@HD\tVN:1.6\tSO:coordinate\n@SQ\tSN:chr1\tLN:1000\n@RG\tID:1\tSM:\(kit)\tCN:Nebula\tPL:ILLUMINA\n"
                + "r1\t0\tchr1\t100\t60\t10M\t*\t0\t0\tACGTACGTAC\tIIIIIIIIII\tRG:Z:1\n"
            try? text.write(to: sam, atomically: true, encoding: .utf8)
            _ = ForensicsReader.output(samtools, ["view", "-b", "-o", root.appending(path: "\(kit).bam").path, sam.path], environment: model.tools.environment, limit: 1 << 16)
            try? FileManager.default.removeItem(at: sam)
            try? "0123456789abcdef0123456789abcdef  \(kit).bam\n".write(to: root.appending(path: "\(kit).bam.md5"), atomically: true, encoding: .utf8)
        }
        let before = Set(model.sessions.map(\.id))
        model.newSession()
        guard let id = model.selectedSessionID else { return }
        model.setFolder(root, role: .input, for: id)
        await model.workspaceLoaded()
        guard let workspace = model.workspace, let session = model.selectedSession else { return }
        check("three people's BAMs in one folder are told apart", workspace.looseKits.map(\.id) == kits,
              workspace.looseKits.map(\.id).joined(separator: ", "))
        check("a folder of several kits is a Problem with Split into Kits",
              model.problems(workspace, session: session).contains { $0.id.hasPrefix("several-kits|") && $0.fix?.title == "Split into 3 Kits…" })
        let card = model.selectedSession?.kitCard
        check("a folder of several kits stores none of their facts on a card", card?[.kitID] == nil && card?[.lab] == nil,
              card.map { $0.facts.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") } ?? "")
        model.splitIntoKits(id, confirm: false)
        let fm = FileManager.default
        check("each kit's files go into a folder of its own",
              kits.allSatisfy { fm.fileExists(atPath: root.appending(path: "\($0)/\($0).bam").path) && fm.fileExists(atPath: root.appending(path: "\($0)/\($0).bam.md5").path) })
        let made = model.sessions.filter { !before.contains($0.id) }
        check("each kit becomes a session; the folder's own goes", made.count == 3 && !made.contains { $0.id == id },
              "\(made.count) new sessions")
        await model.workspaceLoaded()
        for session in made { model.delete(session.id) }
    }

    // MARK: S-017 pause, RAM guard, cancel

    private static func runControls(_ model: AppModel) async {
        guard let id = model.selectedSessionID else { return }
        let folder = URL(fileURLWithPath: "/tmp/GenACGT-selftest/controls", isDirectory: true)
        let plan = PipelinePlan(kind: .prepare, title: "Wait", steps: [.run("Wait", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["60"]))],
                                outputs: [], environment: [:], workingDirectory: URL(fileURLWithPath: "/tmp"),
                                logURL: folder.appending(path: "wait.log"))
        model.runs.start(plan, session: id)
        try? await Task.sleep(for: .milliseconds(500))
        // The Dock icon reads its ladder while GenACGT works (it looks once a second).
        await settle { DockReader.shared.isReading }
        check("Dock icon reads its ladder while a run goes", DockReader.shared.isReading)
        let physical = model.hardware.profile.physicalMemory
        model.hardware.simulate(memory: MemorySnapshot(physical: physical, used: physical / 100 * 97))
        model.runs.simulateGuard()
        await settle { model.runs.active?.paused == true }
        check("S-017 critical memory pauses the run", model.runs.active?.paused == true && model.runs.active?.pausedByGuard == true)
        model.hardware.simulate(memory: MemorySnapshot(physical: physical, used: physical / 10))
        model.runs.simulateGuard()
        await settle { model.runs.active?.paused == false }
        check("S-017 the run resumes when memory frees up", model.runs.active?.paused == false)
        // Memory that stays critical with the run paused: pausing does not help, so after two minutes the run goes on and
        // the guard leaves the step alone (a T2T pick once sat paused for seven and a half hours).
        model.hardware.simulate(memory: MemorySnapshot(physical: physical, used: physical / 100 * 97))
        model.runs.simulateGuard()
        await settle { model.runs.active?.paused == true }
        model.runs.simulateGuard(pausedFor: MemoryGuard.longestPause - 30)
        try? await Task.sleep(for: .milliseconds(300))
        let waited = model.runs.active?.paused == true
        model.runs.simulateGuard(pausedFor: MemoryGuard.longestPause + 1)
        await settle { model.runs.active?.paused == false }
        let wentOn = model.runs.active?.paused == false && model.runs.active?.guardStandsDown == true
        model.runs.simulateGuard()
        try? await Task.sleep(for: .milliseconds(300))
        check("S-017 a run paused in vain goes on after two minutes and is not paused again in that step",
              waited && wentOn && model.runs.active?.paused == false,
              "waited \(waited), went on \(wentOn), paused \(String(describing: model.runs.active?.paused))")
        let started = Date.now
        model.runs.cancel()
        await waitForRun(model, seconds: 10)
        let last = ((try? model.vault.runs(for: id)) ?? []).first
        check("S-017 Cancel stops the run", last?.status == .cancelled && Date.now.timeIntervalSince(started) < 5, last.map { "\($0.status)" } ?? "")
        // Nothing else at work: the Dock icon is macOS's own again, once the strand has come to rest on it (a second's
        // check, then a landing of up to about five seconds when the work was short).
        if model.baseActivity(at: .now) == nil {
            await settle(seconds: 9) { !DockReader.shared.isReading }
            check("Dock icon is plain again when the work ends", !DockReader.shared.isReading)
        }
        model.hardware.simulate(memory: nil)

        // A step allowed to swap (index build) is never paused by the RAM guard.
        let swapPlan = PipelinePlan(kind: .prepare, title: "Index", steps: [PipelineStep.run("Index", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["60"])).allowingSwap()],
                                    outputs: [], environment: [:], workingDirectory: URL(fileURLWithPath: "/tmp"), logURL: folder.appending(path: "swap.log"))
        model.runs.start(swapPlan, session: id)
        // The guard is asked only once the index step runs (the cancelled run before it may still be ending).
        await settle { model.runs.active?.plan.title == "Index" && model.runs.active?.stepIndex == 0 }
        model.hardware.simulate(memory: MemorySnapshot(physical: physical, used: physical / 100 * 97))
        model.runs.simulateGuard()
        try? await Task.sleep(for: .milliseconds(300))
        check("S-036 the RAM guard leaves an index build that may swap alone", model.runs.active?.paused == false,
              model.runs.active.map { "paused \($0.paused) \($0.plan.title) step \($0.stepIndex)" } ?? "no run: \(((try? model.vault.runs(for: id)) ?? []).first.map { "\($0.title) \($0.status) \($0.message)" } ?? "")")
        model.runs.cancel()
        await waitForRun(model, seconds: 10)
        model.hardware.simulate(memory: nil)

        // The run's folder deleted while it goes (the M1's kit folder, 27 November 2026): the watchdog stops it at once,
        // as stopped with what happened, not 2.4 h later as a tool that could not start.
        let kitFolder = folder.appending(path: "kit-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: kitFolder, withIntermediateDirectories: true)
        let gonePlan = PipelinePlan(kind: .prepare, title: "Folder goes", steps: [.run("Wait", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["60"]))],
                                    outputs: [], environment: [:], workingDirectory: kitFolder, logURL: folder.appending(path: "gone.log"))
        model.runs.start(gonePlan, session: id)
        await settle { model.runs.active?.plan.title == "Folder goes" && model.runs.active?.stepIndex == 0 }
        model.runs.simulateGuard()
        try? FileManager.default.removeItem(at: kitFolder)
        let goneAt = Date.now
        model.runs.simulateGuard()
        await waitForRun(model, seconds: 10)
        let stopped = ((try? model.vault.runs(for: id)) ?? []).first
        check("S-017 a run whose folder is deleted stops at once and says why",
              stopped?.title == "Folder goes" && stopped?.status == .interrupted && stopped?.message.contains("run's folder is gone") == true
                && Date.now.timeIntervalSince(goneAt) < 8,
              stopped.map { "\($0.title) \($0.status) \($0.message)" } ?? "no run")

        // A Source folder that is not there (deleted, its disk unplugged): no file is called gone one by one and the list kept
        // stays, so nothing is called added when the folder is back; a folder gone from a disk that is here is said once.
        if let session = model.selectedSession {
            let missing = URL(fileURLWithPath: "/tmp/GenACGT-selftest/no-such-source-\(UUID().uuidString.prefix(6))", isDirectory: true)
            let before = session.sourceList
            model.noteSource([], folder: missing, session: id)
            let after = model.sessions.first { $0.id == id }?.sourceList
            let last = ((try? model.vault.events(for: id)) ?? []).max { $0.at < $1.at }
            check("S-038 a Source folder that is not there keeps its list and is said once as gone",
                  after == before && last?.title == "Source folder gone: \(missing.lastPathComponent)",
                  "list kept \(after == before), last line \(last?.title ?? "none")")
        }
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        if !ok { failures += 1 }
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Quits through NSApp.terminate, never exit(), and closes sheets first:
    /// an open sheet refuses terminate, and the run would wait forever.
    static func finish(code: Int32) {
        exitCode = code
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
}
