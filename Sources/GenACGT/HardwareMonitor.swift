import AppKit
import Foundation
import GenACGTKit

/// The Mac's cores and memory, and live memory use.
/// Memory and heat are read every two seconds while the app runs; the plan
/// follows them, so a run takes fewer threads on its own when memory gets tight.
@Observable
final class HardwareMonitor {
    let profile: HardwareProfile = {
        let profile = HardwareProfile.current()
        // A chip naming its core clusters in a way GenACGT does not know (a later M chip): its slow cores would be taken for
        // fast ones. Said once per launch in the system log (Console: subsystem com.genacgt.app) so the rule can be taught.
        let unknown = profile.clusters.filter { !$0.isKnown }
        if !unknown.isEmpty {
            AppModel.log.notice("Unknown core clusters on \(profile.chip, privacy: .public): \(unknown.map { "\($0.name) \($0.cores)" }.joined(separator: ", "), privacy: .public); counted as fast cores")
        }
        return profile
    }()
    private(set) var memory: MemorySnapshot?
    private(set) var thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState

    /// Threads and memory a run would get right now: every core, at a lower priority (one mode since 26 November 2026).
    var plan: ResourcePlan {
        ResourcePlanner.plan(profile: profile, memory: memory)
    }

    /// One point of the CPU and memory graphs.
    struct Sample: Identifiable, Equatable {
        var id: Date { time }
        var time: Date
        /// Busy share of every core, 0...1.
        var cpu: Double
        /// Memory in use, 0...1 of installed memory.
        var memory: Double
        /// Cores working at least half the time.
        var busyCores: Int = 0
    }

    /// The last three minutes, one sample every two seconds.
    private(set) var history: [Sample] = []
    static let historyLength = 90

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var cpuSampler = CPUSampler()

    init() {
        refresh()
    }

    @ObservationIgnored private var pressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private var lastRefresh = Date.distantPast

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // macOS says when memory turns short (yellow) or critical (red), and back: the bar and the run's memory guard
        // learn it at once, not at the next sample.
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        source.resume()
        pressureSource = source
    }

    /// Every 2 seconds while a run goes or the Dock flows (the Dock follows the CPU), every 5 at rest.
    private func tick() {
        let working = dockFlows || isWorking()
        guard working || Date.now.timeIntervalSince(lastRefresh) >= 5 else { return }
        refresh()
    }

    /// The Dock's reading follows the CPU while it flows, with no window in sight too.
    @ObservationIgnored var dockFlows = false
    /// A run goes: its memory guard reads `memory` whatever is on screen.
    @ObservationIgnored var isWorking: () -> Bool = { false }

    /// A GenACGT window on screen: only then the bar needs new numbers (15 December 2026: with every window hidden the
    /// bar was still redrawn every 2 seconds, most of the app's 2% of a core at rest).
    private var seen: Bool {
        NSApp?.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) } ?? true
    }

    func refresh() {
        guard seen || dockFlows || isWorking() || history.isEmpty else { return }
        lastRefresh = .now
        let snapshot = MemorySnapshot.current(physical: profile.physicalMemory)
        // Only a change the bar would show (a hundredth of the memory, or the pressure): each write redraws the bar.
        if let snapshot, let memory, snapshot.pressure == memory.pressure,
           abs(Double(snapshot.used) - Double(memory.used)) < Double(snapshot.physical) / 100 {
        } else if snapshot != memory { memory = snapshot }
        let heat = ProcessInfo.processInfo.thermalState
        if heat != thermal { thermal = heat }
        if let load = cpuSampler.load() {
            history.append(Sample(time: .now, cpu: load.total, memory: snapshot.map { Double($0.used) / Double(max(1, $0.physical)) } ?? 0,
                                  busyCores: load.busyCores))
            if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
        }
    }

    /// Fixed numbers for snapshots and the self-test.
    func simulate(memory: MemorySnapshot?, thermal: ProcessInfo.ThermalState = .nominal) {
        timer?.invalidate()
        timer = nil
        self.memory = memory
        self.thermal = thermal
        let used = memory.map { Double($0.used) / Double(max(1, $0.physical)) } ?? 0.5
        let start = Date.now.addingTimeInterval(-Double(Self.historyLength) * 2)
        history = (0..<Self.historyLength).map { index in
            let wave = (sin(Double(index) / 7) + 1) / 2
            let cpu = 0.55 + 0.4 * wave
            return Sample(time: start.addingTimeInterval(Double(index) * 2), cpu: cpu, memory: min(1, used + 0.05 * wave),
                          busyCores: Int((cpu * Double(profile.totalCores)).rounded()))
        }
    }
}

/// The tools in BundledResources, and their versions once probed.
@Observable
final class ToolCatalogModel {
    private(set) var folder: URL?
    private(set) var tools: [BundledTool] = []
    private(set) var versions: [String: String] = [:]
    /// The upstream page of each program's release (upstream.tsv), by tool name.
    private(set) var upstreams: [String: URL] = [:]
    private(set) var isProbing = false
    /// What samtools says of its htslib (htscodecs, libdeflate), once probed.
    private(set) var htslib: BuiltInLibrary.HTSlibReport?
    /// The libraries built into the programs and into GenACGT (Developer › Bundled Tools › Built In).
    var builtIn: [BuiltInLibrary] { BuiltInLibrary.list(report: htslib) }

    var programs: [BundledTool] { tools.filter { $0.kind != .library } }
    var libraries: [BundledTool] { tools.filter { $0.kind == .library } }

    /// PATH and library paths for running the bundled tools.
    var environment: [String: String] { SamtoolsRS.environment(BinaryCatalog.environment(for: tools), port: running) }

    /// samtools-rs, when this copy carries it, and its line in Developer › Bundled Tools.
    private(set) var port: SamtoolsRS.Port?
    private(set) var portLine: BundledTool?
    /// The port while it is turned on.
    private var running: SamtoolsRS.Port? { SamtoolsRS.isOn() ? port : nil }

    /// The bundled programs and data, each named in one place.
    /// samtools-rs' while it is on (Developer › Bundled Tools, on by default since 19 December 2026), else the stock tools.
    var samtools: URL? { running?.samtools ?? stock("samtools") }
    var bcftools: URL? { running?.bcftools ?? stock("bcftools") }
    private func stock(_ name: String) -> URL? { BinaryCatalog.tool(named: name, in: tools)?.url }
    /// YFull's trees and markers, rCRS, and the GRCh38 → T2T chain.
    var haplogroupData: URL? { folder?.appending(path: "haplogroups", directoryHint: .isDirectory) }
    /// 23andMe v5's GRCh37 panel: the chip's positions (its Y and MT SNPs give the chip view of a haplogroup).
    var chipManifest: URL? { folder?.appending(path: "manifests/23andMe_v5_GRCh37.tsv.gz") }
    /// The SNPs two kits' DNA is compared at (`KitDNA.Site`).
    var peopleSites: URL? { folder?.appending(path: "people/sites.tsv.gz") }

    init() { rescan() }

    func rescan() {
        folder = BinaryCatalog.locate(resourceURL: Bundle.main.resourceURL)
        tools = folder.map { BinaryCatalog.scan($0) } ?? []
        port = folder.flatMap { SamtoolsRS.Port(in: $0) }
        portLine = port?.line
        upstreams = folder.map { BinaryCatalog.upstreams(in: $0) } ?? [:]
        versions = [:]
        htslib = nil
    }

    func probeVersions() async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }
        let env = environment
        let probes = (programs + [portLine].compactMap { $0 }).map { tool in
            (tool.id, Task { await BinaryCatalog.probeVersion(tool, environment: env) })
        }
        let samtools = BinaryCatalog.tool(named: "samtools", in: tools)
        let report = samtools.map { tool in Task { await BinaryCatalog.htslibReport(samtools: tool, environment: env) } }
        for (id, probe) in probes {
            versions[id] = await probe.value ?? "Unknown"
        }
        htslib = await report?.value
    }
}
