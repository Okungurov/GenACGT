import AppKit
import Foundation
import Observation
import os
import GenACGTKit

/// This Mac's speed test (Kit `Calibration`): once, a minute or so after the first launch when nothing else runs, and from
/// Performance › Measure This Mac’s Speed (⌃⇧⌘M) or Developer › Hardware. Its score sits beside the shipped ones
/// (BundledResources/speedbook/calibration.json, the M5 Pro's and the M1 Pro's), and `ChipSpeed` takes their factors in place of
/// its table: a build or step timed on one of those Macs is carried here by the two scores (28 November 2026: the table put an
/// M1 Pro's T2T build at 11,393 s, it took 15,822).
@MainActor @Observable
final class SpeedTest {
    static var localBook: URL { Store.supportFolder.appending(path: "calibration.json") }
    static var bundledBook: URL? { Bundle.main.resourceURL?.appending(path: "BundledResources/speedbook/calibration.json") }

    /// The stage under way; nil when no test runs.
    fileprivate(set) var stage: Calibration.Stage?
    fileprivate(set) var startedAt: Date?
    /// This Mac's scores.
    private(set) var local: [CalibrationScore]
    /// The scores shipped with the app.
    let shipped: [CalibrationScore]
    /// Why the last test gave no score, said in Settings.
    fileprivate(set) var failure: String?
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate var scheduled: Task<Void, Never>?

    var isRunning: Bool { stage != nil }

    init() {
        local = Calibration.read(Self.localBook)
        shipped = Self.bundledBook.map(Calibration.read) ?? []
        ChipSpeed.calibrate(with: local + shipped)
        useMinibwaSettings()
    }

    /// The minibwa settings for this Mac (Kit `MinibwaSettings`): measured ones, else by its own speed test and memory.
    private func useMinibwaSettings() {
        let profile = HardwareProfile.current()
        let memoryGB = Int(profile.physicalMemory >> 30)
        let own = local.filter { $0.chip == profile.chip && $0.memoryGB == memoryGB && $0.version == Calibration.version }.max { $0.date < $1.date }
        MinibwaSettings.use(.pick(chip: profile.chip, memoryGB: memoryGB, gpu: own?.gpuSeconds))
    }

    /// True until this Mac has a score, and, when no whole build was measured on its chip, one that tried the GPU.
    func isNeeded(chip: String, tools: ToolSet?) -> Bool {
        guard latest(chip: chip) != nil else { return true }
        guard !MinibwaSettings.isMeasured(chip), tools?.useMinibwaRS == true else { return false }
        return !local.contains { $0.chip == chip && $0.version == Calibration.version && $0.gpuSeconds != nil }
    }

    /// This chip's latest score of the current test, its own or shipped.
    func latest(chip: String) -> CalibrationScore? {
        (local + shipped).filter { $0.chip == chip && $0.version == Calibration.version }.max { $0.date < $1.date }
    }

    fileprivate func keep(_ score: CalibrationScore) {
        Calibration.record(score, in: Self.localBook)
        local = Calibration.read(Self.localBook)
        ChipSpeed.calibrate(with: local + shipped)
        useMinibwaSettings()
    }
}

extension AppModel {
    private static let speedLog = Logger(subsystem: "com.genacgt.app", category: "speedtest")

    /// Once, from the main window: a Mac with no score of its own (or the shipped one for its chip) is measured when quiet.
    func scheduleSpeedTest() {
        guard !Store.isOverridden, speedTest.scheduled == nil, speedTest.isNeeded(chip: hardware.profile.chip, tools: toolSet) else { return }
        speedTest.scheduled = Task { [weak self] in
            // After the launch's own work (the open kit's first analysis, the tree check at 20 s).
            try? await Task.sleep(for: .seconds(90))
            while !Task.isCancelled {
                guard let self else { return }
                if !speedTest.isNeeded(chip: hardware.profile.chip, tools: toolSet) { return }
                if isQuietForSpeedTest {
                    startSpeedTest()
                    return
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// Nothing else is working: no run, no download, analysis, or search that would share the cores.
    var isQuietForSpeedTest: Bool { !runs.isBusy && !speedTest.isRunning && baseActivity(at: .now) == nil }

    /// Runs the test now, in Temp (the work it writes, about 1.5 GB, goes with it).
    func startSpeedTest() {
        guard !speedTest.isRunning, !runs.isBusy, let tools = toolSet, tools.minibwa != nil else { return }
        let work = sharedFolder(.scratch) ?? WGSSession.internalTemp
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let profile = hardware.profile
        speedTest.failure = nil
        speedTest.startedAt = .now
        speedTest.stage = .genome
        speedTest.task = Task { [weak self] in
            do {
                let score = try await Calibration.run(tools: tools, work: work, profile: profile) { stage in
                    Task { @MainActor in if self?.speedTest.stage != nil { self?.speedTest.stage = stage } }
                }
                guard let self else { return }
                speedTest.stage = nil
                // Something else took the cores meanwhile: no score, measured again later.
                guard !runs.isBusy else {
                    speedTest.failure = "A run started during the test."
                    return
                }
                speedTest.keep(score)
                runs.estimatesChanged()
                Self.speedLog.notice("Speed test: minibwa \(score.minibwaSeconds, format: .fixed(precision: 2)) s for \(score.megabases) Mbp; factor \(ChipSpeed.factor(score.chip), format: .fixed(precision: 2))")
            } catch {
                guard let self else { return }
                speedTest.stage = nil
                speedTest.failure = error is CancellationError ? "Stopped for a run." : error.localizedDescription
                if !(error is CancellationError) { Self.speedLog.error("Speed test failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }

    /// A run is starting: the test gives it the cores at once.
    func stopSpeedTestForRun() {
        guard speedTest.isRunning else { return }
        speedTest.task?.cancel()
    }

    /// Active's line while the test runs.
    func speedTestActivity() -> Activity? {
        guard let stage = speedTest.stage else { return nil }
        let percent = Int((stage.start * 100).rounded())
        return Activity(kind: "Speed test", line: "Speed test · \(percent)% · \(stage.rawValue)", fraction: stage.start,
                        help: "Measuring this Mac’s speed once, so build times are estimated for it: the bundled aligners on a small made-up genome, with and without the GPU, then Temp’s disk. About a minute; a run started now stops it. Developer › Hardware shows the result.",
                        step: stage.rawValue, live: .init(name: "Speed test", word: "Speed"))
    }
}
