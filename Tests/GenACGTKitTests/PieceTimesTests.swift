import Foundation
import Testing
@testable import GenACGTKit

@Suite("A step's pieces summed up in one log line")
struct PieceTimesTests {
    @Test("Median, range, the slowest by its region, and the Mac's state")
    func summary() {
        var times = PieceTimes()
        for (label, seconds) in [("chr1:1-20000000", 50.0), ("chr2:1-20000000", 61.0), ("regions_014.tsv", 78.4), ("chrM:1-16569", 4.25)] {
            times.add(label, seconds: seconds)
        }
        let line = times.summary(start: .init(load: 9.84, thermal: .nominal), end: .init(load: 10.4, thermal: .fair))
        #expect(line == "   4 pieces: 61 s median (4.2 s–78 s, slowest regions_014.tsv); load 9.8 → 10.4, thermal nominal → fair")
        var few = PieceTimes()
        few.add("a", seconds: 1)
        #expect(few.summary(start: .now, end: .now) == nil)
    }

    @Test("A piece is named by its region or region file")
    func labels() {
        let tool = URL(fileURLWithPath: "/usr/bin/true")
        let byRegion = CommandChain([ToolCommand(tool, ["mpileup", "-r", "chr20:1-20000000", "x.bam"])])
        let byFile = CommandChain([ToolCommand(tool, ["view", "-R", "/tmp/w/spans_003.tsv", "x.g.vcf.gz"])])
        let neither = CommandChain([ToolCommand(tool, ["index", "x.bam"])])
        #expect(PieceTimes.label(byRegion, index: 0) == "chr20:1-20000000")
        #expect(PieceTimes.label(byFile, index: 1) == "spans_003.tsv")
        #expect(PieceTimes.label(neither, index: 2) == "piece 3")
    }
}
