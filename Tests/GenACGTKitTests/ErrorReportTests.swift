import Foundation
import Testing
@testable import GenACGTKit

/// An error report carries no names of a kit and no paths, and its log is the part a person needs.
@Suite struct ErrorReportTests {
    private let started = Date(timeIntervalSince1970: 1_795_104_731)

    private let names = ["PersonA-GFX0000001", "PersonA", "Dante", "GFX0000001"]

    private func kit() -> ErrorReport.Kit {
        ErrorReport.Kit(test: "Whole genome", build: "GRCh38", coverage: 18.7, readLength: 93, readPairs: 345_600_000,
                        sequencer: "Illumina NovaSeq", names: names)
    }

    private func machine() -> ErrorReport.Machine {
        ErrorReport.Machine(model: "MacBook Pro (M1 Pro)", memoryGB: 16, cores: 10, performanceCores: 8, macOS: "macOS 27.2",
                            appVersion: "0.9", freeTempGB: 106, freeResultsGB: 300)
    }

    /// A log of `count` lines, the error (if any) on line `error` (1-based).
    private func log(_ count: Int, error: Int? = nil) -> String {
        (1...count).map { index in
            if index == error {
                return "[bwa] Error: unable to open /Volumes/Kits/PersonA-GFX0000001/PersonA_Dante_GFX0000001.bam for PersonA"
            }
            return "[bwa] [M::mem_process_seqs] Processed \(index) reads of PersonA in the part"
        }.joined(separator: "\n")
    }

    private func run(log: String = "", toolWords: String = "no space left on device") -> ErrorReport.Run {
        ErrorReport.Run(title: "Build GRCh38 with bwa mem for PersonA", kind: "align", status: "failed", started: started,
                        finished: started.addingTimeInterval(4_200), toolWords: toolWords, log: log)
    }

    @Test func namesPathsAndKitNumbersAreTakenOut() {
        let history = [ErrorReport.HistoryLine(when: started, text: "Source files added: PersonA-GFX0000001_Dante_GFX0000001.bam")]
        let report = ErrorReport.make(run: run(log: log(200, error: 120), toolWords: "Dante: no space left on device at /Volumes/Kits/PersonA-GFX0000001/x.bam"),
                                      machine: machine(), kit: kit(), history: history, now: started)
        for word in ["PersonA", "Dante", "GFX0000001", "/Volumes", "1-GEN", "4TB"] {
            #expect(!report.markdown.contains(word), "markdown still has \(word)")
            #expect(!report.json.contains(word), "json still has \(word)")
        }
        #expect(report.markdown.contains("<name>"))
    }

    @Test func aFolderNamedWithSpacesLeavesNoWordOfItsName() {
        // A kit folder named by the person's real name, with spaces: the whole path goes, not its first word alone.
        let text = "samtools: failed to open /Volumes/External/1-GEN/KIT/@Folder_A Anna Example/ULMEDCB00001.md.cram: No such file"
        let scrubbed = RunFailure.scrubbed(text)
        for word in ["Anna", "Example", "Folder", "ULMEDCB"] { #expect(!scrubbed.contains(word), "\(scrubbed)") }
        #expect(scrubbed.contains("<file>.md.cram") && scrubbed.hasPrefix("samtools: failed to open ") && scrubbed.hasSuffix(": No such file"), "\(scrubbed)")
        // Two paths in one line, and words after a path that has no slash after it, stay readable.
        let two = RunFailure.scrubbed("reading /a/b c/x.bam and /d/e.bam failed")
        #expect(!two.contains("b c") && two.hasSuffix(" failed") && two.hasPrefix("reading "), "\(two)")
    }

    @Test func excerptIsTheWindowRoundTheFirstError() {
        let lines = log(200, error: 120).components(separatedBy: "\n")
        let excerpt = ErrorReport.logExcerpt(lines, count: 50)
        #expect(excerpt.start == 109)
        #expect(excerpt.first == 119)
        #expect(excerpt.lines.count == 50)
        #expect(excerpt.lines.contains { $0.contains("unable to open") })
    }

    @Test func excerptWithNoErrorIsTheLastLines() {
        let lines = log(120).components(separatedBy: "\n")
        let excerpt = ErrorReport.logExcerpt(lines, count: 50)
        #expect(excerpt.first == nil)
        #expect(excerpt.start == 70)
        #expect(excerpt.lines.count == 50)
        #expect(excerpt.lines.last == lines.last)
    }

    @Test func errorNearTheStartKeepsTheStart() {
        let lines = log(200, error: 3).components(separatedBy: "\n")
        let excerpt = ErrorReport.logExcerpt(lines, count: 50)
        #expect(excerpt.start == 0)
        #expect(excerpt.first == 2)
        #expect(excerpt.lines.count == 50)
    }

    @Test func fullLogKeepsEveryLine() {
        var options = ErrorReport.Options()
        options.includeFullLog = true
        let report = ErrorReport.make(run: run(log: log(200, error: 120)), machine: machine(), kit: kit(), history: [], options: options, now: started)
        #expect(report.markdown.contains("The whole log: 200 of 200 lines"))
    }

    @Test func knownMessageGetsItsExplanation() {
        let report = ErrorReport.make(run: run(), machine: machine(), kit: kit(), history: [], now: started)
        #expect(report.markdown.contains("The disk is full."))
        #expect(report.markdown.contains("Suggested fix:"))
        #expect(report.json.contains("\"shown\""))
    }

    @Test func unknownMessageSaysSo() {
        let report = ErrorReport.make(run: run(toolWords: "something new went wrong"), machine: machine(), kit: nil, history: [], now: started)
        #expect(report.markdown.contains("GenACGT does not know this message yet"))
        #expect(!report.json.contains("\"shown\""))
        #expect(!report.markdown.contains("## The kit"))
    }

    @Test func jsonIsValidAndSaysItHoldsNoGenotypes() throws {
        let report = ErrorReport.make(run: run(log: log(10, error: 5)), machine: machine(), kit: kit(), history: [], now: started)
        let object = try JSONSerialization.jsonObject(with: Data(report.json.utf8)) as? [String: Any]
        #expect(object?["format"] as? String == "GenACGT error report")
        #expect(object?["genotypeData"] as? Bool == false)
        let runPart = object?["run"] as? [String: Any]
        #expect(runPart?["seconds"] as? Int == 4_200)
        let logPart = object?["log"] as? [String: Any]
        #expect(logPart?["firstErrorLine"] as? Int == 5)
    }

    @Test func historyIsOffWhenAskedAndLimitedWhenOn() {
        let lines = (1...150).map { ErrorReport.HistoryLine(when: started, text: "event \($0)") }
        var options = ErrorReport.Options()
        options.historyLines = 100
        let on = ErrorReport.make(run: run(), machine: machine(), kit: nil, history: lines, options: options, now: started)
        #expect(on.markdown.contains("last 100 lines"))
        #expect(on.markdown.contains("event 150"))
        #expect(!on.markdown.contains("event 50\n"))
        options.includeHistory = false
        let off = ErrorReport.make(run: run(), machine: machine(), kit: nil, history: lines, options: options, now: started)
        #expect(!off.markdown.contains("## The kit’s history"))
    }

    @Test func shortNamesAreNotTakenOut() {
        var kit = ErrorReport.Kit(names: ["Mo", "PersonA"])
        kit.test = "Whole genome"
        let report = ErrorReport.make(run: run(toolWords: "Moderate output from PersonA"), machine: machine(), kit: kit, history: [], now: started)
        #expect(report.markdown.contains("Moderate"))
        #expect(!report.markdown.contains("PersonA"))
    }

    @Test func noLogSaysSo() {
        let report = ErrorReport.make(run: run(log: ""), machine: machine(), kit: nil, history: [], now: started)
        #expect(report.markdown.contains("No log was kept for this run."))
    }
}

extension ErrorReportTests {
    @Test func problemReportWithoutARunListsTheLastRuns() {
        let earlier = run(log: "", toolWords: "")
        let report = ErrorReport.make(run: nil, recentRuns: [earlier], machine: machine(), kit: kit(), history: [], now: started)
        #expect(report.markdown.contains("No run failed"))
        #expect(report.markdown.contains("## The kit’s last runs"))
        #expect(!report.markdown.contains("## The log"))
        #expect(!report.markdown.contains("PersonA"))
        #expect(report.json.contains("recentRuns"))
        #expect(!report.json.contains("\"run\""))
    }
}

extension ErrorReportTests {
    /// A problem report carries the kit's problems now and the tools that failed this launch, scrubbed like the rest.
    @Test func problemsAndFailedToolsAreShownWithoutNames() throws {
        let tool = ErrorReport.FailedTool(when: started, purpose: "Statistics of PersonA_Dante_GFX0000001.cram",
                                          command: "samtools coverage /Volumes/Kits/PersonA-GFX0000001/PersonA_Dante_GFX0000001.cram",
                                          status: 1, words: "[E::cram_get_ref] Failed to populate reference for id 0")
        let report = ErrorReport.make(run: nil, machine: machine(), kit: kit(), history: [],
                                      problems: ["Statistics of PersonA_Dante_GFX0000001.cram were not read"], failedTools: [tool], now: started)
        #expect(report.markdown.contains("## The kit’s problems now"))
        #expect(report.markdown.contains("## Tools that failed (this launch)"))
        #expect(report.markdown.contains("cram_get_ref"))
        for word in ["PersonA", "Dante", "GFX0000001", "/Volumes", "4TB"] {
            #expect(!report.markdown.contains(word), "markdown still has \(word)")
            #expect(!report.json.contains(word), "json still has \(word)")
        }
        let object = try JSONSerialization.jsonObject(with: Data(report.json.utf8)) as? [String: Any]
        #expect(object?["version"] as? Int == 2)
        #expect((object?["problems"] as? [String])?.count == 1)
        #expect((object?["failedTools"] as? [[String: Any]])?.first?["status"] as? Int == 1)
    }
}
