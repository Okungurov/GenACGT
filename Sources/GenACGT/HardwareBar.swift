import AppKit
import GenACGTKit
import SwiftUI

/// The bottom edge of the window: the Mac, threads, and CPU and memory now
/// (CPU as load and busy cores, memory as used of installed), each with a small gauge; the processor's hottest spot
/// before CPU, and the SSDs' temperatures after Disk.
struct HardwareBar: View {
    @Environment(AppModel.self) private var model
    /// Temp's disk when it is another, read with `disk` (in the help it was a statfs on every redraw, on the main thread:
    /// the window froze on the M1 while samtools wrote to that disk, 25 November 2026).
    @State private var tempDisk: DiskSpace?
    @State private var disk: DiskSpace?
    /// The disk a run's work goes to, while one goes (`AppModel.workReservation`).
    @State private var workDisk: DiskSpace?
    @State private var processorTemperature: Double?
    @State private var ssds: [SSDTemperature] = []
    /// Whether any of GenACGT's windows can be seen (not hidden, minimized, or covered) and the screens are on (not asleep: the
    /// display off, or the lid closed with no other display; 5 December 2026, the person's wish): the disks and the sensors
    /// are read only then, and at once when one shows again. The CPU sample goes on (the Dock's reading follows it).
    /// Taken as seen until macOS says otherwise (at launch the window is not on screen yet; an occlusion change says so).
    @State private var windowVisible = true
    @State private var screensAsleep = false
    /// Snapshots draw their windows off screen: the bar is read there whatever macOS says.
    private static let drawnOffScreen = !(ProcessInfo.processInfo.environment["APP_SNAPSHOT"] ?? "").isEmpty
    private var shown: Bool { Self.drawnOffScreen || (windowVisible && !screensAsleep) }

    /// Where the results go: the session's Results folder, which is Settings › Folders › Results when
    /// one is chosen there (it is written into every session) and the Reads folder otherwise.
    private var resultsFolder: URL? {
        model.selectedSession?.kitResultsFolder ?? model.sharedFolder(.output)
    }

    var body: some View {
        @Bindable var hardware = model.hardware
        let plan = hardware.plan
        let latest = hardware.history.last
        // One form for every item, two levels: what it is above (with its gauge), its value below. A narrow window drops
        // the least needed first (the Mac, then threads and YFull), never the gauges.
        ViewThatFits(in: .horizontal) {
            bar(plan: plan, latest: latest, hardware: hardware, showsMac: true, showsMinor: true)
            bar(plan: plan, latest: latest, hardware: hardware, showsMac: false, showsMinor: true)
            bar(plan: plan, latest: latest, hardware: hardware, showsMac: false, showsMinor: false)
        }
        // The whole width: the chosen form spreads (its Spacer between Threads and CPU) and the background reaches both
        // corners. A fixed-size form sat in the middle with the window's own background showing at its sides.
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.own(.caption))
        .padding(.horizontal, Space.margin)
        .padding(.vertical, Space.xs)
        .frame(height: 40)
        .background(.background.secondary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hardware")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            windowVisible = NSApp.occlusionState.contains(.visible)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in screensAsleep = true }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in screensAsleep = false }
        // The disks' free room, the bar's least urgent number: at once when the Results folder changes, a window shows again,
        // or a run starts or ends; then every 15 seconds while a run writes, every 2 minutes at rest (15 December 2026).
        .task(id: [resultsFolder?.path, model.selectedSession?.tempFolder.path, shown ? "shown" : nil, model.runs.isBusy ? "busy" : nil]) {
            guard shown else { return }
            while !Task.isCancelled {
                let results = resultsFolder, temp = model.selectedSession?.tempFolder
                let work = model.runs.isBusy ? model.workReservation?.folder : nil
                let read = await Task.detached(priority: .background) {
                    (results.flatMap(DiskSpace.of), temp.flatMap(DiskSpace.of), work.flatMap(DiskSpace.of))
                }.value
                disk = read.0
                tempDisk = read.1
                workDisk = read.2
                try? await Task.sleep(for: .seconds(model.runs.isBusy ? 15 : 120))
            }
        }
        // Temperatures while a window shows, read off the main thread: the processor's every 5 seconds (its sensors found
        // once), each SSD's SMART log every 30 (a disk's temperature moves slowly, and each read opens its SMART client).
        .task(id: shown) {
            guard shown else { return }
            var round = 0
            while !Task.isCancelled {
                let withDisks = round % 6 == 0
                let reading = await Task.detached { (Thermals.processorTemperature(), withDisks ? Thermals.ssds() : nil) }.value
                processorTemperature = reading.0
                // A test store's window is for pictures: the person's own disks and their names stay out of them.
                if let disks = reading.1 { ssds = Store.isOverridden ? disks.filter(\.isInternal) : disks }
                round += 1
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func bar(plan: ResourcePlan, latest: HardwareMonitor.Sample?, hardware: HardwareMonitor, showsMac: Bool, showsMinor: Bool) -> some View {
        @Bindable var hardware = hardware
        return HStack(spacing: Space.xl) {
            if showsMac {
            BarItem(title: "Mac") {
                Text("\(hardware.profile.chip.replacingOccurrences(of: "Apple ", with: "")) · \(hardware.profile.totalCores) cores · \(bytes(hardware.profile.physicalMemory))")
            }
            .layoutPriority(-1)
            .help("Cores: \(hardware.profile.coreSummary)")
            }

            if showsMinor {
            BarItem(title: "Threads") {
                Reading("\(plan.threads) of \(plan.totalCores)", level: plan.limits.isEmpty ? nil : .yellow)
            }
            .help(limitHelp(plan))
            }

            Spacer(minLength: Space.sm)

            if showsMinor, let celsius = processorTemperature {
                BarItem(title: "Chip", systemImage: "thermometer.medium", centered: true) {
                    Reading(degrees(celsius), level: heat(celsius, warm: 80, hot: 95))
                }
                .help("The processor’s hottest spot now (Apple silicon’s die sensors): yellow from 80 °C, red from 95 °C, where macOS slows it down")
            }

            BarItem(title: "CPU", gauge: latest?.cpu, tint: cpuColor(latest?.cpu)) {
                // The bar has the load's colour (green free, yellow busy, red near the limit), the words none.
                if let latest {
                    let cpu = latest.cpu.formatted(.percent.precision(.fractionLength(0)))
                    Text("\(cpu) · \(latest.busyCores) of \(hardware.profile.totalCores) cores")
                } else {
                    Text("—")
                }
            }
            .help("CPU load now, and the cores that are busy: green while cores are free, yellow when they are busy, red near the limit")
            BarItem(title: "Memory", gauge: latest?.memory, tint: pressureColor(hardware.memory?.pressure ?? .normal)) {
                Text(hardware.memory.map { "\(bytes($0.used)) of \(bytes($0.physical))" } ?? "—")
            }
            .help("Memory in use of what is installed; the gauge turns yellow, then red, as macOS runs short")
            if model.runs.isBusy, let reservation = model.workReservation, let workDisk {
                let written = reservation.written(freeNow: workDisk.free)
                BarItem(title: "Disk", gauge: workDisk.usedShare,
                        gaugeView: AnyView(ReservedDiskGauge(disk: workDisk, reservation: reservation))) {
                    Text("\(workDisk.free.formatted(.byteCount(style: .file))) free of \(workDisk.total.formatted(.byteCount(style: .file)))")
                }
                .help("\(workDisk.volume): the run will take about \(reservation.bytes.formatted(.byteCount(style: .file))) here (the frame), "
                      + "\(written.formatted(.byteCount(style: .file))) of it written so far (A C G T inside).\n" + diskHelp)
            } else if let disk {
                BarItem(title: "Disk", gauge: disk.usedShare,
                        tint: disk.free < 50_000_000_000 ? .red : disk.free < 150_000_000_000 ? Palette.warning : .accentColor) {
                    Text("\(disk.free.formatted(.byteCount(style: .file))) free of \(disk.total.formatted(.byteCount(style: .file)))")
                }
                .help("\(disk.volume)\n" + diskHelp)
            }
            if showsMinor {
                // The internal SSD, then each external one (a Thunderbolt NVMe enclosure; a USB disk says nothing).
                if let own = ssds.filter(\.isInternal).max(by: { $0.celsius < $1.celsius }) {
                    BarItem(title: "SSD", systemImage: "internaldrive", centered: true) {
                        Reading(degrees(own.celsius), level: heat(own.celsius, warm: 60, hot: 70))
                    }
                    .help("The Mac’s own SSD (\(own.name)), from its SMART log: yellow from 60 °C, red from 70 °C, where SSDs slow down")
                }
                // Every external SSD, each under its volumes' names (2TB): two disks showed as one "External", the hotter.
                ForEach(Array(ssds.filter { !$0.isInternal }.enumerated()), id: \.offset) { _, disk in
                    let title = disk.volumes.isEmpty ? disk.name : disk.volumes.joined(separator: ", ")
                    BarItem(title: title, systemImage: "externaldrive", centered: true) {
                        Reading(degrees(disk.celsius), level: heat(disk.celsius, warm: 60, hot: 70))
                    }
                    .help("\(said(title)) (\(disk.name)), from its SMART log: \(degrees(disk.celsius)); yellow from 60 °C, red from 70 °C, where SSDs slow down")
                }
            }

            if showsMinor { TreeVersions() }
            UpdateOffer()

            Button("Hardware Details", systemImage: "info.circle") { model.showDeveloper(.hardware) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Cores, memory budget, and the RAM guard (Option-Command-H)")
        }
        // ViewThatFits takes the first form whose ideal width fits, so a chosen form's texts never shorten.
        .lineLimit(1)
    }

    private var diskHelp: String {
        guard let folder = resultsFolder else { return "" }
        var lines = ["Space where results go: \((folder.path as NSString).abbreviatingWithTildeInPath)",
                     "A 30x build needs about 150 GB while it runs (BAM, sort files, CRAM); red below 50 GB."]
        if let tempDisk, tempDisk.volume != disk?.volume {
            lines.append("Temp is on \(tempDisk.volume): \(tempDisk.free.formatted(.byteCount(style: .file))) free.")
        }
        return lines.joined(separator: "\n")
    }


    private func limitHelp(_ plan: ResourcePlan) -> String {
        for limit in plan.limits {
            switch limit {
            case .memory(let maxThreads): return "Free memory fits \(maxThreads) threads right now."
            case .pressureWarning: return "Memory is getting tight: the budget is cut by a quarter."
            case .pressureCritical: return "Memory is almost full: threads and budget are halved."
            }
        }
        return "Threads a run gets right now: every core, at a lower priority, so the Mac stays responsive while you work"
    }

    private func degrees(_ celsius: Double) -> String { "\(Int(celsius.rounded())) °C" }

    /// No dot while it is fine, yellow when warm, red when hot.
    private func heat(_ celsius: Double, warm: Double, hot: Double) -> Color? {
        celsius >= hot ? .red : celsius >= warm ? .yellow : nil
    }

    private func bytes(_ value: UInt64) -> String {
        Int64(value).formatted(.byteCount(style: .memory))
    }

    /// Green while the cores are free, yellow once they are busy, red near the limit.
    private func cpuColor(_ load: Double?) -> Color {
        guard let load else { return .green }
        return load >= 0.9 ? .red : load >= 0.5 ? Palette.warning : .green
    }

    private func pressureColor(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: Palette.warning
        case .critical: .red
        }
    }
}

/// One item of the bottom bar, in two levels like the session header's facts: what it is above, small, with its gauge
/// beside it where there is one, and its value below.
/// A bar's value; past its limit a dot of that colour goes before it, and the digits stay in the text's own colour
/// (`WarningLabelStyle` says why).
private struct Reading: View {
    let text: String
    let level: Color?

    init(_ text: String, level: Color?) { (self.text, self.level) = (text, level) }

    var body: some View {
        HStack(spacing: Space.xs) {
            if let level { Circle().fill(level).frame(width: 6, height: 6) }  // grid: ok a status dot
            Text(text)
        }
    }
}

struct BarItem<Value: View>: View {
    let title: String
    /// An SF Symbol before the title (the temperatures' thermometer and drives).
    var systemImage: String? = nil
    /// The symbol stands after the title, in a word's place ("Y" and a tree: YTree).
    var imageFollows = false
    var gauge: Double? = nil
    /// A gauge of its own in place of the system one (the disk with a run's room framed).
    var gaugeView: AnyView? = nil
    var tint: Color = .accentColor
    /// Shows the gauge even before its first reading.
    var hasGauge: Bool { gauge != nil || title == "CPU" || title == "Memory" || title == "Disk" }
    /// The value sits centred under the title (the trees' versions).
    var centered = false
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: 1) {
            HStack(spacing: Space.xs) {
                Group {
                    if let systemImage, imageFollows {
                        HStack(spacing: 1) {
                            Text(title)
                            Image(systemName: systemImage).imageScale(.small)
                        }
                    } else if let systemImage {
                        Label(title, systemImage: systemImage).labelStyle(.titleAndIcon)
                    } else {
                        Text(title)
                    }
                }
                .font(.own(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let gaugeView {
                    gaugeView
                } else if hasGauge {
                    let level = min(max(gauge ?? 0, 0), 1)
                    if Store.isOverridden {
                        // A snapshot window is never key (the run has no focus), and a window not key draws a system gauge grey:
                        // the same bar drawn by hand, in its colour.
                        Capsule().fill(.quaternary).frame(width: 56, height: 6)  // grid: ok a gauge track's thickness, not spacing
                            .overlay(alignment: .leading) { Capsule().fill(tint).frame(width: 56 * level, height: 6) }  // grid: ok the same track
                    } else {
                        Gauge(value: level) { EmptyView() }
                            .gaugeStyle(.accessoryLinearCapacity)
                            .tint(tint)
                            .frame(width: 56)
                    }
                }
            }
            // The same two heights on every item, so all titles and all values sit on one line each.
            .frame(height: 12, alignment: centered ? .center : .leading)
            value.font(.own(.caption)).monospacedDigit().lineLimit(1)
                .frame(height: 16, alignment: centered ? .center : .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// The disk while a run writes to it: what was used before it in the accent colour, the room the run will take framed
/// after it, and inside the frame what is written so far as a stretch of DNA in the bases' colours, as the genome strip
/// fills chromosomes (15 December 2026, the person's idea).
struct ReservedDiskGauge: View {
    let disk: DiskSpace
    let reservation: WorkReservation
    private let width: CGFloat = 56, height: CGFloat = 6  // grid: ok the bar's gauge size

    var body: some View {
        let total = Double(max(1, disk.total))
        let before = min(1, max(0, 1 - Double(reservation.freeAtStart) / total))
        let room = min(1 - before, Double(reservation.bytes) / total)
        let written = min(room, Double(reservation.written(freeNow: disk.free)) / total)
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            Rectangle().fill(Color.accentColor).frame(width: width * before)
            // A stretch of DNA, each base in its colour blending into the next: the first bases of rCRS (the mitochondrion's
            // reference, which the Dock's reading starts from too), filled in as the run writes (the person's wish).
            // As every progress bar (`DNAStrands`): both strands of pairs, each base a link of its own.
            let colours = DNAStrands.colours
            Canvas { context, size in
                DNAStrands.draw(in: &context, rect: CGRect(origin: .zero, size: size), litTo: size.width,
                                pair: (1.5, 0.5), colours: colours)
            }
                .frame(width: width * room)
            .mask(alignment: .leading) { Rectangle().frame(width: width * written) }
            .frame(width: width * room, alignment: .leading)
            .offset(x: width * before)  // grid: ok a position along the gauge, not spacing
            Rectangle().strokeBorder(.secondary, lineWidth: 1)
                .frame(width: max(2, width * room), height: height)
                .offset(x: width * before)  // grid: ok a position along the gauge, not spacing
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .accessibilityLabel("Disk: \(Int((before + written) * 100))% used, the run's room \(Int(room * 100))%")
    }
}

