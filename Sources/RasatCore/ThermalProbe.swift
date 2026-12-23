import CProbe
import Foundation

/// Temperature sensors, fans and thermal pressure.
///
/// On the M4 every core and GPU sensor appears in the SMC as a triple: the raw value, the raw value plus a constant
/// (7.1° for P, 6.7° for E, 4.6° for GPU) and a short-term peak. Load tests showed the constant never changes, so the
/// second key is an offset and not a separate measurement. Rasat reports only the raw keys as temperatures.
final class ThermalProbe {
    struct Rule { var group: Sensor.Group; var confidence: Sensor.Confidence }

    static let verifiedM4: [String: Rule] = {
        var map: [String: Rule] = [:]
        for k in ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0U", "Tp0X", "Tp0a", "Tp0d"] { map[k] = Rule(group: .cpuP, confidence: .verified) }
        for k in ["Te04", "Te08", "Te0G", "Te0R"] { map[k] = Rule(group: .cpuE, confidence: .verified) }
        for k in ["Tg0C", "Tg0G", "Tg0K", "Tg0O", "Tg0U", "Tg0X", "Tg0d", "Tg0j", "Tg0m"] { map[k] = Rule(group: .gpu, confidence: .verified) }
        for k in ["Tp1A", "Tp1E", "Tp1Q", "Ts00", "Ts04", "Ts08", "Ts0C", "Ts0G", "Ts0K", "Ts0O", "Ts0S"] { map[k] = Rule(group: .soc, confidence: .conventional) }
        return map
    }()

    private struct Channel { var key: rs_smc_key; var name: String; var rule: Rule }
    private var essential: [Channel] = []
    private var others: [Channel] = []
    private var hid: [(index: Int32, name: String, group: Sensor.Group)] = []
    private var fanCount: Int?
    let isMapped: Bool

    init(chip: String) {
        isMapped = chip == "Apple M4"
        _ = rs_smc_open()
        var keys = [rs_smc_key](repeating: rs_smc_key(), count: 512)
        let n = rs_smc_list(CChar(UInt8(ascii: "T")), &keys, 512)
        for var key in keys.prefix(Int(n)) {
            var raw = [CChar](repeating: 0, count: 5)
            rs_smc_name(&key, &raw)
            let name = String(cBuffer: raw)
            var value = 0.0
            guard rs_smc_read(&key, &value) else { continue }
            if let rule = Self.rule(for: name, mapped: isMapped) {
                if rule.group == .derived { others.append(Channel(key: key, name: name, rule: rule)) }
                else { essential.append(Channel(key: key, name: name, rule: rule)) }
            }
        }
        var counts: [String: Int] = [:]
        for i in 0..<rs_hid_open() {
            var buffer = [CChar](repeating: 0, count: 64)
            rs_hid_name(i, &buffer, 64)
            let name = String(cBuffer: buffer)
            guard let group = Self.group(forHID: name) else { continue }
            counts[name, default: 0] += 1
            hid.append((i, counts[name]! > 1 ? "\(name) #\(counts[name]!)" : name, group))
        }
        var fan = rs_smc_key()
        var value = 0.0
        if rs_smc_lookup("FNum", &fan), rs_smc_read(&fan, &value) { fanCount = Int(value) }
    }

    static func rule(for name: String, mapped: Bool) -> Rule? {
        switch name {
        case "TW0P": return Rule(group: .wireless, confidence: .conventional)
        case "Ts0P", "Ts1P": return Rule(group: .chassis, confidence: .conventional)
        default: break
        }
        if mapped { return verifiedM4[name] ?? Rule(group: .derived, confidence: .unidentified) }
        // Unknown chip: the prefixes are stable across Apple Silicon, but raw and offset keys cannot be told apart.
        if name.hasPrefix("Tp") { return Rule(group: .cpuP, confidence: .unidentified) }
        if name.hasPrefix("Te") { return Rule(group: .cpuE, confidence: .unidentified) }
        if name.hasPrefix("Tg") { return Rule(group: .gpu, confidence: .unidentified) }
        return Rule(group: .derived, confidence: .unidentified)
    }

    static func group(forHID name: String) -> Sensor.Group? {
        if name.hasPrefix("NAND") { return .ssd }
        if name.hasPrefix("gas gauge") { return .battery }
        if name.contains("tdie") { return .pmu }
        return nil // tcal is a calibration constant and tdev channels are partly unconnected
    }

    /// Powered-down blocks report 0 or 5, unconnected inputs report negative values.
    static func isPlausible(_ celsius: Double) -> Bool { celsius > 8 && celsius < 130 }

    func sample(everything: Bool) -> ThermalReading {
        var reading = ThermalReading()
        for channel in everything ? essential + others : essential {
            var key = channel.key
            var value = 0.0
            guard rs_smc_read(&key, &value), Self.isPlausible(value) else { continue }
            reading.sensors.append(Sensor(id: channel.name, group: channel.rule.group, source: "SMC",
                                          confidence: channel.rule.confidence, value: value))
        }
        for h in hid {
            var value = 0.0
            guard rs_hid_read(h.index, &value), Self.isPlausible(value) else { continue }
            reading.sensors.append(Sensor(id: h.name, group: h.group, source: "HID", confidence: .conventional, value: value))
        }
        reading.pressure = Self.pressure()
        reading.fans = fans()
        return reading
    }

    static func pressure() -> ThermalPressure? {
        let raw = rs_thermal_pressure()
        if raw >= 0 { return ThermalPressure(rawValue: Int(raw)) }
        return switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .moderate
        case .serious: .heavy
        case .critical: .trapping
        @unknown default: nil
        }
    }

    private func fans() -> [ThermalReading.Fan]? {
        guard let fanCount, fanCount > 0 else { return nil }
        return (0..<fanCount).compactMap { i in
            guard let rpm = Self.value("F\(i)Ac") else { return nil }
            return .init(id: i, rpm: rpm, maximum: Self.value("F\(i)Mx"))
        }
    }

    private static func value(_ name: String) -> Double? {
        var key = rs_smc_key()
        var value = 0.0
        return rs_smc_lookup(name, &key) && rs_smc_read(&key, &value) ? value : nil
    }
}
