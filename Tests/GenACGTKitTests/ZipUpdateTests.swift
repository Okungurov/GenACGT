import Foundation
import Testing
@testable import GenACGTKit

/// A copy not installed by Homebrew updates itself from the release's zip (`ZipUpdate`).
@Suite struct ZipUpdateTests {
    private let fm = FileManager.default

    private func folder() throws -> URL {
        let url = fm.temporaryDirectory.appending(path: "GenACGTTests-zipupdate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func app(at url: URL, id: String = "com.genacgt.app", version: String, marker: String) throws {
        try fm.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
        try Data(marker.utf8).write(to: url.appending(path: "Contents/marker"))
    }

    private func marker(_ app: URL) -> String? {
        (try? Data(contentsOf: app.appending(path: "Contents/marker"))).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test("GitHub's answer gives the zip and its SHA-256; a release without either has no zip to update from")
    func releaseAssetsAndDigest() throws {
        let json = """
        {"tag_name": "26.4.1", "html_url": "https://github.com/Okungurov/GenACGT/releases/tag/26.4.1", "draft": false, "prerelease": false,
         "assets": [
          {"name": "bwa-0.7.19.tar.gz", "browser_download_url": "https://github.com/Okungurov/GenACGT/releases/download/26.4.1/bwa-0.7.19.tar.gz", "size": 238518, "digest": "sha256:cdff5db67652c5b805a3df08c4e813a822c65791913eccfb3cf7d528588f37bc"},
          {"name": "GenACGT-26.4.1.zip", "browser_download_url": "https://github.com/Okungurov/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip", "size": 28562109, "digest": "sha256:83D7C89B92C72F2459E21419BE88EB9F6C01A48FA97960884D8469B364926C37"}
         ]}
        """
        let release = try JSONDecoder().decode(AppRelease.self, from: Data(json.utf8))
        #expect(release.assets.count == 2)
        #expect(release.appZip?.name == "GenACGT-26.4.1.zip")
        #expect(release.appZip?.sha256 == "83d7c89b92c72f2459e21419be88eb9f6c01a48fa97960884d8469b364926c37")
        #expect(release.appZip?.size == 28_562_109)
        // No digest, a digest of another kind, or no assets at all (an older answer): nothing to update from.
        let noDigest = """
        {"tag_name": "26.4.1", "html_url": "https://github.com/x", "assets": [
          {"name": "GenACGT-26.4.1.zip", "browser_download_url": "https://github.com/x.zip"},
          {"name": "GenACGT-26.4.1.zip", "browser_download_url": "https://github.com/y.zip", "digest": "md5:abc"}]}
        """
        #expect(try JSONDecoder().decode(AppRelease.self, from: Data(noDigest.utf8)).appZip == nil)
        let bare = #"{"tag_name": "26.4.1", "html_url": "https://github.com/x"}"#
        #expect(try JSONDecoder().decode(AppRelease.self, from: Data(bare.utf8)).assets.isEmpty)
    }

    @Test("Only the repository's own release download is fetched; this Mac's address only while testing")
    func allowedDownloads() {
        let repo = "Okungurov/GenACGT"
        #expect(ZipUpdate.isAllowed(URL(string: "https://github.com/Okungurov/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip")!, repository: repo, testing: false))
        for other in ["http://github.com/Okungurov/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip",
                      "https://github.com/someone/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip",
                      "https://example.com/Okungurov/GenACGT/releases/download/26.4.1/GenACGT-26.4.1.zip",
                      "https://github.com.example.com/Okungurov/GenACGT/releases/download/x.zip",
                      "http://127.0.0.1:8765/GenACGT-26.4.2.zip"] {
            #expect(!ZipUpdate.isAllowed(URL(string: other)!, repository: repo, testing: false), "\(other)")
        }
        #expect(ZipUpdate.isAllowed(URL(string: "http://127.0.0.1:8765/GenACGT-26.4.2.zip")!, repository: repo, testing: true))
        #expect(!ZipUpdate.isAllowed(URL(string: "https://github.com/Okungurov/GenACGT/releases/download/x.zip")!, repository: nil, testing: false))
    }

    @Test("A copy Homebrew installed, a translocated one, or one in a folder it can't write does not replace itself")
    func whichCopiesReplaceThemselves() throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let own = root.appending(path: "Applications/GenACGT.app", directoryHint: .isDirectory)
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        let update = try #require(ZipUpdate.detect(bundle: own))
        #expect(update.staging == root.appending(path: "Applications/.GenACGT-update", directoryHint: .isDirectory).resolvingSymlinksInPath()
                || update.staging.lastPathComponent == ".GenACGT-update")
        #expect(update.newApp.lastPathComponent == "GenACGT.app" && update.newApp.deletingLastPathComponent() == update.unpacked)
        #expect(ZipUpdate.detect(bundle: URL(fileURLWithPath: "/opt/homebrew/Cellar/genacgt/26.4.1/GenACGT.app")) == nil)
        #expect(ZipUpdate.detect(bundle: URL(fileURLWithPath: "/private/var/folders/x/T/AppTranslocation/ABC/d/GenACGT.app")) == nil)
        let locked = root.appending(path: "Locked", directoryHint: .isDirectory)
        let inLocked = locked.appending(path: "GenACGT.app", directoryHint: .isDirectory)
        try fm.createDirectory(at: inLocked, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(ZipUpdate.detect(bundle: inLocked) == nil)
    }

    @Test("The unpacked app must be GenACGT at the release's version")
    func unpackedAppIsChecked() throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let app = root.appending(path: "GenACGT.app", directoryHint: .isDirectory)
        try self.app(at: app, version: "26.4.2", marker: "new")
        #expect(ZipUpdate.problem(newApp: app, bundleID: "com.genacgt.app", version: AppVersion("26.4.2")) == nil)
        #expect(ZipUpdate.problem(newApp: app, bundleID: "com.genacgt.app", version: AppVersion("26.5")) != nil)
        #expect(ZipUpdate.problem(newApp: app, bundleID: "com.other.app", version: AppVersion("26.4.2")) != nil)
        #expect(ZipUpdate.problem(newApp: root.appending(path: "Missing.app"), bundleID: "com.genacgt.app", version: AppVersion("26.4.2")) != nil)
    }

    @Test("A file's SHA-256 is read as hex")
    func fileDigest() throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let file = root.appending(path: "x")
        try Data("abc".utf8).write(to: file)
        #expect(try ZipUpdate.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// The swap as the shell runs it, with `open` left out.
    private func swap(_ update: ZipUpdate) throws -> Int32 {
        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", ZipUpdate.swapScript.replacingOccurrences(of: "/usr/bin/open", with: "/usr/bin/true"), "test",
                           String(finished.processIdentifier)] + update.swapArguments
        try shell.run()
        shell.waitUntilExit()
        return shell.terminationStatus
    }

    @Test("Once GenACGT has quit, the new app takes the old one's place and the staging folder goes")
    func swapPutsTheNewAppInPlace() throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let app = root.appending(path: "GenACGT.app", directoryHint: .isDirectory)
        try self.app(at: app, version: "26.4.1", marker: "old")
        let update = ZipUpdate(app: app)
        try self.app(at: update.newApp, version: "26.4.2", marker: "new")
        #expect(try swap(update) == 0)
        #expect(marker(app) == "new")
        #expect(!fm.fileExists(atPath: update.staging.path))
    }

    @Test("When the new app can't go in, the old one is put back where it was")
    func swapPutsTheOldAppBack() throws {
        let root = try folder()
        defer { try? fm.removeItem(at: root) }
        let app = root.appending(path: "GenACGT.app", directoryHint: .isDirectory)
        try self.app(at: app, version: "26.4.1", marker: "old")
        let update = ZipUpdate(app: app)
        try fm.createDirectory(at: update.staging, withIntermediateDirectories: true)   // no new app unpacked
        #expect(try swap(update) == 0)
        #expect(marker(app) == "old")
    }
}

@Suite struct OldSidecarTests {
    @Test("An older GenACGT's results files beside a kit's file are told by name; the person's own JSON is not")
    func oldResultsFilesByName() {
        for name in ["A-SQ0000Z1.cram.stats.json", "x.bam.haplogroups.json", "x_23andMe_v5.txt.summary.json", "k.vcf.gz.stats.json"] {
            #expect(FileResults.isOldSidecar(URL(fileURLWithPath: "/k/\(name)")), "\(name)")
        }
        for name in ["stats.json", "report.json", "x.cram.json", "notes.stats.json", "x.cram.stats.json.bak", "x.cram"] {
            #expect(!FileResults.isOldSidecar(URL(fileURLWithPath: "/k/\(name)")), "\(name)")
        }
    }
}
