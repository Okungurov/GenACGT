import Foundation
import Testing
@testable import GenACGTKit

@Suite("malloc's large cache is the app's setting, not its tools'")
struct MallocLargeCacheTests {
    @Test("A tool's environment never carries the variable")
    func toolsGoWithout() {
        let base = ["PATH": "/usr/bin", "MallocLargeCache": "0", "HOME": "/Users/x"]
        #expect(MallocLargeCache.forTools(base) == ["PATH": "/usr/bin", "HOME": "/Users/x"])
        let tools = BinaryCatalog.environment(for: [], base: base)
        #expect(tools["MallocLargeCache"] == nil)
        #expect(tools["HOME"] == "/Users/x")
    }
}
