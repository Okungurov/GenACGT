import CryptoKit
import Foundation

/// A copy of GenACGT not installed by Homebrew (the release's zip, put in Applications by hand) updates itself
/// (16 December 2026, the person's wish: a person presses Update and it updates itself): the release's
/// GenACGT-<version>.zip is downloaded from GitHub beside the app, checked by GenACGT's own signature of it
/// (`UpdateSignature`) and the SHA-256 GitHub gives for it, unpacked, and the new app checked (its bundle ID, its version,
/// its code signature); once GenACGT has quit, a small shell puts it in
/// place of the old one (moved aside first, and back if the new one can't go in) and opens it. The rules here; the
/// download and the processes in the app (`AppUpdater`).
public struct ZipUpdate: Equatable, Sendable {
    /// The running app.
    public let app: URL
    /// A hidden folder beside it, on its disk, so the new app goes in by a rename: .GenACGT-update.
    public let staging: URL

    public init(app: URL) {
        self.app = app
        staging = app.deletingLastPathComponent().appending(path: ".GenACGT-update", directoryHint: .isDirectory)
    }

    /// Where the zip is downloaded, the new app unpacked, and the old one moved aside.
    public var zip: URL { staging.appending(path: "GenACGT.zip") }
    public var unpacked: URL { staging.appending(path: "unpacked", directoryHint: .isDirectory) }
    public var newApp: URL { unpacked.appending(path: app.lastPathComponent, directoryHint: .isDirectory) }
    public var oldApp: URL { staging.appending(path: "old-" + app.lastPathComponent, directoryHint: .isDirectory) }

    /// nil when this copy can't update itself so: Homebrew installed it (Homebrew updates it), macOS runs it from a
    /// translocated copy (a quarantined app opened where it was downloaded: its path is a read-only image), it is no .app,
    /// or its folder can't be written (an app in /Applications on an account that is no admin).
    public static func detect(bundle: URL = Bundle.main.bundleURL, fileManager: FileManager = .default) -> ZipUpdate? {
        let resolved = bundle.resolvingSymlinksInPath()
        let path = resolved.path
        guard resolved.pathExtension == "app",
              !path.contains("/AppTranslocation/"),
              !path.contains("/Cellar/\(AppUpdate.brewName)/"),
              !path.contains("/Caskroom/"),
              fileManager.isWritableFile(atPath: resolved.deletingLastPathComponent().path) else { return nil }
        return ZipUpdate(app: resolved)
    }

    /// Only GitHub's own download of the repository's release is fetched; an address on this Mac only while the update
    /// path is tried with nothing published (`AppUpdate.localTestURL`).
    public static func isAllowed(_ url: URL, repository: String?, testing: Bool) -> Bool {
        if testing, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           ["127.0.0.1", "localhost", "::1"].contains(url.host()?.lowercased() ?? "") { return true }
        guard let repository, url.scheme?.lowercased() == "https", url.host()?.lowercased() == "github.com" else { return false }
        return url.path.lowercased().hasPrefix("/\(repository.lowercased())/releases/download/")
    }

    /// The file's SHA-256 as hex, read in 8 MB pieces.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 8 << 20), !data.isEmpty { hasher.update(data: data) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What is wrong with the unpacked app, nil when it is the release this copy asked for: the same bundle ID, the
    /// release's version.
    public static func problem(newApp: URL, bundleID: String?, version: AppVersion?) -> String? {
        guard let info = NSDictionary(contentsOf: newApp.appending(path: "Contents/Info.plist")) as? [String: Any] else {
            return "the downloaded zip holds no \(newApp.lastPathComponent)"
        }
        let id = info["CFBundleIdentifier"] as? String
        guard let bundleID, id == bundleID else { return "the downloaded app is not GenACGT (\(id ?? "no bundle ID"))" }
        let got = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        guard let version, got == version else { return "the downloaded app is version \(got?.description ?? "?"), not \(version?.description ?? "?")" }
        return nil
    }

    /// The shell's script, run with the process ID and the paths as arguments ($1 pid, $2 app, $3 new app, $4 old app,
    /// $5 staging): waits for GenACGT to end, moves the old app aside, puts the new one in its place (the old one back if
    /// that fails), removes what is left, and opens the app. Never the Trash (a cleaner that watches it would list the
    /// old bundle as GenACGT's leftovers).
    public static let swapScript = """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.3; done
        if /bin/mv "$2" "$4"; then
          if /bin/mv "$3" "$2"; then /bin/rm -rf "$5"; else /bin/mv "$4" "$2"; fi
        fi
        /usr/bin/open "$2"
        """

    public var swapArguments: [String] { [app.path, newApp.path, oldApp.path, staging.path] }
}
