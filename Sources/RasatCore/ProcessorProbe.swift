import CProbe
import Foundation
import IOKit

/// CPU, GPU, frequency and rail power. Owned and serialized by `Sampler`.
final class ProcessorProbe {
    struct Topology {
        var kinds: [CoreReading.Kind]
        var indexInCluster: [Int]
    }

    let topology: Topology
    let tableP: [Double]
    let tableE: [Double]
    let tableGPU: [Double]
    private var lastTicks: [rs_ticks] = []
    private let hasReport: Bool
    private let rails: Rails

    /// SMC power keys. `PSTR` is the whole system. The cluster rails were identified with load tests on
    /// Mac16,12 (P-only, all-core and GPU load), so they are only used on that model. Checked against the kernel's
    /// per-process energy counters: the E rail agrees (0.37 W vs 0.39 W), but the P rail's current sensor stops at
    /// about 6.8 A (6.45 W while the kernel counts 9.1 W), so readings at that limit are only a lower bound.
    private struct Rails {
        var system, cpuP, cpuE, currentP: rs_smc_key?
        init(model: String) {
            system = Self.key("PSTR")
            guard model == "Mac16,12" else { return }
            cpuP = Self.key("PP0b")
            cpuE = Self.key("PPbb")
            currentP = Self.key("IP0b")
        }
        static func key(_ name: String) -> rs_smc_key? {
            var k = rs_smc_key()
            return rs_smc_lookup(name, &k) ? k : nil
        }
    }

    init(model: String) {
        _ = rs_smc_open()
        topology = Self.readTopology()
        (tableE, tableP, tableGPU) = Self.readTables()
        hasReport = rs_ior_open()
        rails = Rails(model: model)
        if hasReport { var warmup = rs_report(); _ = rs_ior_sample(&warmup) }
        lastTicks = Self.ticks()
    }

    static let railLimit = 6.7 // ampere

    var hasRails: Bool { rails.cpuP != nil && rails.cpuE != nil }
    var hasSystemPower: Bool { rails.system != nil }
    var hasFrequency: Bool { hasReport && !tableP.isEmpty }

    private static func ticks() -> [rs_ticks] {
        var buffer = [rs_ticks](repeating: rs_ticks(), count: 64)
        let n = rs_cpu_ticks(&buffer, 64)
        return Array(buffer.prefix(Int(n)))
    }

    private static func readTopology() -> Topology {
        let count = Sysctl.int("hw.logicalcpu") ?? 1
        var kinds = [CoreReading.Kind](repeating: .performance, count: count)
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        if root != 0 {
            Registry.children(root, plane: "IODeviceTree") { cpu in
                guard let type = (Registry.property(cpu, "cluster-type") as? Data)?.first,
                      let id = (Registry.property(cpu, "logical-cpu-id") as? Data)?.littleEndian32
                        ?? Int(Registry.name(cpu).drop { !$0.isNumber }).map(UInt32.init) else { return }
                if Int(id) < count { kinds[Int(id)] = type == UInt8(ascii: "E") ? .efficiency : .performance }
            }
            IOObjectRelease(root)
        }
        var seen: [CoreReading.Kind: Int] = [:]
        let indexes = kinds.map { kind in
            defer { seen[kind, default: 0] += 1 }
            return seen[kind, default: 0]
        }
        return Topology(kinds: kinds, indexInCluster: indexes)
    }

    /// DVFS steps from the power manager node: pairs of (frequency, voltage).
    static func parseFrequencyTable(_ data: Data?) -> [Double] {
        guard let data else { return [] }
        return stride(from: 0, to: data.count - 7, by: 8).compactMap { offset in
            let raw = Double(data.littleEndian32(at: offset))
            guard raw > 1 else { return nil }
            // M4 stores kHz, earlier chips and the GPU store Hz.
            return raw > 50_000_000 ? raw / 1e6 : raw / 1e3
        }
    }

    static func readTables() -> ([Double], [Double], [Double]) {
        var e: [Double] = [], p: [Double] = [], g: [Double] = []
        Registry.services("AppleARMIODevice") { entry in
            guard e.isEmpty, Registry.name(entry) == "pmgr" else { return }
            e = parseFrequencyTable(Registry.property(entry, "voltage-states1-sram") as? Data)
            p = parseFrequencyTable(Registry.property(entry, "voltage-states5-sram") as? Data)
            g = parseFrequencyTable(Registry.property(entry, "voltage-states9") as? Data)
        }
        return (e, p, g)
    }

    /// Average awake frequency and time-in-step. Returns nil if the table does not match the reported states.
    static func residency(_ active: [Int64], table: [Double]) -> (mhz: Double, bands: [FrequencyBand])? {
        guard !table.isEmpty, active.count == table.count else { return nil }
        let total = Double(active.reduce(0, +))
        guard total > 0 else { return nil }
        let bands = zip(table, active).map { FrequencyBand(megahertz: $0, share: Double($1) / total) }
        return (bands.reduce(0) { $0 + $1.megahertz * $1.share }, bands)
    }

    func sample() -> (CPUReading, GPUReading?, PowerReading) {
        var cpu = CPUReading()
        let now = Self.ticks()
        if now.count == lastTicks.count {
            for (i, (a, b)) in zip(lastTicks, now).enumerated() {
                let user = Double((b.user &- a.user) &+ (b.nice &- a.nice))
                let system = Double(b.system &- a.system)
                let total = user + system + Double(b.idle &- a.idle)
                guard total > 0, i < topology.kinds.count else { continue }
                cpu.cores.append(CoreReading(id: i, kind: topology.kinds[i], indexInCluster: topology.indexInCluster[i],
                                             user: user / total * 100, system: system / total * 100))
            }
        }
        lastTicks = now
        cpu.user = cpu.cores.map(\.user).mean ?? 0
        cpu.system = cpu.cores.map(\.system).mean ?? 0
        cpu.total = min(100, cpu.user + cpu.system)
        cpu.performance = cpu.cores.filter { $0.kind == .performance }.map(\.usage).mean
        cpu.efficiency = cpu.cores.filter { $0.kind == .efficiency }.map(\.usage).mean
        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) == 3 { cpu.load = load }

        var gpu = Self.gpuStatistics()
        var power = PowerReading()
        power.system = Self.read(rails.system)
        power.cpuP = Self.read(rails.cpuP)
        power.cpuE = Self.read(rails.cpuE)
        power.isCPUFloor = (Self.read(rails.currentP) ?? 0) >= Self.railLimit

        var report = rs_report()
        if hasReport, rs_ior_sample(&report) {
            apply(&report, cpu: &cpu, gpu: &gpu)
            if report.gpu_joules > 0 { power.gpu = report.gpu_joules / report.seconds }
            if report.ane_joules > 0 { power.ane = report.ane_joules / report.seconds }
            if report.cpu_joules > 0 { power.cpuModel = report.cpu_joules / report.seconds }
        }
        return (cpu, gpu, power)
    }

    private func apply(_ report: inout rs_report, cpu: inout CPUReading, gpu: inout GPUReading?) {
        var sums: [Int32: [Int64]] = [:]
        var idle: [Int32: Int64] = [:]
        var order: [Int32: Int] = [:]
        for i in 0..<report.perf_count {
            let (kind, active, sleeping) = withUnsafePointer(to: &report) { pointer in
                let perf = rs_report_perf(pointer, i)
                return (perf.pointee.kind, (0..<perf.pointee.state_count).map { rs_perf_active(perf, $0) }, perf.pointee.idle)
            }
            sums[kind] = sums[kind].map { zip($0, active).map(+) } ?? active
            idle[kind, default: 0] += sleeping
            let position = order[kind, default: 0]
            order[kind] = position + 1
            guard kind != RS_PERF_GPU else { continue }
            let coreKind: CoreReading.Kind = kind == RS_PERF_P ? .performance : .efficiency
            if let index = cpu.cores.firstIndex(where: { $0.kind == coreKind && $0.indexInCluster == position }) {
                cpu.cores[index].megahertz = Self.residency(active, table: coreKind == .performance ? tableP : tableE)?.mhz
            }
        }
        if let states = sums[Int32(RS_PERF_P)], let r = Self.residency(states, table: tableP) {
            (cpu.freqP, cpu.bandsP) = (r.mhz, r.bands)
            let awake = Double(states.reduce(0, +)), asleep = Double(idle[Int32(RS_PERF_P)] ?? 0)
            cpu.activeP = awake / (awake + asleep) * 100
        }
        if let states = sums[Int32(RS_PERF_E)], let r = Self.residency(states, table: tableE) {
            (cpu.freqE, cpu.bandsE) = (r.mhz, r.bands)
        }
        if let states = sums[Int32(RS_PERF_GPU)], let r = Self.residency(states, table: tableGPU) {
            gpu?.megahertz = r.mhz
            gpu?.bands = r.bands
        }
    }

    private static func read(_ key: rs_smc_key?) -> Double? {
        guard var key else { return nil }
        var value = 0.0
        guard rs_smc_read(&key, &value), value >= 0, value < 500 else { return nil }
        return value
    }

    private static func gpuStatistics() -> GPUReading? {
        var out: GPUReading?
        Registry.services("IOAccelerator") { entry in
            guard out == nil, let s = Registry.property(entry, "PerformanceStatistics") as? [String: Any],
                  let use = s["Device Utilization %"] as? Double else { return }
            out = GPUReading(utilization: min(100, use), renderer: s["Renderer Utilization %"] as? Double,
                             tiler: s["Tiler Utilization %"] as? Double, memoryInUse: s["In use system memory"] as? Double)
        }
        return out
    }

    /// Cumulative GPU time in nanoseconds per process, from the driver's client list.
    static func gpuTimeByProcess() -> [Int32: Double] {
        var out: [Int32: Double] = [:]
        Registry.services("IOAccelerator") { accelerator in
            Registry.children(accelerator) { client in
                guard let creator = Registry.property(client, "IOUserClientCreator") as? String,
                      let usage = Registry.property(client, "AppUsage") as? [[String: Any]], !usage.isEmpty,
                      let pid = Int32(creator.dropFirst(4).prefix { $0.isNumber }) else { return }
                out[pid, default: 0] += usage.reduce(0) { $0 + ($1["accumulatedGPUTime"] as? Double ?? 0) }
            }
        }
        return out
    }
}

extension Data {
    var littleEndian32: UInt32? { count >= 4 ? littleEndian32(at: 0) : nil }
    func littleEndian32(at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(self[startIndex + offset + $1]) << (8 * UInt32($1)) }
    }
}
