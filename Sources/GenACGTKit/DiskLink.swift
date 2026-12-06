import Foundation
import DiskArbitration

/// How a volume's disk is connected, as macOS says it (DiskArbitration's device protocol): an NVMe disk on Thunderbolt
/// reads and writes at internal speeds (M5 Pro, f9e8685), a USB one does not. Temp's warning follows it.
public enum DiskLink: Sendable, Equatable {
    case internalDisk, thunderbolt, usb, other(String)

    /// Whether runs on it sort as fast as on the internal disk, as a rule.
    public var isFast: Bool {
        switch self { case .internalDisk, .thunderbolt: true; default: false }
    }

    /// The disk of the nearest folder that exists: a kit's results folder is often not made yet when a run asks.
    public static func of(_ url: URL) -> DiskLink? {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 { folder.deleteLastPathComponent() }
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { return nil }
        let device = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, device),
              let description = DADiskCopyDescription(disk) as? [CFString: Any] else { return nil }
        if description[kDADiskDescriptionDeviceInternalKey] as? Bool == true { return .internalDisk }
        let link = description[kDADiskDescriptionDeviceProtocolKey] as? String ?? ""
        switch link.lowercased() {
        case "thunderbolt", "pci-express", "pci": return .thunderbolt
        case "usb": return .usb
        default: return .other(link)
        }
    }
}
