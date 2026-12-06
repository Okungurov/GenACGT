import AppKit
import GenACGTKit

/// Aligner indexes take 7 GB each (T2T's two 12.6 GB): someone who builds once in months keeps 20 GB for nothing. An index
/// GenACGT's mirror has is offered for removal a day after the last run that used it, when nothing else is going on: the
/// person removes it, or keeps it (and the offer is turned off). The next build that needs it downloads it again
/// (`startBuild` asks Download or Build It Here). Indexes built on this Mac, and the genomes themselves, always stay.
/// On by default (24 November 2026, the person's wish); Settings › References › Disk Space turns it off.
@MainActor
enum IndexSpace {
    static let switchKey = "indexes.autoRemove"
    static let lastUseKey = "indexes.lastUse"
    static let removedKey = "indexes.removed"
    /// How long an index waits after its last use before it is offered for removal.
    static let idle: TimeInterval = 24 * 3600

    static var isOn: Bool {
        get { !Store.isOverridden && (UserDefaults.standard.object(forKey: switchKey) as? Bool ?? true) }
        set { UserDefaults.standard.set(newValue, forKey: switchKey) }
    }

    static func key(_ fasta: URL, _ engine: AlignerEngine) -> String { fasta.standardizedFileURL.path + "|" + engine.rawValue }

    private static func dates(_ name: String) -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: name) as? [String: Double] ?? [:]
    }

    private static func setDate(_ date: Date?, _ key: String, in name: String) {
        guard !Store.isOverridden else { return }
        var all = dates(name)
        all[key] = date?.timeIntervalSince1970
        UserDefaults.standard.set(all, forKey: name)
    }

    /// A run used this index (a build, the T2T candidates, the index's own build), or it was just downloaded.
    static func noteUse(_ fasta: URL, _ engine: AlignerEngine) {
        setDate(.now, key(fasta, engine), in: lastUseKey)
        setDate(nil, key(fasta, engine), in: removedKey)
    }

    /// Every minibwa or bwa command of a plan, with the FASTA it reads, is a use of that index.
    static func noteUses(in plan: PipelinePlan) {
        for step in plan.steps {
            guard case .chains(let chains, _) = step.work else { continue }
            for command in chains.flatMap(\.commands) {
                let tool = command.executable.lastPathComponent
                guard tool == "minibwa" || tool == "bwa" else { continue }
                let engine: AlignerEngine = tool == "minibwa" ? .minibwa : .bwaMem
                for argument in command.arguments where argument.hasPrefix("/")
                    && FolderInspector.referenceExtensions.contains(where: { argument.lowercased().hasSuffix("." + $0) }) {
                    noteUse(URL(fileURLWithPath: argument), engine)
                }
            }
        }
    }

    static func lastUse(_ fasta: URL, _ engine: AlignerEngine) -> Date? {
        dates(lastUseKey)[key(fasta, engine)].map(Date.init(timeIntervalSince1970:))
    }

    /// Whether GenACGT unloaded it to free the room and it is not back yet; the next build downloads it without asking.
    static func isUnloaded(_ fasta: URL, _ engine: AlignerEngine) -> Bool { removedOn(fasta, engine) != nil }

    /// When GenACGT unloaded it, while it is not back.
    static func removedOn(_ fasta: URL, _ engine: AlignerEngine) -> Date? {
        dates(removedKey)[key(fasta, engine)].map(Date.init(timeIntervalSince1970:))
    }

    struct Candidate {
        let reference: ReferenceStatus
        let engine: AlignerEngine
        let files: [URL]
        let bytes: Int64
        var name: String { engine == .minibwa ? "minibwa" : "bwa" }
    }

    /// The indexes in the folder that the mirror has and no run used for a day: by their last use, else by their files' date.
    static func candidates(_ references: [ReferenceStatus], downloads: IndexDownloader, now: Date = .now) -> [Candidate] {
        var found: [Candidate] = []
        for reference in references {
            for engine in [AlignerEngine.minibwa, .bwaMem] {
                let here = engine == .minibwa ? reference.hasMinibwaIndex : reference.hasBWAIndex
                guard here, let entry = downloads.entry(for: reference, engine: engine), entry.isPublished,
                      downloads.state(reference.fasta, engine) == nil else { continue }
                let files = reference.indexFiles(engine)
                // No use known (an install made again forgot it with the settings; a download's archive keeps the files'
                // old dates): the day starts now, not at the files' date (the M1, 26 November 2026, was offered to unload
                // GRCh38's index the day after a build with it, dated 14 November).
                guard let used = lastUse(reference.fasta, engine) else { noteUse(reference.fasta, engine); continue }
                guard now.timeIntervalSince(used) >= idle else { continue }
                found.append(Candidate(reference: reference, engine: engine, files: files, bytes: files.map(InputScanner.size).reduce(0, +)))
            }
        }
        return found
    }

    /// Asks once there is room to free: Remove, or Keep Them (the offer is turned off). Only when nothing else is going on.
    static func offer(_ model: AppModel) async {
        guard isOn, NSApp.isActive, !model.runs.isBusy, !model.referenceDownloads.isWorking, !model.indexDownloads.isWorking,
              let folder = model.sharedFolder(.reference) else { return }
        let references = await Task.detached { ReferenceGuardian.fastaFiles(in: folder).map(ReferenceGuardian.inspect) }.value
        let found = candidates(references, downloads: model.indexDownloads)
        guard !found.isEmpty, isOn, !model.runs.isBusy else { return }
        let total = found.map(\.bytes).reduce(0, +)
        let size = { (bytes: Int64) in bytes.formatted(.byteCount(style: .file)) }
        let lines = Dictionary(grouping: found, by: { $0.reference.fasta.lastPathComponent }).sorted { $0.key < $1.key }.map { name, items in
            "\(name): \(items.map(\.name).formatted(.list(type: .and))) (\(size(items.map(\.bytes).reduce(0, +))))"
        }
        let alert = NSAlert()
        alert.messageText = "Unload \(size(total)) of indexes?"
        alert.informativeText = lines.joined(separator: "\n")
            + "\n\nNo build has used them for a day. They download again by themselves with the next build that needs them: a few minutes to half an hour, by your connection. The genomes stay, and so do indexes built on this Mac."
        alert.addButton(withTitle: "Unload")
        alert.addButton(withTitle: "Keep Them")
        if alert.runModal() == .alertFirstButtonReturn {
            remove(found)
            model.refreshWorkspace()
        } else {
            // Kept: GenACGT does not ask again; Settings › References › Disk Space turns it back on.
            isOn = false
        }
    }

    static func remove(_ found: [Candidate]) {
        for candidate in found {
            for file in candidate.files { try? FileManager.default.removeItem(at: file) }
            setDate(.now, key(candidate.reference.fasta, candidate.engine), in: removedKey)
        }
    }
}

extension AppModel {
    /// Once, from the main window: an hour after launch and every hour, the offer to free the indexes' room.
    func startIndexSpaceChecks() {
        guard !Store.isOverridden, indexSpaceChecks == nil else { return }
        indexSpaceChecks = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self else { return }
                await IndexSpace.offer(self)
            }
        }
    }
}
