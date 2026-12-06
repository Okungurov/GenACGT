import Foundation
@testable import GenACGTKit

/// `FileResults.vault` is one for the whole process, and Swift Testing runs suites side by side: a test that set its own
/// database read another test's (a CRAM's carried results, a cached index, a file's problem; it failed now and then on
/// 24 November 2026). The tests that set it take turns: `SharedVault.begin()` before, `defer { SharedVault.end() }`.
enum SharedVault {
    private static let lock = NSLock()
    static func begin() { lock.lock() }
    static func end() { FileResults.vault = nil; lock.unlock() }
}
