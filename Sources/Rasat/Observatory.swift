import AppKit
import Observation
import RasatCore
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case overview, processor, heat, memory, storage, network, energy, processes, timeline, insights, inventory
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Genel Bakış"
        case .processor: "İşlemci ve GPU"
        case .heat: "Isı"
        case .memory: "Bellek"
        case .storage: "Depolama"
        case .network: "Ağ"
        case .energy: "Enerji"
        case .processes: "Süreçler"
        case .timeline: "Zaman Çizelgesi"
        case .insights: "Gözlemler"
        case .inventory: "Donanım"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "scope"
        case .processor: "cpu"
        case .heat: "thermometer.medium"
        case .memory: "memorychip"
        case .storage: "internaldrive"
        case .network: "network"
        case .energy: "bolt"
        case .processes: "list.bullet.rectangle"
        case .timeline: "chart.xyaxis.line"
        case .insights: "text.magnifyingglass"
        case .inventory: "laptopcomputer"
        }
    }

    var demand: Demand {
        switch self {
        case .processor: [.processes, .protectedProcesses, .gpuShare]
        case .memory, .energy, .processes: [.processes, .protectedProcesses]
        case .overview: [.processes]
        case .network: [.network, .processes]
        default: []
        }
    }
}

struct SensorStats { var low: Double; var high: Double; var sum: Double; var count: Int; var mean: Double { sum / Double(count) } }

/// The main-actor side of the app: receives frames from the sampler and publishes them to views.
@MainActor @Observable
final class Observatory {
    static let shared = Observatory()

    var page: Page = .overview { didSet { updateDemand() } }
    var showsAllSensors = false { didSet { updateDemand() } }
    var isPaused = false { didSet { Task { isPaused ? await sampler.stop() : await launch() } } }

    private(set) var cpu = CPUReading()
    private(set) var gpu: GPUReading?
    private(set) var power = PowerReading()
    private(set) var thermal = ThermalReading()
    private(set) var memory = MemoryReading()
    private(set) var disk = DiskIOReading()
    private(set) var network = NetworkReading()
    private(set) var battery: BatteryReading?
    private(set) var volumes: [Volume] = []
    private(set) var smart: SMART?
    private(set) var processes: [ProcessReading] = []
    private(set) var gpuShare: [Int32: Double] = [:]
    private(set) var report: InsightReport?
    private(set) var capabilities: Capabilities?
    private(set) var inventory: Inventory?
    private(set) var live: [Metric: [HistoryPoint]] = [:]
    private(set) var coreHistory: [(time: Double, usage: [Double])] = []
    private(set) var sensorStats: [String: SensorStats] = [:]
    private(set) var now = Date()
    private(set) var hasData = false

    let scan = ScanSession()
    let history: HistoryStore
    @ObservationIgnored let sampler: Sampler
    @ObservationIgnored let preferences = Preferences.shared

    @ObservationIgnored private var isWindowVisible = false
    @ObservationIgnored private var isPopoverVisible = false
    @ObservationIgnored private var backlog: [Frame] = []
    @ObservationIgnored var onFrame: ((Frame) -> Void)?

    static let liveSpan = 300.0

    private init() {
        history = HistoryStore(url: HistoryStore.defaultURL, retentionDays: Preferences.shared.retentionDays)
        sampler = Sampler(history: history, interval: Preferences.shared.interval, settings: Preferences.shared.rules)
    }

    func launch() async {
        await sampler.start { [weak self] frame in await self?.receive(frame) }
        guard inventory == nil else { return }
        inventory = await Inventory.load()
        capabilities = await sampler.capabilities()
        // Continue the strip where the last session stopped, if that was recent.
        let t = Date()
        let earlier = await history.series(Metric.allCases, from: t.addingTimeInterval(-Self.liveSpan), to: t)
        for (metric, points) in earlier {
            let first = live[metric]?.first?.time ?? .infinity
            live[metric] = points.filter { $0.time < first - 5 } + (live[metric] ?? [])
        }
    }

    // MARK: Visibility

    /// While nothing is on screen, frames only reach the menu bar and the archive; views are not invalidated.
    func setVisible(window: Bool? = nil, popover: Bool? = nil) {
        isWindowVisible = window ?? isWindowVisible
        isPopoverVisible = popover ?? isPopoverVisible
        updateDemand()
        guard isOnScreen else { return }
        for frame in backlog { publish(frame) }
        backlog.removeAll()
    }

    private var isOnScreen: Bool { isWindowVisible || isPopoverVisible }

    private func updateDemand() {
        var demand: Demand = []
        if isOnScreen { demand.insert(.visible) }
        if isWindowVisible { demand.formUnion(page.demand) }
        if isPopoverVisible { demand.insert(.processes) }
        if isWindowVisible, page == .heat, showsAllSensors { demand.insert(.allSensors) }
        let sampler = sampler
        Task { await sampler.setDemand(demand) }
    }

    private func receive(_ frame: Frame) {
        if isOnScreen || !hasData { publish(frame) } else {
            backlog.append(frame)
            // The strip shows five minutes, so older frames can never become visible.
            if backlog.count > 70 { backlog.removeFirst(backlog.count - 70) }
        }
        onFrame?(frame)
        if let report = frame.insight { Notifier.shared.consider(report) }
    }

    private func publish(_ f: Frame) {
        now = f.date
        if let v = f.cpu { cpu = v }
        if let v = f.gpu { gpu = v }
        if let v = f.power { power = v }
        if let v = f.memory { memory = v }
        if let v = f.disk { disk = v }
        if let v = f.network { network = v }
        if let v = f.battery { battery = v } else if f.hasNoBattery { battery = nil }
        if let v = f.volumes { volumes = v }
        if let v = f.smart { smart = v }
        if let v = f.processes { processes = v }
        if let v = f.gpuShare { gpuShare = v }
        if let v = f.insight { report = v }
        if let v = f.thermal {
            thermal = v
            for s in v.sensors {
                var stats = sensorStats[s.id] ?? SensorStats(low: s.value, high: s.value, sum: 0, count: 0)
                stats.low = min(stats.low, s.value)
                stats.high = max(stats.high, s.value)
                stats.sum += s.value
                stats.count += 1
                sensorStats[s.id] = stats
            }
        }
        let t = f.date.timeIntervalSince1970
        for (metric, value) in f.values {
            live[metric, default: []].append(HistoryPoint(time: t, average: value, minimum: value, maximum: value))
            if let first = live[metric]?.first, first.time < t - Self.liveSpan - 30 {
                live[metric]?.removeAll { $0.time < t - Self.liveSpan - 4 }
            }
        }
        coreHistory.append((t, cpu.cores.map(\.usage)))
        coreHistory.removeAll { $0.time < t - Self.liveSpan }
        hasData = true
    }

    // MARK: Derived

    var liveDomain: ClosedRange<Double> {
        let t = now.timeIntervalSince1970
        // Right after launch the axis grows with the data instead of showing a mostly empty strip.
        let first = live[.cpu]?.first?.time ?? t
        let length = min(Self.liveSpan, max(60, ((t - first) / 60).rounded(.up) * 60))
        return t - length...t
    }

    var liveStep: Double { max(5, preferences.interval) * 1.2 }

    func lane(_ title: String, _ metrics: [(Metric, String?)], scale: Lane.Scale = .percent, mirrored: Bool = false) -> Lane {
        Lane(title: title, traces: metrics.map { Lane.Trace(metric: $0.0, points: live[$0.0] ?? [], label: $0.1) }, scale: scale, isMirrored: mirrored)
    }

    var systemVolume: Volume? { volumes.first { $0.path == "/" } }

    /// One sentence about the present, built only from current readings and active findings.
    var headline: (title: String, detail: String, severity: Severity?) {
        var parts: [String] = []
        if let t = thermal.cpu { parts.append("Çipin en sıcak noktası \(Format.celsius(t))") }
        if report?.findings.first?.rule != .memoryPressure { parts.append("bellek baskısı \(memory.pressure.title.lowercased(with: Locale(identifier: "tr")))") }
        if let p = power.system { parts.append("sistem \(Format.watts(p)) çekiyor") }
        let detail = parts.joined(separator: ", ") + "."
        if let worst = report?.findings.first, worst.severity >= .attention { return (worst.title, detail, worst.severity) }
        if cpu.total >= 70 { return ("İşlemci yoğun çalışıyor", detail, nil) }
        if (gpu?.utilization ?? 0) >= 70 { return ("GPU yoğun çalışıyor", detail, nil) }
        if cpu.total >= 30 { return ("Orta düzeyde etkinlik var", detail, nil) }
        return ("Her şey sakin", detail, nil)
    }

    // MARK: Export

    func exportReport(format: ReportFormat, from: Date, to: Date) async {
        let series = await history.series(Metric.allCases, from: from, to: to, limit: 1500)
        let events = await history.events(from: from, to: to)
        let data: Data?
        switch format {
        case .csv: data = Report.csv(series)
        case .json:
            data = try? Report(inventory: inventory, current: live.compactMapValues { $0.last?.average }, history: series, range: from...to,
                               findings: report?.findings ?? [], events: events, capabilities: capabilities).json()
        }
        guard let data else { return }
        let panel = NSSavePanel()
        let stamp = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "Rasat \(stamp).\(format.rawValue)"
        panel.allowedContentTypes = [format == .csv ? .commaSeparatedText : .json]
        guard await panel.begin() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }
}

enum ReportFormat: String { case json, csv }

@MainActor @Observable
final class ScanSession {
    enum State { case idle, running(ScanProgress), done(ScanResult), failed(String) }
    private(set) var state: State = .idle
    private(set) var targetName = ""
    var folder = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(_ path: String, name: String, expectedBytes: Double? = nil) {
        task?.cancel()
        targetName = name
        folder = 0
        state = .running(ScanProgress())
        task = Task { [weak self] in
            for await update in DiskScanner.scan(path, expectedBytes: expectedBytes) {
                guard !Task.isCancelled else { return }
                switch update {
                case .progress(let p): self?.state = .running(p)
                case .finished(let r): self?.state = .done(r)
                case .failed(let message): self?.state = .failed(message)
                }
            }
        }
    }

    func cancel() { task?.cancel(); state = .idle }
}

/// User settings, stored in the standard defaults database.
@MainActor @Observable
final class Preferences {
    static let shared = Preferences()

    enum MenuItem: String, CaseIterable, Identifiable {
        case temperature, cpu, gpu, memory, power, network
        var id: String { rawValue }
        var title: String {
            switch self {
            case .temperature: "CPU sıcaklığı"
            case .cpu: "CPU kullanımı"
            case .gpu: "GPU kullanımı"
            case .memory: "Bellek baskısı"
            case .power: "Sistem gücü"
            case .network: "Ağ hızı"
            }
        }
    }

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String { ["system": "Sistem", "light": "Açık", "dark": "Koyu"][rawValue]! }
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    @ObservationIgnored private let store = UserDefaults.standard

    var interval: Double { didSet { store.set(interval, forKey: "interval") } }
    var retentionDays: Int { didSet { store.set(retentionDays, forKey: "retentionDays") } }
    var showsMenuBar: Bool { didSet { store.set(showsMenuBar, forKey: "showsMenuBar") } }
    var menuItems: Set<MenuItem> { didSet { store.set(menuItems.map(\.rawValue), forKey: "menuItems") } }
    var hidesDockIcon: Bool { didSet { store.set(hidesDockIcon, forKey: "hidesDockIcon") } }
    var staysOnTop: Bool { didSet { store.set(staysOnTop, forKey: "staysOnTop") } }
    var notifies: Bool { didSet { store.set(notifies, forKey: "notifies") } }
    var appearance: Appearance { didSet { store.set(appearance.rawValue, forKey: "appearance") } }
    var rules: [RuleID: RuleSetting] {
        didSet { store.set(try? JSONEncoder().encode(rules), forKey: "rules") }
    }

    private init() {
        store.register(defaults: ["interval": 2.0, "retentionDays": 90, "showsMenuBar": true, "menuItems": ["temperature", "cpu"], "hidesDockIcon": true])
        interval = min(10, max(1, store.double(forKey: "interval")))
        retentionDays = max(1, store.integer(forKey: "retentionDays"))
        showsMenuBar = store.bool(forKey: "showsMenuBar")
        menuItems = Set((store.stringArray(forKey: "menuItems") ?? []).compactMap(MenuItem.init))
        hidesDockIcon = store.bool(forKey: "hidesDockIcon")
        staysOnTop = store.bool(forKey: "staysOnTop")
        notifies = store.bool(forKey: "notifies")
        appearance = Appearance(rawValue: store.string(forKey: "appearance") ?? "") ?? .system
        let saved = store.data(forKey: "rules").flatMap { try? JSONDecoder().decode([RuleID: RuleSetting].self, from: $0) }
        rules = RuleSetting.defaults.merging(saved ?? [:]) { $1 }
    }
}
