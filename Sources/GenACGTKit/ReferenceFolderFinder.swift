import Foundation

/// The Reference folder GenACGT used before, found again when none is chosen (a first launch, or after an Uninstall that
/// kept the genomes: on the M1 on 26 November 2026 the first kit opened started downloading a genome that sat in
/// /Volumes/Data/GenACGT/Reference). The genomes are found by their catalog names (Spotlight, in the app), checked by size;
/// only a folder that is GenACGT's (a GenACGT folder on its path, or a minibwa index beside a genome) is taken,
/// so another program's folder (WGS Extract's hs37d5) never becomes the place GenACGT downloads into.
public enum ReferenceFolderFinder {
    /// The folder holding the most genomes `isGenome` accepts, among those marked as GenACGT's; nil when none is.
    /// Copies in a Trash, in a cache, or in an unpacking left unfinished are no Reference folder.
    public static func pick(_ files: [URL], isGenome: (URL) -> Bool, hasIndex: (URL) -> Bool) -> URL? {
        var counts: [URL: Int] = [:]
        var marked: Set<URL> = []
        for file in files {
            let path = file.standardizedFileURL.path
            guard !path.contains("/.Trash"), !path.contains("/Library/Caches/"), !path.contains("/.genacgt-"),
                  isGenome(file) else { continue }
            let folder = file.deletingLastPathComponent().standardizedFileURL
            counts[folder, default: 0] += 1
            let components = folder.pathComponents
            if components.contains("GenACGT") || hasIndex(file) { marked.insert(folder) }
        }
        return counts.filter { marked.contains($0.key) }
            .max { a, b in a.value != b.value ? a.value < b.value : a.key.path.count > b.key.path.count }?.key
    }
}
