import CProbe
import DiskArbitration
import Foundation
import IOKit

final class StorageProbe {
    private struct Counters { var read = 0.0, write = 0.0, readOps = 0.0, writeOps = 0.0 }
    private var last: (Counters, Double)?

    /// Throughput of physical drives. Disk images are skipped because their I/O already reaches the host drive.
    func sampleIO() -> DiskIOReading? {
        var c = Counters()
        Registry.services("IOBlockStorageDriver") { entry in
            if let p = Registry.inherited(entry, "Protocol Characteristics") as? [String: Any],
               p["Physical Interconnect"] as? String == "Virtual Interface" { return }
            guard let s = Registry.property(entry, "Statistics") as? [String: Any] else { return }
            c.read += s["Bytes (Read)"] as? Double ?? 0
            c.write += s["Bytes (Write)"] as? Double ?? 0
            c.readOps += s["Operations (Read)"] as? Double ?? 0
            c.writeOps += s["Operations (Write)"] as? Double ?? 0
        }
        let now = awakeSeconds()
        defer { last = (c, now) }
        guard let (old, time) = last, now > time else { return nil }
        let dt = now - time
        func rate(_ a: Double, _ b: Double) -> Double { b >= a ? (b - a) / dt : 0 }
        var reading = DiskIOReading()
        reading.read = rate(old.read, c.read)
        reading.write = rate(old.write, c.write)
        reading.readOps = rate(old.readOps, c.readOps)
        reading.writeOps = rate(old.writeOps, c.writeOps)
        return reading
    }

    static func volumes() -> [Volume] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeLocalizedFormatDescriptionKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
            .volumeIsLocalKey, .volumeIsReadOnlyKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []
        let session = DASessionCreate(nil)
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys), v.volumeIsLocal == true,
                  let total = v.volumeTotalCapacity, total > 0 else { return nil }
            let free = Double(v.volumeAvailableCapacity ?? 0)
            var fs = statfs()
            let device = statfs(url.path, &fs) == 0
                ? withUnsafeBytes(of: &fs.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : ""
            // FileVault encrypts the data volume. The sealed system volume at "/" always reports unencrypted.
            var data = statfs()
            let encrypted = url.path == "/" && statfs("/System/Volumes/Data", &data) == 0
                ? withUnsafeBytes(of: &data.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : device
            let media = session.map { describe(device, $0) } ?? [:]
            return Volume(path: url.path, name: v.volumeName ?? url.lastPathComponent,
                          format: v.volumeLocalizedFormatDescription ?? "", device: device,
                          capacity: Double(total), free: free,
                          available: max(free, Double(v.volumeAvailableCapacityForImportantUsage ?? 0)),
                          isInternal: v.volumeIsInternal ?? false,
                          isRemovable: (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false),
                          isEncrypted: session.flatMap { describe(encrypted, $0)[kDADiskDescriptionMediaEncryptedKey as String] as? Bool },
                          isDiskImage: media[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface")
        }
    }

    private static func describe(_ device: String, _ session: DASession) -> [String: Any] {
        DADiskCreateFromBSDName(nil, session, device).flatMap { DADiskCopyDescription($0) as? [String: Any] } ?? [:]
    }

    static func smart() -> SMART? {
        var raw = rs_smart()
        guard rs_smart_read(&raw) else { return nil }
        return SMART(criticalWarning: Int(raw.critical_warning), temperature: raw.temperature, spare: Int(raw.spare),
                     spareThreshold: Int(raw.spare_threshold), percentUsed: Int(raw.percent_used),
                     written: raw.bytes_written, read: raw.bytes_read, powerOnHours: Int(clamping: raw.power_on_hours),
                     powerCycles: Int(clamping: raw.power_cycles), unsafeShutdowns: Int(clamping: raw.unsafe_shutdowns),
                     mediaErrors: Int(clamping: raw.media_errors))
    }
}

/// APFS containers and the volumes that share their space, from `diskutil apfs list -plist`.
public struct APFSContainer: Sendable, Codable, Identifiable {
    public struct Volume: Sendable, Codable, Identifiable {
        public var id: String
        public var name: String
        public var role: String
        public var used: Double
        public var isEncrypted: Bool
        public var isLocked: Bool
    }

    public var id: String
    public var capacity: Double
    public var free: Double
    public var volumes: [Volume]

    public static func load() async -> [APFSContainer] {
        await Task.detached(priority: .utility) {
            runTool("/usr/sbin/diskutil", ["apfs", "list", "-plist"]).map(parse) ?? []
        }.value
    }

    static func parse(_ data: Data) -> [APFSContainer] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else { return [] }
        return containers.compactMap { c in
            guard let id = c["ContainerReference"] as? String, let capacity = c["CapacityCeiling"] as? Double else { return nil }
            let volumes = (c["Volumes"] as? [[String: Any]] ?? []).map { v in
                Volume(id: v["DeviceIdentifier"] as? String ?? UUID().uuidString, name: v["Name"] as? String ?? "–",
                       role: (v["Roles"] as? [String])?.first ?? "", used: v["CapacityInUse"] as? Double ?? 0,
                       isEncrypted: (v["FileVault"] as? Bool ?? false) || (v["Encryption"] as? Bool ?? false),
                       isLocked: v["Locked"] as? Bool ?? false)
            }
            return APFSContainer(id: id, capacity: capacity, free: c["CapacityFree"] as? Double ?? 0,
                                 volumes: volumes.sorted { $0.used > $1.used })
        }.sorted { $0.capacity > $1.capacity }
    }
}
