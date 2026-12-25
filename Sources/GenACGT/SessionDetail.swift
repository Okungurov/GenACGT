import AppKit
import GenACGTKit
import SwiftUI

/// One session: its header, its Reads folder, the run, and the files it made. Runs start from the Run menu.
struct SessionDetail: View {
    @Environment(AppModel.self) private var model
    @AppStorage(HealthModule.key) private var healthModule = false
    let session: WGSSession
    private var healthOn: Bool { healthModule || HealthModule.isOn }

    /// One vertical scroll: the header, Source (the lab's files and what GenACGT made from them, one list), then the run.
    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                SessionHeader(session: session)
                    .padding(.horizontal, Space.margin)
                    .padding(.top, Space.md)
                    .padding(.bottom, Space.sm)
                    .snapRow()
                Divider()
                // Source: the lab's files, then what GenACGT made from them, in one list.
                VStack(alignment: .leading, spacing: Space.xs) {
                    ReadsTile(sessionID: session.id, ref: session.folders[.input])
                        .gridProbe("source", area: "session")
                    if let workspace = model.workspace, workspace.sessionID == session.id {
                        // Make right under Source (9 December 2026, the person's wish): what Make writes shows in Source.
                        MakeSection(workspace: workspace, session: session)
                    }
                    ReferenceNotice(session: session)
                        .snapRow()
                        .gridProbe("reference-notice", area: "session")
                    if let workspace = model.workspace, workspace.sessionID == session.id {
                        // What stands in the way, with its fix; the person decides.
                        SessionProblems(workspace: workspace, session: session)
                            .snapRow()
                            .gridProbe("problems", area: "session", edge: "lead")
                        LaneCheckRow(workspace: workspace, session: session)
                        // A Big Y is left out by the row itself: the kit card read here made the whole page depend on
                        // everything the card reads, and drew it again with each.
                        if healthOn { HealthReportRow(workspace: workspace, session: session).snapRow() }
                        RunSection(session: session)
                            .gridProbe("run", area: "session", edge: "lead")  // one left edge with Source (21 December 2026, the person: the set-in step read as crooked)
                    }
                }
                .padding(.horizontal, Space.margin)
                .padding(.vertical, Space.sm)
                // The page's column: Source at the margin, Quality, Make, and Results set in by one step.
                .gridArea("session")
                form
            }
            .snapsRows()
        }
        .navigationTitle(session.name)
        // The name and haplogroups take the title's place in the title bar.
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(id: "title", placement: .navigation) { SessionTitle(session: session) }
                .sharedBackgroundVisibility(.hidden)
        }
    }

    private var form: some View {
        // What runs now and the files it made, the full width like the Reads tile; Statistics and History sit on the header.
        // The page's sheets and loaders; the Run window sits between Source and Results above.
        Color.clear.frame(height: 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.runs.historyVersion) {
            model.workspace?.reloadRecords(vault: model.vault)
            model.refreshWorkspace()
        }
        .onChange(of: model.runs.isRunning(session: session.id)) {
            model.workspace?.reloadRecords(vault: model.vault)
        }
        .sheet(item: Binding(get: { model.forensicsInput }, set: { model.forensicsInput = $0 })) { input in
            ForensicsSheet(input: input, forensics: model.workspace?.forensics[input.id]).themed()
        }
        .sheet(isPresented: Binding(get: { model.showsOptimize }, set: { model.showsOptimize = $0 })) {
            if let workspace = model.workspace, workspace.sessionID == session.id {
                OptimizeSheet(workspace: workspace, session: session).environment(model).themed()
            }
        }
        .sheet(isPresented: Binding(get: { model.showsEditSheet }, set: { model.showsEditSheet = $0 })) {
            SessionEditSheet(session: session).environment(model).themed()
        }
        // Make's three sheets: one at a time, each named by its task.
        .sheet(item: Binding(get: { model.makeSheet }, set: { model.makeSheet = $0 })) { sheet in
            if let workspace = model.workspace, workspace.sessionID == session.id {
                switch sheet {
                case .fastq: FASTQSheet(workspace: workspace, session: session).environment(model).themed()
                case .bam: BuildSheet(workspace: workspace, session: session).environment(model).themed()
                case .export: ExportSheet(workspace: workspace, session: session).environment(model).themed()
                }
            }
        }
        .modifier(OptionalStatsLoader(workspace: model.workspace?.sessionID == session.id ? model.workspace : nil))
        .noInitialFocus()
        .onAppear { model.refreshFolderLocations(session.id) }
    }
}

/// The session's Source: the lab's files, then what GenACGT made from them (the kit's GenACGT-… folders, or its results
/// folder elsewhere as one folder row), in one Finder-style list. Files GenACGT made can be deleted from disk; their record
/// and the run history stay.
/// Click to choose; drop a folder on it; … for file details, Finder, and Forget.
/// Reference, Results, and Temp are set once for every session in Settings › Folders.
struct ReadsTile: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID
    let ref: FolderRef?

    @State private var status: FolderStatus?
    @State private var isTargeted = false
    @State private var entries: [SourceEntry] = []
    /// What GenACGT made for the kit (`SourceEntry.made`), listed after the lab's files.
    @State private var made: [SourceEntry] = []
    /// Folders shown open: GenACGT's own open when they first show.
    @State private var open: Set<String> = []
    @State private var pendingDelete: ArtifactRecord?
    /// Sequencing files lying in the folder above Source (a BAM put next to the FASTQ folder): Source should be that folder.
    @State private var filesAbove: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // The list also shows when Source is on a disk not connected but GenACGT's files for the kit are on another one
            // (Results elsewhere): those can still be opened.
            if ref != nil, status?.problem == nil || status?.problem == .noReads || !made.isEmpty {
                Divider()
                SourceFileList(entries: entries, workspace: workspace, made: made, resultsRoot: resultsRoot,
                               delete: { pendingDelete = $0 }, open: $open)
            }
        }
        .frame(minHeight: 56)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isTargeted ? AnyShapeStyle(.tint) : ref == nil ? AnyShapeStyle(Palette.warning.opacity(0.6)) : AnyShapeStyle(.separator),
                              lineWidth: isTargeted ? 2 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            if url.hasDirectoryPath || isDirectory(url) { model.loadReads(url, from: sessionID) } else { model.openKit(file: url, from: sessionID) }
            return true
        } isTargeted: { isTargeted = $0 }
        // By the whole reference: the same path chosen again (a new bookmark) reads the folder again.
        .task(id: ref) {
            // Off the main thread: it walks the folder two levels down (a slow or sleeping disk held the window).
            let url = ref?.url
            status = await Task.detached { url.map { FolderInspector.inspect($0, role: .input) } }.value
            guard let folder = ref?.url else { entries = []; return }
            let root = model.sessions.first { $0.id == sessionID }?.folders[.output]?.url
            while !Task.isCancelled {
                // A folder that is gone is waited for: made again at its path (copied back, its disk connected), it is read
                // with no one choosing it again. Its watch says nothing more once it is deleted, so its going ends the watch.
                if !FileManager.default.fileExists(atPath: folder.path) {
                    status = FolderInspector.inspect(folder, role: .input)
                    model.noteSource([], folder: folder, session: sessionID)
                    if model.workspace?.sessionID == sessionID { model.refreshWorkspace() }
                    while !Task.isCancelled, !FileManager.default.fileExists(atPath: folder.path) { try? await Task.sleep(for: .seconds(5)) }
                    guard !Task.isCancelled else { return }
                    status = FolderInspector.inspect(folder, role: .input)
                    if model.workspace?.sessionID == sessionID { model.refreshWorkspace() }
                }
                entries = await Task.detached { SourceEntry.list(folder) }.value
                model.noteSource(entries, folder: folder, session: sessionID)
                filesAbove = await Task.detached { [root] in Self.sequencingFiles(above: folder, resultsRoot: root) }.value
                // Files added to Source later (a copy finishing, a BAM from the lab) show without reopening the session.
                for await _ in FolderWatcher.changes(of: folder) {
                    guard FileManager.default.fileExists(atPath: folder.path) else { break }
                    status = FolderInspector.inspect(folder, role: .input)
                    entries = await Task.detached { SourceEntry.list(folder) }.value
                    model.noteSource(entries, folder: folder, session: sessionID)
                    filesAbove = await Task.detached { [root] in Self.sequencingFiles(above: folder, resultsRoot: root) }.value
                    if model.workspace?.sessionID == sessionID { model.refreshWorkspace() }
                }
            }
        }
        // The Reference Genome folder: a genome or an index put there by hand (downloaded with a tool that resumes,
        // docs/INDEXES.md) is read at once, not only when the kit is read again (13 December 2026, #20). The watcher waits
        // for a copy to finish; GenACGT's own downloads, hidden until they are done, don't wake it.
        .task(id: session?.folders[.reference]?.url.path ?? "") {
            guard let folder = session?.folders[.reference]?.url else { return }
            // Made by the first download: watched once it is there.
            while !Task.isCancelled, !FileManager.default.fileExists(atPath: folder.path) { try? await Task.sleep(for: .seconds(5)) }
            for await _ in FolderWatcher.changes(of: folder) {
                if model.workspace?.sessionID == sessionID { model.refreshWorkspace() }
            }
        }
        // What GenACGT made: the kit's GenACGT-… folders beside the lab's files, or its results folder elsewhere as one row.
        .task(id: (session?.kitResultsFolder?.path ?? "") + (workspace?.artifacts.map(\.path).joined() ?? "")) {
            guard let session, let folder = session.kitResultsFolder else { made = []; return }
            let beside = session.resultsLayout?.plainNames == false
            func list() async -> [SourceEntry] {
                await Task.detached {
                    if beside { return SourceEntry.list(folder, showResults: true, include: ResultsLayout.isPrefixedName).map { $0.asMade() } }
                    guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
                    let children = SourceEntry.list(folder, depth: 2, showResults: true)
                    let values = try? folder.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                    return [SourceEntry(url: folder, isFolder: true, size: children.map(\.size).reduce(0, +), modified: values?.contentModificationDate,
                                        created: values?.creationDate, children: children).asMade()]
                }.value
            }
            @MainActor func refresh() async {
                let fresh = await list()
                // A GenACGT folder opens when it first shows (and the kind folders of a results folder elsewhere).
                let known = Set(made.map(\.id))
                for entry in fresh where !known.contains(entry.id) {
                    open.insert(entry.id)
                    if !beside { open.formUnion(entry.children.filter(\.isFolder).map(\.id)) }
                }
                made = fresh
            }
            await refresh()
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            for await _ in FolderWatcher.changes(of: folder, results: beside) { await refresh() }
        }
        .confirmationDialog("Delete “\(pendingDelete?.url.lastPathComponent ?? "")” from disk?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete from Disk", role: .destructive) {
                if let artifact = pendingDelete { model.deleteArtifact(artifact) }
                pendingDelete = nil
            }
        } message: {
            if let pendingDelete, Pipelines.isLabCopy(pendingDelete.url) {
                Text("This CRAM is the lab’s reads: it took the place of the lab’s BAM, which went to the Trash. Deleted, it cannot be made again unless you still have that BAM. Frees \(pendingDelete.size.formatted(.byteCount(style: .file))).")
            } else {
                Text("Frees \(pendingDelete?.size.formatted(.byteCount(style: .file)) ?? ""), together with its index and companion files. The run history stays. You can make the file again by running the step again.")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var session: WGSSession? { model.sessions.first { $0.id == sessionID } }

    /// The kit's results folder when it is not the lab's folder itself (its row in the list says where it is).
    private var resultsRoot: URL? {
        guard let session, session.resultsLayout?.plainNames != false else { return nil }
        return session.kitResultsFolder
    }

    /// Source, its path, and its buttons; click it (or drop a folder on the window) to choose another folder.
    /// The title row, then what Source says about its folder on a line of its own, under it: on the title row the second
    /// line ran under Source Quality in the row's middle (PersonP's "No FASTQ, BAM, or CRAM files here", 13 December 2026).
    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            titleRow
            // Under the word Source, not under its icon (21 December 2026, the person's screenshot: the line started left of
            // the title): the icon's 20 points and the row's spacing.
            notes.padding(.leading, 20 + Space.sm)
        }
        .padding(Space.sm)
        .contentShape(Rectangle())
        .onTapGesture { choose() }
    }

    /// What Source says about its folder: a Big Y VCF, a chip, a problem, the lab's files in the folder above.
    @ViewBuilder private var notes: some View {
        if workspace?.isBigYVCFSession == true {
            Text("FTDNA’s Big Y VCF: calls on Y, no reads").font(.own(.caption)).foregroundStyle(.secondary).lineLimit(2)
        } else if workspace?.isChipSession == true {
            // Not a problem: a chip test's raw data, no reads.
            Text("A chip test’s raw data: no reads").font(.own(.caption)).foregroundStyle(.secondary).lineLimit(2)
        } else if let problem = status?.problem {
            HStack(spacing: Space.sm) {
                let words = problemText(problem)
                Label(words.short, systemImage: "exclamationmark.triangle").warning(strong: true).lineLimit(2).help(words.more)
                // The fix beside the words (21 December 2026, the person: "Choose it again" had nothing to click).
                if case .missing = problem {
                    Button("Choose…") { choose() }.smallControls()
                        .help("Choose Source's folder again; the kit's card, haplogroups and history stay")
                }
            }
        }
        if let parent = ref?.url.deletingLastPathComponent(), !filesAbove.isEmpty {
            HStack(spacing: Space.sm) {
                Label("\(filesAbove.formatted(.list(type: .and))) \(filesAbove.count == 1 ? "is" : "are") in \(parent.lastPathComponent), the folder above Source." as String,
                      systemImage: "exclamationmark.triangle")
                    .warning(.caption).lineLimit(2)
                Button("Use \(parent.lastPathComponent)") { model.loadReads(parent, from: sessionID) }
                    .smallControls()
                    .help("Make \(parent.lastPathComponent) the Source: GenACGT reads the lab's files in it and in its folders (\(ref?.url.lastPathComponent ?? "") too). Results stay in its GenACGT folder.")
            }
        }
    }

    private var titleRow: some View {
        // Three columns (21 December 2026, the person: Source Quality was not in the middle): Source on the left and the
        // buttons on the right take equal flexible widths, so Source Quality sits in the very middle of the row, and as a
        // part of the row it never runs under the build badge "38" or Optimize (it was an overlay). Everything centred
        // on the row's middle (a text baseline lifted Finder's icon above the word Source, the person's screenshot 17:31).
        HStack(alignment: .center, spacing: Space.sm) {
            HStack(alignment: .center, spacing: Space.sm) {
                // The folder's sign leads and shows it in Finder, its path the help (9 December 2026, the person's rule).
                if let url = ref?.url {
                    FinderButton(url: url)
                } else {
                    SignView(sign: .mark(.noFolder), side: 20)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text(Palette.bases(in: FolderRole.input.title)).font(.strong(.callout))
                            .help(ref.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? FolderRole.input.detail)
                        if ref == nil {
                            Text("Choose or drop a folder").font(.own(.caption)).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Not while the folder is gone: there is nothing to judge. A Big Y VCF has no reads.
            if let workspace, let session, ref != nil, !folderGone, !workspace.isBigYVCFSession {
                HealthSection(workspace: workspace, session: session, inline: true)
                    .fixedSize()
            }
            HStack(alignment: .center, spacing: Space.sm) {
                if let workspace, let pair = workspace.pairToFix {
                    Button("Fix Pair", systemImage: "arrow.left.arrow.right") { model.startRepairPair() }
                        .disabled(model.runs.isBusy)
                        .help("\(pair.files.map(\.lastPathComponent).joined(separator: " and ")): mates are out of step. Writes a new pair with each read next to its mate, into Results; the build then uses it. Option-Command-J")
                }
                // The references the kit's files are aligned to, the lab's and GenACGT's, their files in the help. Only of files
                // that are there: the records of earlier builds stood over an empty Source as if it held them (the person,
                // 23 December 2026). What was made before is in the kit's history.
                if let workspace, ref != nil, !folderGone {
                    BuildBadges(files: workspace.alignedInputs.compactMap { input in
                        guard let f = workspace.bamForensics(input) else { return nil }
                        let build: ReferenceBuild? = f.identity.isHg19 ? .hg19 : f.identity.build.flatMap { ReferenceBuild(text: $0.rawValue) }
                        return build.map { (input.files[0].lastPathComponent, $0) }
                    } + workspace.artifacts.filter { !$0.isDeleted && FileManager.default.fileExists(atPath: $0.url.path) }.compactMap { record in
                        ReferenceBuild(text: record.assembly).map { (record.url.lastPathComponent, $0) }
                    })
                    .fixedSize()
                }
                // What in this kit's files can go because it can be made again: on Source, where the files are.
                if let workspace, ref != nil, !folderGone, !workspace.isChipSession, !workspace.isBigYVCFSession {
                    Button("Optimize", systemImage: "externaldrive.badge.minus") { model.showsOptimize = true }
                        .help("Optimize Disk Space: what of Source and Results can go because it can be made again, and what stays (Option-Command-O)")
                }
                Menu {
                    Button(ref == nil ? "Choose…" : "Change…") { choose() }
                    if let workspace, !workspace.inputs.isEmpty {
                        Section("Details") {
                            ForEach(workspace.inputs) { input in
                                Button("\(input.name)…") { model.forensicsInput = input }
                                    .disabled(workspace.forensics[input.id] == nil)
                            }
                        }
                    }
                    if let url = ref?.url {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    // Where GenACGT writes this kit's files: beside the lab's (the default), or a folder chosen for the kit.
                    if let session {
                        Section("This Kit’s Results") {
                            Button("Choose This Kit’s Results Folder…") { model.chooseKitResultsFolder() }
                            Button("Save Beside Source") { model.setResultsFolder(nil, for: session.id) }
                                .disabled(session.overrides[WGSSession.resultsPlaceKey] == WGSSession.besideSource)
                            if let folder = resultsRoot, FileManager.default.fileExists(atPath: folder.path) {
                                Button("Show Results in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                            }
                        }
                    }
                    if ref?.url != nil {
                        Divider()
                        Button("Forget This Folder", role: .destructive) { model.clearFolder(.input, for: sessionID) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More for Source")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Source's folder is not there (deleted, or on a disk not connected).
    private var folderGone: Bool {
        if case .missing? = status?.problem { return true }
        return false
    }

    private var workspace: SessionWorkspace? {
        model.workspace.flatMap { $0.sessionID == sessionID ? $0 : nil }
    }

    /// FASTQ, BAM, or CRAM files right in the folder above Source (not in its other folders), unless that folder is
    /// Results' root (where many kits live side by side).
    nonisolated static func sequencingFiles(above folder: URL, resultsRoot: URL?) -> [String] {
        let parent = folder.deletingLastPathComponent()
        if let resultsRoot, parent.standardizedFileURL.path == resultsRoot.standardizedFileURL.path { return [] }
        let items = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        let files = items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        return InputScanner.classify(files).flatMap(\.files).map(\.lastPathComponent)
    }

    /// The name of the disk a path under /Volumes is on when that disk is not mounted.
    static func unmountedDisk(of url: URL?) -> String? {
        guard let parts = url?.standardizedFileURL.pathComponents, parts.count > 2, parts[1] == "Volumes" else { return nil }
        return FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) ? nil : parts[2]
    }

    /// A problem in the fewest words, and what the pointer adds to them.
    private func problemText(_ problem: FolderStatus.Problem) -> (short: String, more: String) {
        switch problem {
        case .missing:
            // On a disk that is not connected the folder is not gone: say which disk to connect.
            if let disk = Self.unmountedDisk(of: ref?.url) {
                ("Disk \(disk) is not connected", "Source is on it. Connect the disk, or choose the folder again.")
            }
            else { ("The folder is gone", "\(ref?.url.path ?? "Source") is not there any more. Choose Source’s folder again; the kit’s card, haplogroups, and history stay.") }
        case .notDirectory: ("This is a file, not a folder", "Choose the folder it is in.")
        case .notWritable: ("GenACGT can’t write here", "Allow writing to this folder in Finder (Get Info › Sharing & Permissions), or choose another one.")
        case .noReads:
            // The lab's reads still in a ZIP: Problems below offers to unpack it.
            if let zip = model.workspace?.packedReads.keys.map(\.lastPathComponent).sorted().first { ("Still packed in \(zip)", "The lab’s files are in this ZIP: Problems below unpacks it.") }
            else { ("No FASTQ, BAM, or CRAM files here", "The kit’s card, haplogroups, and health findings stay in GenACGT.") }
        case .noReference: ("No FASTA file here", "A reference genome is a .fa or .fasta file, also packed as .gz.")
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    private func choose() {
        Task {
            if let url = await FolderPicker.choose(role: .input, current: ref?.url ?? model.sessions.first { $0.id == sessionID }.flatMap { model.lastFolder(.input, for: $0) }) {
                model.loadReads(url, from: sessionID)
            }
        }
    }
}

/// The open panel for folders.
enum FolderPicker {
    /// One panel at a time. Every click on the Source tile, File › Open Kit…, or a folder's Choose… starts a Task of
    /// its own; clicked several times in a row they made one NSOpenPanel after another, and the app stopped responding
    /// inside NSOpenPanel's initializer (#26). A request while a panel is up gets nil, as a cancelled one does.
    @MainActor private static var isShowing = false

    @MainActor static func choose(role: FolderRole, current: URL?, message: String? = nil, files: Bool = false) async -> URL? {
        guard !isShowing else { return nil }
        isShowing = true
        defer { isShowing = false }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.title = said(files ? "Open Kit" : "Choose \(role.title) Folder")
        panel.message = said(message ?? role.detail)
        panel.prompt = said("Choose")
        panel.directoryURL = current
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.canBecomeMain }
        let response = if let window {
            await panel.beginSheetModal(for: window)
        } else {
            panel.runModal()
        }
        return response == .OK ? panel.url : nil
    }
}

/// StatsLoader for the open session's workspace, once it is loaded.
private struct OptionalStatsLoader: ViewModifier {
    let workspace: SessionWorkspace?

    func body(content: Content) -> some View {
        if let workspace { content.modifier(StatsLoader(workspace: workspace)) } else { content }
    }
}

/// The reference lives in Settings; the session page speaks up only when it needs attention:
/// no folder, no FASTA, or a FASTA that doesn't fit the lab's files.
private struct ReferenceNotice: View {
    @Environment(AppModel.self) private var model
    let session: WGSSession
    @State private var showsDetails = false

    var body: some View {
        if session.folders[.reference] == nil {
            notice("No Reference Genome folder yet.", details: false)
        } else if let workspace = model.workspace, workspace.sessionID == session.id {
            let summary = ReferenceSummary(workspace: workspace)
            // Names that differ are said once, in Problems, with their fix.
            let named = !model.namingProblems(workspace).files.isEmpty
            if summary.level >= .fixable, !named { notice(summary.line, details: true) }
        }
    }

    private func notice(_ text: String, details: Bool) -> some View {
        HStack(spacing: Space.sm) {
            Label("Reference Genome: \(text)", systemImage: "exclamationmark.triangle.fill")
                .warning()
                .lineLimit(1)
            if details {
                Button("Details…") { showsDetails = true }
                    .smallControls()
                    .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
                        if let workspace = model.workspace {
                            Form { GuardianSection(workspace: workspace, session: session) }
                                .formStyle(.grouped)
                                .fitsContent(max: 520)
                                .frame(width: 460)
                                .noInitialFocus()
                                .themed()
                        }
                    }
            }
            Button("Open References…") { model.showSettings(.genomes) }
                .smallControls()
                .help("Choose the Reference Genome folder or download references in Settings")
            Spacer(minLength: 0)
        }
    }
}

/// A titled card the width of the page: the title small above, rows inside a rounded box, a note below.
struct PageCard<Content: View, Footer: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(Palette.bases(in: title)).font(.strong(.subheadline)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            footer.font(.own(.caption)).foregroundStyle(.secondary)
        }
    }
}

extension PageCard where Footer == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.footer = EmptyView()
    }
}
