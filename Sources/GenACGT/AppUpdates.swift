import AppKit
import GenACGTKit
import SwiftUI

/// Whether a newer GenACGT is out (Kit `AppUpdate`): 30 s after launch, when a week (a day for a beta) has passed since the last check, GenACGT asks
/// GitHub for its newest release, one request with nothing of the Mac or the kits in it, and says so in the bottom bar.
/// GenACGT › Check for Updates… asks at once. A copy Homebrew installed updates itself through Homebrew (9 December
/// 2026, the person's wish; Kit `HomebrewInstall`): Update Now runs `brew upgrade --formula okungurov/genacgt/genacgt` (`--cask` for the cask) and restarts, and with
/// updates.install on (the default) it does so by itself while nothing runs, restarting only while GenACGT is not the
/// app in front (else the bar says Restart). A copy from the zip updates itself the same way from the release's zip on
/// GitHub (16 December 2026, the person's wish; Kit `ZipUpdate`): downloaded beside the app, checked by GenACGT's own
/// signature of it (Kit `UpdateSignature`, 23 December 2026), GitHub's SHA-256, its bundle ID, version and code signature,
/// and put in place of the old copy once GenACGT has quit. The formula's copy
/// links itself into /Applications (~/Applications when it can't write there). Off in Settings › General (updates.check). A build whose Info.plist names no
/// repository (GenACGTRepository) asks nothing.
@Observable
final class AppUpdater {
    static let enabledKey = "updates.check"
    static let lastCheckKey = "updates.lastCheck"
    /// The release whose offer the person put away: the bar says nothing more until a newer one.
    static let dismissedKey = "updates.dismissed"
    /// Another repository than Info.plist's (a test of the check before the public one exists).
    static let repositoryKey = "updates.repository"
    /// The answer served on this Mac in place of GitHub's (`AppUpdate.localTestURL`): the update path tried with nothing published.
    static let testURLKey = "updates.url"
    /// Install a new version by itself through Homebrew while nothing runs (on unless turned off).
    static let installKey = "updates.install"
    static var installsByItself: Bool { UserDefaults.standard.object(forKey: installKey) as? Bool ?? true }
    /// How Homebrew installed this copy; nil for the zip's copy or a build of one's own.
    static let homebrew = HomebrewInstall.detect()
    /// A copy not Homebrew's that can put a new version in its own place (not translocated, its folder writable).
    static let zipUpdate: ZipUpdate? = homebrew == nil ? ZipUpdate.detect() : nil
    /// This copy installs new versions itself, through Homebrew or from the release's zip.
    static var installsItself: Bool { homebrew != nil || zipUpdate != nil }

    /// Whether Update Now can install this release here: Homebrew's copy always; the zip's when the release has its zip,
    /// with GitHub's SHA-256, at GitHub's own address.
    static func canInstall(_ release: AppRelease) -> Bool {
        if homebrew != nil { return true }
        guard zipUpdate != nil, let zip = release.appZip else { return false }
        return isAllowed(zip.url)
    }

    /// A file of the release at the repository's own address on GitHub (or on this Mac, in the local test).
    private static func isAllowed(_ url: URL) -> Bool {
        ZipUpdate.isAllowed(url, repository: repository, testing: AppUpdate.localTestURL(UserDefaults.standard.string(forKey: testURLKey)) != nil)
    }

    /// Where the check asks: the local test's address, else the repository's latest release on GitHub.
    static var releaseURL: URL? {
        AppUpdate.localTestURL(UserDefaults.standard.string(forKey: testURLKey))
            ?? repository.flatMap(AppUpdate.latestReleaseURL(repository:))
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        /// brew upgrade is running, or the release's zip is being downloaded and checked.
        case installing(AppRelease)
        /// Installed: GenACGT restarts into it (now, or when the person is not working in it).
        case installed(AppRelease)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: AppUpdater.lastCheckKey) as? Date
    private var dismissed = UserDefaults.standard.string(forKey: AppUpdater.dismissedKey)
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The zip's copy: the new app is unpacked and checked beside this one, to go in its place at the restart.
    @ObservationIgnored private var staged: ZipUpdate?

    static var currentText: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    /// The version as people read it: "26.1 beta" while Info.plist's GenACGTStage says so (the number alone is compared).
    static var shownText: String {
        let stage = (Bundle.main.object(forInfoDictionaryKey: "GenACGTStage") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return stage.isEmpty ? currentText : currentText + " " + stage
    }
    static var buildText: String? { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String }
    static var current: AppVersion? { AppVersion(currentText) }

    static var repository: String? {
        AppUpdate.repository(UserDefaults.standard.string(forKey: repositoryKey))
            ?? AppUpdate.repository(Bundle.main.object(forInfoDictionaryKey: "GenACGTRepository") as? String)
    }

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// A newer release the person has not put away: what the bottom bar shows.
    var offer: AppRelease? {
        switch state {
        case .available(let release) where dismissed != release.tag: return release
        case .installing(let release), .installed(let release): return release
        default: return nil
        }
    }

    /// A beta (Info.plist's GenACGTStage "beta") asks GitHub every day, a release every week.
    static var isBeta: Bool {
        ((Bundle.main.object(forInfoDictionaryKey: "GenACGTStage") as? String) ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "beta"
    }

    /// Whether GenACGT may install and restart now: no run, nothing in Active (set by `start`).
    @ObservationIgnored private var isQuiet: () -> Bool = { false }

    /// Once, from the main window: never in a test store, never when this build names no repository.
    func start(isQuiet: @escaping () -> Bool) {
        guard !Store.isOverridden, loop == nil else { return }
        self.isQuiet = isQuiet
        Self.linkIntoApplications()
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled {
                guard let self else { return }
                if Self.isEnabled, Self.releaseURL != nil, AppUpdate.isDue(lastCheck: lastCheck, beta: Self.isBeta) { await check() }
                await installByItself()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// The new version through Homebrew while nothing runs, then a restart while the person is not in GenACGT.
    private func installByItself() async {
        guard Self.installsByItself, Self.installsItself, isQuiet() else { return }
        switch state {
        case .available(let release) where dismissed != release.tag && Self.canInstall(release): await install(release, announce: false)
        case .installed where !NSApp.isActive: restart()
        default: break
        }
    }

    /// Update Now: `brew upgrade` of the formula or cask by its whole name, or the release's zip downloaded and checked
    /// beside this copy; then GenACGT restarts into the new version when nothing runs.
    func install(_ release: AppRelease, announce: Bool) async {
        guard Self.canInstall(release) else { return }
        if case .installing = state { return }
        guard isQuiet() else {
            if announce { Self.say("GenACGT updates when nothing runs", "A run or a reading is going on. Update Now again once it ends, or leave it: GenACGT updates by itself then.") }
            return
        }
        state = .installing(release)
        let result: String?
        var untrusted = false
        if let homebrew = Self.homebrew {
            result = await Task.detached { Self.runBrew(homebrew) }.value
        } else if let zipUpdate = Self.zipUpdate, let asset = release.appZip {
            let failure = await Self.prepare(zipUpdate, release: release, asset: asset)
            result = failure?.text
            untrusted = failure?.isUntrusted ?? false
            if failure == nil { staged = zipUpdate }
        } else {
            result = "this copy can't install it"
        }
        if let failure = result {
            state = .failed(failure)
            AppModel.log.error("update: \(failure, privacy: .public)")
            if announce {
                if Self.homebrew != nil {
                    Self.say("Homebrew could not update GenACGT", failure + "\n\nIn Terminal: \(AppUpdate.brewCommand() ?? AppUpdate.formulaCommand)")
                } else if untrusted {
                    // Never the release's page here: what is there may not be GenACGT.
                    Self.say("GenACGT did not install version \(release.tag)", failure + "\n\nThis copy stays as it is. Don’t install that version by hand either, until GenACGT’s page explains it.")
                } else {
                    Self.say("GenACGT could not update itself", failure + "\n\nThe release’s page has it: \(release.page.absoluteString)")
                }
            }
            return
        }
        state = .installed(release)
        if announce || !NSApp.isActive, isQuiet() { restart() }
    }

    /// The release's zip into the staging folder beside this copy: GenACGT's own signature read and checked first (it
    /// vouches for this version with this SHA-256), then the zip downloaded, held to that SHA-256, unpacked with ditto, and
    /// the new app checked (bundle ID, version, code signature) and freed of a quarantine mark; nil, or what went wrong
    /// (the staging folder then goes).
    nonisolated private static func prepare(_ update: ZipUpdate, release: AppRelease, asset: AppRelease.Asset) async -> ZipFailure? {
        let fm = FileManager.default
        try? fm.removeItem(at: update.staging)
        do {
            try await checkSignature(of: release, asset: asset)
            try fm.createDirectory(at: update.staging, withIntermediateDirectories: true)
            var request = URLRequest(url: asset.url, timeoutInterval: 60)
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            request.setValue("GenACGT/\(current)", forHTTPHeaderField: "User-Agent")
            let (file, response) = try await URLSession.shared.download(for: request)
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw ZipFailure("the download answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            }
            try fm.moveItem(at: file, to: update.zip)
            guard try ZipUpdate.sha256(of: update.zip) == asset.sha256 else { throw ZipFailure("the download's SHA-256 is not the release's") }
            guard run("/usr/bin/ditto", ["-x", "-k", update.zip.path, update.unpacked.path]).status == 0 else {
                throw ZipFailure("the zip could not be unpacked")
            }
            if let problem = ZipUpdate.problem(newApp: update.newApp, bundleID: Bundle.main.bundleIdentifier, version: release.version) {
                throw ZipFailure(problem)
            }
            let signature = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", update.newApp.path])
            guard signature.status == 0 else { throw ZipFailure("the downloaded app's signature does not verify: \(signature.output)") }
            _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", update.newApp.path])
            try? fm.removeItem(at: update.zip)
            return nil
        } catch {
            try? fm.removeItem(at: update.staging)
            return error as? ZipFailure ?? ZipFailure(error.localizedDescription)
        }
    }

    /// Throws unless the release carries a signature by GenACGT's key for this version and this zip's SHA-256.
    nonisolated private static func checkSignature(of release: AppRelease, asset: AppRelease.Asset) async throws {
        guard let signature = release.appZipSignature, let sha256 = asset.sha256 else {
            throw ZipFailure("The release has no signature by GenACGT’s author, so nothing shows that it comes from them.", isUntrusted: true)
        }
        guard await isAllowed(signature.url), (signature.size ?? 0) <= UpdateSignature.longest else {
            throw ZipFailure("The release’s signature is not where or what it should be.", isUntrusted: true)
        }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: signature.url, timeoutInterval: 30))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ZipFailure("the signature's download answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard UpdateSignature.verifies(String(decoding: data, as: UTF8.self), version: release.tag, sha256: sha256) else {
            throw ZipFailure("The release’s signature is not GenACGT’s author’s, or is for another file.", isUntrusted: true)
        }
    }

    /// `isUntrusted`: the release is not shown to be GenACGT's own, so the person is not sent to its page.
    private struct ZipFailure: Error {
        let text: String
        let isUntrusted: Bool
        nonisolated init(_ text: String, isUntrusted: Bool = false) { self.text = text; self.isUntrusted = isUntrusted }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output.split(separator: "\n").suffix(3).joined(separator: "\n"))
    }

    /// brew upgrade with Homebrew's cleanup held back (the running version's folder stays); nil, or the failure's last lines.
    nonisolated private static func runBrew(_ homebrew: HomebrewInstall) -> String? {
        let process = Process()
        process.executableURL = homebrew.brew
        process.arguments = homebrew.upgradeArguments
        process.environment = ProcessInfo.processInfo.environment.merging(HomebrewInstall.environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return error.localizedDescription }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        return output.split(separator: "\n").suffix(6).joined(separator: "\n")
    }

    /// Quit, and open the new version once this process has ended (Homebrew's opt link for the formula); the zip's new
    /// app goes in place of this one first (`ZipUpdate.swapScript`).
    func restart() {
        let app = Self.homebrew?.optApp ?? Bundle.main.bundleURL
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        if let staged {
            waiter.arguments = ["-c", ZipUpdate.swapScript, "genacgt-update", pid] + staged.swapArguments
        } else {
            waiter.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.3; done; /usr/bin/open \"$2\"",
                                "genacgt-restart", pid, app.path]
        }
        waiter.standardInput = FileHandle.nullDevice
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        guard (try? waiter.run()) != nil else { return }
        NSApp.terminate(nil)
    }

    /// The formula's copy in /Applications (an admin writes it with no password; else ~/Applications), as a link through
    /// opt, so Finder's Applications, Launchpad, and Spotlight have it with no second command; a real app or a link of
    /// the person's own there is left alone.
    static func linkIntoApplications() {
        guard let target = homebrew?.optApp else { return }
        let fm = FileManager.default
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let folder = fm.isWritableFile(atPath: system.path) ? system
            : fm.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory)
        let link = folder.appending(path: "GenACGT.app")
        switch HomebrewInstall.linkStep(at: link, target: target) {
        case .none: return
        case .replace: try? fm.removeItem(at: link)
        case .create: try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        do { try fm.createSymbolicLink(at: link, withDestinationURL: target) } catch {
            AppModel.log.error("link into Applications: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Asks GitHub now. The answer stays in `state`; a failure is kept quiet unless asked for (`announce`).
    func check(announce: Bool = false) async {
        guard state != .checking else { return }
        // brew upgrade is running or has put the new version in: GitHub still names it as newer than this process, and
        // `.available` again would let Update Now start a second brew upgrade beside the first.
        switch state {
        case .installing, .installed:
            if announce { announceState() }
            return
        default: break
        }
        guard let url = Self.releaseURL else {
            if announce { Self.say("Updates are not set up in this copy of GenACGT", "It names no place to look for new versions. Get the newest from GenACGT’s page on GitHub.") }
            return
        }
        guard let current = Self.current else { return }
        state = .checking
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("GenACGT/\(Self.currentText)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404: no release published yet.
            if code == 404 { finish(.upToDate); if announce { announceState() }; return }
            guard code == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(AppRelease.self, from: data)
            switch AppUpdate.status(current: current, latest: release) {
            case .available(let newer): finish(.available(newer))
            case .upToDate, .unknown: finish(.upToDate)
            }
        } catch {
            if state == .checking { state = .failed(error.localizedDescription) }
            AppModel.log.error("update check: \(error.localizedDescription, privacy: .public)")
        }
        if announce { announceState() }
    }

    private func finish(_ new: State) {
        // Update Now may have started brew upgrade while GitHub was answering: its `.installing` stays.
        if state == .checking { state = new }
        lastCheck = Date()
        UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
    }

    /// The answer to Check for Updates…, or a click on the bar's offer.
    func announceState() {
        switch state {
        case .available(let release): offerAlert(release)
        case .upToDate:
            Self.say("GenACGT \(Self.shownText) is the newest version", "There is no newer release on GitHub.")
        case .failed(let reason):
            Self.say("GenACGT could not look for a new version", "\(reason)\n\nTry again when the Mac is online.")
        case .installing(let release):
            Self.say("Installing GenACGT \(release.version?.description ?? release.tag)…",
                     (Self.homebrew != nil ? "Homebrew is installing it." : "GenACGT is downloading and checking it.") + " GenACGT restarts into it when nothing runs.")
        case .installed(let release):
            if isQuiet() { restart() } else {
                Self.say("GenACGT \(release.version?.description ?? release.tag) is installed", "It starts once the run or reading going on now ends and GenACGT restarts.")
            }
        case .idle, .checking: break
        }
    }

    private func offerAlert(_ release: AppRelease) {
        let alert = NSAlert()
        alert.messageText = "GenACGT \(release.version?.description ?? release.tag) is out"
        let brew = Self.canInstall(release)
        var text = "You have \(Self.shownText)."
        if let notes = release.notesExcerpt() { text += "\n\n" + notes }
        text += !brew
            ? "\n\nDownload it from the release’s page and put it in place of this copy. Your kits, settings, and downloads stay. macOS may ask again for access to your folders."
            : Self.homebrew != nil
                ? "\n\nUpdate Now has Homebrew install it and restarts GenACGT. Your kits, settings, and downloads stay. macOS may ask again for access to your folders."
                : "\n\nUpdate Now downloads it from GitHub, checks it, puts it in place of this copy, and restarts GenACGT. Your kits, settings, and downloads stay. macOS may ask again for access to your folders."
        alert.informativeText = text
        alert.addButton(withTitle: brew ? "Update Now" : "Open Release Page")
        alert.addButton(withTitle: brew ? "Open Release Page" : "Later")
        if brew { alert.addButton(withTitle: "Later") }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = said("Don’t remind me about this version")
        NSApp.activate()
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on {
            dismissed = release.tag
            UserDefaults.standard.set(release.tag, forKey: Self.dismissedKey)
        }
        switch (answer, brew) {
        case (.alertFirstButtonReturn, true):
            Task { await install(release, announce: true) }
        case (.alertFirstButtonReturn, false), (.alertSecondButtonReturn, true):
            NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    private static func say(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate()
        alert.runModal()
    }
}

/// The bottom bar's offer of a newer GenACGT, only while there is one. Click: what it brings and how to update.
struct UpdateOffer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let release = model.updater.offer {
            let title = switch model.updater.state {
            case .installing: "Installing"
            case .installed: "Restart"
            default: "Update"
            }
            Button { model.updater.announceState() } label: {
                BarItem(title: title, systemImage: "arrow.down.circle", centered: true) {
                    Text(release.version?.description ?? release.tag).foregroundStyle(Palette.accentText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("GenACGT \(release.version?.description ?? release.tag) is out; you have \(AppUpdater.shownText). Click for what it brings and how to update.")
        }
    }
}

/// Settings › General › Updates.
struct UpdateSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppUpdater.enabledKey) private var checks = true
    @AppStorage(AppUpdater.installKey) private var installs = true

    var body: some View {
        let updater = model.updater
        Section {
            LabeledContent("This version") {
                Text(AppUpdater.shownText + (AppUpdater.buildText.map { " (\($0))" } ?? "")).monospacedDigit().foregroundStyle(.secondary)
            }
            Toggle(AppUpdater.isBeta ? "Look for new versions every day (beta)" : "Look for new versions once a week", isOn: $checks)
                .disabled(AppUpdater.repository == nil)
            if AppUpdater.installsItself {
                Toggle("Install new versions by itself", isOn: $installs)
                    .disabled(!checks || AppUpdater.repository == nil)
                    .help(AppUpdater.homebrew != nil
                          ? "Homebrew installs a new version while nothing runs, and GenACGT restarts into it when you are not working in it"
                          : "GenACGT downloads and checks a new version while nothing runs, and restarts into it when you are not working in it")
            }
            LabeledContent("Last looked") {
                Text(status(updater)).foregroundStyle(.secondary)
            }
            Button("Check for Updates Now") { Task { await updater.check(announce: true) } }
                .disabled(updater.state == .checking || AppUpdater.repository == nil)
        } header: {
            Heading("Updates")
        } note: {
            Text(AppUpdater.repository == nil
                 ? "This copy names no place to look for new versions."
                 : AppUpdater.homebrew != nil
                    ? "GenACGT asks GitHub for its newest release, and nothing about this Mac or your kits goes with the question. Homebrew installed this copy: a new version is installed with \(AppUpdate.brewCommand() ?? AppUpdate.formulaCommand), never during a run."
                    : AppUpdater.zipUpdate != nil
                        ? "GenACGT asks GitHub for its newest release, and nothing about this Mac or your kits goes with the question. A new version is downloaded from the release, checked by its SHA-256 and signature, and put in place of this copy, never during a run."
                        : "GenACGT asks GitHub for its newest release, and nothing about this Mac or your kits goes with the question. This copy can’t replace itself where it is (opened where it was downloaded, or in a folder it can’t write): a new version comes from the release’s page.")
        }
    }

    private func status(_ updater: AppUpdater) -> String {
        switch updater.state {
        case .checking: return "Looking…"
        case .available(let release): return "\(release.version?.description ?? release.tag) is out"
        case .installing(let release): return "Installing \(release.version?.description ?? release.tag)…"
        case .installed(let release): return "\(release.version?.description ?? release.tag) installed: restart"
        case .failed: return "Not reached"
        case .idle, .upToDate:
            guard let date = updater.lastCheck else { return "Never" }
            return date.formatted(.relative(presentation: .named))
        }
    }
}
