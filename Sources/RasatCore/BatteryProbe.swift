import Foundation
import IOKit

enum BatteryProbe {
    static func sample() -> BatteryReading? {
        var out: BatteryReading?
        Registry.services("AppleSmartBattery") { entry in
            guard out == nil else { return }
            out = parse(Registry.properties(entry))
        }
        return out
    }

    static func parse(_ p: [String: Any]) -> BatteryReading? {
        guard p["BatteryInstalled"] as? Bool != false, let level = p["CurrentCapacity"] as? Double else { return nil }
        var b = BatteryReading()
        let data = p["BatteryData"] as? [String: Any] ?? [:]
        func value(_ key: String) -> Double? { p[key] as? Double ?? data[key] as? Double }
        // On Apple Silicon CurrentCapacity and MaxCapacity are percentages; the raw keys are in mAh.
        b.level = level / max(1, p["MaxCapacity"] as? Double ?? 100) * 100
        b.isCharging = p["IsCharging"] as? Bool ?? false
        b.isExternal = p["ExternalConnected"] as? Bool ?? false
        b.isFull = p["FullyCharged"] as? Bool ?? false
        b.cycles = p["CycleCount"] as? Int
        b.designCycles = p["DesignCycleCount9C"] as? Int
        b.design = value("DesignCapacity")
        b.nominal = value("NominalChargeCapacity") ?? value("AppleRawMaxCapacity")
        b.remaining = value("AppleRawCurrentCapacity") ?? value("RemainingCapacity")
        b.temperature = (p["Temperature"] as? Double).map { $0 / 100 }
        b.volts = (p["Voltage"] as? Double).map { $0 / 1000 }
        b.amps = signed(p["InstantAmperage"] ?? p["Amperage"]).map { $0 / 1000 }
        b.minutesToEmpty = minutes(p["AvgTimeToEmpty"])
        b.minutesToFull = minutes(p["AvgTimeToFull"])
        if let adapter = p["AdapterDetails"] as? [String: Any] {
            b.adapterWatts = adapter["Watts"] as? Double
            b.adapterName = (adapter["Name"] as? String ?? adapter["Description"] as? String)
        }
        if let telemetry = p["PowerTelemetryData"] as? [String: Any], let load = telemetry["SystemLoad"] as? Double, load > 0 {
            b.systemLoad = load / 1000
        }
        return b
    }

    /// The registry publishes negative currents as unsigned 64-bit numbers.
    static func signed(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        return Double(Int64(truncatingIfNeeded: number.uint64Value))
    }

    /// 65535 means the controller has no estimate yet.
    private static func minutes(_ value: Any?) -> Int? {
        guard let v = value as? Int, v > 0, v < 65535 else { return nil }
        return v
    }
}
