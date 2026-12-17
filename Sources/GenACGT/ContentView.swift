import GenACGTKit
import SwiftUI

struct ContentView: View {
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
            ToolbarSpacer(.flexible)
            ToolbarItem(id: "active") { ActiveBadge().opacity(model.selectedSessionID == nil ? 0 : 1) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarItem(id: "new") {
                Button("New Session", systemImage: "plus") { model.newSession() }
                    .help("Add a session (Command-N)")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.windowWidth = $0 }
        .onChange(of: model.runs.historyVersion) { model.reloadSummaries() }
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
            AppDelegate.stopRun = { model.runs.clearQueue(); model.runs.cancel() }
            Snapshot.runIfRequested(model: model, openSettings: openSettings)
            SwitchMemoryTest.runIfRequested(model: model)
            model.startTreeUpdates()
            model.scheduleSpeedTest()
            model.startIndexSpaceChecks()
            DownloadTempFiles.sweepAtLaunch()
            model.updater.start { model.isQuietForSpeedTest }
            // The Dock icon reads its ladder while GenACGT works.
            DockReader.shared.start(model: model)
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
            UninstallSheet().environment(model)
        }
        .sheet(isPresented: $model.showsKitsTable) {
            KitsTableSheet().environment(model)
        }
        .confirmationDialog(
            "Delete “\(model.pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { model.pendingDelete != nil }, set: { if !$0 { model.pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Session", role: .destructive) {
                if let id = model.pendingDelete?.id { model.delete(id) }
            }
        } message: {
            Text("GenACGT forgets the session and its folder choices. Files on disk stay where they are.")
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
                    noSession
                        .frame(minHeight: 320)
                    EarlierSessions(current: nil)
                }
                .snapsRows()
                // As wide as the window also when nothing is below (a first launch): the title bar's line follows
                // the scrolled content's width, and was a short stroke in the middle.
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("GenACGT")
        }
    }

    private var noSession: some View {
        ContentUnavailableView {
            Label(model.sessions.isEmpty ? "Open a Kit" : "No Session Open", systemImage: model.sessions.isEmpty ? "folder.badge.plus" : "folder.badge.questionmark")
        } description: {
            // A first launch has no kits below to point at: say what to open, and that nothing else is needed first.
            Text(model.sessions.isEmpty
                 ? "Open the folder a lab’s files are in: FASTQ, BAM, CRAM, or a chip’s raw data. GenACGT reads what the kit is and shows what can be made from it; reference genomes are downloaded when a build first needs them."
                 : "A session keeps the folders and files of one kit. Open a kit’s Source folder, or one of the sessions below.")
        } actions: {
            Button("Open Kit…") { model.openKit() }
                .buttonStyle(.borderedProminent)
            Button("New Session") { model.newSession() }
        }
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
