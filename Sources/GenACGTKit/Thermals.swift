import Foundation
import IOKit

// Temperatures for the bottom bar, read without root:
// - the processor: the hottest of Apple silicon's die sensors (IOHIDEventSystem's temperature services, "PMU tdie…"),
//   as Activity Monitor-like tools read them;
// - each NVMe SSD: its SMART log's composite temperature (IONVMeSMART, the interface smartctl uses on macOS), internal
//   and external (a Thunderbolt enclosure) alike. A USB disk without NVMe SMART says nothing.

/// One SSD's temperature.
public struct SSDTemperature: Sendable, Equatable {
    /// "APPLE SSD AP1024Z", "CT4000P310SSD8".
    public var name: String
    /// The volumes mounted from it, by their names ("2TB", "Crucial"): what the person calls the disk.
    public var volumes: [String] = []
    public var isInternal: Bool
    public var celsius: Double
}

public enum Thermals {
    // MARK: The processor

    @_silgen_name("IOHIDEventSystemClientCreate")
    private static func IOHIDEventSystemClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?
    @_silgen_name("IOHIDEventSystemClientSetMatching")
    private static func IOHIDEventSystemClientSetMatching(_ client: AnyObject, _ matching: CFDictionary) -> Int32
    @_silgen_name("IOHIDEventSystemClientCopyServices")
    private static func IOHIDEventSystemClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?
    @_silgen_name("IOHIDServiceClientCopyProperty")
    private static func IOHIDServiceClientCopyProperty(_ service: AnyObject, _ key: CFString) -> Unmanaged<AnyObject>?
    @_silgen_name("IOHIDServiceClientCopyEvent")
    private static func IOHIDServiceClientCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?
    @_silgen_name("IOHIDEventGetFloatValue")
    private static func IOHIDEventGetFloatValue(_ event: AnyObject, _ field: Int32) -> Double

    /// kIOHIDEventTypeTemperature, and its value field.
    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    /// Every temperature sensor macOS lists (name, °C); the PMU's unused channels read about −9200 and are left out.
    public static func sensors() -> [(name: String, celsius: Double)] {
        guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
        // Apple's vendor page (0xff00), usage 5: temperature sensors.
        _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] else { return [] }
        return services.compactMap { service in
            let name = IOHIDServiceClientCopyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            guard let event = IOHIDServiceClientCopyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            let value = IOHIDEventGetFloatValue(event, temperatureField)
            return (-40...150).contains(value) ? (name, value) : nil
        }
    }

    /// The processor's sensors, found once and kept with their client: making the client and listing every sensor each
    /// 5 seconds was most of the bottom bar's cost (15 December 2026, a profile of the app during a build).
    private final class ProcessorSensors: @unchecked Sendable {
        let lock = NSLock()
        var client: AnyObject?
        var services: [AnyObject]?
    }
    private static let kept = ProcessorSensors()

    /// The hottest spot of the processor now: the hottest core the SMC reports (`SMCCores`), else the die sensors
    /// `hottestProcessor` would pick (22 December 2026, the person on the M1 Pro: its cores read 95° and the bar said 59; the
    /// PMU's sensors there top out about 60° while the SMC's core keys read 100°; on the M5 Pro 94° against 100°).
    public static func processorTemperature() -> Double? {
        let die = dieTemperature()
        guard let cores = SMCCores.shared.hottest() else { return die }
        return max(cores, die ?? cores)
    }

    static func dieTemperature() -> Double? {
        kept.lock.withLock {
            if kept.services == nil {
                guard let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
                _ = IOHIDEventSystemClientSetMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
                let all = (IOHIDEventSystemClientCopyServices(client)?.takeRetainedValue() as? [AnyObject]) ?? []
                let named = all.map { ($0, IOHIDServiceClientCopyProperty($0, "Product" as CFString)?.takeRetainedValue() as? String ?? "") }
                let die = named.filter { $0.1.contains("tdie") }
                let cluster = named.filter { $0.1.contains("ACC") || $0.1.contains("SOC") || $0.1.contains("CPU") }
                kept.client = client
                kept.services = (die.isEmpty ? cluster : die).map(\.0)
            }
            return kept.services?.compactMap { service -> Double? in
                guard let event = IOHIDServiceClientCopyEvent(service, temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
                let value = IOHIDEventGetFloatValue(event, temperatureField)
                return (-40...150).contains(value) ? value : nil
            }.max()
        }
    }

    /// The hottest spot of the processor: the die sensors ("PMU tdie1"…), else the CPU cluster's ("pACC MTR …", older chips).
    public static func hottestProcessor(_ sensors: [(name: String, celsius: Double)]) -> Double? {
        let die = sensors.filter { $0.name.contains("tdie") }
        let cluster = sensors.filter { $0.name.contains("ACC") || $0.name.contains("SOC") || $0.name.contains("CPU") }
        return (die.isEmpty ? cluster : die).map(\.celsius).max()
    }

    /// The CPU cores' temperatures as the SMC reports them, read without root through AppleSMC's user client: keys Tp…
    /// (performance cores), Te… (efficiency cores) and TCM… (the cluster's maximum), each a float in °C. The keys are found
    /// once (every key listed, the float ones of those families kept); each reading asks only them. No SMC, or a struct
    /// layout this code does not know: nil, and the die sensors stand alone.
    final class SMCCores: @unchecked Sendable {
        static let shared = SMCCores()
        private let lock = NSLock()
        private var connection: io_connect_t = 0
        private var keys: [UInt32]?

        private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
        private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
        private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0 }
        /// AppleSMC's SMCParamStruct (80 bytes): KeyInfo is 9 bytes in Swift and 12 in C, hence the padding.
        private struct Param {
            var key: UInt32 = 0
            var version = Version()
            var pLimit = PLimit()
            var keyInfo = KeyInfo()
            var padding: UInt16 = 0
            var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
            var data32: UInt32 = 0
            var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        }
        private static let readBytes: UInt8 = 5, readIndex: UInt8 = 8, readInfo: UInt8 = 9
        private static func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
        private static let floatType = code("flt ")

        private func call(_ input: inout Param) -> Param? {
            var output = Param()
            var size = MemoryLayout<Param>.stride
            let status = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &output, &size)
            return status == kIOReturnSuccess && output.result == 0 ? output : nil
        }

        private func info(_ key: UInt32) -> KeyInfo? {
            var input = Param(); input.key = key; input.data8 = Self.readInfo
            return call(&input)?.keyInfo
        }

        private func float(_ key: UInt32, _ info: KeyInfo) -> Double? {
            var input = Param(); input.key = key; input.keyInfo.dataSize = info.dataSize; input.data8 = Self.readBytes
            guard let output = call(&input) else { return nil }
            let value = Double(Float(bitPattern: UInt32(truncatingIfNeeded: output.bytes.0)))
            return (1...150).contains(value) ? value : nil
        }

        private func open() -> Bool {
            if connection != 0 { return true }
            guard MemoryLayout<Param>.size == 80 else { return false }
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
            guard service != 0 else { return false }
            defer { IOObjectRelease(service) }
            return IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess
        }

        private func findKeys() -> [UInt32] {
            guard let count = info(Self.code("#KEY")).flatMap({ info -> UInt32? in
                var input = Param(); input.key = Self.code("#KEY"); input.keyInfo.dataSize = info.dataSize; input.data8 = Self.readBytes
                return call(&input).map { UInt32(truncatingIfNeeded: $0.bytes.0).bigEndian }
            }), count < 10_000 else { return [] }
            var found: [UInt32] = []
            for index in 0..<count {
                var input = Param(); input.data8 = Self.readIndex; input.data32 = index
                guard let key = call(&input)?.key else { continue }
                let name = String(bytes: [UInt8(key >> 24), UInt8(key >> 16 & 0xff), UInt8(key >> 8 & 0xff), UInt8(key & 0xff)], encoding: .ascii) ?? ""
                guard name.hasPrefix("Tp") || name.hasPrefix("Te") || name.hasPrefix("TCM"),
                      let info = info(key), info.dataType == Self.floatType, info.dataSize == 4, float(key, info) != nil else { continue }
                found.append(key)
            }
            return found
        }

        /// The hottest core now, °C.
        func hottest() -> Double? {
            lock.withLock {
                guard open() else { return nil }
                if keys == nil { keys = findKeys() }
                return keys?.compactMap { key in info(key).flatMap { float(key, $0) } }.max()
            }
        }
    }

    // MARK: SSDs

    /// IONVMeSMART's user client and interface (IOKit's NVMeSMARTLibExternal.h), and IOCFPlugIn's own interface.
    private static var smartClientType: CFUUID? { CFUUIDGetConstantUUIDWithBytes(nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F,
                                                                         0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F) }
    private static var smartInterface: CFUUID? { CFUUIDGetConstantUUIDWithBytes(nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF,
                                                                        0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6) }
    private static var plugInInterface: CFUUID? { CFUUIDGetConstantUUIDWithBytes(nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4,
                                                                         0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F) }

    /// Every NVMe SSD with its SMART temperature.
    public static func ssds() -> [SSDTemperature] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IONVMeBlockStorageDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [SSDTemperature] = []
        let mounted = mountedVolumesByDevice()
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let device = IORegistryEntryCreateCFProperty(service, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            let link = IORegistryEntryCreateCFProperty(service, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            let name = (device?["Product Name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? "SSD"
            guard let celsius = smartTemperature(service) else { continue }
            var id: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &id)
            result.append(SSDTemperature(name: name, volumes: mounted[id] ?? [],
                                         isInternal: link?["Physical Interconnect Location"] as? String == "Internal", celsius: celsius))
        }
        return result
    }

    /// Each NVMe device's mounted volumes, by the device's registry entry ID: a volume's IOMedia (from statfs's /dev/diskNsM) is
    /// followed up the service plane (APFS volume, container, partition, whole disk) to its IONVMeBlockStorageDevice.
    private static func mountedVolumesByDevice() -> [UInt64: [String]] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var found: [UInt64: [String]] = [:]
        for url in urls where url.path.hasPrefix("/Volumes/") {
            var info = statfs()
            guard statfs(url.path, &info) == 0 else { continue }
            let device = withUnsafeBytes(of: info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard device.hasPrefix("/dev/") else { continue }
            let bsd = String(device.dropFirst(5))
            var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, bsd))
            var depth = 0
            while entry != 0, depth < 40 {
                if IOObjectConformsTo(entry, "IONVMeBlockStorageDevice") != 0 {
                    var id: UInt64 = 0
                    IORegistryEntryGetRegistryEntryID(entry, &id)
                    let name = (try? url.resourceValues(forKeys: Set(keys)))?.volumeLocalizedName ?? url.lastPathComponent
                    found[id, default: []].append(name)
                    break
                }
                var parent: io_registry_entry_t = 0
                let status = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
                IOObjectRelease(entry)
                entry = status == KERN_SUCCESS ? parent : 0
                depth += 1
            }
            if entry != 0 { IOObjectRelease(entry) }
        }
        return found
    }

    /// The SMART log's composite temperature (bytes 1–2, kelvin).
    private static func smartTemperature(_ service: io_service_t) -> Double? {
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, smartClientType, plugInInterface, &plugin, &score) == KERN_SUCCESS,
              let plugin, let vtable = plugin.pointee else { return nil }
        defer { IODestroyPlugInInterface(plugin) }
        var smart: LPVOID?
        guard vtable.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(smartInterface), &smart) == S_OK, let smart else { return nil }
        // IONVMeSMARTInterface: IUnknown's reserved pointer, QueryInterface, AddRef, Release (8 bytes each), version and
        // revision (2 each, padded to 8), then SMARTReadData.
        let functions = smart.assumingMemoryBound(to: UnsafeMutableRawPointer.self).pointee
        typealias Read = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> IOReturn
        typealias Release = @convention(c) (UnsafeMutableRawPointer?) -> UInt32
        defer { _ = functions.load(fromByteOffset: 24, as: Release.self)(smart) }
        var log = [UInt8](repeating: 0, count: 512)
        let status = log.withUnsafeMutableBytes { functions.load(fromByteOffset: 40, as: Read.self)(smart, $0.baseAddress) }
        let kelvin = Int(log[1]) | Int(log[2]) << 8
        guard status == kIOReturnSuccess, kelvin > 200 else { return nil }
        return Double(kelvin - 273)
    }
}
