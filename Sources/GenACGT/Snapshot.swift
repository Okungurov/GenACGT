import os
import GenACGTKit
import AppKit
import PDFKit
import IOKit.pwr_mgt
import UniformTypeIdentifiers
import SwiftUI

/// Screenshot mode for agents.
///   APP_STORE=/tmp/test.store APP_SNAPSHOT=/tmp/shots /Applications/GenACGT.app/Contents/MacOS/GenACGT
/// writes <page>-light.png and <page>-dark.png for every sidebar page, and
/// settings-<tab>-light.png and settings-<tab>-dark.png for every Settings tab, then quits.
/// Each PNG gets a <page>-<mode>-layout.json with the grid probes (tools/check-layout.swift).
/// APP_SNAPSHOT_PAGES=session,none limits the pages (none: no session open). Add "settings" to include Settings.
/// Add APP_ACCENT=<id> to see the pages in another accent.
enum Snapshot {
    static func runIfRequested(model: AppModel, openSettings: OpenSettingsAction) {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["APP_SNAPSHOT"], !dir.isEmpty else { return }
        // Snapshots never run against the real database.
        guard Store.isOverridden else {
            print("SNAPSHOT refused: set APP_STORE to a file in /tmp")
            NSApp.terminate(nil)
            return
        }
        let only = env["APP_SNAPSHOT_PAGES"].map { Set($0.split(separator: ",").map(String.init)) }
        Task {
            // A sleeping display gives screencapture nothing. Declaring user
            // activity wakes it; the assertion keeps it on until the run quits.
            var activity: IOPMAssertionID = 0
            IOPMAssertionDeclareUserActivity("Snapshots" as CFString, kIOPMUserActiveLocal, &activity)
            var awake: IOPMAssertionID = 0
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "Snapshots" as CFString, &awake)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? await Task.sleep(for: .seconds(1.5))
            // Seed data runs a real alignment first; wait for it.
            for _ in 0..<600 where model.runs.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            await model.workspaceLoaded()
            // Fixed graphs at the bottom: the memory in use now, a made-up CPU wave.
            model.hardware.simulate(memory: model.hardware.memory)
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                // APP_SNAPSHOT_WIDTH=900: the main window that wide, to see how the page fits a small window.
                if let width = ProcessInfo.processInfo.environment["APP_SNAPSHOT_WIDTH"].flatMap(Double.init),
                   let main = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) {
                    main.setContentSize(NSSize(width: width, height: main.contentLayoutRect.height))
                }
                // APP_SNAPSHOT_SESSION=<name>: that session instead of the first.
                let wanted = ProcessInfo.processInfo.environment["APP_SNAPSHOT_SESSION"]
                if let first = wanted.flatMap({ name in model.sessions.first { $0.name == name } }) ?? model.sessions.first, only?.contains("session") ?? true {
                    model.selection = .session(first.id)
                    try? await Task.sleep(for: .seconds(0.8))
                    // Statistics still being read (a real kit's file): wait for them, up to a minute.
                    for _ in 0..<120 where !model.statsStore.measuringSince.isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
                    try? await Task.sleep(for: .seconds(0.5))
                    capture(to: "\(dir)/session-\(mode).png")
                }
                if only?.contains("none") ?? true {
                    model.selection = nil
                    try? await Task.sleep(for: .seconds(0.8))
                    capture(to: "\(dir)/none-\(mode).png")
                }
            }
            if let first = model.sessions.first {
                await sessionPages(model: model, session: first.id, dir: dir, only: only)
            }
            if only == nil || only?.contains("settings") == true {
                let main = NSApp.windows.first { $0.canBecomeMain && !$0.isSheet }
                // References shows an index offered for download: the seed's bwa index, as the list would offer one.
                if let folder = model.sharedFolder(.reference) {
                    model.indexDownloads.override = IndexCatalog(indexes: ReferenceGuardian.fastaFiles(in: folder).map {
                        IndexCatalog.Entry(fasta: $0.lastPathComponent, fastaBytes: InputScanner.size($0), fastaMD5: "", engine: AlignerEngine.bwaMem.rawValue,
                                           tool: "bwa", url: URL(fileURLWithPath: "/dev/null"), bytes: 3_100_000_000, sha256: "", files: [:])
                    })
                }
                openSettings()
                try? await Task.sleep(for: .seconds(1))
                for mode in ["light", "dark"] {
                    NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                    for tab in SettingsTab.allCases {
                        model.settingsTab = tab
                        try? await Task.sleep(for: .seconds(0.8))
                        let settings = NSApp.windows.first { $0.isVisible && $0 !== main && !$0.isSheet }
                        capture(to: "\(dir)/settings-\(tab.rawValue)-\(mode).png", window: settings)
                    }
                }
            }
            // dock: the Dock icon sequencing its ladder (DockReader): the icon coming alive, the flow under way, the work
            // ending at 3 s and the strand coming to rest on the icon, then Reduce Motion at half done.
            if only?.contains("dock") ?? true {
                let strand = DockReader.strand(haplogroupData: model.tools.haplogroupData)
                let landing = DockReading.Landing(stoppingAt: 3)
                let moments = [0, 0.6, 1.2, 2.4] + [0.3, 0.6, 0.85, 1].map { landing.stop + landing.duration * $0 }
                // The icon in this Mac's icon style, then any other look given as PNGs (APP_SNAPSHOT_DOCK_ICONS=a.png:b.png,
                // icons of 1024 with macOS’s margin, as tools/icon_review.sh --dock writes): one row each.
                let others = (ProcessInfo.processInfo.environment["APP_SNAPSHOT_DOCK_ICONS"] ?? "").split(separator: ":").compactMap { NSImage(contentsOfFile: String($0)) }
                saveStrip(([DockReader.appIcon] + others).map {
                    DockReader.pictures(icon: $0, size: 128, at: moments, strand: strand, landing: landing)
                }, to: "\(dir)/dock-reading.png")
                // The same in motion at the Dock's own pace, from the start to half a second at rest, every look side by
                // side (dock-reading.gif).
                let pace = 1 / DockReading.framesPerSecond
                let span = (0..<Int(((landing.ends + 0.5) / pace).rounded())).map { Double($0) * pace }
                let looks = ([DockReader.appIcon] + others).map {
                    Array(DockReader.pictures(icon: $0, size: 128, at: span, strand: strand, landing: landing).dropLast())
                }
                saveGIF(looks, delay: pace, to: "\(dir)/dock-reading.gif")
                // What a frame costs this process (the Dock draws it on its side): over a six-hour build, 30 a second.
                let started = Date.now
                _ = DockReader.pictures(icon: DockReader.appIcon, size: 128, at: span + span, strand: strand)
                print("INFO a Dock frame draws in \((Date.now.timeIntervalSince(started) / Double(span.count * 2) * 1000).formatted(.number.precision(.fractionLength(2)))) ms")
            }
            print("SNAPSHOT done \(dir)")
            // An open sheet refuses terminate, and the run would wait forever.
            for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
            NSApp.terminate(nil)
        }
    }

    /// The forensics sheet, the export sheet, and a paused run.
    private static func sessionPages(model: AppModel, session: UUID, dir: String, only: Set<String>?) async {
        model.selection = .session(session)
        await model.workspaceLoaded()
        func sheetWindow() -> NSWindow? { NSApp.windows.first { $0.isSheet && $0.isVisible } }
        if only?.contains("at-work") ?? false { await atWorkGIF(model: model, session: session, dir: dir) }
        // source-gone / source-back: the kit's Source folder taken away (its disk unplugged, the folder deleted), then put back
        // at its path: the page says it is gone, then reads it again by itself (no Change… needed).
        if only?.contains("source-gone") ?? false, let folder = model.selectedSession?.folders[.input]?.url,
           let main = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) {
            let aside = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + "-aside")
            try? FileManager.default.removeItem(at: aside)
            if (try? FileManager.default.moveItem(at: folder, to: aside)) != nil {
                try? await Task.sleep(for: .seconds(4))
                capture(to: "\(dir)/source-gone-light.png", window: main)
                print("SOURCE-GONE inputs \(model.workspace?.inputs.count ?? -1)")
                try? FileManager.default.moveItem(at: aside, to: folder)
                try? await Task.sleep(for: .seconds(8))
                capture(to: "\(dir)/source-back-light.png", window: main)
                let history = ((try? model.vault.events(for: model.selectedSessionID ?? UUID())) ?? []).sorted { $0.at > $1.at }.prefix(3).map(\.title)
                print("SOURCE-BACK inputs \(model.workspace?.inputs.count ?? -1); last history lines: \(history)")
            }
        }
        // source-quality: the kit's Source Quality in its own window.
        if only?.contains("source-quality") ?? true, let session = model.selectedSessionID {
            model.openWindowAction?(id: SourceQualityWindow.id, value: session)
            try? await Task.sleep(for: .seconds(1.5))
            let window = NSApp.windows.first { $0.title.hasPrefix("Source Quality") && $0.isVisible }
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/source-quality-\(mode).png", window: window)
            }
            window?.close()
        }
        // health-preparing: the Health Report window while what it reads with comes (ClinVar, AlphaMissense half-way).
        if only?.contains("health-preparing") ?? true, let session = model.selectedSessionID {
            model.recordHealthConsent(session, person: "A. Example")
            model.health.showPreparing(true)
            model.openWindowAction?(id: HealthReportWindow.id, value: session)
            try? await Task.sleep(for: .seconds(1.5))
            let window = NSApp.windows.first { $0.title.hasPrefix("Health Report") && $0.isVisible }
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/health-preparing-\(mode).png", window: window)
            }
            window?.close()
            model.health.showPreparing(false)
            model.withdrawHealthConsent(session)
        }
        // health-report: the kit's Health Report window (one finding to discuss, one uncertain: a single read), and its
        // PDF with its first two pages as pictures (health-report.pdf, health-report-pdf-1.png, -2.png).
        if only?.contains("health-report") ?? true, let workspace = model.workspace, let source = model.healthSource(workspace) {
            let gjb2 = ClinVarSite(chrom: "13", position: 20763686, ref: "CG", alt: "C", rsid: "rs80338939", gene: "GJB2",
                                   condition: "not provided; Autosomal recessive nonsyndromic hearing loss 1A", significance: "Pathogenic", stars: 3, variation: "17004", frequency: 0.006)
            let hbb = ClinVarSite(chrom: "11", position: 5248232, ref: "T", alt: "A", rsid: "rs334", gene: "HBB",
                                  condition: "Hb SS disease", significance: "Pathogenic", stars: 2, variation: "15333")
            let cftr = ClinVarSite(chrom: "7", position: 117199644, ref: "ATCT", alt: "A", rsid: "rs113993960", gene: "CFTR",
                                   condition: "Cystic fibrosis", significance: "Pathogenic", stars: 3, variation: "7105", frequency: 0.01)
            let report = HealthReport(clinvar: "2026-11-01", build: "GRCh37", checked: 325_384, read: 285_158, findings: [
                HealthFinding(site: gjb2, copies: 1, depth: 38, altReads: 19, fromChip: false),
                HealthFinding(site: cftr, copies: 1, depth: 36, altReads: 18, fromChip: false),
                HealthFinding(site: hbb, copies: 2, depth: 1, altReads: 1, fromChip: false)], fromChip: false)
            model.health.ended(source.url, report: report, error: nil)
            let medicines = MedicinesReport(pharmcatVersion: PharmCAT.version, dataVersion: "2026-07-13", genes: [
                .init(gene: "SLCO1B1", diplotype: "*15/*37", phenotypes: ["Decreased Function"], called: true, uncalledPositions: 0),
                .init(gene: "CYP2C19", diplotype: "*17/*17", phenotypes: ["Ultrarapid Metabolizer"], called: true, uncalledPositions: 0),
                .init(gene: "TPMT", diplotype: "*1/*1", phenotypes: ["Normal Metabolizer"], called: true, uncalledPositions: 0),
                .init(gene: "CYP2D6", diplotype: "Unknown/Unknown", phenotypes: [], called: false, uncalledPositions: 0)], advice: [
                .init(drug: "simvastatin", source: "CPIC", genes: ["SLCO1B1": "Decreased Function"],
                      recommendation: "Prescribe an alternative statin depending on the desired potency. If simvastatin therapy is warranted, limit dose to <20mg/day.",
                      classification: "Strong", implications: ["SLCO1B1: increased risk of myopathy"], population: nil,
                      url: "https://www.clinpgx.org/guidelineAnnotation/PA166105005", pmids: ["35152405"]),
                .init(drug: "citalopram", source: "CPIC", genes: ["CYP2C19": "Ultrarapid Metabolizer"],
                      recommendation: "Consider a clinically appropriate alternative antidepressant not predominantly metabolized by CYP2C19.",
                      classification: "Moderate", implications: ["CYP2C19: increased metabolism"], population: nil,
                      url: "https://www.clinpgx.org/guidelineAnnotation/PA166127638", pmids: ["37032427"])])
            model.health.medicinesEnded(source.url, report: medicines, error: nil)
            model.health.predictionsEnded(source.url, report: PredictionsReport(source: AlphaMissense.source, hits: [
                .init(chrom: "chr7", position: 152265091, ref: "C", alt: "A", uniprot: "Q8NEZ4", transcript: "ENST00000262189.11", protein: "C988F",
                      score: 0.9986, copies: 1, depth: 54, altReads: 27),
                .init(chrom: "chr4", position: 68646035, ref: "G", alt: "C", uniprot: "Q96BD0", transcript: "ENST00000505770.1", protein: "N193K",
                      score: 0.9028, copies: 1, depth: 36, altReads: 18)]), error: nil)
            model.recordHealthConsent(session, person: "A. Example")
            model.openWindowAction?(id: HealthReportWindow.id, value: session)
            try? await Task.sleep(for: .seconds(1.5))
            let window = NSApp.windows.first { $0.title.hasPrefix("Health Report") && $0.isVisible }
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/health-report-\(mode).png", window: window)
            }
            if let session = model.selectedSession, let document = model.healthDocument(workspace, session: session) {
                let data = HealthReportPDF.render(document)
                try? data.write(to: URL(fileURLWithPath: "\(dir)/health-report.pdf"))
                if let pdf = PDFDocument(data: data) {
                    for index in 0..<min(2, pdf.pageCount) {
                        guard let page = pdf.page(at: index) else { continue }
                        let image = page.thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)   // grid: ok A4 at 2x for a look
                        if let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                           let png = bitmap.representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: "\(dir)/health-report-pdf-\(index + 1).png"))
                        }
                    }
                }
                // health-export: Export PDF…'s preview with its options and Save….
                for mode in ["light", "dark"] {
                    NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
                    sheet.title = "Export Health Report"
                    sheet.contentView = NSHostingView(rootView: NavigationStack {
                        ExportHealthReportSheet(document: document, sessionID: session.id, folder: HealthReportWindow.defaultFolder(session)) { _ in }
                    }.environment(model))
                    sheet.center()
                    sheet.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(1.2))
                    capture(to: "\(dir)/health-export-\(mode).png", window: sheet)
                    sheet.orderOut(nil)
                }
            }
            window?.close()
            model.withdrawHealthConsent(session)
            FileResults.remove("health", for: source.url)
        }
        // haplo-header: the session header once a Y and an mtDNA haplogroup are found (yleaf only, no YFull tree).
        if only?.contains("haplo-header") ?? true, let workspace = model.workspace, let source = model.statsStore.current(workspace) {
            let y = YHaplogroup(haplogroup: "E1b1b1a1b1a", short: "E-V13", notBelow: ["L17"], quality: 0.99, deepest: "E1b1b1a1b1a", calledMarkers: 64161, derivedMarkers: 1262)
            var shown = HaplogroupResults(y: y, mt: MTHaplogroup(haplogroup: "N1a1a1a1", quality: 0.91, variants: 38))
            shown.yfull = YFullHaplogroup(branch: "E-Y328283", path: ["E-V13", "E-Z1057", "E-Y328283"], derived: 36, ancestral: 0, pathAgreement: 0.97,
                                          notIn: [], unread: 0, tmrca: 200, treeVersion: "14.06.0")
            shown.chip = "23andMe v5"
            shown.yChip = y
            // The mitochondrion on YFull's MTree, and the chip's name haplogrep gave on PhyloTree: "N1a1a1>N1a1a1a1".
            shown.mtYFull = try? JSONDecoder().decode(YFullMTHaplogroup.self, from: JSONSerialization.data(withJSONObject: [
                "branch": "N1a1a1a1", "treeVersion": "1.04", "derived": 38, "ancestral": 0, "notIn": [String](), "walk": YFullMTHaplogroup.currentWalk,
                "path": ["L3", "N", "N1", "N1a", "N1a1", "N1a1a", "N1a1a1", "N1a1a1a", "N1a1a1a1"]]))
            shown.mtChip = MTHaplogroup(haplogroup: "N1a1a1", quality: 0.95, variants: 21)
            shown.save(for: source.url)
            model.haploStore.forget(source)
            model.haploStore.load(source)
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/haplo-header-\(mode).png")
            }
            FileResults.remove("haplogroups", for: source.url)
            model.haploStore.forget(source)
        }
        for mode in ["light", "dark"] {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            if only?.contains("forensics-sheet") ?? true, let input = model.workspace?.inputs.first {
                model.forensicsInput = input
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/forensics-sheet-\(mode).png", window: sheetWindow())
                model.forensicsInput = nil
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("edit-sheet") ?? true {
                model.showsEditSheet = true
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/edit-sheet-\(mode).png", window: sheetWindow())
                model.showsEditSheet = false
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("stats-sheet") ?? true {
                for _ in 0..<50 where model.statsStore.stats.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                model.statsStore.showsTable = true
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/stats-sheet-\(mode).png", window: sheetWindow())
                model.statsStore.showsTable = false
                try? await Task.sleep(for: .seconds(0.6))
            }
            // genome-gif: a build's chromosomes filling in its colour, one row per build, in motion (genome-fill.gif).
            if only?.contains("genome-gif") ?? false {
                let contigs = BuildDetector.primaryOrder.enumerated().map { index, name in
                    Contig(name: "chr" + name, length: name == "MT" ? 16_569 : max(48_000_000, 248_000_000 - index * 9_000_000))
                }
                let regions = Pipelines.genomeRegions(contigs)
                let steps = 60
                var frames: [CGImage] = []
                for mode in [ColorScheme.light] {
                    for step in 0...steps {
                        let done = regions.count * step / steps
                        let view = VStack(alignment: .leading, spacing: Space.md) {
                            ForEach(["T2T", "GRCh38", "GRCh37"], id: \.self) { build in
                                let map = GenomeProgress.pieces(regions, contigs: contigs, finished: done, parallel: 12, assembly: build)
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    Text("\(build) · \(map.currentText.map { "reading \($0)" } ?? "done")").font(.callout)
                                    GenomeStrip(genome: map)
                                }
                            }
                        }
                        .padding(Space.margin).frame(width: 560).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, mode)
                        let renderer = ImageRenderer(content: view)
                        renderer.scale = 2
                        if let image = renderer.cgImage { frames.append(image) }
                    }
                }
                if let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(dir)/genome-fill.gif") as CFURL, UTType.gif.identifier as CFString, frames.count, nil) {
                    CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
                    for frame in frames {
                        CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary)
                    }
                    if CGImageDestinationFinalize(gif) { print("SNAPSHOT \(dir)/genome-fill.gif") }
                }
            }
            // disk-gauge: the bottom bar's Disk while a run writes: 40% used before it, its room of 20% framed, filled 0, 50%
            // and 100% with A C G T; each at its size and four times larger, light and dark.
            if only?.contains("disk-gauge") ?? false {
                let tb: Int64 = 1 << 40
                let reservation = WorkReservation(folder: URL(fileURLWithPath: "/"), bytes: tb / 5, freeAtStart: tb * 6 / 10)
                for mode in [ColorScheme.light, .dark] {
                    let view = VStack(alignment: .leading, spacing: Space.md) {
                        ForEach([0.0, 0.3, 0.6, 1.0], id: \.self) { done in
                            let disk = DiskSpace(free: reservation.freeAtStart - Int64(Double(reservation.bytes) * done), total: tb, volume: "Macintosh HD")
                            HStack(spacing: Space.lg) {
                                ReservedDiskGauge(disk: disk, reservation: reservation)
                                ReservedDiskGauge(disk: disk, reservation: reservation).scaleEffect(4).frame(width: 224, height: 24)
                                Text("\(Int(done * 100))% written").font(.caption).fixedSize()
                            }
                        }
                    }
                    .padding(Space.margin).environment(\.colorScheme, mode)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
                    window.title = "Disk"
                    window.appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
                    window.contentView = NSHostingView(rootView: view)
                    window.setContentSize(window.contentView?.fittingSize ?? NSSize(width: 420, height: 160))
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(0.8))
                    capture(to: "\(dir)/disk-gauge-\(mode == .dark ? "dark" : "light").png", window: window)
                    window.orderOut(nil)
                }
            }
            // active-badge: Active while a run goes, as the title bar shows it (only then), at its widest, a middle and its
            // narrowest, in a row as tall as the title bar's items, light and dark.
            if only?.contains("active-badge") ?? false {
                let run = Activity(kind: "Run", line: "about 24 min left · 44% · Build GRCh38 with minibwa", fraction: 0.44,
                                   help: "Build GRCh38 with minibwa", tool: "minibwa map", kit: "GFX0000001", reference: .grch38, short: "24 min")
                for mode in [ColorScheme.light, .dark] {
                    let view = VStack(alignment: .leading, spacing: Space.sm) {
                        ForEach([ActiveBadge.widest, 260, ActiveBadge.narrowestWithKit], id: \.self) { width in
                            BusyBadge(activity: run, width: width).frame(height: 28).border(.quaternary)
                        }
                    }
                    .padding(Space.margin).environment(\.colorScheme, mode)
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
                    window.title = "Active"
                    window.appearance = NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
                    window.contentView = NSHostingView(rootView: view)
                    window.setContentSize(window.contentView?.fittingSize ?? NSSize(width: 500, height: 160))
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(for: .seconds(0.8))
                    capture(to: "\(dir)/active-badge-\(mode == .dark ? "dark" : "light").png", window: window)
                    window.orderOut(nil)
                }
            }
            // genome-strip: the genome filling in each build's colour (ACGT), as a run's card shows it, in a window of its own.
            if only?.contains("genome-strip") ?? false {
                let contigs = BuildDetector.primaryOrder.enumerated().map { index, name in
                    Contig(name: "chr" + name, length: name == "MT" ? 16_569 : max(48_000_000, 248_000_000 - index * 9_000_000))
                }
                let regions = Pipelines.genomeRegions(contigs)
                let rows: [(String, Int)] = [("T2T", 40), ("GRCh38", 90), ("GRCh37", 130), ("hg19", regions.count)]
                let view = VStack(alignment: .leading, spacing: Space.md) {
                    ForEach(rows, id: \.0) { row in
                        let map = GenomeProgress.pieces(regions, contigs: contigs, finished: row.1, parallel: 12, assembly: row.0)
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("\(row.0) · \(map.currentText.map { "reading \($0)" } ?? "done")").font(.callout)
                            ProgressView(value: Double(row.1) / Double(regions.count)).tint(ReferenceBuild(text: row.0)?.color)
                            GenomeStrip(genome: map)
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // The tests' colours beside the builds', as TestKindBadge draws them.
                    HStack(spacing: Space.xs) {
                        ForEach([("WGS", TestKind.genome), ("WGS", .lowPass), ("Chip", .chip), ("Big Y-700", .onBuild(.grch38)), ("Capture", .capture), ("Strelka", .onBuild(.t2t)), ("WGS", .mixed), ("WGS", .cutOut)], id: \.1) { text, kind in
                            Text(text).font(.caption2.weight(.bold)).foregroundStyle(Palette.test(kind))
                        }
                        ForEach(ReferenceBuild.allCases, id: \.self) { BuildTag(build: $0) }
                    }
                    .padding(Space.margin)
                }
                .padding(Space.margin).frame(width: 560)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
                window.title = "Genome"
                window.contentView = NSHostingView(rootView: view)
                window.setContentSize(window.contentView?.fittingSize ?? NSSize(width: 560, height: 320))
                window.center()
                window.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .seconds(0.8))
                capture(to: "\(dir)/genome-strip-\(mode).png", window: window)
                window.orderOut(nil)
            }
            // busy: the title bar while a run goes (a short sleep stands in for a build).
            if only?.contains("busy") ?? false, let id = model.selectedSessionID {
                var plan = PipelinePlan(kind: .prepare, title: "Build GRCh37 with minibwa",
                                        steps: [PipelineStep.run("Align", ToolCommand(URL(fileURLWithPath: "/bin/sleep"), ["4"]))],
                                        outputs: [], environment: [:], workingDirectory: URL(fileURLWithPath: "/tmp"),
                                        logURL: URL(fileURLWithPath: "/tmp/genacgt-snapshot-busy.log"))
                plan.reference = "GRCh37"
                model.runs.start(plan, session: id)
                try? await Task.sleep(for: .seconds(1.5))
                capture(to: "\(dir)/busy-\(mode).png")
                try? await Task.sleep(for: .seconds(3))
            }
            // history: the session's history in its own window.
            if only?.contains("history") ?? true {
                model.showHistory()
                try? await Task.sleep(for: .seconds(1.2))
                let history = NSApp.windows.first { $0.title.hasPrefix("History") && $0.isVisible }
                capture(to: "\(dir)/history-\(mode).png", window: history)
                history?.close()
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("optimize-sheet") ?? true {
                model.showsOptimize = true
                try? await Task.sleep(for: .seconds(1.5))
                capture(to: "\(dir)/optimize-sheet-\(mode).png", window: sheetWindow())
                model.showsOptimize = false
                try? await Task.sleep(for: .seconds(0.6))
            }
            // about: the standard About panel with the credits and licences (AboutPanel).
            if only?.contains("about") ?? true {
                let before = Set(NSApp.windows.map(\.windowNumber))
                AboutPanel.show()
                try? await Task.sleep(for: .seconds(1))
                // The panel is the window that came with it (AppKit's own class, no title of ours).
                let about = NSApp.windows.first { $0.isVisible && !before.contains($0.windowNumber) }
                capture(to: "\(dir)/about-\(mode).png", window: about)
                about?.close()
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("uninstall-sheet") ?? true {
                model.showsUninstall = true
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/uninstall-sheet-\(mode).png", window: sheetWindow())
                model.showsUninstall = false
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("build-sheet") ?? true, let refFolder = model.selectedSession?.folders[.reference]?.url {
                // Two GRCh38 FASTAs the person put in the Reference folder (their .fai give the lengths; the sequence is a
                // stub): GRCh38's row builds on the no-ALT one, the one with an ALT contig is a row of its own. Laid only for
                // this picture (the seed's own build would take them), then removed.
                let main38 = zip((1...22).map { "chr\($0)" } + ["chrX", "chrY", "chrM"],
                                 [248_956_422, 242_193_529, 198_295_559, 190_214_555, 181_538_259, 170_805_979, 159_345_973, 145_138_636, 138_394_717,
                                  133_797_422, 135_086_622, 133_275_309, 114_364_328, 107_043_718, 101_991_189, 90_338_345, 83_257_441, 80_373_285,
                                  58_617_616, 64_444_167, 46_709_983, 50_818_468, 156_040_895, 57_227_415, 16_569]).map { ($0.0, $0.1) }
                var stubs: [URL] = []
                for (name, contigs) in [("GCA_000001405.15_GRCh38_no_alt_analysis_set.fna", main38),
                                        ("hs38DH_from_my_lab.fa", main38 + [("chr1_KI270762v1_alt", 354_444)])] {
                    let fasta = refFolder.appending(path: name), fai = URL(fileURLWithPath: refFolder.appending(path: name).path + ".fai")
                    try? contigs.map { ">\($0.0)\nN\n" }.joined().write(to: fasta, atomically: true, encoding: .utf8)
                    try? contigs.map { "\($0.0)\t\($0.1)\t0\t1\t2" }.joined(separator: "\n").appending("\n").write(to: fai, atomically: true, encoding: .utf8)
                    stubs += [fasta, fai]
                }
                model.workspace?.loadReferences(model.selectedSession!)
                try? await Task.sleep(for: .seconds(1))
                model.makeSheet = .bam
                try? await Task.sleep(for: .seconds(1.5))
                capture(to: "\(dir)/build-sheet-\(mode).png", window: sheetWindow())
                model.makeSheet = nil
                for stub in stubs { try? FileManager.default.removeItem(at: stub) }
                model.workspace?.loadReferences(model.selectedSession!)
                try? await Task.sleep(for: .seconds(0.6))
            }
            if only?.contains("kitstable-sheet") ?? true {
                model.showsKitsTable = true
                try? await Task.sleep(for: .seconds(1))
                capture(to: "\(dir)/kitstable-sheet-\(mode).png", window: sheetWindow())
                model.showsKitsTable = false
                try? await Task.sleep(for: .seconds(0.6))
            }
            // Make's three sheets: fastq-sheet, bam-sheet, export-sheet.
            for sheet in MakeSheet.allCases where only?.contains("\(sheet.rawValue)-sheet") ?? true {
                model.makeSheet = sheet
                try? await Task.sleep(for: .seconds(1.5))
                capture(to: "\(dir)/\(sheet.rawValue)-sheet-\(mode).png", window: sheetWindow())
                model.makeSheet = nil
                try? await Task.sleep(for: .seconds(0.6))
            }
        }
        // A real alignment, paused at once, then cancelled.
        if only?.contains("run") ?? true {
            model.buildWholeGenome(.grch37)
            model.runs.togglePause()
            try? await Task.sleep(for: .seconds(1))
            for mode in ["light", "dark"] {
                NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                try? await Task.sleep(for: .seconds(0.8))
                capture(to: "\(dir)/run-\(mode).png")
            }
            // Window › Activity: the paused run's tools at work, and the ones that ran before.
            model.openWindowAction?(id: ActivityWindow.id)
            try? await Task.sleep(for: .seconds(1.2))
            if let activity = NSApp.windows.first(where: { $0.title == "Activity" }) {
                for mode in ["light", "dark"] {
                    NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                    try? await Task.sleep(for: .seconds(1.2))
                    capture(to: "\(dir)/activity-\(mode).png", window: activity)
                }
                activity.close()
            }
            model.runs.cancel()
            for _ in 0..<100 where model.runs.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    /// Rows of pictures on a mid-grey sheet (neither light nor dark), at their own pixel size.
    private static func saveStrip(_ rows: [[NSBitmapImageRep]], to path: String) {
        let gap = 24, cell = rows.flatMap { $0 }.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
        let width = gap + (rows.map(\.count).max() ?? 0) * (cell + gap), height = gap + rows.count * (cell + gap)
        guard let strip = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: strip)
        NSColor(white: 0.55, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (row, pictures) in rows.enumerated() {
            for (column, picture) in pictures.enumerated() {
                picture.draw(in: NSRect(x: gap + column * (cell + gap), y: height - (row + 1) * (cell + gap),
                                        width: picture.pixelsWide, height: picture.pixelsHigh),
                             from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? strip.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("SNAPSHOT \(path)")
    }

    /// Frames of several looks side by side, played in a loop: frame n of each look in one picture.
    private static func saveGIF(_ looks: [[NSBitmapImageRep]], delay: TimeInterval, to path: String) {
        guard let count = looks.first?.count, count > 0,
              let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.gif.identifier as CFString, count, nil) else { return }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let gap = 16, cell = looks.flatMap { $0 }.map(\.pixelsWide).max() ?? 0
        let width = gap + looks.count * (cell + gap), height = cell + 2 * gap
        for index in 0..<count {
            guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            NSColor(white: 0.55, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            for (column, look) in looks.enumerated() where index < look.count {
                look[index].draw(in: NSRect(x: gap + column * (cell + gap), y: gap, width: cell, height: cell),
                                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
            if let image = picture.cgImage {
                CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
            }
        }
        if CGImageDestinationFinalize(gif) { print("SNAPSHOT \(path)") }
    }

    /// Captures the real window with screencapture, so glass, sidebars, and
    /// materials look exactly as on screen. That needs Screen Recording
    /// permission for the app that started this one (your terminal, or Claude).
    /// Without it, falls back to drawing the view hierarchy, which leaves
    /// sidebars and glass blank.
    /// at-work: GenACGT at work as a person sees it (6 December 2026, the person's wish: one picture, in the program, not
    /// the Dock and the chromosomes apart): the main window on a desktop while a GRCh38 build reads the genome, its run card's
    /// chromosomes filling in orange, and below it a Dock whose GenACGT icon sequences its ladder, then comes to rest on
    /// A C G T as the build ends (at-work.gif). The window is the real one, captured frame by frame while a stand-in run's
    /// progress is set for each frame; the Dock and the desktop are drawn around it (no wallpaper of Apple's).
    @MainActor
    private static func atWorkGIF(model: AppModel, session first: UUID, dir: String) async {
        NSApp.appearance = NSAppearance(named: .aqua)
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) else { return }
        window.setContentSize(NSSize(width: 1080, height: 760))
        window.center()
        // The bottom bar names the YFull trees the haplogroups are read with: in the test store, the versions the app ships.
        if let shipped = model.tools.haplogroupData {
            let data = model.yfull.data
            try? FileManager.default.createDirectory(at: data.versionURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            for (from, to) in [(shipped.appending(path: "yfull/version.txt"), data.versionURL), (shipped.appending(path: "mtree_version.txt"), data.mtreeVersionURL)] {
                try? FileManager.default.removeItem(at: to)
                try? FileManager.default.copyItem(at: from, to: to)
            }
        }
        // A seed kit whose haplogroups are found (the title bar shows them), not one with problems to show.
        var session = first
        if let pilot = model.sessions.first(where: { $0.name.contains("NA12878") }) {
            session = pilot.id
            model.selection = .session(pilot.id)
            await model.workspaceLoaded()
            try? await Task.sleep(for: .seconds(1))
        }
        let lengths = [248_956_422, 242_193_529, 198_295_559, 190_214_555, 181_538_259, 170_805_979, 159_345_973, 145_138_636, 138_394_717,
                       133_797_422, 135_086_622, 133_275_309, 114_364_328, 107_043_718, 101_991_189, 90_338_345, 83_257_441, 80_373_285,
                       58_617_616, 64_444_167, 46_709_983, 50_818_468, 156_040_895, 57_227_415, 16_569]
        let contigs = zip(BuildDetector.primaryOrder, lengths).map { Contig(name: "chr" + $0.0, length: $0.1) }
        let regions = Pipelines.genomeRegions(contigs)
        // The frame's share of the genome, set by the loop below and shown by the run as it would show a build's.
        let shown = OSAllocatedUnfairLock(initialState: 0)
        let total = regions.count
        var plan = PipelinePlan(kind: .prepare, title: "Build GRCh38 with minibwa", steps: [
            PipelineStep("Align PersonA's reads with minibwa", .task { context in
                var last = -1
                while last < total {
                    let done = shown.withLock { $0 }
                    if done != last {
                        last = done
                        context.progress(Double(done) / Double(total), "reading the genome",
                                         genome: GenomeProgress.pieces(regions, contigs: contigs, finished: done, parallel: 12, assembly: "GRCh38"))
                    }
                    try await Task.sleep(for: .milliseconds(40))
                }
            }, weight: 1),
        ], outputs: [], environment: [:], workingDirectory: URL(fileURLWithPath: "/tmp"), logURL: URL(fileURLWithPath: "/tmp/genacgt-snapshot-at-work.log"))
        plan.reference = "GRCh38"
        model.runs.start(plan, session: session)
        try? await Task.sleep(for: .seconds(2))
        // The page down to its run card, where the chromosomes fill.
        func scrollToEnd(_ view: NSView) {
            for sub in view.subviews {
                if let scroll = sub as? NSScrollView, let page = scroll.documentView,
                   page.frame.height > scroll.contentView.bounds.height + 40, scroll.frame.height > 200 {
                    page.scroll(NSPoint(x: 0, y: page.isFlipped ? page.frame.height - scroll.contentView.bounds.height : 0))
                }
                scrollToEnd(sub)
            }
        }
        if let content = window.contentView { scrollToEnd(content) }
        try? await Task.sleep(for: .seconds(0.8))

        let pace = 0.08, fill = 6.0
        let landing = DockReading.Landing(stoppingAt: fill)
        let times = (0..<Int(((landing.ends + 1.2) / pace).rounded())).map { Double($0) * pace }
        let strand = DockReader.strand(haplogroupData: model.tools.haplogroupData)
        let dock = DockReader.pictures(icon: DockReader.appIcon, size: 128, at: times, strand: strand, landing: landing).dropLast()
        let shot = "/tmp/genacgt-at-work-frame.png"
        var windowImage: CGImage?
        var frames: [CGImage] = []
        for (i, time) in times.enumerated() {
            if time <= fill || windowImage == nil {
                shown.withLock { $0 = min(total, Int((Double(total) * time / fill).rounded())) }
                try? await Task.sleep(for: .milliseconds(160))
                captureQuietly(window, to: shot)
                if let image = NSImage(contentsOfFile: shot)?.cgImage(forProposedRect: nil, context: nil, hints: nil) { windowImage = image }
            }
            guard let windowImage, i < dock.count, let icon = dock[dock.index(dock.startIndex, offsetBy: i)].cgImage else { continue }
            if let frame = desktopFrame(window: windowImage, dockIcon: icon) { frames.append(frame) }
        }
        shown.withLock { $0 = total }
        try? await Task.sleep(for: .seconds(1))
        try? FileManager.default.removeItem(atPath: shot)
        let path = "\(dir)/at-work.gif"
        guard let gif = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else { return }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in frames {
            CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: pace]] as CFDictionary)
        }
        if CGImageDestinationFinalize(gif) { print("SNAPSHOT \(path) (\(frames.count) frames)") }
    }

    /// The window as screencapture takes it, with its shadow, no sound or log line.
    private static func captureQuietly(_ window: NSWindow, to path: String) {
        try? FileManager.default.removeItem(atPath: path)
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-l", String(window.windowNumber), path]
        try? shot.run()
        shot.waitUntilExit()
    }

    /// One frame of the desktop: a plain gradient, the window high in the middle, and a Dock along the bottom with a few of
    /// macOS's own apps and GenACGT's icon at work, its running dot below it. 960 points wide, drawn at 1x for the GIF's size.
    private static func desktopFrame(window: CGImage, dockIcon: CGImage) -> CGImage? {
        let width = 960, height = 700
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let colors = [CGColor(srgbRed: 0.42, green: 0.55, blue: 0.78, alpha: 1), CGColor(srgbRed: 0.74, green: 0.66, blue: 0.80, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: CGFloat(width), y: 0), options: [])
        }
        // The window (captured at 2x with its shadow), scaled to fit above the Dock.
        let scale = min(Double(width - 60) / Double(window.width), Double(height - 130) / Double(window.height))
        let w = Double(window.width) * scale, h = Double(window.height) * scale
        context.draw(window, in: CGRect(x: (Double(width) - w) / 2, y: 104, width: w, height: h))
        // The Dock: a light, rounded shelf with Finder, Safari, Mail, Notes, System Settings, then GenACGT.
        let apps = ["/System/Library/CoreServices/Finder.app", "/Applications/Safari.app", "/System/Applications/Mail.app",
                    "/System/Applications/Notes.app", "/System/Applications/System Settings.app"]
        let icon = 56.0, gap = 8.0, count = Double(apps.count + 1)
        let shelfWidth = count * icon + (count + 1) * gap + 10
        let shelf = CGRect(x: (Double(width) - shelfWidth) / 2, y: 14, width: shelfWidth, height: icon + 2 * gap + 6)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.42))
        context.addPath(CGPath(roundedRect: shelf, cornerWidth: 20, cornerHeight: 20, transform: nil))
        context.fillPath()
        context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55))
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: shelf.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 20, cornerHeight: 20, transform: nil))
        context.strokePath()
        var x = shelf.minX + gap + 5
        let y = shelf.minY + gap + 4
        for app in apps {
            if let image = NSWorkspace.shared.icon(forFile: app).cgImage(forProposedRect: nil, context: nil, hints: nil) {
                context.draw(image, in: CGRect(x: x, y: y, width: icon, height: icon))
            }
            x += icon + gap
        }
        context.draw(dockIcon, in: CGRect(x: x, y: y, width: icon, height: icon))
        // The running app's dot.
        context.setFillColor(CGColor(srgbRed: 0.15, green: 0.15, blue: 0.18, alpha: 0.8))
        context.fillEllipse(in: CGRect(x: x + icon / 2 - 2, y: shelf.minY + 3, width: 4, height: 4))
        return context.makeImage()
    }

    private static func capture(to path: String, window: NSWindow? = nil) {
        // Another app can hide this one while snapshots run (computer use hides
        // apps it does not control). Hidden windows cannot be captured.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        guard let window = window ?? NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) else {
            print("SNAPSHOT no window")
            return
        }
        // Active, like a window someone is using: real accent colors and focus rings.
        // A window that is not key draws its controls grey (gauges, traffic lights): activate and let the run loop settle.
        NSApp.activate()
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<10 where !window.isKeyWindow {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        print("INFO window key: \(window.isKeyWindow)")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        let size = window.contentView?.bounds.size ?? .zero
        GridProbes.shared.write(to: path.replacingOccurrences(of: ".png", with: "-layout.json"), window: size)
        try? FileManager.default.removeItem(atPath: path)
        // The first capture of a run sometimes misses the window. Try three times.
        for _ in 1...3 {
            let shot = Process()
            shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            shot.arguments = ["-x", "-o", "-l", String(window.windowNumber), path]
            try? shot.run()
            shot.waitUntilExit()
            if FileManager.default.fileExists(atPath: path) {
                print("SNAPSHOT \(path)")
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("SNAPSHOT \(path) (fallback: no Screen Recording permission, sidebars and glass are blank)")
        }
    }
}
