import Foundation
import Testing
@testable import GenACGTKit

@Suite struct AppUpdateTests {
    private func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> AppRelease {
        AppRelease(tag: tag, page: URL(string: "https://github.com/o/GenACGT/releases/tag/\(tag)")!, draft: draft, prerelease: prerelease)
    }

    @Test("The local test address is taken only on this Mac")
    func localTestAddressStaysOnThisMac() {
        #expect(AppUpdate.localTestURL("http://127.0.0.1:8765/latest.json")?.port == 8765)
        #expect(AppUpdate.localTestURL(" http://localhost/latest.json ") != nil)
        for other in ["https://example.com/latest.json", "http://127.0.0.1.example.com/x", "file:///tmp/latest.json", "", nil] {
            #expect(AppUpdate.localTestURL(other) == nil, "\(other ?? "nil")")
        }
    }

    @Test("Homebrew's formula, its cask, or neither tells the update command")
    func brewCommandByHowItWasInstalled() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "GenACGT-brew-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let caskroom = root.appending(path: "Caskroom"), app = root.appending(path: "Cellar/genacgt/26/GenACGT.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caskroom, withIntermediateDirectories: true)
        // The formula's app, opened in the Cellar or through a link in Applications.
        let link = root.appending(path: "GenACGT.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        #expect(AppUpdate.brewCommand(bundle: app, caskrooms: [caskroom]) == "brew upgrade --formula okungurov/genacgt/genacgt")
        #expect(AppUpdate.brewCommand(bundle: link, caskrooms: [caskroom]) == "brew upgrade --formula okungurov/genacgt/genacgt")
        let own = root.appending(path: "Applications/GenACGT.app")
        #expect(AppUpdate.brewCommand(bundle: own, caskrooms: [caskroom]) == nil)
        try FileManager.default.createDirectory(at: caskroom.appending(path: "genacgt"), withIntermediateDirectories: true)
        #expect(AppUpdate.brewCommand(bundle: own, caskrooms: [caskroom]) == "brew upgrade --cask okungurov/genacgt/genacgt")
    }

    @Test func versionsCompareAsApplesDo() throws {
        let v = { (text: String) in try #require(AppVersion(text)) }
        #expect(try v("27") == v("27.0"))
        #expect(try v("27") < v("27.1"))
        #expect(try v("27.2") < v("27.10"))
        #expect(try v("v27.1") == v("27.1"))
        #expect(try v("28") > v("27.9.9"))
        #expect(try v("0.1") < v("27"))
        for bad in ["", "27a", "27..1", "beta", "-1"] { #expect(AppVersion(bad) == nil, "\(bad)") }
    }

    @Test func onlyANewerPublishedReleaseIsOffered() throws {
        let current = try #require(AppVersion("27.1"))
        #expect(AppUpdate.status(current: current, latest: release("27.2")) == .available(release("27.2")))
        #expect(AppUpdate.status(current: current, latest: release("27.1")) == .upToDate(current))
        #expect(AppUpdate.status(current: current, latest: release("27")) == .upToDate(current))
        #expect(AppUpdate.status(current: current, latest: release("28", prerelease: true)) == .unknown)
        #expect(AppUpdate.status(current: current, latest: release("28", draft: true)) == .unknown)
        #expect(AppUpdate.status(current: current, latest: release("nightly")) == .unknown)
    }

    @Test func gitHubsAnswerIsRead() throws {
        let json = """
        {"tag_name":"27.1","name":"GenACGT 27.1","html_url":"https://github.com/o/GenACGT/releases/tag/27.1",
         "body":"- Faster Y search\\r\\n- Fixes","published_at":"2026-12-03T10:00:00Z","draft":false,"prerelease":false,"assets":[]}
        """
        let release = try JSONDecoder().decode(AppRelease.self, from: Data(json.utf8))
        #expect(release.version == AppVersion("27.1"))
        #expect(release.notesExcerpt() == "- Faster Y search\n- Fixes")
        #expect(release.published != nil)
    }

    @Test func theRepositoryAndTheSchedule() {
        #expect(AppUpdate.repository("someone/GenACGT") == "someone/GenACGT")
        for bad in [nil, "", "GenACGT", "a/b/c", "a/b?x=1"] { #expect(AppUpdate.repository(bad) == nil) }
        #expect(AppUpdate.latestReleaseURL(repository: "o/GenACGT")?.absoluteString == "https://api.github.com/repos/o/GenACGT/releases/latest")
        let now = Date()
        #expect(AppUpdate.isDue(lastCheck: nil, now: now))
        #expect(!AppUpdate.isDue(lastCheck: now.addingTimeInterval(-6 * 24 * 3600), now: now))
        #expect(AppUpdate.isDue(lastCheck: now.addingTimeInterval(-8 * 24 * 3600), now: now))
        #expect(AppUpdate.isDue(lastCheck: now.addingTimeInterval(3600), now: now))   // a clock set back
        // A beta asks every day.
        #expect(!AppUpdate.isDue(lastCheck: now.addingTimeInterval(-20 * 3600), now: now, beta: true))
        #expect(AppUpdate.isDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now, beta: true))
    }
}

@Suite struct HomebrewInstallTests {
    private let fm = FileManager.default

    private func temp() throws -> URL {
        let dir = fm.temporaryDirectory.appending(path: "genacgt-brew-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fakeBrew(_ prefix: URL) throws {
        try fm.createDirectory(at: prefix.appending(path: "bin"), withIntermediateDirectories: true)
        fm.createFile(atPath: prefix.appending(path: "bin/brew").path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    @Test("A formula's app in the Cellar is updated by brew upgrade --formula and its whole name, and opened through opt")
    func formula() throws {
        let prefix = try temp(); defer { try? fm.removeItem(at: prefix) }
        let app = prefix.appending(path: "Cellar/genacgt/26.3/GenACGT.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(HomebrewInstall.detect(bundle: app, prefixes: []) == nil, "no brew to run")
        try fakeBrew(prefix)
        let install = try #require(HomebrewInstall.detect(bundle: app, prefixes: []))
        #expect(install.kind == .formula)
        #expect(install.upgradeArguments == ["upgrade", "--formula", "okungurov/genacgt/genacgt"])
        #expect(install.optApp?.path == prefix.appending(path: "opt/genacgt/GenACGT.app").path)
        #expect(HomebrewInstall.environment["HOMEBREW_NO_INSTALL_CLEANUP"] == "1")
    }

    @Test("A cask is told by its Caskroom; a build of one's own is no Homebrew copy")
    func caskAndOwnBuild() throws {
        let prefix = try temp(); defer { try? fm.removeItem(at: prefix) }
        let own = prefix.appending(path: "Applications/GenACGT.app")
        #expect(HomebrewInstall.detect(bundle: own, prefixes: [prefix]) == nil)
        try fakeBrew(prefix)
        try fm.createDirectory(at: prefix.appending(path: "Caskroom/genacgt"), withIntermediateDirectories: true)
        let install = try #require(HomebrewInstall.detect(bundle: own, prefixes: [prefix]))
        #expect(install.kind == .cask && install.optApp == nil)
        #expect(install.upgradeArguments == ["upgrade", "--cask", "okungurov/genacgt/genacgt"])
    }

    @Test("The link into Applications is made, put right, or left alone")
    func linkSteps() throws {
        let dir = try temp(); defer { try? fm.removeItem(at: dir) }
        let target = dir.appending(path: "opt/genacgt/GenACGT.app")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let link = dir.appending(path: "GenACGT.app")
        #expect(HomebrewInstall.linkStep(at: link, target: target) == .create)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        #expect(HomebrewInstall.linkStep(at: link, target: target) == .none)
        // An older link straight into the Cellar, or a dangling one: put right.
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appending(path: "Cellar/genacgt/26.2/GenACGT.app").path)
        #expect(HomebrewInstall.linkStep(at: link, target: target) == .replace)
        // The person's own link elsewhere, and a real app: never touched.
        try fm.removeItem(at: link)
        let other = dir.appending(path: "Mine/GenACGT.app")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: other.path)
        #expect(HomebrewInstall.linkStep(at: link, target: target) == .none)
        try fm.removeItem(at: link)
        try fm.createDirectory(at: link, withIntermediateDirectories: true)
        #expect(HomebrewInstall.linkStep(at: link, target: target) == .none)
    }
}
