import Foundation
import IOKit

public struct Inventory: Sendable, Codable {
    public struct Item: Sendable, Codable, Identifiable {
        public var label: String
        public var value: String
        /// Serial numbers and similar identifiers are hidden until the user asks and are left out of reports.
        public var isPrivate = false
        public var id: String { label }
        public init(_ label: String, _ value: String, isPrivate: Bool = false) {
            (self.label, self.value, self.isPrivate) = (label, value, isPrivate)
        }
    }

    public struct Section: Sendable, Codable, Identifiable {
        public var title: String
        public var symbol: String
        public var items: [Item]
        public var id: String { title }
    }

    public var sections: [Section]
    public var bootDate: Date?
    public var chip: String
    public var model: String
    public var marketingName: String

    public static func load() async -> Inventory {
        await Task.detached(priority: .utility) { read() }.value
    }

    static func read() -> Inventory {
        let chip = Sysctl.string("machdep.cpu.brand_string") ?? "–"
        let model = Sysctl.string("hw.model") ?? "–"
        let name = productName() ?? model
        let p = Sysctl.int("hw.perflevel0.logicalcpu") ?? 0, e = Sysctl.int("hw.perflevel1.logicalcpu") ?? 0
        let (tableE, tableP, tableG) = ProcessorProbe.readTables()

        var machine = [Item("Ürün", name), Item("Model tanımlayıcı", model), Item("Çip", chip)]
        if let serial = serialNumber() { machine.append(Item("Seri numarası", serial, isPrivate: true)) }

        var processor = [Item("CPU çekirdekleri", "\(p + e) (\(p) P + \(e) E)")]
        if let f = tableP.max() { processor.append(Item("P çekirdeği tavan hızı", Format.frequency(f))) }
        if let f = tableE.max() { processor.append(Item("E çekirdeği tavan hızı", Format.frequency(f))) }
        for (level, label) in [(0, "P"), (1, "E")] {
            if let l2 = Sysctl.int("hw.perflevel\(level).l2cachesize"), let l1 = Sysctl.int("hw.perflevel\(level).l1dcachesize") {
                processor.append(Item("\(label) önbelleği", "L1 veri \(Format.bytes(Double(l1))), L2 \(Format.bytes(Double(l2)))"))
            }
        }
        Registry.services("IOAccelerator") { entry in
            if let cores = Registry.property(entry, "gpu-core-count") as? Int { processor.append(Item("GPU çekirdekleri", "\(cores)")) }
        }
        if let f = tableG.max() { processor.append(Item("GPU tavan hızı", Format.frequency(f))) }
        processor.append(Item("Birleşik bellek", "\(Format.bytes(Double(ProcessInfo.processInfo.physicalMemory))), CPU ve GPU ortak kullanır"))
        processor.append(Item("Bellek sayfa boyutu", Format.bytes(Double(Sysctl.int("hw.pagesize") ?? 0))))

        var uts = utsname()
        uname(&uts)
        let arch = withUnsafeBytes(of: &uts.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let system = [
            Item("macOS", ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")),
            Item("Kernel", "Darwin \(Sysctl.string("kern.osrelease") ?? "–")"), Item("Mimari", arch),
            Item("Açılış", Sysctl.bootDate.map { $0.formatted(.dateTime.locale(Locale(identifier: "tr")).day().month(.wide).hour().minute()) } ?? "–"),
        ]
        return Inventory(sections: [
            Section(title: "Bilgisayar", symbol: "laptopcomputer", items: machine),
            Section(title: "İşlemci ve bellek", symbol: "cpu", items: processor),
            Section(title: "Yazılım", symbol: "gearshape", items: system),
            Section(title: "Sürücüler", symbol: "internaldrive", items: drives()),
            Section(title: "USB aygıtları", symbol: "cable.connector", items: usb()),
        ], bootDate: Sysctl.bootDate, chip: chip, model: model, marketingName: name)
    }

    private static func productName() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return (Registry.property(entry, "product-name") as? Data).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func serialNumber() -> String? {
        var out: String?
        Registry.services("IOPlatformExpertDevice") { out = Registry.property($0, "IOPlatformSerialNumber") as? String }
        return out
    }

    private static func drives() -> [Item] {
        var items: [Item] = []
        Registry.services("IOBlockStorageDevice") { entry in
            let device = Registry.property(entry, "Device Characteristics") as? [String: Any] ?? [:]
            let link = Registry.property(entry, "Protocol Characteristics") as? [String: Any] ?? [:]
            guard let interconnect = link["Physical Interconnect"] as? String, interconnect != "Virtual Interface" else { return }
            let name = (device["Product Name"] as? String ?? "Sürücü").trimmingCharacters(in: .whitespaces)
            let place = link["Physical Interconnect Location"] as? String == "Internal" ? "dahili" : "harici"
            items.append(Item(items.contains { $0.label == name } ? "\(name) (\(items.count + 1))" : name, "\(interconnect), \(place)"))
        }
        return items
    }

    private static func usb() -> [Item] {
        var items: [Item] = []
        Registry.services("IOUSBHostDevice") { entry in
            let name = Registry.property(entry, "USB Product Name") as? String ?? Registry.name(entry)
            let vendor = Registry.property(entry, "USB Vendor Name") as? String ?? "üretici bilinmiyor"
            items.append(Item(items.contains { $0.label == name } ? "\(name) (\(items.count + 1))" : name, vendor))
        }
        return items
    }
}
