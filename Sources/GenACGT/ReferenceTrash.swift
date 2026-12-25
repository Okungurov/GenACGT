import Foundation
import GenACGTKit

/// A genome or an index the person moved to the Trash in Settings › Genomes is taken back from there when it is asked
/// for again, in place of a download of gigabytes. Where each file went is kept when it is trashed (`FileManager.trashItem`
/// says where), with its size; a file is put back only to its old place, only when nothing is there now, and only with the
/// size it had. A genome put back is then checked by MD5 like a download (`AppModel.startReferenceDownload`).
enum ReferenceTrash {
    private static let key = "references.trashed"

    /// Original path → [path in the Trash, size].
    private static var kept: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Moves the files to the Trash and keeps where each went; returns the names that could not be moved.
    static func trash(_ files: [URL], remember: Bool = true) -> [String] {
        var failed: [String] = []
        var map = kept
        for file in files {
            let size = InputScanner.size(file)
            var resulting: NSURL?
            do {
                try FileManager.default.trashItem(at: file, resultingItemURL: &resulting)
                if remember, let resulting = resulting as URL? { map[file.path] = [resulting.path, String(size)] }
                else { map[file.path] = nil }
            } catch { failed.append(file.lastPathComponent) }
        }
        // Files no longer in the Trash (emptied, put back by hand) are forgotten.
        kept = map.filter { FileManager.default.fileExists(atPath: $0.value[0]) }
        return failed
    }

    /// What reading a genome needs beside it: its .fai (and a bgzip .gzi). An aligner's index only for a build with it.
    static let readParts = [".fai", ".gzi"]
    static func indexParts(_ engine: AlignerEngine) -> [String] {
        switch engine {
        case .minibwa: [".mbw", ".l2b"]
        case .bwaMem: BWAMem4.indexSuffixes + [".bwa4tsa16"]
        }
    }

    /// Puts back what the work needs of this FASTA and nothing more: the FASTA itself when `genome`, and the files named
    /// <fasta><part> for each part (".fai", ".mbw"…). The rest stays in the Trash until something needs it. Returns the
    /// files put back.
    @discardableResult
    static func restore(beside fasta: URL, genome: Bool, parts: [String], sizes: [String: Int64] = [:]) -> [URL] {
        let fm = FileManager.default
        var map = kept
        var restored: [URL] = []
        let wanted = Set((genome ? [fasta.path] : []) + parts.map { fasta.path + $0 })
        // Trashed with no record (from the Finder, or before the records): found in the Trash by its name, and taken only
        // with the size the catalog gives it (25 November 2026: T2T's minibwa index lay in the Trash and was downloaded).
        for trash in trashes(for: fasta) {
            for path in wanted where map[path] == nil {
                let part = path == fasta.path ? "" : String(path.dropFirst(fasta.path.count))
                guard let size = sizes[part] else { continue }
                let there = trash.appending(path: URL(fileURLWithPath: path).lastPathComponent)
                if map[path] == nil, InputScanner.size(there) == size { map[path] = [there.path, String(size)] }
            }
        }
        for (original, value) in map {
            guard wanted.contains(original) else { continue }
            let trashed = URL(fileURLWithPath: value[0])
            let target = URL(fileURLWithPath: original)
            guard fm.fileExists(atPath: trashed.path) else { map[original] = nil; continue }
            guard !fm.fileExists(atPath: original), InputScanner.size(trashed) == Int64(value[1]) ?? -1 else { continue }
            do {
                try fm.moveItem(at: trashed, to: target)
                restored.append(target)
                map[original] = nil
            } catch {
                AppModel.log.error("Could not take \(target.lastPathComponent, privacy: .public) back from the Trash: \(error.localizedDescription, privacy: .public)")
            }
        }
        kept = map
        return restored
    }

    /// Before a run: every genome its tools name that is not in its place but waits in the Trash comes back, with its
    /// indexes, so a run started after the genome was trashed reads it instead of failing ("Failed to open reference file",
    /// M1, 25 November 2026). Returns a line for the run's log per genome taken back.
    static func takeBack(for plan: PipelinePlan) -> [String] {
        // Each genome the tools name, with the parts its tools read: every tool its .fai, minibwa or bwa-mem4 its own index.
        var needs: [String: Set<String>] = [:]
        for step in plan.steps {
            guard case .chains(let chains, _) = step.work else { continue }
            for command in chains.flatMap(\.commands) {
                let tool = command.executable.lastPathComponent
                let index = tool == "minibwa" ? indexParts(.minibwa) : tool == BWAMem4.toolName ? indexParts(.bwaMem) : []
                for argument in command.arguments where argument.hasPrefix("/")
                    && FolderInspector.referenceExtensions.contains(where: { argument.lowercased().hasSuffix("." + $0) }) {
                    needs[argument, default: []].formUnion(readParts + index)
                }
            }
        }
        var notes: [String] = []
        for (path, parts) in needs.sorted(by: { $0.key < $1.key }) {
            let fasta = URL(fileURLWithPath: path)
            let missing = !FileManager.default.fileExists(atPath: fasta.path)
            guard !missing || holdsGenome(fasta) else { continue }
            let back = restore(beside: fasta, genome: missing, parts: parts.sorted())
            guard !back.isEmpty else { continue }
            let names = back.map(\.lastPathComponent).formatted(.list(type: .and))
            // Its MD5 kept from before must still be the file's (the Trash keeps the date and size it is kept by).
            notes.append("Taken back from the Trash for this run: \(names)"
                         + (missing ? (FastaMD5.known(fasta).map { " (MD5 \($0), as kept)" } ?? "") : "") + ".")
        }
        return notes
    }

    /// Whether the FASTA itself waits in the Trash, put there from Settings › Genomes.
    static func holdsGenome(_ fasta: URL, size: Int64? = nil) -> Bool {
        if let value = kept[fasta.path] { return FileManager.default.fileExists(atPath: value[0]) }
        guard let size else { return false }
        return trashes(for: fasta).contains { InputScanner.size($0.appending(path: fasta.lastPathComponent)) == size }
    }

    /// The Trash of the disk the FASTA is on first (an external disk keeps its own, /Volumes/<disk>/.Trashes/<uid>: a
    /// genome trashed on the 2TB disk was looked for only in ~/.Trash and downloaded again, M1, 25 November 2026), then
    /// the home folder's.
    static func trashes(for fasta: URL) -> [URL] {
        let fm = FileManager.default
        let folder = fasta.deletingLastPathComponent()
        var found: [URL] = []
        if let own = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: false) { found.append(own) }
        let volume = (try? folder.resourceValues(forKeys: [.volumeURLKey]))?.volume
        if let volume, volume.path != "/" {
            let byUID = volume.appending(path: ".Trashes/\(getuid())")
            if !found.contains(where: { $0.standardizedFileURL == byUID.standardizedFileURL }) { found.append(byUID) }
        }
        if let home = try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
           !found.contains(where: { $0.standardizedFileURL == home.standardizedFileURL }) { found.append(home) }
        return found
    }
}
