import Foundation

/// JSON and CSV exports. Contains no user name, serial number, IP or MAC address.
public struct Report: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public var metric: String
        public var title: String
        public var unit: String
        public var value: Double?
        public var history: [HistoryPoint]?
    }

    public var generator = "Rasat 1.0"
    public var createdAt: Date
    public var machine: String
    public var chip: String
    public var system: String
    public var rangeStart: Date?
    public var rangeEnd: Date?
    public var metrics: [Entry]
    public var findings: [Finding]
    public var events: [HistoryEvent]
    public var capabilities: Capabilities?
    public var notes = [
        "Sıcaklıklar ham sensör değerleridir. Sabit ofsetli türevler kullanılmaz.",
        "CPU gücü, SMC güç hatlarından hesaplanır ve yalnızca doğrulanmış modellerde bulunur. P hattı sensörü 6,5 W dolayında doyar; o düzeydeki değerler alt sınırdır.",
        "Boş değer, metriğin bu cihazda okunamadığını gösterir.",
    ]

    public init(inventory: Inventory?, current: [Metric: Double], history: [Metric: [HistoryPoint]]?, range: ClosedRange<Date>?,
                findings: [Finding], events: [HistoryEvent], capabilities: Capabilities?) {
        createdAt = Date()
        machine = inventory?.model ?? "–"
        chip = inventory?.chip ?? "–"
        system = ProcessInfo.processInfo.operatingSystemVersionString
        rangeStart = range?.lowerBound
        rangeEnd = range?.upperBound
        metrics = Metric.allCases.map {
            Entry(metric: $0.key, title: $0.title, unit: $0.unitSymbol, value: current[$0], history: history?[$0])
        }
        self.findings = findings
        self.events = events
        self.capabilities = capabilities
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// One row per time bucket and metric (long format), which spreadsheets and data tools can pivot.
    public static func csv(_ history: [Metric: [HistoryPoint]]) -> Data {
        var out = "zaman,metrik,birim,ortalama,minimum,maksimum\n"
        let formatter = ISO8601DateFormatter()
        for metric in Metric.allCases {
            for p in history[metric] ?? [] {
                out += "\(formatter.string(from: Date(timeIntervalSince1970: p.time))),\(metric.key),\(metric.unitSymbol),\(p.average),\(p.minimum),\(p.maximum)\n"
            }
        }
        return Data(out.utf8)
    }
}

extension Metric {
    public var unitSymbol: String {
        switch unit {
        case .percent: "%"
        case .bytes: "B"
        case .bytesPerSecond: "B/s"
        case .celsius: "C"
        case .watts: "W"
        case .megahertz: "MHz"
        case .level: "0-4"
        }
    }
}
