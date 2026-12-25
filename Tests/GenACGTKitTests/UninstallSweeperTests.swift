import Foundation
import Testing
@testable import GenACGTKit

@Suite struct UninstallSweeperTests {
    private func fakeMac() throws -> (root: URL, footprint: AppFootprint) {
        let root = FileManager.default.temporaryDirectory.appending(path: "genacgt-sweeper-\(UUID().uuidString)", directoryHint: .isDirectory)
        let home = root.appending(path: "home"), support = home.appending(path: "Library/Application Support/GenACGT")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let db = support.appending(path: "SessionVault.sqlite")
        return (root, AppFootprint(home: home, bundleID: "com.genacgt.app", support: support, database: [db], temp: root.appending(path: "T"),
                                   systemCache: root.appending(path: "C")))
    }

    private func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    @Test func onlyGenACGTsOwnPlacesAreSwept() throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = footprint.home.appending(path: "Library")
        // What quitting can write again is all its own, there or not; the kits' folder only when the kits go.
        let keeping = footprint.afterQuit(keepDatabase: true), all = footprint.afterQuit(keepDatabase: false)
        #expect(keeping.allSatisfy(footprint.isOwn) && !keeping.contains(footprint.support) && all.contains(footprint.support))
        #expect(keeping.contains(library.appending(path: "Preferences/com.genacgt.app.plist"))
                && keeping.contains(library.appending(path: "Saved Application State/com.genacgt.app.savedState"))
                && keeping.contains(library.appending(path: "Preferences/GenACGT.plist")))
        // Not its own: another app's, the folders above, a kit, a path that climbs out.
        for path in ["Library/Preferences/com.other.app.plist", "Library/Preferences", "Library", "Documents/GenACGT", "Library/Caches",
                     "Library/Caches/com.genacgt.app/../../Preferences/com.other.app.plist", "Library/Application Support/GenACGTplus"] {
            #expect(!footprint.isOwn(footprint.home.appending(path: path)), "\(path)")
        }
        #expect(!footprint.isOwn(URL(fileURLWithPath: "/")) && !footprint.isOwn(footprint.home) && !footprint.isOwn(URL(fileURLWithPath: "/tmp/GenACGT")))
        // The compiled modules of GenACGT's Python: the support folder's whole path again, under Caches/com.apple.python.
        let bytecode = footprint.pythonBytecode
        #expect(bytecode.path.hasPrefix(library.appending(path: "Caches/com.apple.python").path + "/") && bytecode.path.hasSuffix("/Library/Application Support/GenACGT"))
        try write(bytecode.appending(path: "python/lib/site.cpython-39.pyc"))
        #expect(footprint.caches.contains(bytecode))
    }

    /// The app is removed by the sweeper once it has quit, not moved to the Trash (a cleaner watching the Trash opens at once).
    @Test func theAppItselfIsRemovedAfterItQuitsAndNothingElseNamedLikeIt() async throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = footprint.home.appending(path: "Applications")
        let app = apps.appending(path: "GenACGT.app/Contents/MacOS/GenACGT"), other = apps.appending(path: "Other.app/Contents/x")
        for url in [app, other] { try write(url) }
        let bundle = apps.appending(path: "GenACGT.app")
        let quitting = try runningApp()
        defer { quitting.terminate() }
        let sweeper = UninstallSweeper.process(appPID: quitting.processIdentifier, domains: [], paths: [], footprint: footprint, bundle: bundle)
        try sweeper.run()
        try await Task.sleep(for: .milliseconds(300))
        #expect(FileManager.default.fileExists(atPath: bundle.path), "the sweeper must wait for the app to quit")
        quitting.terminate()
        await exited(sweeper)
        #expect(sweeper.terminationStatus == 0 && !FileManager.default.fileExists(atPath: bundle.path), "the app is gone")
        #expect(FileManager.default.fileExists(atPath: other.path), "another app stays")
        // A path that is no GenACGT app bundle is never removed this way, whatever it is handed.
        let notOurs = apps.appending(path: "Other.app")
        let refused = UninstallSweeper.process(appPID: 999_999, domains: [], paths: [], footprint: footprint, bundle: notOurs)
        try refused.run(); await exited(refused)
        #expect(FileManager.default.fileExists(atPath: other.path), "an app not named for GenACGT is refused")
    }

    /// Homebrew's formula: the app lies in the Cellar and opens through a link in Applications. The app itself goes,
    /// then the link that points at nothing; another link stays.
    @Test func theFormulasAppGoesWithItsLink() async throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let keg = root.appending(path: "Cellar/genacgt/26/GenACGT.app")
        try write(keg.appending(path: "Contents/MacOS/GenACGT"))
        let apps = footprint.home.appending(path: "Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let link = apps.appending(path: "GenACGT.app"), other = apps.appending(path: "Other.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: keg)
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: root.appending(path: "nowhere"))
        let sweeper = UninstallSweeper.process(appPID: 999_999, domains: [], paths: [], footprint: footprint, bundle: link)
        try sweeper.run(); await exited(sweeper)
        #expect(sweeper.terminationStatus == 0 && !FileManager.default.fileExists(atPath: keg.path), "the app in the Cellar is gone")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil, "and the link to it")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: other.path)) != nil, "another link stays")
    }

    /// A fake Homebrew whose `brew` only writes down how it was called.
    private func fakeBrew(in root: URL, exitCode: Int = 0) throws -> (install: (HomebrewInstall.Kind) -> HomebrewInstall, calls: URL) {
        let prefix = root.appending(path: "brewprefix"), calls = root.appending(path: "brew-calls.txt")
        let brew = prefix.appending(path: "bin/brew")
        try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\necho \"$@\" >> '\(calls.path)'\nexit \(exitCode)\n".write(to: brew, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
        return ({ HomebrewInstall(kind: $0, prefix: prefix) }, calls)
    }

    @Test func aHomebrewCopyIsUninstalledByBrewToo() async throws {
        for kind in [HomebrewInstall.Kind.formula, .cask] {
            let (root, footprint) = try fakeMac()
            defer { try? FileManager.default.removeItem(at: root) }
            let app = root.appending(path: "Cellar/genacgt/26/GenACGT.app")
            try write(app.appending(path: "Contents/MacOS/GenACGT"))
            let (install, calls) = try fakeBrew(in: root)
            let sweeper = UninstallSweeper.process(appPID: 999_999, domains: [], paths: [], footprint: footprint, bundle: app,
                                                   homebrew: install(kind))
            try sweeper.run(); await exited(sweeper)
            let said = (try? String(contentsOf: calls, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(sweeper.terminationStatus == 0 && !FileManager.default.fileExists(atPath: app.path), "the app goes")
            #expect(said == "uninstall --\(kind == .formula ? "formula" : "cask") --force genacgt", "brew uninstall, never --zap: \(said ?? "not called")")
        }
    }

    @Test func aCopyHomebrewDidNotInstallIsNeverGivenToBrew() async throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/GenACGT.app")
        try write(app.appending(path: "Contents/MacOS/GenACGT"))
        let (_, calls) = try fakeBrew(in: root)
        let sweeper = UninstallSweeper.process(appPID: 999_999, domains: [], paths: [], footprint: footprint, bundle: app)
        try sweeper.run(); await exited(sweeper)
        #expect(!FileManager.default.fileExists(atPath: app.path) && !FileManager.default.fileExists(atPath: calls.path), "brew is not called")
    }

    @Test func aBrewThatFailsLeavesTheRestOfTheRemovalDone() async throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Cellar/genacgt/26/GenACGT.app")
        try write(app.appending(path: "Contents/MacOS/GenACGT"))
        let leftover = footprint.database[0]
        try write(leftover)
        let (install, calls) = try fakeBrew(in: root, exitCode: 1)
        let sweeper = UninstallSweeper.process(appPID: 999_999, domains: [], paths: footprint.afterQuit(keepDatabase: false), footprint: footprint, bundle: app,
                                               homebrew: install(.formula))
        try sweeper.run(); await exited(sweeper)
        #expect(sweeper.terminationStatus == 0, "the sweeper ends well")
        #expect(!FileManager.default.fileExists(atPath: app.path) && !FileManager.default.fileExists(atPath: leftover.path), "the rest was done")
        #expect(FileManager.default.fileExists(atPath: calls.path), "brew was tried")
    }

    /// A kits database in a folder the person chose goes with the kits; a work folder GenACGT left in the temporary folder
    /// is swept after the quit; nothing else in the temporary folder is GenACGT's.
    @Test func aDatabaseInAChosenFolderAndTheTempWorkFolderGoToo() async throws {
        let (root, base) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let chosen = root.appending(path: "Chosen/BaseGenACGT")
        let db = chosen.appending(path: "GenACGTAllkitsinfo.sqlite"), wal = chosen.appending(path: "GenACGTAllkitsinfo.sqlite-wal")
        for url in [db, wal] { try write(url) }
        let footprint = AppFootprint(home: base.home, bundleID: base.bundleID, support: base.support, database: [db, wal], temp: base.temp, systemCache: base.systemCache)
        let work = footprint.temp.appending(path: "GenACGT-Temp/x"), foreign = footprint.temp.appending(path: "other-app/x")
        for url in [work, foreign] { try write(url) }
        func paths(_ urls: [URL]) -> Set<String> { Set(urls.map { $0.standardizedFileURL.path }) }
        let going = paths(footprint.data(keepDatabase: false))
        #expect(going.contains(db.standardizedFileURL.path) && going.contains(wal.standardizedFileURL.path), "the kits go with their database")
        #expect(!paths(footprint.data(keepDatabase: true)).contains(db.standardizedFileURL.path), "a kept database stays")
        let swept = paths(footprint.afterQuit(keepDatabase: true))
        #expect(swept.contains(footprint.temp.appending(path: "GenACGT-Temp").standardizedFileURL.path), "the temp work folder is swept after the quit")
        #expect(!swept.contains(footprint.temp.appending(path: "other-app").standardizedFileURL.path) && !footprint.isOwn(footprint.temp.appending(path: "other-app")))
    }

    @Test func whatQuittingWritesAgainIsGoneOnceTheAppHasQuit() async throws {
        let (root, footprint) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = footprint.home.appending(path: "Library")
        let settings = library.appending(path: "Preferences/com.genacgt.app.plist")
        let state = library.appending(path: "Saved Application State/com.genacgt.app.savedState/windows.plist")
        let others = library.appending(path: "Preferences/com.other.app.plist"), kit = footprint.home.appending(path: "Kits/kit/GenACGT/BAM/x.bam")
        let database = footprint.support.appending(path: "SessionVault.sqlite")
        for url in [others, kit, database] { try write(url) }
        // The sweeper starts while the app runs, as Uninstall starts it.
        let app = try runningApp()
        defer { app.terminate() }
        // No settings domains here: the real ones are never touched by a test. Another app's file is handed over too, and refused.
        let sweeper = UninstallSweeper.process(appPID: app.processIdentifier, domains: [], paths: footprint.afterQuit(keepDatabase: true) + [others, kit],
                                               footprint: footprint)
        try sweeper.run()
        // Quitting writes its settings and window state again, after Uninstall removed them.
        try await Task.sleep(for: .milliseconds(800))
        try write(settings)
        try write(state)
        #expect(FileManager.default.fileExists(atPath: settings.path), "the sweeper must wait for the app")
        app.terminate()
        await exited(sweeper)
        await exited(app)
        #expect(sweeper.terminationStatus == 0)
        #expect(!FileManager.default.fileExists(atPath: settings.path) && !FileManager.default.fileExists(atPath: state.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: others.path) && FileManager.default.fileExists(atPath: kit.path)
                && FileManager.default.fileExists(atPath: database.path), "what is not GenACGT's, the kits, and the kept database stay")
        #expect(footprint.afterQuit(keepDatabase: true).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func foldersLeftEmptyGoAndNothingElse() throws {
        let (root, _) = try fakeMac()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let source = root.appending(path: "Kits/kit"), results = source.appending(path: "GenACGT")
        let bam = results.appending(path: "BAM"), yfull = results.appending(path: "YFull")
        try write(source.appending(path: "lab.cram"))
        try write(bam.appending(path: ".DS_Store"))
        try write(yfull.appending(path: "kept.bam"))
        // BAM holds only Finder's file: it goes. GenACGT still holds YFull: it stays, and so does all above it.
        #expect(EmptyFolders.prune(from: bam, upTo: source).map(\.lastPathComponent) == ["BAM"])
        #expect(fm.fileExists(atPath: yfull.appending(path: "kept.bam").path) && fm.fileExists(atPath: results.path))
        #expect(EmptyFolders.prune(from: yfull, upTo: source).isEmpty)
        // Emptied: YFull, then GenACGT; the kit's own folder is the stop and stays, with the lab's file.
        try fm.removeItem(at: yfull.appending(path: "kept.bam"))
        #expect(EmptyFolders.prune(from: yfull, upTo: source).map(\.lastPathComponent) == ["YFull", "GenACGT"])
        #expect(fm.fileExists(atPath: source.appending(path: "lab.cram").path))
        // A stop that is not above the folder: nothing is touched.
        let elsewhere = root.appending(path: "elsewhere/empty")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        #expect(EmptyFolders.prune(from: elsewhere, upTo: source).isEmpty && fm.fileExists(atPath: elsewhere.path))
    }
}

/// The "app" the sweeper waits for: it runs until the test ends it, never by the clock (under the whole suite's load a
/// `sleep 3` was over before the test had looked). Ten minutes at most, should the test itself die.
private func runningApp() throws -> Process {
    let app = Process()
    app.executableURL = URL(fileURLWithPath: "/bin/sleep")
    app.arguments = ["600"]
    try app.run()
    return app
}

/// A process's end, waited for without blocking the test's thread: `waitUntilExit` in an async test once hung for good
/// after the process had ended (13 December 2026, under the whole suite's load).
private func exited(_ process: Process) async {
    while process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
}
