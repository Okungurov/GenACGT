import GenACGTKit
import SwiftUI

struct ContentView: View {
    @AppStorage(LiveActivityState.alsoInWindowKey) private var activeAlsoInWindow = false
    /// Active steps aside while the Live Activity shows the same in the menu bar (C2), unless asked for in Settings; a
    /// paused run stays, it waits for the person. Window › Activity (⌥⌘A) has the whole of it.
    private var activeStepsAside: Bool {
        LiveActivityState.shared.isShowing && !activeAlsoInWindow && model.activity(at: .now)?.kind != "Paused"
    }

    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.selectedSessionID != nil {
                Divider()
                EarlierSessionsDrawer()
            }
            Divider()
            HardwareBar()
        }
        // While a run works, a red frame goes round the whole window (as Windows XP's active title bar did).
        .overlay { RunFrame() }
        // The same items always, so the toolbar never adds or drops one during a layout pass; without a session they are
        // disabled and Active hides.
        .toolbar {
            // A test copy says so at the top of its window, always (19 December 2026, the person's rule: every test, so its
            // window is never taken for the person's own). Empty in the person's copy, so the toolbar keeps the same items.
            ToolbarItem(id: "test", placement: .navigation) { TestCopyBadge() }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
            ToolbarItem(id: "active") { ActiveBadge().opacity(model.selectedSessionID == nil || activeStepsAside ? 0 : 1) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(id: "new") {
                Button("New Session", systemImage: "plus") { model.newSession() }
                    .help("Add a session (Command-N)")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.windowWidth = $0 }
        // A new YFull tree: the closed kits read on the old one are checked again (the open one by its page).
        .onChange(of: model.yfull.revision) { model.retraceHaplogroups() }
        .task {
            model.hardware.isWorking = { [runs = model.runs] in runs.isBusy }
            model.hardware.start()
            SeedData.insertIfRequested(into: model)
            model.importLogFiles()
            // Not awaited: the first page shows meanwhile.
            Task {
                // Y readings no record names any more (a record replaced, a kit deleted) go; the last hour's stay.
                _ = try? model.vault.collectPileups()
                // Indexes kept for files no kit holds (a kit deleted, its files gone).
                _ = try? model.vault.removeOrphanIndexes()
                // One record for one file (moves before 23 December 2026 could leave two).
                _ = try? model.vault.mergeRepeatedArtifacts()
                await model.keepWGSExtractReports()
                await model.followMovedResults()
            }
            model.dropPlaceholderKitIDs()
            model.nameSessionsByFolder()
            model.dropBlankSessions()
            model.sweepWorkFolders()
            model.resumeDownloads()
            // No Reference folder chosen (a first launch, an Uninstall that kept the genomes): the one used before is found.
            if !Store.isOverridden, model.referenceFolderUnset { model.lookForEarlierReferenceFolder() }
            SelfTest.runIfRequested(model: model)
            model.openSettingsAction = openSettings
            model.openWindowAction = openWindow
            AppDelegate.activeRun = { model.runs.active?.record.title }
            AppDelegate.openFolder = { url in
                if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    model.loadReads(SourceFolder.narrowed(url), from: nil)
                } else {
                    model.openKit(file: url, from: nil)
                }
            }
            AppDelegate.address = { url in model.runAddress(url) }
            AppDelegate.runGoesOn = { model.runs.canGoOnLater }
            AppDelegate.stopRun = { model.runs.clearQueue(); model.runs.stop(because: "GenACGT was quit.") }
            Snapshot.runIfRequested(model: model, openSettings: openSettings)
            SwitchMemoryTest.runIfRequested(model: model)
            model.startTreeUpdates()
            model.scheduleSpeedTest()
            model.startIndexSpaceChecks()
            DownloadTempFiles.sweepAtLaunch()
            model.updater.start { model.isQuietForSpeedTest }
            // The Dock icon reads its ladder while GenACGT works.
            DockReader.shared.start(model: model)
            // What Active shows, in the menu bar as a Live Activity (macOS 27.3 and later).
            WorkLiveActivity.shared.start(model: model)
            // The genome strip's real bases come from the Reference folder's FASTA.
            ReferenceBases.shared.folder = { model.sharedFolder(.reference) }
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $model.showsUninstall) {
            UninstallSheet().environment(model).themed()
        }
        .sheet(isPresented: Binding(get: { model.namingPerson != nil }, set: { if !$0 { model.namingPerson = nil } })) {
            PersonNameSheet(kits: model.namingPerson ?? []).environment(model).themed()
        }
        .sheet(isPresented: $model.showsKitsTable) {
            KitsTableSheet().environment(model).themed()
        }
        .confirmationDialog(
            "Forget “\(model.pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Forget Session, Keep Data", role: .destructive) {
                if let id = model.pendingDelete?.id { model.delete(id) }
            }
            Button("Forget Session and Data", role: .destructive) {
                if let id = model.pendingDelete?.id { model.delete(id, results: true) }
            }
        } message: {
            Text("Your files on disk are never touched: the lab’s files and everything GenACGT made stay where they are. Forget Session, Keep Data: GenACGT forgets the session; what it learned about the kit’s files (statistics, haplogroups, indexes) stays in GenACGT Base and comes back if the kit is added again. Forget Session and Data: that is removed from GenACGT Base too. Either way the kit’s health report goes with the session.")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let id = model.selectedSessionID, let session = model.sessions.first(where: { $0.id == id }) {
            SessionDetail(session: session)
                .id(id)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    if model.sessions.isEmpty {
                        firstKit.frame(minHeight: 320)
                    } else {
                        VStack(spacing: Space.lg) {
                            OwnName()
                            HStack(spacing: Space.md) { openButtons }
                        }
                        .padding(.vertical, 32)
                        StartKits()
                    }
                }
                .snapsRows()
                // As wide as the window also when nothing is below (a first launch): the title bar's line follows
                // the scrolled content's width, and was a short stroke in the middle.
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(TestCopyBadge.windowTitle)
        }
    }

    /// A first launch: what to open, and that nothing else is needed first.
    private var firstKit: some View {
        ContentUnavailableView {
            OwnEmptyLabel(title: "Open a Kit", symbol: "folder.badge.plus")
        } description: {
            Text("Open the folder a lab’s files are in: FASTQ, BAM, CRAM, or a chip’s raw data. GenACGT reads what the kit is and shows what can be made from it; reference genomes are downloaded when a build first needs them.").ownLabel()
        } actions: {
            openButtons
        }
    }

    @ViewBuilder private var openButtons: some View {
        Button("Open Kit…") { model.openKit() }
            .buttonStyle(OwnButton(prominent: true))
        Button("New Session") { model.newSession() }
    }
}

/// The frame round the window while a run is active (paused too), in the colour of the build it makes (its letter of ACGT),
/// else red. It takes no clicks.
struct RunFrame: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        RoundedRectangle(cornerRadius: Space.md, style: .continuous)
            .strokeBorder(model.runs.active.flatMap { AppModel.reference(of: $0.plan) ?? $0.progress.genome?.assembly.flatMap(ReferenceBuild.init(text:)) }?.color
                          ?? Color.red, lineWidth: 4)
            .opacity(model.runs.active == nil ? 0 : 1)
            .animation(.easeInOut(duration: 0.3), value: model.runs.active == nil)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// TEST and the test copy's database at the top of the window of a copy run with GENACGT_DATABASE (an experiment, a full test
/// build): nothing in the person's own copy, nor in snapshots (APP_STORE), whose pictures must look as the person's do.
struct TestCopyBadge: View {
    static var database: URL? { Store.experimentDatabase }
    static var windowTitle: String { database.map { "GenACGT — TEST (\($0.deletingPathExtension().lastPathComponent))" } ?? "GenACGT" }

    var body: some View {
        if let database = Self.database {
            Text("TEST")
                .font(.strong(.body))
                .foregroundStyle(.black)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.xs)
                .background(Capsule().fill(.yellow))
                .help("A test copy of GenACGT with its own kits database: \(database.path). Your own kits are not in it.")
                .accessibilityLabel("Test copy, database \(database.lastPathComponent)")
        }
    }
}
