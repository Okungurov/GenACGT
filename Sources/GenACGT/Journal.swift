import AppKit
import GenACGTKit
import SwiftUI
import UniformTypeIdentifiers

extension AppModel {
    /// Writes one line of a kit's history (the events table): what happened to the kit besides its runs. A line that says
    /// again what the history says is not written (`KitHistory.isRepeat`). GenACGT's decisions and failed tries are not
    /// history: Problems shows what stands in the way while it stands, Activity the tools, the system log the rest.
    func note(_ kind: JournalEvent.Kind, _ title: String, _ detail: String = "", session id: UUID?) {
        guard let id else { return }
        if (try? vault.addEvent(JournalEvent(sessionID: id, kind: kind, title: title, detail: detail))) == true { journalVersion += 1 }
    }

    /// The Source list the history compares with (`WGSSession.sourceList`), brought up to date with what GenACGT itself sent
    /// to the Trash or moved into Source, so the next look at Source doesn't tell it again as files that went or came.
    /// Files outside Source are left out.
    func updateSourceList(_ id: UUID, removing: [URL] = [], adding: [URL] = []) {
        guard let session = sessions.first(where: { $0.id == id }), let root = session.folders[.input]?.url,
              let before = session.sourceList else { return }
        let base = root.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        func inside(_ url: URL) -> String? {
            let path = url.standardizedFileURL.path
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        }
        var list = before
        for url in removing { if let key = inside(url) { list[key] = nil } }
        for url in adding { if let key = inside(url) { list[key] = InputScanner.size(url) } }
        guard list != before, let data = try? JSONEncoder().encode(list), let text = String(data: data, encoding: .utf8) else { return }
        try? vault.setOverride(id, key: WGSSession.sourceListKey, value: text)
        cacheOverride(id, key: WGSSession.sourceListKey, value: text)
    }

    /// Work folders (Temp/genacgt-…) left by runs that were cut off or cancelled before GenACGT removed them on its own:
    /// at launch no run goes, so every one is a leftover. To the Trash; a test store touches /tmp only. A build that can go
    /// on from what it had aligned stays, and its kit's Make shows it (`findCutOffBuilds`).
    func sweepWorkFolders() {
        guard runs.active == nil else { return }
        let fm = FileManager.default
        findCutOffBuilds()
        // A kit that is gone has no one to go on with its build. A test copy leaves another database's builds alone.
        cutOffBuilds.removeAll { cut in !sessions.contains { $0.id == cut.record.words.session } }
        let kept = Set(cutOffBuilds.map(\.folder.path))
        for item in workFolders() where !kept.contains(item.path) {
            if Store.experimentDatabase != nil, CarryOn.read(item) != nil { continue }
            try? fm.trashItem(at: item, resultingItemURL: nil)
        }
        // A build's half-written output (x_partial.bam and its index) that a quit or crash left in a kit's results root:
        // nothing in it is whole, and Source would read it as the kit's file.
        for folder in Set(sessions.compactMap(\.kitResultsFolder).map(\.standardizedFileURL)) {
            for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where InputScanner.isPartialFileName(item.lastPathComponent) {
                if Store.isOverridden, !Store.isTemporary(item) { continue }
                try? fm.trashItem(at: item, resultingItemURL: nil)
            }
        }
        // An index download's work folder, or a genome's unpacking folder, that a quit or crash left beside the references
        // (hidden, up to 7 GB): nothing in it is whole, and the archive it came from can be fetched again, so it goes
        // outright. The launch sweep runs before downloads resume, so no unpacking is going on.
        guard !indexDownloads.isWorking else { return }
        for folder in Set((sessions.compactMap { $0.folders[.reference]?.url } + [sharedFolder(.reference)].compactMap { $0 }).map(\.standardizedFileURL)) {
            for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where item.lastPathComponent.hasPrefix(IndexInstaller.workPrefix) || item.lastPathComponent.hasPrefix(ReferenceDownloader.untarPrefix) {
                if Store.isOverridden, !Store.isTemporary(item) { continue }
                try? fm.removeItem(at: item)
            }
            // A download's record of its pieces whose download is gone (a quit after its last piece, while it unpacked):
            // nothing to go on from, a few hundred bytes left behind.
            for item in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where item.pathExtension == "pieces" && !fm.fileExists(atPath: item.deletingPathExtension().path) {
                if Store.isOverridden, !Store.isTemporary(item) { continue }
                try? fm.removeItem(at: item)
            }
        }
    }

    /// Downloads a quit cut off go on by themselves at the next launch, from the pieces already in place (25 November 2026:
    /// after a restart nothing came until the person clicked again): a genome (.<fasta>.download with its .pieces) and an
    /// aligner index (.genacgt-download-<archive> with its .pieces, beside its FASTA). Never in a test store.
    func resumeDownloads() {
        guard !Store.isOverridden else { return }
        let fm = FileManager.default
        let folders = Set((sessions.compactMap { $0.folders[.reference]?.url } + [sharedFolder(.reference)].compactMap { $0 }).map(\.standardizedFileURL))
        for folder in folders {
            let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasSuffix(".download.pieces") && name.hasPrefix(".") {
                var fasta = String(name.dropFirst().dropLast(".download.pieces".count))
                let part = "." + fasta + ".download"
                if fasta.hasSuffix(".source") { fasta = String(fasta.dropLast(".source".count)) }
                guard names.contains(part), let entry = ReferenceCatalog.downloadable.first(where: { $0.fileName == fasta }),
                      !fm.fileExists(atPath: folder.appending(path: fasta).path) else { continue }
                AppModel.log.notice("Going on with the download of \(fasta, privacy: .public)")
                startReferenceDownload(entry)
            }
            let prefix = ".genacgt-download-"
            for name in names where name.hasPrefix(prefix) && name.hasSuffix(".pieces") {
                let archive = String(name.dropFirst(prefix.count).dropLast(".pieces".count))
                guard names.contains(prefix + archive), let entry = indexDownloads.catalog.indexes.first(where: { $0.url.lastPathComponent == archive }) else { continue }
                let fasta = folder.appending(path: entry.fasta)
                guard fm.fileExists(atPath: fasta.path) else { continue }
                AppModel.log.notice("Going on with the download of \(archive, privacy: .public)")
                indexDownloads.start(entry, for: fasta)
            }
        }
    }

    /// Statistics and haplogroup files left beside the lab's files from before (x.bam.stats.json, x.cram.haplogroups.json),
    /// in every session's Source: into the database, and the files go to the Trash (FileResults.read does both).
    /// The folders are walked off the main thread, four levels down (where the files and their GenACGT folders lie): every
    /// kit's Source at launch, on disks that may sleep, held the window before the first page showed.
    /// Results whose file moved on the same disk follow it: its inode is the same, so the file is found again under the
    /// kit's Source and results folders (`MovedResults`), and its results' path is updated. The folders are walked off the
    /// main thread; a file that is truly gone keeps its row, as before.
    func followMovedResults() async {
        var work: [([SessionVault.MissingResult], [URL])] = []
        for session in sessions {
            let roots = [session.folders[.input]?.url, session.kitResultsFolder].compactMap { $0 }
            if let missing = try? vault.missingResults(under: roots), !missing.isEmpty { work.append((missing, roots)) }
        }
        guard !work.isEmpty else { return }
        let moves = await Task.detached { work.map { MovedResults.locate($0.0, under: $0.1) } }.value
        perform {
            for found in moves where !found.isEmpty { try vault.repointResults(found) }
        }
    }

    /// WGS Extract's Stats reports beside an alignment (x_idxstats.csv, x_bincvg.csv): small, so into the database with the
    /// file they describe (`WGSExtractReport`), the files to the Trash, and a line in the kit's history. Walked off the main
    /// thread, Source and the kit's own results folder (outside Source when Results is elsewhere), four folders deep.
    func keepWGSExtractReports() async {
        let fm = FileManager.default
        let roots = sessions.map { session in (session, [session.folders[.input]?.url, session.kitResultsFolder].compactMap { $0 }) }
        let found = await Task.detached { () -> [[URL]] in
            roots.map { _, folders in
                var seen = Set<String>(), files: [URL] = []
                for folder in folders {
                    guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                    for case let file as URL in walker {
                        if walker.level > 4 { walker.skipDescendants(); continue }
                        if file.lastPathComponent.hasSuffix(".csv") || FileResults.isOldSidecar(file), seen.insert(file.path).inserted { files.append(file) }
                    }
                }
                return files
            }
        }.value
        for ((session, _), files) in zip(roots, found) {
            // An older GenACGT's results files beside the kit's files: read no more, so they go, in one line of the history.
            let old = files.filter { FileResults.isOldSidecar($0) && FileResults.mayRemoveSidecar($0) }
                .filter { (try? fm.trashItem(at: $0, resultingItemURL: nil)) != nil }
            if !old.isEmpty {
                updateSourceList(session.id, removing: old)
                note(.storage, old.count == 1 ? "Moved \(old[0].lastPathComponent) to the Trash" : "Moved \(old.count) old results files to the Trash",
                     "Written beside the kit’s files by an earlier GenACGT (\(old.map(\.lastPathComponent).joined(separator: ", "))); "
                     + "GenACGT keeps results in its database and reads these no more.", session: session.id)
            }
            for file in files where !FileResults.isOldSidecar(file) && FileResults.mayRemoveSidecar(file) {
                guard let kept = WGSExtractReport.keep(file), (try? fm.trashItem(at: file, resultingItemURL: nil)) != nil else { continue }
                updateSourceList(session.id, removing: [file])
                note(.storage, "Kept \(file.lastPathComponent) in the database", "WGS Extract’s \(kept.title) of \(kept.alignment.lastPathComponent); "
                     + "the file went to the Trash.", session: session.id)
            }
        }
    }

    /// The open kit's history in a window of its own (the person's choice, 19 November 2026: not a panel on the right).
    func showHistory() {
        guard let id = selectedSessionID else { return }
        showHistory(for: id)
    }

    /// A kit's history in its own window (one per kit; a Previous Kit's without opening its session).
    func showHistory(for id: UUID) {
        openWindowAction?(id: KitHistoryWindow.id, value: id)
    }

    /// Haplogroups found before the kit's history kept them: written once, from the session's card.
    func noteKnownHaplogroups(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }),
              let events = try? vault.events(for: id), !events.contains(where: { $0.kind == .haplogroup }) else { return }
        let card = kitCard(for: session)
        let build = card[.haploBuild].map { " · \($0)" } ?? ""
        for (key, label) in [(KitCard.Key.yHaplogroup, "Y"), (.mtHaplogroup, "mtDNA")] {
            guard let fact = card.facts.first(where: { $0.key == key }), fact.source != "typed" else { continue }
            note(.haplogroup, "\(label) \(fact.value)\(build)", "Found before the kit’s history began: \(fact.source)", session: id)
        }
    }


    /// Files that came into Source or went, since GenACGT last looked: compared with the list kept in the session.
    /// The first look writes the whole list. A download still being written (x.cram.download, x.crdownload) is no file of
    /// the kit's yet: it shows once, under its own name, when it is whole.
    func noteSource(_ entries: [SourceEntry], folder: URL, session id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        // No folder (its disk not connected, the folder deleted or moved): its files are not gone one by one, and the list kept
        // stays as it was, so they are not called lost now and added again when it is back (an unplugged 4 TB disk wrote
        // "4 files gone from Source" for a kit whose files were all there, 27 November 2026). A folder gone from a disk that
        // is connected is said once.
        guard FileManager.default.fileExists(atPath: folder.path) else {
            if ReadsTile.unmountedDisk(of: folder) == nil {
                note(.gone, "Source folder gone: \(folder.lastPathComponent)", folder.path, session: id)
            }
            return
        }
        func files(_ entries: [SourceEntry]) -> [String: Int64] {
            var result: [String: Int64] = [:]
            for entry in entries {
                if entry.isFolder { for (name, size) in files(entry.children) { result[entry.name + "/" + name] = size } }
                else { result[entry.name] = entry.size }
            }
            return result
        }
        let now = files(entries).filter { !LabFolder.isDownloading($0.key) }
        let before = session.sourceList?.filter { !LabFolder.isDownloading($0.key) }
        guard before != now else { return }
        func listed(_ names: [String]) -> String {
            names.sorted().map { name in "\(name) (\((now[name] ?? before?[name] ?? 0).formatted(.byteCount(style: .file))))" }.joined(separator: "\n")
        }
        if let before {
            let added = now.keys.filter { before[$0] == nil }
            let gone = before.keys.filter { now[$0] == nil }
            if !added.isEmpty { note(.added, added.count == 1 ? "Added to Source: \(added[0])" : "\(added.count) files added to Source", listed(added), session: id) }
            if !gone.isEmpty { note(.gone, gone.count == 1 ? "Gone from Source: \(gone[0])" : "\(gone.count) files gone from Source", listed(gone), session: id) }
        } else if !now.isEmpty {
            note(.added, "Source: \(folder.lastPathComponent), \(now.count) file\(now.count == 1 ? "" : "s")", folder.path + "\n" + listed(Array(now.keys)), session: id)
        }
        if let data = try? JSONEncoder().encode(now), let text = String(data: data, encoding: .utf8) {
            try? vault.setOverride(id, key: WGSSession.sourceListKey, value: text)
            cacheOverride(id, key: WGSSession.sourceListKey, value: text)
        }
    }

    /// A run cut off (GenACGT quit or stopped while it went) has its log only as a file: read into the run at launch, then the
    /// file goes to the Trash. One whose file is gone comes from its copy in keepsakes. A test store touches /tmp only.
    func importLogFiles() {
        let fm = FileManager.default
        for (id, session, path) in (try? vault.runsWithLogFiles()) ?? [] {
            let file = URL(fileURLWithPath: path)
            if Store.isOverridden, !Store.isTemporary(file) { continue }
            if let text = (try? Data(contentsOf: file)).map({ String(decoding: $0, as: UTF8.self) }) {
                guard (try? vault.setRunLog(id, text)) != nil else { continue }
                for item in [file, ProducedArtifact.url(forLog: file)] where fm.fileExists(atPath: item.path) {
                    try? fm.trashItem(at: item, resultingItemURL: nil)
                }
            } else if let kept = try? vault.keepsakeData(path, in: session) {
                try? vault.setRunLog(id, String(decoding: kept, as: UTF8.self))
            } else {
                try? vault.setRunLog(id, "")
            }
        }
        journalVersion += 1
    }
}

/// One line of a kit's history: a run (with its log) or an event.
enum HistoryEntry: Identifiable {
    case run(RunRecord)
    case event(JournalEvent)

    var id: UUID {
        switch self {
        case .run(let run): run.id
        case .event(let event): event.id
        }
    }

    var at: Date {
        switch self {
        case .run(let run): run.startedAt
        case .event(let event): event.at
        }
    }
}

/// A kit's history in a window of its own (Session › Show Kit History ⌘Y, a Previous Kits row's clock): what happened to
/// the kit, newest first, by day. Runs open into their log (kept in the database); the other lines say what came and went,
/// what GenACGT moved, sent to the Trash, or made, what was found or checked, and what the person changed. No filter:
/// a kit's history is a few dozen lines (20 November 2026: the journal before it was half repeats and decisions).
struct KitHistoryWindow: View {
    static let id = "history"
    @Environment(AppModel.self) private var model
    let sessionID: UUID

    var body: some View {
        VStack(spacing: 0) {
            KitHistoryList(sessionID: sessionID)
            if let session = model.sessions.first(where: { $0.id == sessionID }) {
                Divider()
                // Reports name the kit by this number, never by its names: here its owner sees which kit a report means.
                Text("In error and problem reports this kit is \(session.reportID)")
                    .font(.own(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.lg).padding(.vertical, Space.sm)
            }
        }
            .frame(minWidth: 360, idealWidth: 460, minHeight: 360, idealHeight: 680)
            .navigationTitle("History — " + (model.sessions.first { $0.id == sessionID }?.name ?? "Kit"))
            .noInitialFocus()
    }
}

struct KitHistoryList: View {
    @Environment(AppModel.self) private var model
    let sessionID: UUID
    @State private var entries: [HistoryEntry] = []

    var body: some View {
        let days = Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.at) }.sorted { $0.key > $1.key }
        Group {
            if entries.isEmpty {
                NothingHere("Nothing Yet", systemImage: "clock",
                                       description: Text("What happens to this kit shows here: files that come and go, runs, haplogroups, checks, and your changes."))
            } else {
                List {
                    ForEach(days, id: \.key) { day, items in
                        Section(own: day.formatted(date: .abbreviated, time: .omitted)) {
                            ForEach(items.sorted { $0.at > $1.at }) { entry in
                                Group {
                                    switch entry {
                                    case .run(let run): HistoryRunRow(run: run)
                                    case .event(let event): HistoryEventRow(event: event)
                                    }
                                }
                                .ownLabel()
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .snapsRows()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: [sessionID.uuidString, String(model.journalVersion), String(model.runs.historyVersion)]) { load() }
    }

    private func load() {
        let runs = ((try? model.vault.runs(for: sessionID)) ?? []).map(HistoryEntry.run)
        let events = ((try? model.vault.events(for: sessionID)) ?? []).map(HistoryEntry.event)
        entries = (runs + events).sorted { $0.at > $1.at }
    }
}

private struct HistoryEventRow: View {
    let event: JournalEvent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    BuildText(text: event.title).foregroundStyle(.primary).lineLimit(2)
                    Spacer(minLength: Space.xs)
                    Text(event.at.formatted(date: .omitted, time: .shortened)).font(.own(.caption)).foregroundStyle(.secondary).monospacedDigit()
                }
                if !event.detail.isEmpty {
                    Text(event.detail).font(.own(.caption)).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                }
            }
        } icon: {
            switch event.kind {
            case .haplogroup: SignView(sign: .mark(.haplogroup), side: 14)
            case .health: SignView(sign: .file(.report), side: 14)
            default: Image(systemName: symbol).foregroundStyle(color)
            }
        }
        .help(event.detail.isEmpty ? event.title : event.title + "\n" + event.detail)
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString([event.at.formatted(), event.title, event.detail].filter { !$0.isEmpty }.joined(separator: "\n"), forType: .string)
            }
        }
    }

    /// One symbol per kind of line, so what it says never decides how it looks.
    private var symbol: String {
        switch event.kind {
        case .session: "sparkles"
        case .added: "plus.circle"
        case .gone: "minus.circle"
        case .moved: "arrow.right.circle"
        case .storage: "trash"
        case .made: "doc.badge.plus"
        case .haplogroup: "arrow.triangle.branch"
        case .check: "checkmark.seal"
        case .problem: "exclamationmark.triangle"
        case .health: "stethoscope"
        case .edit: "pencil"
        }
    }

    private var color: Color {
        switch event.kind {
        case .check: .green
        case .problem: Palette.warning
        default: .secondary
        }
    }
}

/// A run in the history: status, when, how long; click to read its log (in a sheet: a scrolling log inside a list row
/// can send AppKit's layout round in circles).
private struct HistoryRunRow: View {
    @Environment(AppModel.self) private var model
    let run: RunRecord
    @State private var showsLog = false

    var body: some View {
        Button { showsLog = true } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        BuildText(text: run.title).foregroundStyle(.primary).lineLimit(2)
                        Spacer(minLength: Space.xs)
                        Text(run.startedAt.formatted(date: .omitted, time: .shortened)).font(.own(.caption)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(detail).font(.own(.caption)).foregroundStyle(.secondary).lineLimit(2)
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the log: every step and command of the run")
        .sheet(isPresented: $showsLog) { RunLogSheet(run: run, log: model.runLog(run) ?? "").themed() }
        .contextMenu {
            Button("Show Log") { showsLog = true }
            Button("Export Log…") { export() }
            if let output = run.outputs.first, FileManager.default.fileExists(atPath: output) {
                Button("Show Output in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: output)]) }
            }
        }
    }

    private func export() {
        let text = model.runLog(run) ?? ""
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.log, .plainText]
        panel.nameFieldStringValue = "\(run.startedAt.formatted(.iso8601.year().month().day()))-\(run.kind.rawValue)-\(run.id.uuidString.prefix(8)).log"
        if panel.runModal() == .OK, let url = panel.url { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    private var detail: String {
        var parts = [statusText]
        if let end = run.finishedAt {
            parts.append(Duration.seconds(end.timeIntervalSince(run.startedAt)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow)))
        }
        if run.startedFromAddress { parts.append("started from an address") }
        if !run.message.isEmpty, run.status != .succeeded { parts.append(run.message) }
        return parts.joined(separator: " · ")
    }

    private var statusText: String {
        switch run.status {
        case .running: "Running"
        case .succeeded: "Finished"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        case .interrupted: "Interrupted"
        }
    }

    private var symbol: String {
        switch run.status {
        case .running: "play.circle"
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled, .interrupted: "stop.circle"
        }
    }

    private var color: Color {
        switch run.status {
        case .running: .blue
        case .succeeded: .green
        case .failed: .red
        case .cancelled, .interrupted: Palette.warning
        }
    }
}

extension AppModel {
    /// A run's log: from the database, else (a run going now) its live lines, else an old log file still on disk.
    func runLog(_ run: RunRecord) -> String? {
        if let active = runs.active, active.record.id == run.id { return active.log.joined(separator: "\n") }
        if let text = try? vault.runLog(run.id) { return text }
        return run.logPath.isEmpty ? nil : try? String(contentsOf: URL(fileURLWithPath: run.logPath), encoding: .utf8)
    }
}

/// A run's log, read from the database: every step and command.
private struct RunLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let run: RunRecord
    let log: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Palette.bases(in: run.title)).font(.strong(.body)).padding(Space.md)
            Divider()
            ScrollView {
                Text(log.isEmpty ? "No log was kept for this run." : log)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.md)
            }
            Divider()
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Space.md)
        }
        .frame(width: 640, height: 480)
        .noInitialFocus()
    }
}

extension WGSSession {
    /// The session override holding what its Source folder held when GenACGT last looked.
    static let sourceListKey = "journal.source"

    /// What Source held when GenACGT last looked (path inside Source → size): files that have left stay findable by it
    /// (their kept haplogroups, where a moved kit went, calls of older rules).
    var sourceList: [String: Int64]? {
        overrides[Self.sourceListKey].flatMap { try? JSONDecoder().decode([String: Int64].self, from: Data($0.utf8)) }
    }
}
