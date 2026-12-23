import Foundation
import RasatCore

enum HeadlessProbe {
    private struct Output: Encodable {
        var values: [String: Double]
        var capabilities: Capabilities
        var cpu: CPUReading?
        var gpu: GPUReading?
        var power: PowerReading?
        var thermal: ThermalReading?
        var memory: MemoryReading?
        var battery: BatteryReading?
        var smart: SMART?
        var volumes: [Volume]?
        var processCount: Int
        /// The ten busiest processes, in percent of one core.
        var busiest: [ProcessReading]
        /// Percent of GPU time by PID.
        var gpuShare: [Int32: Double]?
    }

    static func run() async {
        let sampler = Sampler(history: nil)
        await sampler.setDemand([.visible, .processes, .gpuShare])
        let first = await sampler.tick()
        try? await Task.sleep(for: .seconds(4.2))
        let f = await sampler.tick()
        let output = Output(values: Dictionary(uniqueKeysWithValues: f.values.map { ($0.key.key, $0.value) }), capabilities: await sampler.capabilities(),
                            cpu: f.cpu, gpu: f.gpu, power: f.power, thermal: f.thermal, memory: f.memory, battery: f.battery ?? first.battery,
                            smart: first.smart, volumes: first.volumes, processCount: f.processes?.count ?? 0,
                            busiest: Array((f.processes ?? []).sorted { ($0.cpu ?? 0) > ($1.cpu ?? 0) }.prefix(10)), gpuShare: f.gpuShare)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(output) { print(String(decoding: data, as: UTF8.self)) }
    }
}
