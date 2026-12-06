import Foundation
import Testing
@testable import GenACGTKit

@Suite("Uninstall and the Reference folder")
struct UninstallReferenceTests {
    /// A reference the person keeps lies in the Reference folder of the support folder: the uninstall list must not take the
    /// folder, or the file, with the rest of the support folder (it was removed although "Keep" was on, 24 November 2026).
    @Test func aKeptReferenceIsNotInTheRemovalList() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "uninstall-ref-\(UUID().uuidString)", directoryHint: .isDirectory)
        let home = root.appending(path: "home", directoryHint: .isDirectory)
        let support = home.appending(path: "Library/Application Support/GenACGT", directoryHint: .isDirectory)
        let reference = support.appending(path: "Reference", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: true)
        try "x".write(to: reference.appending(path: "hs37d5.fa"), atomically: true, encoding: .utf8)
        let footprint = AppFootprint(home: home, bundleID: "com.genacgt.app", support: support, database: [],
                                     temp: root.appending(path: "temp", directoryHint: .isDirectory),
                                     systemCache: root.appending(path: "cache", directoryHint: .isDirectory))
        let items = footprint.everything(keepDatabase: false).map { $0.standardizedFileURL.path }
        #expect(!items.contains(support.standardizedFileURL.path))
        #expect(!items.contains(reference.standardizedFileURL.path))
        #expect(!items.contains { $0.hasPrefix(reference.standardizedFileURL.path + "/") })
    }
}
