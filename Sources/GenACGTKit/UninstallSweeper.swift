import Foundation

/// The last step of Uninstall, run after the app has quit. What the app removes while it runs, quitting can write
/// again: AppKit saves window frames into the settings and the window state on the way out, and the settings service
/// writes back the copy it holds. So a small shell script waits for the app's process to end, has the system forget
/// the settings and the privacy permissions, and removes the places `AppFootprint.afterQuit` lists.
public enum UninstallSweeper {
    /// $1: the app's process; then the settings domains; "--"; then the paths. Waits 30 s for the app to quit, then ends it
    /// (it could write its settings again after the sweep), and sweeps only once it is gone.
    public static let script = """
    pid="$1"; shift
    n=0; while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 150 ]; do sleep 0.2; n=$((n+1)); done
    if kill -0 "$pid" 2>/dev/null; then
      kill -9 "$pid" 2>/dev/null
      n=0; while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n+1)); done
    fi
    kill -0 "$pid" 2>/dev/null && exit 1
    sleep 1
    ids=""
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do
      ids="$ids $1"
      /usr/bin/defaults delete "$1" >/dev/null 2>&1
      /usr/bin/tccutil reset All "$1" >/dev/null 2>&1
      shift
    done
    [ $# -gt 0 ] && shift
    for p in "$@"; do /bin/rm -rf -- "$p"; done
    # The app itself: removed here, not moved to the Trash (a cleaner watching the Trash would open at once); the Trash
    # only when it cannot be removed (an app in /Applications that this user may not delete from).
    if [ -n "$GENACGT_APP" ]; then
      /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$GENACGT_APP" >/dev/null 2>&1
      /bin/rm -rf -- "$GENACGT_APP" 2>/dev/null || /bin/mv "$GENACGT_APP" "$HOME/.Trash/" 2>/dev/null
      # Homebrew's formula puts the app in its Cellar and the person links it into Applications: the link goes once
      # it points at nothing (only a link, and only a dangling one).
      for l in "${GENACGT_LINK:-}" "$HOME/Applications/$(/usr/bin/basename "$GENACGT_APP")" "/Applications/$(/usr/bin/basename "$GENACGT_APP")"; do
        [ -L "$l" ] && [ ! -e "$l" ] && /bin/rm -f -- "$l"
      done
    fi
    # A copy Homebrew installed: Homebrew keeps a record of its own (the formula's keg in the Cellar and its opt link, or the
    # cask's folder in the Caskroom), so `brew list` would go on naming GenACGT and `brew reinstall` would bring it back.
    # `brew uninstall` takes that record away (never --zap: what GenACGT kept is the person's to keep). It gets a minute; if
    # brew is missing, locked, or fails, everything above is done all the same and the sheet's words say what is left.
    if [ -n "${GENACGT_BREW:-}" ] && [ -x "$GENACGT_BREW" ]; then
      HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_COLOR=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
        "$GENACGT_BREW" uninstall "--${GENACGT_BREW_KIND:-formula}" --force "${GENACGT_BREW_NAME:-genacgt}" >/dev/null 2>&1 &
      bp=$!
      n=0; while kill -0 "$bp" 2>/dev/null && [ "$n" -lt 300 ]; do sleep 0.2; n=$((n+1)); done
      kill -0 "$bp" 2>/dev/null && kill "$bp" 2>/dev/null
    fi
    # Every other copy Launch Services still lists by these identifiers (an older build, one on another disk): its record
    # only, no file is touched.
    lsreg=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    if [ -n "$ids" ]; then "$lsreg" -dump 2>/dev/null | /usr/bin/awk -v ids="$ids" '
      BEGIN { n = split(ids, list, " "); for (i = 1; i <= n; i++) want[list[i]] = 1 }
      /^-+$/ { path = "" }
      /^path:/ { sub(/^path: */, ""); sub(/ [(]0x[0-9a-f]+[)]$/, ""); path = $0 }
      /^identifier:/ { if (path != "" && ($2 in want)) print path }' | sort -u | while IFS= read -r p; do
        "$lsreg" -u "$p" >/dev/null 2>&1
      done
    fi
    exit 0
    """

    /// The process that sweeps: `domains` are forgotten by the settings service and the privacy database (none in a
    /// test), `paths` removed. Only paths the footprint calls its own are passed on.
    public static func process(appPID: Int32, domains: [String], paths: [URL], footprint: AppFootprint, bundle: URL? = nil,
                               homebrew: HomebrewInstall? = nil) -> Process {
        let process = Process()
        var environment = ProcessInfo.processInfo.environment
        // A copy Homebrew installed: its own record goes last, by `brew uninstall` (17 December 2026, the person's test on an M1:
        // Uninstall left the formula in `brew list`).
        if let homebrew {
            environment["GENACGT_BREW"] = homebrew.brew.path
            environment["GENACGT_BREW_KIND"] = homebrew.kind == .formula ? "formula" : "cask"
            environment["GENACGT_BREW_NAME"] = AppUpdate.brewName
            process.environment = environment
        }
        // Only an app bundle named for GenACGT (or the earlier name) is ever removed this way.
        if let bundle, bundle.pathExtension == "app", bundle.lastPathComponent.hasPrefix("GenACGT") {
            // The app itself, not a link to it in Applications (the formula's app lies in Homebrew's Cellar).
            let app = bundle.resolvingSymlinksInPath().standardizedFileURL
            environment["GENACGT_APP"] = app.path
            // The link it was opened through, if any.
            if app.path != bundle.standardizedFileURL.path { environment["GENACGT_LINK"] = bundle.standardizedFileURL.path }
            process.environment = environment
        }
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "genacgt-uninstall", String(appPID)] + domains + ["--"] + paths.filter(footprint.isOwn).map(\.path)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }
}

/// Folders a removal left empty.
public enum EmptyFolders {
    /// Removes `folder` when it holds nothing (a .DS_Store does not count), then its parent, and so on up to, and not
    /// including, `stop`. Returns the folders removed. A folder that holds anything stays, and so does all above it.
    @discardableResult
    public static func prune(from folder: URL, upTo stop: URL) -> [URL] {
        let fm = FileManager.default
        let stopPath = stop.standardizedFileURL.path
        var removed: [URL] = []
        var current = folder.standardizedFileURL
        while current.path.hasPrefix(stopPath + "/"), current.path != stopPath {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: current.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  let held = try? fm.contentsOfDirectory(atPath: current.path), held.allSatisfy({ $0 == ".DS_Store" }) else { break }
            guard (try? fm.removeItem(at: current)) != nil else { break }
            removed.append(current)
            current = current.deletingLastPathComponent()
        }
        return removed
    }
}
