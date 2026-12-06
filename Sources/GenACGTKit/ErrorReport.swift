import Foundation

/// An error report a person can send to the developer, hand to an agent, or give to someone who can help: one text in Markdown
/// (`report.md`, read first) and the same facts in JSON (`report.json`, fixed keys for a program to read). It is made from plain
/// values the app passes in, so no database, view, or file is touched here, and it holds no genotype data: the log's lines, the
/// kit's history, its problems, and the tools that failed are scrubbed, and every name the caller lists (the kit's name, the
/// person, the lab, the kit ID, the sample) is taken out wherever it appears. GenACGT sends nothing: the app saves the two
/// files and the person decides who gets them.
public enum ErrorReport {
    /// The failed (or stopped) run, as the app's record holds it.
    public struct Run: Sendable, Equatable {
        public var title: String
        /// "align", "export"… as the run's kind.
        public var kind: String
        /// "failed", "cancelled", "interrupted", "succeeded".
        public var status: String
        public var started: Date
        public var finished: Date?
        /// The tool's own words, as the run recorded them (the last message of the step that failed).
        public var toolWords: String
        /// The run's whole log as kept, for the excerpt; empty when none was kept.
        public var log: String

        public init(title: String, kind: String, status: String, started: Date, finished: Date?, toolWords: String, log: String) {
            self.title = title; self.kind = kind; self.status = status; self.started = started
            self.finished = finished; self.toolWords = toolWords; self.log = log
        }
    }

    /// This Mac, in words a person would say (no names of the Mac's owner).
    public struct Machine: Sendable, Equatable {
        public var model: String
        public var memoryGB: Int
        public var cores: Int
        public var performanceCores: Int?
        public var macOS: String
        public var appVersion: String
        /// Free space on the disks that hold Temp and Results, in gigabytes, when known.
        public var freeTempGB: Int?
        public var freeResultsGB: Int?

        public init(model: String, memoryGB: Int, cores: Int, performanceCores: Int?, macOS: String, appVersion: String,
                    freeTempGB: Int?, freeResultsGB: Int?) {
            self.model = model; self.memoryGB = memoryGB; self.cores = cores; self.performanceCores = performanceCores
            self.macOS = macOS; self.appVersion = appVersion; self.freeTempGB = freeTempGB; self.freeResultsGB = freeResultsGB
        }
    }

    /// The kit the run was for, as facts (no names): what the files are and how big.
    public struct Kit: Sendable, Equatable {
        /// "Whole genome", "Microarray · 640,000 SNPs", "Y cut", "Big Y-700".
        public var test: String?
        public var build: String?
        public var coverage: Double?
        public var readLength: Int?
        public var readPairs: Int?
        public var sequencer: String?
        /// Words to take out of every text in the report: the kit's name, the person, the lab, the kit ID, the sample.
        public var names: [String]
        /// The kit's report number (`WGSSession.reportID`), said where its names were.
        public var reference: String? = nil

        public init(test: String? = nil, build: String? = nil, coverage: Double? = nil, readLength: Int? = nil, readPairs: Int? = nil,
                    sequencer: String? = nil, names: [String] = []) {
            self.test = test; self.build = build; self.coverage = coverage; self.readLength = readLength
            self.readPairs = readPairs; self.sequencer = sequencer; self.names = names
        }
    }

    /// One line of the kit's history, newest last.
    public struct HistoryLine: Sendable, Equatable {
        public var when: Date
        public var text: String

        public init(when: Date, text: String) { self.when = when; self.text = text }
    }

    /// A tool that ended with an error this launch (Activity): what it was for, its command, and its last words.
    public struct FailedTool: Sendable, Equatable {
        public var when: Date
        /// Why it ran: "Statistics of X.cram", a run's title.
        public var purpose: String
        public var command: String
        public var status: Int32
        /// The last lines it wrote to stderr.
        public var words: String

        public init(when: Date, purpose: String, command: String, status: Int32, words: String) {
            self.when = when; self.purpose = purpose; self.command = command; self.status = status; self.words = words
        }
    }

    public struct Options: Sendable, Equatable {
        /// Lines of the log in the excerpt when the full log is not included: the window round the first error.
        public var excerptLines: Int
        /// The whole log instead of the excerpt.
        public var includeFullLog: Bool
        /// The kit's history, the last lines of it.
        public var includeHistory: Bool
        public var historyLines: Int

        public init(excerptLines: Int = 50, includeFullLog: Bool = false, includeHistory: Bool = true, historyLines: Int = 100) {
            self.excerptLines = excerptLines; self.includeFullLog = includeFullLog
            self.includeHistory = includeHistory; self.historyLines = historyLines
        }
    }

    public struct Report: Sendable, Equatable {
        public var markdown: String
        public var json: String
    }

    /// The report's two files, from the facts. `run` is nil for a problem that is not a run's (Help › Make Problem Report…):
    /// the report then lists the kit's last runs. `problems` are what stands in the kit's way now (its Problems), `failedTools`
    /// the tools that ended with an error this launch. `now` is the time it was made.
    public static func make(run: Run?, recentRuns: [Run] = [], machine: Machine, kit: Kit?, history: [HistoryLine],
                            problems: [String] = [], failedTools: [FailedTool] = [],
                            options: Options = Options(), now: Date = Date()) -> Report {
        let names = (kit?.names ?? []).filter { $0.count >= 3 }
        let token = kit?.reference.map { "<\($0)>" } ?? "<name>"
        func clean(_ text: String) -> String { scrub(text, names: names, as: token) }

        let logText = run?.log ?? ""
        let logLines = logText.isEmpty ? [] : logText.components(separatedBy: "\n")
        let excerpt = options.includeFullLog ? (lines: logLines, start: 0, first: firstErrorLine(in: logLines))
            : logExcerpt(logLines, count: options.excerptLines)
        let cleanExcerpt = excerpt.lines.map(clean)
        let explanation = run.flatMap { RunFailure.explain($0.toolWords) }
        let cleanWords = clean(run?.toolWords ?? "")
        let recent: [RecentRun] = recentRuns.map { other in
            RecentRun(title: clean(other.title), kind: other.kind, status: other.status, started: iso(other.started),
                      seconds: other.finished.map { Int($0.timeIntervalSince(other.started).rounded()) })
        }
        let historyLines = options.includeHistory ? Array(history.suffix(options.historyLines)) : []
        let cleanHistory = historyLines.map { (time: iso($0.when), text: clean($0.text)) }
        let cleanProblems = problems.map(clean)
        let cleanTools = failedTools.map { tool in
            (time: iso(tool.when), purpose: clean(tool.purpose), command: clean(tool.command), status: tool.status, words: clean(tool.words))
        }

        let markdown = markdownText(run: run, recent: recent, machine: machine, kit: kit, explanation: explanation,
                                    toolWords: cleanWords, excerpt: cleanExcerpt, excerptFirst: excerpt.first,
                                    logTotal: logLines.count, fullLog: options.includeFullLog,
                                    end: End(history: cleanHistory, historyShown: options.includeHistory, problems: cleanProblems, tools: cleanTools),
                                    now: now, clean: clean)

        var json: [String: Any] = [
            "format": "GenACGT error report",
            "version": 2,
            "created": iso(now),
            "genotypeData": false,
            "app": ["version": machine.appVersion],
            "failure": compact([
                "toolWords": cleanWords,
                "shown": explanation?.what,
                "fix": explanation?.fix,
            ]),
            "log": [
                "lines": logLines.count,
                "full": options.includeFullLog,
                "text": cleanExcerpt,
            ].merging(compact(["firstErrorLine": excerpt.first.map { $0 + 1 }])) { current, _ in current },
            "machine": compact([
                "model": machine.model,
                "memoryGB": machine.memoryGB,
                "cores": machine.cores,
                "performanceCores": machine.performanceCores,
                "macOS": machine.macOS,
                "freeTempGB": machine.freeTempGB,
                "freeResultsGB": machine.freeResultsGB,
            ]),
            "history": cleanHistory.map { ["time": $0.time, "text": $0.text] },
        ]
        if !cleanProblems.isEmpty { json["problems"] = cleanProblems }
        if !cleanTools.isEmpty {
            json["failedTools"] = cleanTools.map { tool in
                ["time": tool.time, "purpose": tool.purpose, "command": tool.command, "status": Int(tool.status), "words": tool.words] as [String: Any]
            }
        }
        if let run {
            json["run"] = compact([
                "title": clean(run.title),
                "kind": run.kind,
                "status": run.status,
                "started": iso(run.started),
                "finished": run.finished.map(iso),
                "seconds": run.finished.map { Int($0.timeIntervalSince(run.started).rounded()) },
            ])
        }
        if !recent.isEmpty {
            json["recentRuns"] = recent.map { item in
                compact(["title": item.title, "kind": item.kind, "status": item.status, "started": item.started, "seconds": item.seconds])
            }
        }
        if let kit {
            json["kit"] = compact([
                "reference": kit.reference,
                "test": kit.test.map(clean),
                "build": kit.build,
                "coverage": kit.coverage.map { String(format: "%.1fx", $0) },
                "readLength": kit.readLength,
                "readPairs": kit.readPairs,
                "sequencer": kit.sequencer.map(clean),
            ])
        }
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return Report(markdown: markdown, json: String(decoding: data, as: UTF8.self))
    }

    /// The part of the log a person needs: the lines from ten before the first error, `count` of them in all; the last
    /// `count` lines when no error line is found. `start` is the index of the excerpt's first line in `lines`, `first` the
    /// index of the first error line (nil when none).
    public static func logExcerpt(_ lines: [String], count: Int) -> (lines: [String], start: Int, first: Int?) {
        guard !lines.isEmpty, count > 0 else { return ([], 0, nil) }
        let first = firstErrorLine(in: lines)
        let start: Int
        if let first {
            start = min(max(0, first - 10), max(0, lines.count - count))
        } else {
            start = max(0, lines.count - count)
        }
        let end = min(lines.count, start + count)
        return (Array(lines[start..<end]), start, first)
    }

    /// The first line that reads as an error, by the words tools use for one.
    public static func firstErrorLine(in lines: [String]) -> Int? {
        let words = ["error", "failed", "fatal", "abort", "no space left", "permission denied", "not permitted", "killed",
                     "terminated", "cannot", "can't", "unable", "truncated", "eof marker", "[e::"]
        return lines.firstIndex { line in
            let lower = line.lowercased()
            return words.contains { lower.contains($0) }
        }
    }

    /// Takes paths and long numbers out first (`RunFailure.scrubbed`: a path keeps only its ending), then the names, longest
    /// first and in any case, each as "<name>". Paths go first so a name inside a path cannot break the path's pattern.
    public static func scrub(_ text: String, names: [String], as token: String = "<name>") -> String {
        var result = RunFailure.scrubbed(text)
        for name in names.sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: name, with: token, options: [.caseInsensitive])
        }
        return result
    }

    // MARK: Markdown

    /// One of the kit's last runs, as the report lists it.
    struct RecentRun {
        var title: String
        var kind: String
        var status: String
        var started: String
        var seconds: Int?
    }

    /// What closes every report, scrubbed: the kit's history, its problems now, and the tools that failed this launch.
    struct End {
        var history: [(time: String, text: String)]
        var historyShown: Bool
        var problems: [String]
        var tools: [(time: String, purpose: String, command: String, status: Int32, words: String)]
    }

    private static func markdownText(run: Run?, recent: [RecentRun], machine: Machine, kit: Kit?, explanation: RunFailure.Explanation?,
                                     toolWords: String, excerpt: [String], excerptFirst: Int?, logTotal: Int, fullLog: Bool,
                                     end: End, now: Date, clean: (String) -> String) -> String {
        var out: [String] = []
        out.append("# GenACGT error report")
        out.append("")
        out.append("This report holds no genotype data and no names of people, labs, or kits. Read “What happened” first.")
        out.append("Made \(iso(now)) by GenACGT \(machine.appVersion) on \(machine.macOS).")
        out.append("")

        out.append("## What happened")
        out.append("")
        if let run {
            let ended: String
            if let finished = run.finished {
                ended = ", \(run.status) after \(duration(finished.timeIntervalSince(run.started)))"
            } else {
                ended = ", \(run.status)"
            }
            out.append("“\(clean(run.title))” (\(run.kind)) started \(iso(run.started))\(ended).")
            out.append("")
            if let explanation {
                out.append(explanation.what)
                out.append("")
                out.append("Suggested fix: \(explanation.fix)")
            } else {
                out.append("GenACGT does not know this message yet. The tool’s words below say what it reported.")
            }
        } else {
            out.append("No run failed: this report was made from Help › Make Problem Report…. The person’s own words about the")
            out.append("problem are in the message this file came with. The kit’s last runs, its problems, the tools that failed, and its")
            out.append("history below show what was done.")
        }
        out.append("")

        if !recent.isEmpty {
            out.append("## The kit’s last runs")
            out.append("")
            for item in recent {
                let time = item.seconds.map { ", \(duration(TimeInterval($0)))" } ?? ""
                out.append("- \(item.started) “\(item.title)” (\(item.kind)): \(item.status)\(time)")
            }
            out.append("")
        }

        guard run != nil else { return finish(out, machine: machine, kit: kit, end: end, clean: clean) }

        out.append("## The tool’s words")
        out.append("")
        out.append(fence(toolWords.isEmpty ? "(none recorded)" : toolWords))
        out.append("")

        out.append("## The log")
        out.append("")
        if logTotal == 0 {
            out.append("No log was kept for this run.")
        } else {
            let what = fullLog ? "The whole log" : "An excerpt"
            let firstText = excerptFirst.map { "the first error is at line \($0 + 1)" } ?? "no line reads as an error; the last lines are shown"
            out.append("\(what): \(excerpt.count) of \(logTotal) lines; \(firstText).")
            out.append("")
            out.append(fence(excerpt.joined(separator: "\n")))
        }
        out.append("")

        return finish(out, machine: machine, kit: kit, end: end, clean: clean)
    }

    /// The kit's problems and the tools that failed, the kit, this Mac, and the kit's history: the end of every report.
    private static func finish(_ lines: [String], machine: Machine, kit: Kit?, end: End, clean: (String) -> String) -> String {
        var out = lines
        if !end.problems.isEmpty {
            out.append("## The kit’s problems now")
            out.append("")
            for problem in end.problems { out.append("- \(problem)") }
            out.append("")
        }
        if !end.tools.isEmpty {
            out.append("## Tools that failed (this launch)")
            out.append("")
            for tool in end.tools {
                out.append("- \(tool.time) \(tool.purpose.isEmpty ? "" : "“\(tool.purpose)”: ")exit \(tool.status)")
                out.append("")
                out.append(fence("$ " + tool.command + (tool.words.isEmpty ? "" : "\n" + tool.words)))
                out.append("")
            }
        }
        if let kit {
            out.append("## The kit")
            out.append("")
            if let reference = kit.reference { out.append("- Kit: \(reference) (GenACGT’s number for it; its owner sees which kit that is in its History)") }
            if let test = kit.test { out.append("- Test: \(clean(test))") }
            if let build = kit.build { out.append("- Build: \(build)") }
            if let coverage = kit.coverage { out.append(String(format: "- Coverage: %.1fx", coverage)) }
            if let readLength = kit.readLength { out.append("- Read length: \(readLength) bp") }
            if let readPairs = kit.readPairs { out.append("- Read pairs: \(readPairs)") }
            if let sequencer = kit.sequencer { out.append("- Sequencer: \(clean(sequencer))") }
            out.append("")
        }

        out.append("## This Mac")
        out.append("")
        let cores = machine.performanceCores.map { " (\($0) performance)" } ?? ""
        out.append("- Model: \(machine.model), \(machine.cores) cores\(cores), \(machine.memoryGB) GB memory")
        out.append("- macOS: \(machine.macOS)")
        out.append("- GenACGT: \(machine.appVersion)")
        if let temp = machine.freeTempGB { out.append("- Free space on Temp’s disk: \(temp) GB") }
        if let results = machine.freeResultsGB { out.append("- Free space on Results’ disk: \(results) GB") }
        out.append("")

        if end.historyShown && !end.history.isEmpty {
            out.append("## The kit’s history (last \(end.history.count) lines)")
            out.append("")
            for line in end.history { out.append("- \(line.time) \(line.text)") }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    private static func fence(_ text: String) -> String {
        "````\n" + text + "\n````"
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours > 0 { return "\(hours) h \(minutes) min" }
        if minutes > 0 { return "\(minutes) min \(rest) s" }
        return "\(rest) s"
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// Drops the nil values, so the JSON carries only what is known.
    private static func compact(_ values: [String: Any?]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in values {
            if let value { result[key] = value }
        }
        return result
    }
}
