import Foundation
import Testing
@testable import GenACGTKit

@Suite("minibwa's settings per Mac")
struct MinibwaSettingsTests {
    private func pick(chip: String = "Apple M4 Max", _ memory: Int, _ rescue: Double?, _ extend: Double?) -> MinibwaSettings {
        var gpu = [Calibration.cpuMode: 10.0]
        gpu[MinibwaSettings.rescue] = rescue
        gpu[MinibwaSettings.extend] = extend
        return .pick(chip: chip, memoryGB: memory, gpu: gpu)
    }

    @Test("A measured Mac takes the table's settings, whatever its speed test says")
    func measured() {
        #expect(pick(chip: "Apple M1 Pro", 64, 5, 5) == MinibwaSettings.measured["Apple M1 Pro"])
    }

    @Test("Without an answer, the CPU")
    func noAnswer() {
        #expect(MinibwaSettings.pick(chip: "Apple M4 Max", memoryGB: 64, gpu: nil) == .cpu)
        #expect(MinibwaSettings.pick(chip: "Apple M4 Max", memoryGB: 64, gpu: [:]) == .cpu)
        #expect(pick(64, nil, nil) == .cpu)
    }

    @Test("A GPU mode needs both a clear gain and the memory")
    func rules() {
        #expect(pick(64, 9, 8).acceleration == MinibwaSettings.extend)
        #expect(pick(24, 9, 8) == MinibwaSettings(acceleration: MinibwaSettings.rescue, memory: 0))
        #expect(pick(16, 9, 8) == MinibwaSettings(acceleration: MinibwaSettings.rescue, memory: 0), "an M1 Pro with 16 GB was faster with it")
        #expect(pick(8, 9, 8) == .cpu)
        #expect(pick(64, 9.8, 9.5) == .cpu)
        #expect(pick(64, 30, 30) == .cpu)
    }

    @Test("A part starts with the GPU mode its free memory allows, else on the CPU")
    func roomForTheGPU() throws {
        let gb: UInt64 = 1 << 30
        let extend = MinibwaSettings.extend, rescue = MinibwaSettings.rescue
        func chain(_ mode: String?, _ arguments: [String] = ["map", "--rs-fixmate", "--mem=0", "-t", "8"]) -> CommandChain {
            CommandChain([ToolCommand(URL(filePath: "/x/samtools"), ["cat"]),
                          ToolCommand(URL(filePath: "/x/minibwa"), arguments, environment: mode.map { ["SAMTOOLS_RS_ACCEL": $0] } ?? [:])])
        }
        func start(_ mode: String?, free: UInt64, pressure: Int = 1, forced: Bool = false) -> CommandChain {
            SamtoolsRS.fitting(chain(mode), memory: MemorySnapshot(physical: 64 * gb, used: (64 - free) * gb, systemPressureLevel: pressure),
                               forced: forced).chain
        }
        let cpu = chain(nil, ["map", "--rs-fixmate", "-t", "8"])
        let most = try #require(MinibwaSettings.room[extend]) / gb, least = try #require(MinibwaSettings.room[rescue]) / gb
        #expect(least < most)
        #expect(start(extend, free: most) == chain(extend))
        #expect(start(extend, free: most - 1) == chain(rescue))
        #expect(start(extend, free: least - 1) == cpu)
        #expect(start(rescue, free: least) == chain(rescue))
        #expect(start(rescue, free: least - 1) == cpu)
        #expect(start(extend, free: 40, pressure: 2) == cpu)
        #expect(SamtoolsRS.fitting(chain(extend), memory: nil, forced: false).chain == cpu)
        // A forced mode stays, and the CPU's own command line is not touched.
        #expect(start(extend, free: 1, forced: true) == chain(extend))
        #expect(start(nil, free: 1) == chain(nil))
    }

    @Test("The settings are minibwa's arguments")
    func arguments() {
        #expect(MinibwaSettings.cpu.arguments.isEmpty)
        #expect(MinibwaSettings(memory: 0, inflight: 2).arguments == ["--mem=0", "--inflight=2"])
    }

    @Test("A score from before the GPU was tried still reads")
    func oldScore() throws {
        let old = #"{"chip":"Apple M2","cores":8,"memoryGB":16,"date":0,"version":1,"threads":8,"effectiveCores":6,"megabases":180,"minibwaSeconds":10,"bwaSeconds":20,"sortSeconds":2}"#
        #expect(try JSONDecoder().decode(CalibrationScore.self, from: Data(old.utf8)).gpuSeconds == nil)
    }
}
