import AppKit
import Foundation
import GenACGTKit

extension AppModel {
    /// The failure banner's Make Error Report…: the last failed run as two files, `<name>.md` (read first) and `<name>.json`, saved where
    /// the person chooses; then Report on GitHub… opens a new issue with the report on the clipboard, or Show in Finder. Nothing
    /// is sent by GenACGT: the person decides whether to post it. The report holds the kit's facts and this Mac's, the run's log
    /// excerpt, the kit's problems now, the tools that failed this launch, and the kit's history; names of the kit, the
    /// person, the lab, and the files are taken out.
    func makeErrorReport() {
        guard let record = runs.lastFailedRecord else {
            errorMessage = "No run has failed in this session, so there is no error report to make."
            return
        }
        saveReport(failed: record, session: sessions.first { $0.id == record.sessionID })
    }

    /// Help › Make Problem Report… (⌥⌘/): the one report in the menus (21 December 2026, the person: Run's Make Error Report
    /// went, it made the same report). When the open kit's last run failed, it is that run's report; otherwise the report for a
    /// problem that is not a failed run (a kit that does not open, a result that looks wrong): its last runs, its problems, the
    /// tools that failed, its history, this Mac.
    func makeProblemReport() {
        if let record = runs.lastFailedRecord, record.sessionID == selectedSession?.id {
            saveReport(failed: record, session: selectedSession)
        } else {
            saveReport(failed: nil, session: selectedSession)
        }
    }

    private func saveReport(failed record: RunRecord?, session: WGSSession?) {
        let version = AppUpdater.shownText
        func reportRun(_ record: RunRecord, log: String) -> ErrorReport.Run {
            ErrorReport.Run(title: record.title, kind: record.kind.rawValue, status: record.status.rawValue,
                            started: record.startedAt, finished: record.finishedAt, toolWords: record.message, log: log)
        }
        let run = record.map { reportRun($0, log: runLog($0) ?? "") }
        let recent = record != nil ? [] : session.map { session in
            ((try? vault.runs(for: session.id)) ?? []).sorted { $0.startedAt > $1.startedAt }.prefix(10).map { reportRun($0, log: "") }
        } ?? []

        let profile = hardware.profile
        let machine = ErrorReport.Machine(model: profile.model, memoryGB: Int(profile.physicalMemory >> 30),
                                          cores: profile.totalCores, performanceCores: profile.performanceCores,
                                          macOS: ProcessInfo.processInfo.operatingSystemVersionString, appVersion: version,
                                          freeTempGB: freeGigabytes(session?.tempFolder),
                                          freeResultsGB: freeGigabytes(session?.kitResultsFolder ?? sharedFolder(.output)))

        var kit: ErrorReport.Kit?
        var history: [ErrorReport.HistoryLine] = []
        var problems: [String] = []
        if let session {
            let card = kitCard(for: session)
            let names = reportNames(for: session)
            kit = ErrorReport.Kit(test: card[.testType], build: card[.sourceBuild], coverage: Self.number(card[.coverage]),
                                  readLength: Self.wholeNumber(card[.readLength]), readPairs: Self.wholeNumber(card[.readPairs]),
                                  sequencer: card[.instrument], names: names)
            kit?.reference = session.reportID
            let events = (try? vault.events(for: session.id)) ?? []
            history = events.sorted { $0.at < $1.at }.map {
                ErrorReport.HistoryLine(when: $0.at, text: $0.detail.isEmpty ? $0.title : "\($0.title): \($0.detail)")
            }
            // What stands in the kit's way now, as its page shows it (the history holds no failed tries).
            if let workspace, workspace.sessionID == session.id {
                problems = self.problems(workspace, session: session).map { "\($0.title). \($0.detail)" }
            }
        }
        // The tools that ended with an error this launch (Activity), the last ten: what the history no longer holds.
        let failedTools = ToolLog.shared.snapshot().done.filter { ($0.status ?? 0) != 0 }.prefix(10).map { entry in
            ErrorReport.FailedTool(when: entry.ended ?? entry.started, purpose: entry.purpose ?? "", command: entry.command,
                                   status: entry.status ?? 0, words: entry.message ?? "")
        }

        let report = ErrorReport.make(run: run, recentRuns: Array(recent), machine: machine, kit: kit, history: history,
                                      problems: problems, failedTools: Array(failedTools))

        let panel = NSSavePanel()
        panel.nameFieldStringValue = record == nil ? "GenACGT problem report.md" : "GenACGT error report.md"
        panel.canCreateDirectories = true
        panel.message = said("Saves the report as two files: the .md to read and the .json for a program.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = url.deletingPathExtension()
        let markdown = base.appendingPathExtension("md")
        let json = base.appendingPathExtension("json")
        do {
            try Data(report.markdown.utf8).write(to: markdown, options: .atomic)
            try Data(report.json.utf8).write(to: json, options: .atomic)
        } catch {
            errorMessage = "Unable to save the error report: \(error.localizedDescription)"
            return
        }
        let alert = NSAlert()
        alert.messageText = "Report Saved"
        alert.informativeText = "It holds no names, no paths, and no genotype data" + (session.map { ": the kit is called \($0.reportID) in it (its History says so)" } ?? "") + ". Read it before you send it. Report on GitHub puts it on the clipboard and opens a new public issue to paste it into."
        // Reports go to GitHub Issues only (26 and 30 November 2026, the person's choice): no e-mail address exists for them.
        let github = AppUpdater.repository
        if github != nil { alert.addButton(withTitle: "Report on GitHub…") }
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Done")
        let button = Int(alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        let opensIssue = github != nil && button == 0
        let showsFiles = button == (github != nil ? 1 : 0)
        if opensIssue, let github {
            // A new issue in the app's repository: the report goes on the clipboard to paste, since an address can't carry
            // it whole; the person reads it there and sends it, or does not.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report.markdown, forType: .string)
            let title = record.map { "Run failed: \(ErrorReport.scrub($0.title, names: session.map(reportNames(for:)) ?? [], as: session.map { "<\($0.reportID)>" } ?? "<name>"))" } ?? "Problem report"
            var parts = URLComponents(string: "https://github.com/\(github)/issues/new")!
            parts.queryItems = [URLQueryItem(name: "template", value: "problem_report.md"), URLQueryItem(name: "title", value: title)]
            if let url = parts.url { NSWorkspace.shared.open(url) }
        } else if showsFiles {
            NSWorkspace.shared.activateFileViewerSelecting([markdown, json])
        }
    }


    /// What a report must not say of a kit: its name, kit ID, person, lab, the Source files' names (a file name often
    /// carries the person's), and its haplogroups, which are genetic data (26 November 2026: a run's title named the
    /// person and the kit in the copied report, and the history kept R-Y254645 and H49a4).
    func reportNames(for session: WGSSession) -> [String] {
        let card = kitCard(for: session)
        let identity = kit(for: session)
        var names = [session.name, identity.kitID, card[.person], card[.yHaplogroup], card[.yChip], card[.mtHaplogroup], card[.mtChip]].compactMap { $0 }
        if identity.lab != KitCard.placeholderLab { names.append(identity.lab) }
        if let workspace, workspace.sessionID == session.id {
            names += workspace.inputs.flatMap(\.files).map { $0.deletingPathExtension().lastPathComponent }
            // The files GenACGT made are named after the kit too.
            names += workspace.artifacts.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }
        }
        // A name's parts as well ("Alex-KIT0001" holds "Alex" and "KIT0001").
        names += names.flatMap { $0.split(whereSeparator: { "_-. ".contains($0) }).map(String.init) }.filter { $0.count >= 4 && !["GRCh37", "GRCh38", "FASTQ", "fastq", "CRAM", "cram", "GenACGT"].contains($0) && $0.rangeOfCharacter(from: .letters) != nil && !$0.hasSuffix("x") }
        return Array(Set(names))
    }

    /// The free space of the disk a folder is on, in whole gigabytes; nil when the folder is not known.
    private func freeGigabytes(_ folder: URL?) -> Int? {
        guard let folder, let bytes = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage else { return nil }
        return Int(bytes >> 30)
    }

    /// "18.7x" or "18.7" as a number, nil when there is none.
    private static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.filter { $0.isNumber || $0 == "." })
    }

    private static func wholeNumber(_ text: String?) -> Int? {
        guard let text else { return nil }
        return Int(text.filter(\.isNumber))
    }
}
