import Testing
@testable import GenACGTKit

@Suite("Work groups") struct LiveGroupTests {
    @Test func everyKindOfActiveHasItsGroup() {
        #expect(LiveGroup(kind: "Run", run: .align) == .make && LiveGroup(kind: "Paused", run: .export) == .make)
        #expect(LiveGroup(kind: "Run", run: .health) == .read)
        for kind in ["Analysis", "Stats", "Haplogroup", "MD5", "Split"] { #expect(LiveGroup(kind: kind) == .read) }
        #expect(LiveGroup(kind: "Download") == .move && LiveGroup(kind: "Move") == .move && LiveGroup(kind: "Speed test") == .service)
    }

    @Test func theStrandFollowsTheLoadAndRests() {
        #expect(LiveGroup.make.pace(cpuLoad: 0, waits: false) == 6 && LiveGroup.make.pace(cpuLoad: 1, waits: false) == 10)
        #expect(LiveGroup.read.pace(cpuLoad: 7, waits: false) == 10 && LiveGroup.read.pace(cpuLoad: .nan, waits: false) == 6)
        #expect(LiveGroup.move.pace(cpuLoad: 0, waits: false) == 8)
        for group in LiveGroup.allCases { #expect(group.pace(cpuLoad: 1, waits: true) == 0) }
    }

    @Test func aRunIsNamedByWhatItMakes() {
        func name(_ run: RunKind, _ title: String, _ build: String?) -> String { let w = LiveGroup.words(run: run, title: title, build: build); return "\(w.name)|\(w.short)" }
        #expect(name(.align, "Build GRCh38 with minibwa", "38") == "Make 38 BAM|38")
        #expect(name(.alignT2T, "Build T2T CRAM with minibwa", "T2T") == "Make T2T CRAM|T2T")
        // An export has a build too, and is no BAM (it was called "Make 38 BAM" until 22 December 2026).
        #expect(name(.export, "Export YFull BAM", "38") == "Export YFull BAM|Export")
        #expect(name(.cram, "Check CRAM against BAM", "38") == "Check CRAM|CRAM" && name(.cram, "Archive as CRAM", "37") == "Make 37 CRAM|37")
        #expect(name(.prepare, "Prepare kit.zip", nil) == "Prepare kit.zip|Files")
        // Every run has a name and a word short enough for the menu bar.
        for run in RunKind.allCases {
            let words = LiveGroup.words(run: run, title: "Some run", build: nil)
            #expect(!words.name.isEmpty && (1...6).contains(words.short.count))
        }
    }

    @Test func onlyNewsStays() {
        #expect(LiveGroup.make.staysFor == 600 && LiveGroup.read.staysFor == 600 && LiveGroup.move.staysFor == 60 && LiveGroup.service.staysFor == 0)
    }
}
