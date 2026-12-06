import Foundation

/// Everything GenACGT leaves on a Mac outside the kits' own folders, so Uninstall and Clear Cache miss nothing:
/// the support folder (the kits database, downloaded trees and health data, GenACGT's Python), caches, settings, saved
/// window state, network storage, crash reports, and work left in the temporary folders. Paths come from `home` and
/// the two per-user system folders, so a test lays the same tree out under /tmp and checks what goes and what stays.
public struct AppFootprint: Sendable {
    public var home: URL
    public var bundleID: String
    /// Application Support/GenACGT (a test store has its own).
    public var support: URL
    /// The kits database with its WAL files, and the build times this Mac learned: what "keep the kits" keeps.
    public var database: [URL]
    /// The per-user temporary and cache folders (/var/folders/…/T and …/C).
    public var temp: URL
    public var systemCache: URL
    /// The process's name when run without its bundle (a bare binary writes GenACGT.plist, Caches/GenACGT).
    public var name = "GenACGT"

    public init(home: URL, bundleID: String, support: URL, database: [URL], temp: URL, systemCache: URL) {
        self.home = home; self.bundleID = bundleID; self.support = support; self.database = database
        self.temp = temp; self.systemCache = systemCache
    }

    private var library: URL { home.appending(path: "Library", directoryHint: .isDirectory) }

    /// The names whose places are the app's.
    private var identities: [String] { [bundleID, name] }
    private var names: [String] { [name] }
    private func existing(_ urls: [URL]) -> [URL] { urls.filter { FileManager.default.fileExists(atPath: $0.path) } }
    private func children(_ folder: URL, where keep: (String) -> Bool) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { keep($0.lastPathComponent) }
    }

    /// What can always be made again and holds nothing of the person's: caches (lab files' indexes among them), network
    /// storage, and work left in the temporary folders. Clear Cache removes these; nothing else.
    public var caches: [URL] {
        var urls: [URL] = []
        for id in identities {
            urls += [library.appending(path: "Caches/\(id)"), library.appending(path: "HTTPStorages/\(id)"),
                     library.appending(path: "HTTPStorages/\(id).binarycookies"), library.appending(path: "Cookies/\(id).binarycookies"),
                     library.appending(path: "WebKit/\(id)"), systemCache.appending(path: id)]
        }
        // GenACGT-Temp (the default Temp), genacgt-<run> work, and helpers a crash left.
        urls += children(temp) { $0.hasPrefix("genacgt-") || $0.hasPrefix("GenACGT") }
        urls += [pythonBytecode]
        return existing(urls)
    }

    /// Where macOS's python3 keeps the compiled modules of GenACGT's Python (Cyrius): a copy of the support folder's
    /// whole path under Caches/com.apple.python.
    public var pythonBytecode: URL {
        library.appending(path: "Caches/com.apple.python", directoryHint: .isDirectory).appending(path: String(support.path.drop { $0 == "/" }), directoryHint: .isDirectory)
    }

    /// What quitting can write again after Uninstall removed it (AppKit saves window frames and state, the network
    /// stack its caches, on the way out), listed whether there now or not: `UninstallSweeper` removes these once the
    /// app has quit. The support folder is among them only when the kits go too.
    public func afterQuit(keepDatabase: Bool) -> [URL] {
        var urls: [URL] = []
        for id in identities {
            urls += [library.appending(path: "Preferences/\(id).plist"), library.appending(path: "Saved Application State/\(id).savedState"),
                     library.appending(path: "Caches/\(id)"), library.appending(path: "HTTPStorages/\(id)"),
                     library.appending(path: "HTTPStorages/\(id).binarycookies"), library.appending(path: "Cookies/\(id).binarycookies"),
                     library.appending(path: "WebKit/\(id)"), systemCache.appending(path: id)]
        }
        if !keepDatabase { urls.append(support) }
        // Work folders in the user's temporary folder (GenACGT-Temp is made again while the app runs).
        urls += children(temp) { $0.hasPrefix("genacgt-") || $0.hasPrefix("GenACGT") }
        return urls.filter(isOwn)
    }

    /// Whether a path is one of GenACGT's own places: inside the home Library or the per-user cache folder, and named
    /// by the bundle ID or the app's name. The sweeper removes nothing else, whatever it is handed.
    public func isOwn(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path, last = url.lastPathComponent
        let roots = [library.standardizedFileURL.path, systemCache.standardizedFileURL.path].map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let tempRoot = temp.standardizedFileURL.path.hasSuffix("/") ? temp.standardizedFileURL.path : temp.standardizedFileURL.path + "/"
        guard !path.contains("/../") else { return false }
        // The temporary folder: only the work folders GenACGT names itself.
        if path.hasPrefix(tempRoot), path.count > tempRoot.count {
            return last.hasPrefix("genacgt-") || last.hasPrefix("GenACGT")
        }
        guard roots.contains(where: { path.hasPrefix($0) && path.count > $0.count }) else { return false }
        return identities.contains { last == $0 || last.hasPrefix($0 + ".") }
    }

    /// Settings, saved window state, and crash reports.
    public var settings: [URL] {
        var urls: [URL] = []
        for id in identities {
            urls += [library.appending(path: "Preferences/\(id).plist"), library.appending(path: "Saved Application State/\(id).savedState")]
        }
        urls += children(library.appending(path: "Application Support/CrashReporter")) { file in names.contains { file.hasPrefix($0 + "_") } }
        urls += children(library.appending(path: "Logs/DiagnosticReports")) { file in names.contains { file.hasPrefix($0 + "-") || file.hasPrefix($0 + "_") } }
        return existing(urls)
    }

    /// The support folder's contents: all of it, or all but the kits database.
    public func data(keepDatabase: Bool) -> [URL] {
        let kept = Set(database.map { $0.standardizedFileURL.path })
        // The Reference folder is not in this list: its FASTAs and indexes go or stay by the Keep switches (`Housekeeping`),
        // and the folder itself goes only once it is empty. Removing the support folder whole took the kept ones with it.
        // A child holding a kept file stays whole: the database lies in Kits/ (GenACGTAllkitsinfo.sqlite and its WAL files), and
        // an Uninstall told to keep it removed that folder, database and all, keeping only speedbook.json (the M1, 26 November 2026).
        let items = children(support) { $0 != "Reference" }.filter { child in
            let path = child.standardizedFileURL.path
            return !keepDatabase || !(kept.contains(path) || kept.contains { $0.hasPrefix(path + "/") })
        }
        // A kits database in a folder the person chose (Settings › Folders › Database) lies outside the support folder: it
        // goes with the kits, and its folder when GenACGT made it (BaseGenACGT) and nothing else is in it.
        let outside = keepDatabase ? [] : existing(database).filter { !$0.standardizedFileURL.path.hasPrefix(support.standardizedFileURL.path + "/") }
        // The support folder itself goes too, unless the Reference folder still holds files (they are decided above).
        let referenceHeld = children(support.appending(path: "Reference", directoryHint: .isDirectory)) { $0 != ".DS_Store" }.isEmpty == false
        return keepDatabase ? items : items + outside + (referenceHeld ? [] : existing([support]))
    }

    /// Everything Uninstall removes besides the app, the references, and the kits' files.
    public func everything(keepDatabase: Bool) -> [URL] {
        data(keepDatabase: keepDatabase) + caches + settings + existing([home.appending(path: "GenACGT Tools")])
    }

    /// What is still there after an uninstall that should have removed it: empty when nothing was left.
    public func leftovers(keepDatabase: Bool) -> [URL] { existing(everything(keepDatabase: keepDatabase)) }
}
