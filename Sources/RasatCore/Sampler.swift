import Foundation

/// What the UI currently needs. Everything not demanded is skipped or slowed down.
public struct Demand: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let visible = Demand(rawValue: 1 << 0)
    public static let processes = Demand(rawValue: 1 << 1)
    public static let protectedProcesses = Demand(rawValue: 1 << 2)
    public static let gpuShare = Demand(rawValue: 1 << 3)
    public static let network = Demand(rawValue: 1 << 4)
    public static let allSensors = Demand(rawValue: 1 << 5)
}

public struct Capabilities: Sendable, Codable {
    public var smcSystemPower = false
    public var cpuRails = false
    public var frequency = false
    public var gpu = false
    public var mappedSensors = false
    public var smart = false
    public var battery = false
    public var hasFans = false
    public var temperatureSensors = 0
    public var maximumFreqP: Double?
    public var maximumFreqE: Double?
    public var maximumFreqGPU: Double?
}

/// Owns every probe and is the only place that reads the system on a schedule.
public actor Sampler {
    public typealias Handler = @Sendable (Frame) async -> Void

    private let processor: ProcessorProbe
    private let thermal: ThermalProbe
    private let memory = MemoryProbe()
    private let storage = StorageProbe()
    private let network = NetworkProbe()
    private let processes = ProcessProbe()
    private let history: HistoryStore?

    private var demand: Demand = []
    private var foregroundInterval: Double
    private var settings: [RuleID: RuleSetting]
    private var loop: Task<Void, Never>?
    private var nap: Task<Void, Never>?

    private var due: [String: Double] = [:]
    private var context = InsightContext(now: 0, trend: TrendWindow())
    private var gpuTimes: (values: [Int32: Double], time: Double)?
    private var lastEvent: [String: Double] = [:]
    private var topAccumulator: [String: (cpu: Double, memory: Double)] = [:]
    private var topCount = 0

    public init(history: HistoryStore?, interval: Double = 2, settings: [RuleID: RuleSetting] = RuleSetting.defaults) {
        self.history = history
        self.foregroundInterval = interval
        self.settings = settings
        processor = ProcessorProbe(model: Sysctl.string("hw.model") ?? "")
        thermal = ThermalProbe(chip: Sysctl.string("machdep.cpu.brand_string") ?? "")
        context.maximumFreqP = processor.tableP.max()
    }

    public func capabilities() -> Capabilities {
        let reading = thermal.sample(everything: false)
        return Capabilities(
            smcSystemPower: processor.hasSystemPower, cpuRails: processor.hasRails, frequency: processor.hasFrequency,
            gpu: processor.sample().1 != nil, mappedSensors: thermal.isMapped, smart: StorageProbe.smart() != nil,
            battery: BatteryProbe.sample() != nil, hasFans: reading.fans != nil, temperatureSensors: reading.sensors.count,
            maximumFreqP: processor.tableP.max(), maximumFreqE: processor.tableE.max(), maximumFreqGPU: processor.tableGPU.max())
    }

    public func setDemand(_ new: Demand) {
        guard new != demand else { return }
        let added = new.subtracting(demand)
        demand = new
        if added.contains(.processes) || added.contains(.protectedProcesses) { due["process"] = 0 }
        if added.contains(.gpuShare) { due["gpu"] = 0 }
        if !added.isEmpty { nap?.cancel() } // show fresh data right after navigation
    }

    public func setInterval(_ seconds: Double) { foregroundInterval = max(0.5, seconds); nap?.cancel() }
    public func setRules(_ new: [RuleID: RuleSetting]) { settings = new; due["insight"] = 0 }

    public func start(_ handler: @escaping Handler) {
        guard loop == nil else { return }
        loop = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let started = awakeSeconds()
                await handler(await self.tick())
                await self.rest(since: started)
            }
        }
    }

    public func stop() async {
        loop?.cancel()
        nap?.cancel()
        loop = nil
        await history?.flush()
    }

    private func rest(since started: Double) async {
        let interval = demand.contains(.visible) ? foregroundInterval : max(5, foregroundInterval)
        let remaining = max(0.25, interval - (awakeSeconds() - started))
        // Tolerance lets the kernel merge this wake-up with others.
        let task = Task { _ = try? await Task.sleep(for: .seconds(remaining), tolerance: .seconds(interval * 0.1)) }
        nap = task
        await task.value
    }

    private func isDue(_ name: String, every seconds: Double, _ now: Double) -> Bool {
        guard now >= due[name] ?? 0 else { return false }
        due[name] = now + seconds - 0.25
        return true
    }

    /// Takes one sample. Public so the command-line probe and the tests can drive it without the loop.
    public func tick() async -> Frame {
        let now = awakeSeconds()
        let date = Date()
        let isVisible = demand.contains(.visible)
        var f = Frame(date: date)

        let (cpu, gpu, power) = processor.sample()
        f.cpu = cpu
        f.gpu = gpu
        f.power = power
        f.memory = memory.sample()
        f.disk = storage.sampleIO()
        f.network = network.sample(details: demand.contains(.network))
        if isVisible || isDue("thermal", every: 10, now) { f.thermal = thermal.sample(everything: demand.contains(.allSensors)) }

        if isDue("battery", every: isVisible ? 5 : 20, now) {
            var battery = BatteryProbe.sample()
            // Recent macOS versions no longer publish the pack temperature here; the gas gauge HID sensors do.
            if battery != nil, battery?.temperature == nil { battery?.temperature = f.thermal?.battery ?? context.batteryTemperature }
            f.battery = battery
            f.hasNoBattery = battery == nil
        }
        if isDue("volumes", every: isVisible ? 30 : 120, now) { f.volumes = StorageProbe.volumes() }
        if isDue("smart", every: 1800, now) { f.smart = StorageProbe.smart() }

        let wantsProcesses = demand.contains(.processes)
        if isDue("process", every: wantsProcesses ? max(3, foregroundInterval) : 15, now) {
            f.processes = processes.sample(includeProtected: demand.contains(.protectedProcesses))
        }
        if demand.contains(.gpuShare), isDue("gpu", every: 4, now) { f.gpuShare = sampleGPUShare(now) }

        f.values = Self.metrics(f)
        await analyze(&f)
        return f
    }

    private func sampleGPUShare(_ now: Double) -> [Int32: Double]? {
        let current = ProcessorProbe.gpuTimeByProcess()
        defer { gpuTimes = (current, now) }
        guard let old = gpuTimes, now - old.time < 30, now > old.time else { return nil }
        return current.reduce(into: [:]) { out, item in
            guard let before = old.values[item.key], item.value > before else { return }
            out[item.key] = (item.value - before) / ((now - old.time) * 1e9) * 100
        }
    }

    static func metrics(_ f: Frame) -> [Metric: Double] {
        var v: [Metric: Double] = [:]
        if let c = f.cpu {
            v[.cpu] = c.total
            v[.cpuP] = c.performance
            v[.cpuE] = c.efficiency
            v[.freqP] = c.freqP
            v[.freqE] = c.freqE
        }
        v[.gpu] = f.gpu?.utilization
        if let m = f.memory {
            v[.memoryUsed] = m.used
            v[.memoryPressure] = m.pressurePercent
            v[.swap] = m.swapUsed
        }
        if let t = f.thermal {
            v[.tempCPU] = t.cpu
            v[.tempGPU] = t.gpu
            v[.tempSSD] = t.ssd
            v[.tempBattery] = t.battery
            v[.thermalPressure] = t.pressure.map { Double($0.rawValue) }
        }
        v[.powerSystem] = f.power?.system
        v[.powerCPU] = f.power?.cpu
        v[.powerGPU] = f.power?.gpu
        v[.diskRead] = f.disk?.read
        v[.diskWrite] = f.disk?.write
        v[.netIn] = f.network?.inRate
        v[.netOut] = f.network?.outRate
        v[.battery] = f.battery?.level
        return v
    }

    private func analyze(_ f: inout Frame) async {
        let t = f.date.timeIntervalSince1970
        await history?.record(f.values, at: f.date)

        context.now = t
        context.trend.append(f.values, at: t)
        context.memory = f.memory ?? context.memory
        context.battery = f.battery ?? context.battery
        context.smart = f.smart ?? context.smart
        context.activeP = f.cpu?.activeP
        if let thermal = f.thermal {
            context.pressure = thermal.pressure
            context.batteryTemperature = thermal.battery
        }
        if let volumes = f.volumes { context.systemVolume = volumes.first { $0.path == "/" } }
        if let processes = f.processes {
            context.tracker.update(processes, at: t)
            context.topMemory = Array(processes.sorted { $0.memory ?? 0 > $1.memory ?? 0 }.prefix(5))
            await recordTop(processes, date: f.date)
        }
        let now = awakeSeconds()
        if isDue("baseline", every: 3600, now), let history {
            await history.prune()
            for metric in [Metric.cpu, .powerSystem, .netOut] { context.baselines[metric] = await history.baseline(metric) }
        }
        if isDue("insight", every: 10, now) {
            let report = InsightEngine.evaluate(context, settings: settings)
            // A finding that stays active, or flickers, becomes one event.
            for finding in report.findings {
                defer { lastEvent[finding.id] = t }
                // After a relaunch the archive still knows about a finding that was already active.
                var last = lastEvent[finding.id]
                if last == nil { last = await history?.lastEvent(rule: finding.rule.rawValue, title: finding.title) }
                guard t - (last ?? 0) > 900 else { continue }
                await history?.recordEvent(rule: finding.rule.rawValue, severity: finding.severity, title: finding.title,
                                           detail: finding.observation, at: f.date)
            }
            f.insight = report
        }
    }

    /// Keeps the four busiest processes of each minute so the timeline can answer "what was running then?".
    private func recordTop(_ processes: [ProcessReading], date: Date) async {
        for p in processes where (p.cpu ?? 0) >= 1 {
            let old = topAccumulator[p.name] ?? (0, 0)
            topAccumulator[p.name] = (old.cpu + (p.cpu ?? 0), max(old.memory, p.memory ?? 0))
        }
        topCount += 1
        guard isDue("top", every: 60, awakeSeconds()) else { return }
        let top = topAccumulator.map { TopProcess(name: $0.key, cpu: $0.value.cpu / Double(topCount), memory: $0.value.memory) }
            .sorted { $0.cpu > $1.cpu }.prefix(4)
        if topCount > 1 { await history?.recordTop(Array(top), at: date) }
        topAccumulator = [:]
        topCount = 0
    }
}
