import AppKit
import RasatCore
import SwiftUI

/// Rasat's palette: mineral grey paper with petroleum ink by day, the same ink as ground by night.
enum Ink {
    static let canvas = dynamic(0xF1F4F3, 0x0F1514)
    static let plate = dynamic(0xFBFCFC, 0x161E1D)
    static let sunken = dynamic(0xE4E9E7, 0x0A0F0E)
    static let text = dynamic(0x13201E, 0xE9F0EE)
    static let muted = dynamic(0x52625E, 0x98A9A5)
    static let faint = dynamic(0x9AA8A4, 0x50605C)
    static let rule = dynamic(0xD2DAD7, 0x27322F)

    static let cpu = dynamic(0x2459BF, 0x7CA6FF)
    static let efficiency = dynamic(0x2E86AB, 0x6CC7E8)
    static let gpu = dynamic(0x8A3F97, 0xCF93DE)
    static let memory = dynamic(0x14785F, 0x55C7A5)
    static let heat = dynamic(0xB5481A, 0xF4935A)
    static let power = dynamic(0x8A6700, 0xE2BC4B)
    static let network = dynamic(0x1E6F85, 0x5FC0D6)
    static let upload = dynamic(0xA8456B, 0xEE92B4)
    static let disk = dynamic(0x5E6B1F, 0xB7C36B)
    static let attention = dynamic(0xA85B00, 0xF2A93B)
    static let critical = dynamic(0xB3261E, 0xFF7A6E)
    static let good = dynamic(0x14785F, 0x55C7A5)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
        })
    }

    private static let ramp: [(Double, SIMD3<Double>)] = [
        (24, [0.30, 0.50, 0.66]), (40, [0.33, 0.64, 0.57]), (56, [0.85, 0.70, 0.30]), (72, [0.88, 0.49, 0.22]), (92, [0.78, 0.21, 0.17]),
    ]

    /// Temperature colour as RGB components, always shown together with the number.
    static func heatRGB(_ celsius: Double) -> SIMD3<Double> {
        guard let upper = ramp.firstIndex(where: { $0.0 >= celsius }) else { return ramp.last!.1 }
        guard upper > 0 else { return ramp[0].1 }
        let (a, b) = (ramp[upper - 1], ramp[upper])
        return a.1 + (b.1 - a.1) * ((celsius - a.0) / (b.0 - a.0))
    }

    static func heat(_ celsius: Double) -> Color { Color(rgb: heatRGB(celsius)) }

    static func severity(_ s: Severity) -> Color { [muted, attention, critical][s.rawValue] }

    static func pressure(_ p: ThermalPressure) -> Color {
        switch p {
        case .nominal: good
        case .moderate: attention
        default: critical
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

extension Color {
    init(rgb: SIMD3<Double>) { self.init(.sRGB, red: rgb.x, green: rgb.y, blue: rgb.z) }
}

extension Metric {
    var color: Color {
        switch self {
        case .cpu, .cpuP, .freqP: Ink.cpu
        case .cpuE, .freqE: Ink.efficiency
        case .gpu, .tempGPU, .powerGPU: Ink.gpu
        case .memoryUsed, .memoryPressure, .swap: Ink.memory
        case .tempCPU, .thermalPressure: Ink.heat
        case .tempSSD: Ink.disk
        case .tempBattery: Ink.power
        case .powerSystem, .battery: Ink.power
        case .powerCPU: Ink.cpu
        case .diskRead: Ink.disk
        case .diskWrite: Ink.attention
        case .netIn: Ink.network
        case .netOut: Ink.upload
        }
    }
}

extension Font {
    /// Condensed figures, like the engraved scale of an instrument.
    static func reading(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight).width(.condensed).monospacedDigit()
    }
    static let label = Font.system(size: 12)
    static let labelStrong = Font.system(size: 12, weight: .semibold)
    static let small = Font.system(size: 11)
}
