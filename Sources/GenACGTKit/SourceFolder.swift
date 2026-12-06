import Foundation

/// The Source a folder chosen in Open Kit means (30 November 2026: a person chose the folder above a kit's folder, Kit, and
/// GenACGT made its Results in that folder's root with the root's name, although the kit's files were in one subfolder, PersonU).
public enum SourceFolder {
    /// The folder a choice means. A folder that holds no reads itself, with one subfolder that holds a kit (its reads, or its
    /// GenACGT-… result folders), is that subfolder: the person chose the folder above it. A folder with reads of its own, or
    /// with several kits' folders, stays as chosen: GenACGT never guesses between kits.
    public static func narrowed(_ chosen: URL, fileManager: FileManager = .default) -> URL {
        let entries = (try? fileManager.contentsOfDirectory(at: chosen, includingPropertiesForKeys: [.isDirectoryKey],
                                                            options: [.skipsHiddenFiles])) ?? []
        let folders = entries.filter { isDirectory($0) && !isNotKitFolder($0.lastPathComponent) }
        let files = entries.filter { !isDirectory($0) }
        // Reads lying directly in the chosen folder: it is the kit's own folder.
        if !InputScanner.classify(files).isEmpty { return chosen }
        let kits = folders.filter { holdsKit($0, fileManager: fileManager) }
        guard kits.count == 1, let kit = kits.first else { return chosen }
        return kit
    }

    /// A folder that is never a kit's folder: GenACGT's own results and work folders.
    private static func isNotKitFolder(_ name: String) -> Bool {
        InputScanner.isResultsFolderName(name) || InputScanner.isWorkFolderName(name)
    }

    /// Reads inside the folder, or one of its GenACGT-… result folders beside them.
    private static func holdsKit(_ folder: URL, fileManager: FileManager) -> Bool {
        if !InputScanner.scan(folder, fileManager: fileManager).isEmpty { return true }
        let children = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                             options: [.skipsHiddenFiles])) ?? []
        return children.contains { isDirectory($0) && InputScanner.isResultsFolderName($0.lastPathComponent) }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
