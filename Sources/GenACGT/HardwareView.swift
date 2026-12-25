import AppKit
import GenACGTKit
import SwiftUI

/// The Mac's cores and memory, and the plan a run would get.
struct HardwareView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var hardware = model.hardware
        let profile = hardware.profile
        let plan = hardware.plan
        Form {
            Section(own: "This Mac") {
                LabeledContent("Chip", value: profile.chip)
                LabeledContent("Cores", value: profile.coreSummary)
                LabeledContent("Memory", value: bytes(profile.physicalMemory))
                LabeledContent("Aligner") {
                    Text("minibwa; haplogroup data: bwa-mem4")
                }
                .help("Every build runs minibwa unless another aligner is chosen in Build CRAM. The T2T that haplogroup data is cut from is bwa-mem4’s.")
            }

            Section {
                LabeledContent("Threads") {
                    HStack(spacing: Space.sm) {
                        Gauge(value: Double(plan.threads), in: 0...Double(max(1, plan.totalCores))) { EmptyView() }
                            .gaugeStyle(.accessoryLinearCapacity)
                            .frame(width: 120)
                        Text("\(plan.threads) of \(plan.totalCores)")
                            .monospacedDigit()
                    }
                }
                LabeledContent("Memory budget", value: bytes(plan.memoryBudget))
                    .help("Memory the pipeline may use. \(bytes(plan.memoryReserve)) always stays free for macOS and other apps.")
                LabeledContent("Sort buffer per thread", value: plan.sortMemoryArgument)
                    .monospacedDigit()
                    .help("Passed to samtools sort -m.")
            } header: {
                Heading("Performance")
            } note: {
                PlanLimits(plan: plan)
            }

            Section(own: "Memory Now") {
                if let memory = hardware.memory {
                    LabeledContent("In use") {
                        HStack(spacing: Space.sm) {
                            Gauge(value: Double(memory.used), in: 0...Double(max(1, memory.physical))) { EmptyView() }
                                .gaugeStyle(.accessoryLinearCapacity)
                                .tint(pressureColor(memory.pressure))
                                .frame(width: 120)
                            Text("\(bytes(memory.used)) of \(bytes(memory.physical))")
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("Available", value: bytes(memory.available))
                        .monospacedDigit()
                    LabeledContent("Pressure") {
                        Label(pressureText(memory.pressure), systemImage: "circle.fill")
                            .foregroundStyle(pressureColor(memory.pressure))
                    }
                } else {
                    Text("Memory use is not available.").foregroundStyle(.secondary)
                }
                LabeledContent("Temperature", value: thermalText(hardware.thermal))
                    .help("For information only. The fans and macOS handle heat; GenACGT never lowers threads because of it.")
            }
            Section {
                Toggle("Keep Running With the Lid Closed", isOn: Binding(get: { LidSleepState.shared.isOn }, set: { LidSleepState.shared.set($0) }))
            } note: {
                MoreText("A build goes on with the lid shut. macOS asks for the administrator password.",
                     more: "Keeps this Mac awake with its lid shut, so a build goes on. macOS asks for the administrator password each time this changes. Also in the Performance menu.")
            }
            SpeedTestSection()
            SpeedBookSection()
        }
        .formStyle(.grouped)
    }


    private func bytes(_ value: UInt64) -> String {
        Int64(value).formatted(.byteCount(style: .memory))
    }

    private func pressureText(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: "Normal"
        case .warning: "High"
        case .critical: "Critical"
        }
    }

    private func pressureColor(_ pressure: MemoryPressure) -> Color {
        switch pressure {
        case .normal: .green
        case .warning: Palette.warning
        case .critical: .red
        }
    }

    private func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Very hot"
        @unknown default: "Unknown"
        }
    }
}

/// Why the plan gives fewer threads than the Mac has cores.
private struct PlanLimits: View {
    let plan: ResourcePlan

    var body: some View {
        if plan.limits.isEmpty {
            Text("Every run: \(plan.threads) threads at a lower priority, so the Mac stays responsive while you work; \(Int64(plan.memoryReserve).formatted(.byteCount(style: .memory))) of memory kept free for macOS.")
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(Array(plan.limits.enumerated()), id: \.offset) { _, limit in
                    Label(text(limit), systemImage: "exclamationmark.triangle").warning(.body)
                }
            }
        }
    }

    private func text(_ limit: ResourcePlan.Limit) -> String {
        switch limit {
        case .memory(let maxThreads): "Memory fits \(maxThreads) \(maxThreads == 1 ? "thread" : "threads"), so the rest wait."
        case .pressureWarning: "Memory is getting tight. The budget is cut by a quarter."
        case .pressureCritical: "Memory is almost full. Threads and budget are halved."
        }
    }
}

/// Measured builds: this Mac's own and the verified ones shipped with the app.
private struct SpeedBookSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let local = model.runs.speedBookVersion >= 0 ? SpeedBook.read(RunController.localSpeedBook) : []
        let bundled = RunController.bundledSpeedBook.map(SpeedBook.read) ?? []
        let chip = model.hardware.profile.chip
        Section {
            LabeledContent("Builds on this Mac", value: "\(local.count)")
            LabeledContent("Verified builds in the app") {
                Text("\(bundled.count) (\(bundled.filter { $0.chip == chip }.count) on an \(chip))")
            }
            HStack {
                Button("Export Speed Book…") { export(local + bundled.filter { !local.contains($0) }) }
                    .disabled(local.isEmpty && bundled.isEmpty)
                    .help("Save every measured build as speedbook.json, to ship with the app")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([RunController.localSpeedBook]) }
                    .disabled(local.isEmpty)
            }
        } header: {
            Heading("Speed Book")
        } note: {
            MoreText("Build times come from measured runs, this Mac’s own first. Nothing leaves this Mac.",
                     more: "Build times come from measured runs: this Mac’s own first, then the verified runs shipped with the app for the same chip, else a rough figure. Every build counts its gigabases, aligner, GRCh37 or T2T, FASTQ or BAM/CRAM, and threads. Nothing leaves this Mac. To ship your runs, export the book into BundledResources/speedbook/speedbook.json and build the app.")
        }
    }

    private func export(_ runs: [SpeedRun]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "speedbook.json"
        panel.allowedContentTypes = [.json]
        panel.message = said("Every measured build, for BundledResources/speedbook/speedbook.json")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try SpeedBook.write(runs, to: url) } catch { model.errorMessage = error.localizedDescription }
    }
}

/// This Mac's speed test: what it measured, how this Mac compares per core with an M1, and Measure Again.
private struct SpeedTestSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chip = model.hardware.profile.chip
        let test = model.speedTest
        let score = test.latest(chip: chip)
        let own = score.map { score in test.local.contains(score) } ?? false
        Section {
            if let stage = test.stage {
                LabeledContent("Measuring") {
                    VStack(alignment: .leading, spacing: Space.xs) { Text(stage.rawValue); DNAProgressBar(stage.start) }
                        .frame(maxWidth: 240)
                }
            } else if let score {
                LabeledContent("Measured", value: score.date.formatted(date: .abbreviated, time: .shortened) + (own ? "" : " (shipped with the app)"))
                LabeledContent("Aligning", value: "minibwa \(rate(score.minibwaSeconds, score))")
                LabeledContent("Per core against an M1", value: ChipSpeed.factor(chip).formatted(.number.precision(.fractionLength(2))) + "×")
                if let write = score.diskWriteMBps, let read = score.diskReadMBps {
                    LabeledContent("Temp’s disk", value: "writes \(Int(write.rounded())) MB/s, reads \(Int(read.rounded())) MB/s")
                }
            } else {
                LabeledContent("Measured", value: "Not yet")
            }
            LabeledContent("minibwa runs on", value: MinibwaSettings.here.title)
            if let failure = test.failure, !test.isRunning {
                Label(failure + " It is measured again when this Mac is free.", systemImage: "exclamationmark.triangle")
                    .warning(.body)
            }
            Button(score == nil ? "Measure Now" : "Measure Again") { model.startSpeedTest() }
                .disabled(test.isRunning || model.runs.isBusy)
                .help(test.isRunning ? "Off while the speed test runs" : model.runs.isBusy ? "Off while a run goes: both would share the cores, and the speed would be wrong"
                      : "About a minute on every core: the bundled aligners on a small made-up genome, with and without the GPU, then Temp’s disk (Control-Shift-Command-M)")
        } header: {
            Heading("This Mac’s Speed")
        } note: {
            MoreText("Carries build times measured on other Macs over to this one.",
                     more: "Build times measured on other Macs are carried here by each Mac’s speed test, and each run here then corrects them. The test does not see memory: a build that needs more than this Mac has slows more than it says, until a build here shows by how much.")
        }
    }

    private func rate(_ seconds: Double, _ score: CalibrationScore) -> String {
        "\(Int((score.megabases / max(seconds, 0.001)).rounded())) Mbp/s"
    }
}
