import Foundation
import Testing
@testable import GenACGTKit

@Suite("Files a stopped step leaves, and tools that talk on stderr")
struct PartialWritesTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GenACGTTests-partial-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func plan(data: URL, work: URL) throws -> PipelinePlan {
        let bam = data.appending(path: "kit.bam")
        FileManager.default.createFile(atPath: bam.path, contents: Data())
        let tools = ToolSet(samtools: URL(fileURLWithPath: "/usr/bin/true"), bcftools: URL(fileURLWithPath: "/usr/bin/true"),
                            mem4: URL(fileURLWithPath: "/usr/bin/true"), environment: [:])
        return try AlphaMissense.plan(file: bam, reference: data.appending(path: "ref.fa"), sample: nil, male: nil, data: data,
                                      folders: RunFolders(results: work, scratch: work), tools: tools, threads: 2)
    }

    /// The list of coding bases goes in place only whole: a cancel leaves no list a later report would take as made.
    @Test("AlphaMissense's list of coding bases is written beside itself, then put in place")
    func regionsListWrittenWhole() throws {
        let data = try Self.folder(), work = try Self.folder()
        defer { try? FileManager.default.removeItem(at: data); try? FileManager.default.removeItem(at: work) }
        let plan = try Self.plan(data: data, work: work)
        let partial = data.appending(path: AlphaMissense.regions + ".partial")
        // The map of the table's blocks is written beside itself too (AlphaMissenseIndex.load).
        #expect(plan.partials == [partial, data.appending(path: AlphaMissense.index + ".partial")])
        #expect(plan.steps.map(\.title).contains("Keep the list of coding bases"))
        // The list is made in the app (AlphaMissenseIndex.codingStretches, into the partial file; tested on a made-up table).
        guard case .task? = plan.steps.first(where: { $0.title.hasPrefix("Find the coding bases") })?.work else {
            Issue.record("no step makes the list"); return
        }
    }

    @Test("A list cut short is made again; a whole one is used")
    func cutListMadeAgain() throws {
        let data = try Self.folder(), work = try Self.folder()
        defer { try? FileManager.default.removeItem(at: data); try? FileManager.default.removeItem(at: work) }
        let regions = data.appending(path: AlphaMissense.regions)
        try Data(repeating: 0x41, count: 1000).write(to: regions)
        #expect(try Self.plan(data: data, work: work).steps.contains { $0.title.hasPrefix("Find the coding bases") })
        try Data(repeating: 0x41, count: Int(AlphaMissense.regionsLeast)).write(to: regions)
        #expect(try !Self.plan(data: data, work: work).steps.contains { $0.title.hasPrefix("Find the coding bases") })
    }

    /// 200 KB on stderr before a word on stdout: read one after the other, the tool waited on a full stderr pipe and the
    /// reader on stdout, for good.
    @Test("A tool that writes much on stderr before stdout is read to its end", .timeLimit(.minutes(1)))
    func stderrBeforeStdout() {
        let result = ForensicsReader.output(URL(fileURLWithPath: "/bin/sh"), ["-c", "head -c 200000 /dev/zero | tr '\\0' x >&2; echo ok"],
                                            environment: [:], limit: 1 << 20)
        #expect(result.status == 0)
        #expect(result.text == "ok\n")
    }
}
