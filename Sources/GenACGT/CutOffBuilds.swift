import AppKit
import GenACGTKit
import SwiftUI

/// Whole-genome builds cut off (a crash, a quit, a full disk) that can go on from what they had aligned (`CarryOn`): found in the
/// work folders at launch and after each run, shown as a row in the kit's Make, and never started by themselves. Asking for the
/// same build again goes on from there too.
extension AppModel {
    /// The folders a run's work may lie in: Temp, and Results or Reference when Temp was short of room (`roomForWork`).
    private var workPlaces: Set<URL> {
        let references = sessions.compactMap { $0.folders[.reference]?.url } + [sharedFolder(.reference)].compactMap { $0 }
        let results = sessions.flatMap { [$0.resultsFolder?.url, $0.kitResultsFolder].compactMap { $0 } }
        // Where one was found before: the Temp folder may have been changed since.
        let known = (UserDefaults.standard.stringArray(forKey: Self.cutOffKey) ?? []).map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        return Set((sessions.map(\.tempFolder) + [WGSSession.internalTemp] + references + results + (Store.isOverridden ? [] : known)).map(\.standardizedFileURL))
    }
    private static let cutOffKey = "builds.cutoff"

    /// The runs' work folders (genacgt-…) that lie there now; with a test store, those in /tmp only.
    func workFolders() -> [URL] {
        let fm = FileManager.default
        return workPlaces.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter {
            InputScanner.isWorkFolderName($0.lastPathComponent) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && (!Store.isOverridden || Store.isTemporary($0))
        }
    }

    /// Reads the cut-off builds again. Not while a run goes: its own record is being written.
    func findCutOffBuilds() {
        guard !runs.isRunning else { return }
        cutOffBuilds = workFolders().compactMap { folder in CarryOn.read(folder).map { CarryOn.Cut(folder: folder, record: $0) } }
            .sorted { $0.record.updated > $1.record.updated }
        guard !Store.isOverridden else { return }
        // A disk not connected now keeps its line.
        let away = (UserDefaults.standard.stringArray(forKey: Self.cutOffKey) ?? []).filter { !FileManager.default.fileExists(atPath: ($0 as NSString).deletingLastPathComponent) }
        let paths = Set(cutOffBuilds.map(\.folder.path) + away).sorted()
        if paths.isEmpty { UserDefaults.standard.removeObject(forKey: Self.cutOffKey) } else { UserDefaults.standard.set(paths, forKey: Self.cutOffKey) }
    }

    /// Why a cut-off build can't go on (a file changed, the tools updated); nil when it can.
    func reasonNotToGoOn(_ cut: CarryOn.Cut) -> String? {
        guard FileManager.default.fileExists(atPath: cut.folder.path) else { return "its work folder is gone" }
        guard case .success(let set) = ToolSet.from(tools.tools, environment: tools.environment, carried: tools.port) else { return nil }
        return cut.record.same.changed(tools: set)
    }

    /// The same build cut off before, to go on from: its words are the build asked for now. One that can't go on is of no use
    /// to anyone once its build starts over: its folder goes.
    func takeUpCutOff(_ words: CarryOn.Words) -> CarryOn.Cut? {
        guard let cut = cutOffBuilds.first(where: { $0.record.words == words }) else { return nil }
        guard let reason = reasonNotToGoOn(cut) else { return cut }
        AppModel.log.notice("A cut-off build can't go on (\(reason, privacy: .private)): it starts over")
        runs.noteNextRun("This build was cut off before, but it can’t go on: \(reason). It starts over.")
        removeCutOff(cut)
        return nil
    }

    func removeCutOff(_ cut: CarryOn.Cut) {
        cutOffBuilds.removeAll { $0.folder == cut.folder }
        // Thousands of files, up to a few hundred GB: off the main thread.
        Task.detached(priority: .userInitiated) { try? FileManager.default.removeItem(at: cut.folder) }
    }

    /// Continue in Make: the same build asked for again, which takes up what is aligned (`startBuild`).
    func goOn(with cut: CarryOn.Cut) {
        let words = cut.record.words
        guard let workspace, let session = selectedSession, session.id == words.session, !runs.isBusy else { return }
        guard let target = BuildTarget(name: words.target), let input = Self.sameInput(words.input, in: buildInputs(workspace, session: session)) else {
            errorMessage = "The files this build read are no longer in Source. Put them back, or delete what is left of it."
            return
        }
        startBuild(target, from: input, engine: AlignerEngine(rawValue: words.engine), asBAM: words.format == "bam")
    }

    /// The person's Delete: hours of work, so it is asked.
    func askToDelete(_ cut: CarryOn.Cut) {
        let alert = NSAlert()
        alert.messageText = "Delete what is left of the \(Self.name(of: cut)) build?"
        alert.informativeText = "\(Self.progress(of: cut)). Without it the build starts over from the beginning. The lab’s files are not touched."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        guard answersFirstButton(alert) else { return }
        removeCutOff(cut)
    }

    /// "GRCh38", or the person's own FASTA by its file name.
    static func name(of cut: CarryOn.Cut) -> String {
        switch BuildTarget(name: cut.record.words.target) {
        case .own(let path): (path as NSString).lastPathComponent
        case let target?: target.runName
        case nil: cut.record.words.target
        }
    }

    /// "3 of 4 parts are aligned".
    static func progress(of cut: CarryOn.Cut) -> String {
        let record = cut.record, unit = record.edges == nil ? "lanes" : "parts"
        return record.done.count >= record.units ? "All reads are aligned" : "\(record.done.count) of \(record.units) \(unit) are aligned"
    }

    /// Room for the rest of a build that goes on: what its folder holds is there already, and its work stays on that disk.
    func roomToGoOn(_ cut: CarryOn.Cut, work: Int64, output: Int64, in folders: RunFolders, what: String?) -> RunFolders? {
        var folders = folders
        folders.scratch = cut.folder.deletingLastPathComponent()
        let left = max(0, work - Housekeeping.size(cut.folder))
        let need = DiskRoom.sameDisk(folders.scratch, folders.results) ? DiskRoom.atPeak(work: left, output: output) : left
        guard need > 0, let free = DiskRoom.free(at: folders.scratch) else { return folders }
        guard free >= need else {
            let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
            errorMessage = "Not enough room to go on with \(what ?? "this build"): the rest needs about \(size(need)), and the disk of \(folders.scratch.path) has \(size(free)) free. Free some space, then Continue in Make."
            return nil
        }
        workReservation = WorkReservation(folder: folders.scratch, bytes: need, freeAtStart: free)
        return folders
    }
}

/// A cut-off build in Make: what it is, how far it got, what it holds, and the two things to do about it.
struct CutOffBuildRow: View {
    @Environment(AppModel.self) private var model
    let cut: CarryOn.Cut
    @State private var size: Int64?
    @State private var reason: String?

    var body: some View {
        let name = AppModel.name(of: cut)
        HStack(alignment: .center, spacing: Space.sm) {
            Image(systemName: "pause.circle").foregroundStyle(.orange).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(name) was cut off").font(.own(.callout))
                Text(([AppModel.progress(of: cut)] + (size.map { ["holds \($0.formatted(.byteCount(style: .file)))"] } ?? [])
                      + (reason.map { ["can’t go on: \($0)"] } ?? [])).joined(separator: " · "))
                    .font(.own(.caption)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Delete…") { model.askToDelete(cut) }
                .smallControls()
                .help("Delete what this build had aligned; the lab’s files are not touched")
            if reason == nil {
                Button("Continue") { model.goOn(with: cut) }
                    .smallControls()
                    .help("Go on with the \(name) build from what is aligned already")
            }
        }
        .disabled(model.runs.isBusy)
        .padding(Space.sm)
        .task(id: cut) {
            reason = model.reasonNotToGoOn(cut)
            let folder = cut.folder
            size = await Task.detached { Housekeeping.size(folder) }.value
        }
    }
}
