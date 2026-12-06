import AppKit
import GenACGTKit
import SwiftUI

/// Whether a newer GenACGT is out (Kit `AppUpdate`): 30 s after launch, when a week (a day for a beta) has passed since the last check, GenACGT asks
/// GitHub for its newest release, one request with nothing of the Mac or the kits in it, and says so in the bottom bar.
/// GenACGT › Check for Updates… asks at once. It never downloads or installs itself: Homebrew updates it
/// (`brew upgrade genacgt`, the command copied for the person), else the release's page has the app.
/// Off in Settings › General (updates.check). A build whose Info.plist names no repository (GenACGTRepository) asks nothing.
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
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: AppUpdater.lastCheckKey) as? Date
    private var dismissed = UserDefaults.standard.string(forKey: AppUpdater.dismissedKey)
    @ObservationIgnored private var loop: Task<Void, Never>?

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
        guard case .available(let release) = state, dismissed != release.tag else { return nil }
        return release
    }

    /// A beta (Info.plist's GenACGTStage "beta") asks GitHub every day, a release every week.
    static var isBeta: Bool {
        ((Bundle.main.object(forInfoDictionaryKey: "GenACGTStage") as? String) ?? "").trimmingCharacters(in: .whitespaces).lowercased() == "beta"
    }

    /// Once, from the main window: never in a test store, never when this build names no repository.
    func start() {
        guard !Store.isOverridden, loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled {
                guard let self else { return }
                if Self.isEnabled, Self.releaseURL != nil, AppUpdate.isDue(lastCheck: lastCheck, beta: Self.isBeta) { await check() }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    /// Asks GitHub now. The answer stays in `state`; a failure is kept quiet unless asked for (`announce`).
    func check(announce: Bool = false) async {
        guard state != .checking else { return }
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
            state = .failed(error.localizedDescription)
            AppModel.log.error("update check: \(error.localizedDescription, privacy: .public)")
        }
        if announce { announceState() }
    }

    private func finish(_ new: State) {
        state = new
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
        case .idle, .checking: break
        }
    }

    private func offerAlert(_ release: AppRelease) {
        let alert = NSAlert()
        alert.messageText = "GenACGT \(release.version?.description ?? release.tag) is out"
        let command = AppUpdate.brewCommand(), brew = command != nil
        var text = "You have \(Self.shownText)."
        if let notes = release.notesExcerpt() { text += "\n\n" + notes }
        text += brew
            ? "\n\nTo update, quit GenACGT and run in Terminal:\n\(command ?? "")\n\nYour kits, settings, and downloads stay. macOS may ask again for access to your folders."
            : "\n\nDownload it from the release’s page and put it in place of this copy. Your kits, settings, and downloads stay. macOS may ask again for access to your folders."
        alert.informativeText = text
        alert.addButton(withTitle: brew ? "Copy Command" : "Open Release Page")
        alert.addButton(withTitle: brew ? "Open Release Page" : "Later")
        if brew { alert.addButton(withTitle: "Later") }
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t remind me about this version"
        NSApp.activate()
        let answer = alert.runModal()
        if alert.suppressionButton?.state == .on {
            dismissed = release.tag
            UserDefaults.standard.set(release.tag, forKey: Self.dismissedKey)
        }
        switch (answer, brew) {
        case (.alertFirstButtonReturn, true):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command ?? "", forType: .string)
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
            Button { model.updater.announceState() } label: {
                BarItem(title: "Update", systemImage: "arrow.down.circle", centered: true) {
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

    var body: some View {
        let updater = model.updater
        Section {
            LabeledContent("This version") {
                Text(AppUpdater.shownText + (AppUpdater.buildText.map { " (\($0))" } ?? "")).monospacedDigit().foregroundStyle(.secondary)
            }
            Toggle(AppUpdater.isBeta ? "Look for new versions every day (beta)" : "Look for new versions once a week", isOn: $checks)
                .disabled(AppUpdater.repository == nil)
            LabeledContent("Last looked") {
                Text(status(updater)).foregroundStyle(.secondary)
            }
            Button("Check for Updates Now") { Task { await updater.check(announce: true) } }
                .disabled(updater.state == .checking || AppUpdater.repository == nil)
        } header: {
            Text("Updates")
        } footer: {
            Text(AppUpdater.repository == nil
                 ? "This copy names no place to look for new versions."
                 : "GenACGT asks GitHub for its newest release, and nothing about this Mac or your kits goes with the question. It never installs anything itself: with Homebrew, \(AppUpdate.brewCommand() ?? AppUpdate.formulaCommand) updates it.")
        }
    }

    private func status(_ updater: AppUpdater) -> String {
        switch updater.state {
        case .checking: return "Looking…"
        case .available(let release): return "\(release.version?.description ?? release.tag) is out"
        case .failed: return "Not reached"
        case .idle, .upToDate:
            guard let date = updater.lastCheck else { return "Never" }
            return date.formatted(.relative(presentation: .named))
        }
    }
}
