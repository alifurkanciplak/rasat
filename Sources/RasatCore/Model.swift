import Foundation

/// Where a number comes from. The UI shows this next to values that are not direct measurements.
public enum Provenance: String, Codable, Sendable {
    case measured      // read from a counter or sensor
    case computed      // arithmetic on measurements
    case estimated     // a prediction or model output, for example remaining battery time

    public var label: String {
        switch self {
        case .measured: "ölçüm"
        case .computed: "hesap"
        case .estimated: "tahmin"
        }
    }
}

/// Everything that is recorded over time. Raw values are stored in the database, so never renumber them.
public enum Metric: Int, CaseIterable, Codable, Sendable, Identifiable {
    case cpu = 1, cpuP = 2, cpuE = 3, gpu = 4
    case memoryUsed = 5, memoryPressure = 6, swap = 7
    case tempCPU = 8, tempGPU = 9, tempSSD = 10, tempBattery = 11
    case powerSystem = 12, powerCPU = 13, powerGPU = 14
    case diskRead = 15, diskWrite = 16, netIn = 17, netOut = 18
    case battery = 19, thermalPressure = 20, freqP = 21, freqE = 22

    public var id: Int { rawValue }

    public enum Unit: Sendable { case percent, bytes, bytesPerSecond, celsius, watts, megahertz, level }

    public var unit: Unit {
        switch self {
        case .cpu, .cpuP, .cpuE, .gpu, .memoryPressure, .battery: .percent
        case .memoryUsed, .swap: .bytes
        case .tempCPU, .tempGPU, .tempSSD, .tempBattery: .celsius
        case .powerSystem, .powerCPU, .powerGPU: .watts
        case .diskRead, .diskWrite, .netIn, .netOut: .bytesPerSecond
        case .thermalPressure: .level
        case .freqP, .freqE: .megahertz
        }
    }

    public var title: String {
        switch self {
        case .cpu: "İşlemci"
        case .cpuP: "P çekirdekleri"
        case .cpuE: "E çekirdekleri"
        case .gpu: "GPU"
        case .memoryUsed: "Kullanılan bellek"
        case .memoryPressure: "Bellek baskısı"
        case .swap: "Takas"
        case .tempCPU: "CPU sıcaklığı"
        case .tempGPU: "GPU sıcaklığı"
        case .tempSSD: "SSD sıcaklığı"
        case .tempBattery: "Pil sıcaklığı"
        case .powerSystem: "Sistem gücü"
        case .powerCPU: "CPU gücü"
        case .powerGPU: "GPU gücü"
        case .diskRead: "Disk okuma"
        case .diskWrite: "Disk yazma"
        case .netIn: "İndirme"
        case .netOut: "Yükleme"
        case .battery: "Pil"
        case .thermalPressure: "Termal baskı"
        case .freqP: "P frekansı"
        case .freqE: "E frekansı"
        }
    }

    /// Stable machine name for exports.
    public var key: String { String(describing: self) }

    public func format(_ value: Double) -> String {
        switch unit {
        case .percent: Format.percent(value)
        case .bytes: Format.bytes(value)
        case .bytesPerSecond: Format.rate(value)
        case .celsius: Format.celsius(value)
        case .watts: Format.watts(value)
        case .megahertz: Format.frequency(value)
        case .level: ThermalPressure(rawValue: Int(value.rounded()))?.title ?? "–"
        }
    }
}

public enum ThermalPressure: Int, Codable, Sendable, CaseIterable, Comparable {
    case nominal = 0, moderate, heavy, trapping, sleeping

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .nominal: "Normal"
        case .moderate: "Orta"
        case .heavy: "Ağır"
        case .trapping: "Kritik"
        case .sleeping: "Uyku eşiği"
        }
    }

    public var meaning: String {
        switch self {
        case .nominal: "Sistem ısı nedeniyle hız sınırlamıyor."
        case .moderate: "macOS ısıyı dengelemeye başladı. Arka plan işleri yavaşlayabilir."
        case .heavy: "macOS işlemci ve GPU hızını belirgin biçimde sınırlıyor."
        case .trapping: "Sistem kendini korumak için hızı en alt düzeylere çekiyor."
        case .sleeping: "Sistem soğumak için uykuya geçebilir."
        }
    }
}

// MARK: - Readings

public struct CoreReading: Sendable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable { case performance = "P", efficiency = "E" }
    public var id: Int
    public var kind: Kind
    public var indexInCluster: Int
    public var user: Double
    public var system: Double
    /// Average frequency while awake, from DVFS residency. nil when IOReport is unavailable or the core slept throughout.
    public var megahertz: Double?
    public var usage: Double { min(100, user + system) }
    public var name: String { "\(kind.rawValue)\(indexInCluster)" }
}

public struct FrequencyBand: Sendable, Codable, Identifiable {
    public var megahertz: Double
    /// Share of awake time spent at this step, 0...1
    public var share: Double
    public var id: Double { megahertz }
}

public struct CPUReading: Sendable, Codable {
    public init() {}
    public var total: Double = 0
    public var user: Double = 0
    public var system: Double = 0
    public var performance: Double?
    public var efficiency: Double?
    public var cores: [CoreReading] = []
    public var load: [Double] = []
    public var freqP: Double?
    public var freqE: Double?
    /// Share of time the P cluster was awake, 0...100
    public var activeP: Double?
    public var bandsP: [FrequencyBand] = []
    public var bandsE: [FrequencyBand] = []
}

public struct GPUReading: Sendable, Codable {
    public var utilization: Double = 0
    public var renderer: Double?
    public var tiler: Double?
    public var memoryInUse: Double?
    public var megahertz: Double?
    public var bands: [FrequencyBand] = []
}

public struct PowerReading: Sendable, Codable {
    public init() {}
    public var system: Double?
    public var cpuP: Double?
    public var cpuE: Double?
    public var gpu: Double?
    public var ane: Double?
    /// The P rail sensor is at its limit: real CPU power is at least this much.
    public var isCPUFloor = false
    /// Fallback for chips where the IOReport CPU channel works.
    public var cpuModel: Double?
    public var cpu: Double? {
        if let cpuP, let cpuE { return cpuP + cpuE }
        return cpuModel
    }
    public var cpuText: String? { cpu.map { (isCPUFloor ? "en az " : "") + Format.watts($0) } }
}

public struct Sensor: Sendable, Codable, Identifiable {
    public enum Group: String, Sendable, Codable, CaseIterable {
        case cpuP, cpuE, gpu, soc, pmu, ssd, battery, wireless, chassis, derived

        public var title: String {
            switch self {
            case .cpuP: "P çekirdek kümesi"
            case .cpuE: "E çekirdek kümesi"
            case .gpu: "GPU"
            case .soc: "SoC (diğer bölgeler)"
            case .pmu: "Güç yönetimi (PMU)"
            case .ssd: "SSD"
            case .battery: "Pil"
            case .wireless: "Kablosuz modül"
            case .chassis: "Kasa"
            case .derived: "Türetilmiş ve tanımlanmamış"
            }
        }
    }

    public enum Confidence: String, Sendable, Codable {
        case verified, conventional, unidentified

        public var label: String {
            switch self {
            case .verified: "yük testiyle doğrulandı"
            case .conventional: "yaygın adlandırma"
            case .unidentified: "anlamı doğrulanmadı"
            }
        }
    }

    public var id: String
    public var group: Group
    public var source: String
    public var confidence: Confidence
    public var value: Double
}

public struct ThermalReading: Sendable, Codable {
    public init() {}
    public var sensors: [Sensor] = []
    public var pressure: ThermalPressure?
    /// nil means the machine has no fans; an empty array means the state could not be read.
    public var fans: [Fan]?

    public struct Fan: Sendable, Codable, Identifiable {
        public var id: Int
        public var rpm: Double
        public var maximum: Double?
    }

    public func values(_ group: Sensor.Group) -> [Double] { sensors.filter { $0.group == group }.map(\.value) }
    public func average(_ group: Sensor.Group) -> Double? { values(group).mean }
    public func maximum(_ group: Sensor.Group) -> Double? { values(group).max() }

    /// The hottest CPU sensor of either cluster.
    public var cpu: Double? { [maximum(.cpuP), maximum(.cpuE)].compactMap { $0 }.max() }
    public var gpu: Double? { maximum(.gpu) }
    public var ssd: Double? { maximum(.ssd) }
    public var battery: Double? { average(.battery) }
}

public struct MemoryReading: Sendable, Codable {
    public init() {}
    public enum Pressure: Int, Sendable, Codable {
        case unknown = 0, normal = 1, warning = 2, critical = 4
        public var title: String {
            switch self {
            case .unknown: "Bilinmiyor"
            case .normal: "Normal"
            case .warning: "Uyarı"
            case .critical: "Kritik"
            }
        }
    }

    public var physical: Double = 0
    public var wired: Double = 0
    public var active: Double = 0
    public var inactive: Double = 0
    public var speculative: Double = 0
    public var free: Double = 0
    public var app: Double = 0
    public var compressed: Double = 0
    /// What the compressor's contents would occupy if they were not compressed.
    public var compressedLogical: Double = 0
    public var cached: Double = 0
    public var purgeable: Double = 0
    public var swapUsed: Double = 0
    public var swapTotal: Double = 0
    public var pressure: Pressure = .unknown
    /// 100 - kern.memorystatus_level
    public var pressurePercent: Double?
    public var swapInRate: Double = 0
    public var swapOutRate: Double = 0
    public var compressionRate: Double = 0
    public var decompressionRate: Double = 0

    /// Same definition as Activity Monitor: app + wired + compressed.
    public var used: Double { app + wired + compressed }
    public var compressionRatio: Double? { compressed > 0 ? compressedLogical / compressed : nil }
}

public struct DiskIOReading: Sendable, Codable {
    public init() {}
    public var read: Double = 0
    public var write: Double = 0
    public var readOps: Double = 0
    public var writeOps: Double = 0
}

public struct Volume: Sendable, Codable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var format: String
    public var device: String
    public var capacity: Double
    public var free: Double
    /// Includes space macOS can reclaim by purging.
    public var available: Double
    public var isInternal: Bool
    public var isRemovable: Bool
    public var isEncrypted: Bool?
    /// Mounted from a .dmg or similar file rather than a drive.
    public var isDiskImage = false
    public var used: Double { max(0, capacity - free) }
    public var purgeable: Double { max(0, available - free) }
}

public struct SMART: Sendable, Codable {
    public var criticalWarning: Int
    public var temperature: Double
    public var spare: Int
    public var spareThreshold: Int
    public var percentUsed: Int
    public var written: Double
    public var read: Double
    public var powerOnHours: Int
    public var powerCycles: Int
    public var unsafeShutdowns: Int
    public var mediaErrors: Int
}

public struct NetworkInterface: Sendable, Codable, Identifiable {
    public var id: String
    public var title: String
    public var isUp: Bool
    public var isPrimary: Bool
    public var addresses: [String]
    public var mac: String?
    public var mtu: Int
    public var inRate: Double
    public var outRate: Double
    public var sessionIn: Double
    public var sessionOut: Double
    public var errors: Double
}

public struct NetworkReading: Sendable, Codable {
    public init() {}
    public var inRate: Double = 0
    public var outRate: Double = 0
    public var sessionIn: Double = 0
    public var sessionOut: Double = 0
    public var interfaces: [NetworkInterface] = []
    public var router: String?
    public var dns: [String] = []
    public var wifi: WiFi?

    public struct WiFi: Sendable, Codable {
        public var rssi: Int
        public var noise: Int
        public var linkRate: Double
        public var channel: Int
        public var band: String
        public var width: String
        public var standard: String
    }
}

public struct BatteryReading: Sendable, Codable {
    public init() {}
    public var level: Double = 0
    public var isCharging = false
    public var isExternal = false
    public var isFull = false
    public var cycles: Int?
    public var designCycles: Int?
    public var design: Double?       // mAh
    public var nominal: Double?      // mAh
    public var remaining: Double?    // mAh
    public var temperature: Double?
    public var volts: Double?
    public var amps: Double?         // negative while discharging
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    public var adapterWatts: Double?
    public var adapterName: String?
    public var systemLoad: Double?   // W, battery controller telemetry
    public var watts: Double? { if let volts, let amps { volts * amps } else { nil } }
    public var health: Double? {
        guard let nominal, let design, design > 0 else { return nil }
        return min(100, nominal / design * 100)
    }
}

public struct ProcessReading: Sendable, Codable, Identifiable, Hashable {
    public struct Key: Hashable, Sendable, Codable { public var pid: Int32; public var start: Int64 }
    public enum State: String, Sendable, Codable {
        case running, idle, stopped, zombie
        public var title: String {
            switch self {
            case .running: "Çalışıyor"
            case .idle: "Beklemede"
            case .stopped: "Durduruldu"
            case .zombie: "Zombi"
            }
        }
    }

    public var key: Key
    public var id: Key { key }
    public var pid: Int32 { key.pid }
    public var parent: Int32
    public var uid: UInt32
    public var name: String
    public var path: String
    public var state: State
    /// Percent of one core, so a multithreaded process can exceed 100. nil until two samples exist.
    public var cpu: Double?
    /// Physical footprint; resident size for protected processes.
    public var memory: Double?
    public var threads: Int?
    /// Average power attributed by the kernel, in watts.
    public var watts: Double?
    public var diskRead: Double?
    public var diskWrite: Double?
    /// false when the values come from /bin/ps because the process belongs to another user.
    public var isDetailed: Bool
    public var startDate: Date { Date(timeIntervalSince1970: Double(key.start) / 1e6) }

    /// The outermost bundle, so helpers show their app's icon.
    public var bundlePath: String? {
        guard let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
}

public struct ProcessNetwork: Sendable, Codable, Identifiable {
    public var pid: Int32
    public var name: String
    public var inRate: Double
    public var outRate: Double
    public var totalIn: Double
    public var totalOut: Double
    public var id: Int32 { pid }
}

/// One sampler tick. Groups that were not due are nil.
public struct Frame: Sendable {
    public var date: Date
    public var cpu: CPUReading?
    public var gpu: GPUReading?
    public var power: PowerReading?
    public var thermal: ThermalReading?
    public var memory: MemoryReading?
    public var disk: DiskIOReading?
    public var network: NetworkReading?
    public var battery: BatteryReading?
    public var hasNoBattery = false
    public var volumes: [Volume]?
    public var smart: SMART?
    public var processes: [ProcessReading]?
    public var gpuShare: [Int32: Double]?
    public var values: [Metric: Double] = [:]
    public var insight: InsightReport?
}

extension Collection where Element == Double {
    public var mean: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }
    public var median: Double? {
        guard !isEmpty else { return nil }
        let s = sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
