import Foundation

/// Turkish number formatting shared by the UI, notifications and reports. Avoids NumberFormatter on hot paths.
public enum Format {
    public static func number(_ value: Double, digits: Int) -> String {
        guard value.isFinite else { return "–" }
        return String(format: "%.\(digits)f", value).replacingOccurrences(of: ".", with: ",")
    }

    public static func percent(_ value: Double, digits: Int = 0) -> String { "%" + number(value, digits: digits) }
    public static func celsius(_ value: Double, digits: Int = 0) -> String { number(value, digits: digits) + "°" }
    public static func watts(_ value: Double) -> String {
        if abs(value) < 0.0995 { return number(value * 1000, digits: 0) + " mW" }
        return number(value, digits: abs(value) < 9.995 ? 2 : 1) + " W"
    }

    public static func frequency(_ megahertz: Double) -> String {
        megahertz >= 1000 ? number(megahertz / 1000, digits: 2) + " GHz" : number(megahertz, digits: 0) + " MHz"
    }

    /// Splits a byte count so the UI can set the unit smaller. Memory uses 1024, storage 1000, like macOS itself.
    public static func byteParts(_ value: Double, base: Double = 1024) -> (value: String, unit: String) {
        let units = ["B", "KB", "MB", "GB", "TB", "PB"]
        var v = abs(value), i = 0
        while v >= base * 0.9995, i < units.count - 1 { v /= base; i += 1 }
        let digits = i == 0 || v >= 100 ? 0 : (v >= 10 ? 1 : 2)
        return ((value < 0 ? "-" : "") + number(v, digits: i < 2 ? 0 : digits), units[i])
    }

    public static func bytes(_ value: Double, base: Double = 1024) -> String {
        let p = byteParts(value, base: base)
        return p.value + " " + p.unit
    }

    /// Storage sizes, decimal like Finder.
    public static func storage(_ value: Double) -> String { bytes(value, base: 1000) }
    public static func rate(_ value: Double) -> String { bytes(value, base: 1000) + "/sn" }

    public static func duration(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        let (d, h, m) = (s / 86400, s % 86400 / 3600, s % 3600 / 60)
        if d > 0 { return "\(d) g \(h) sa" }
        if h > 0 { return "\(h) sa \(m) dk" }
        if m > 0 { return "\(m) dk \(s % 60) sn" }
        return "\(s) sn"
    }

    public static func count(_ value: Int) -> String {
        var out = "", digits = Array(String(abs(value)))
        while digits.count > 3 {
            out = "." + String(digits.suffix(3)) + out
            digits.removeLast(3)
        }
        return (value < 0 ? "-" : "") + String(digits) + out
    }
}
