import CProbe
import Foundation

final class MemoryProbe {
    private var last: (raw: rs_memory, time: Double)?
    private let physical = Double(ProcessInfo.processInfo.physicalMemory)

    func sample() -> MemoryReading? {
        var raw = rs_memory()
        guard rs_memory_read(&raw) else { return nil }
        let time = awakeSeconds()
        defer { last = (raw, time) }
        return Self.interpret(raw, physical: physical, previous: last.map { ($0.raw, time - $0.time) })
    }

    static func interpret(_ raw: rs_memory, physical: Double, previous: (raw: rs_memory, seconds: Double)?) -> MemoryReading {
        let page = Double(raw.page_size)
        func bytes(_ pages: UInt64) -> Double { Double(pages) * page }
        var m = MemoryReading()
        m.physical = physical
        m.wired = bytes(raw.wired)
        m.active = bytes(raw.active)
        m.inactive = bytes(raw.inactive)
        m.speculative = bytes(raw.speculative)
        // free_count includes speculative pages, which hold read-ahead file data.
        m.free = max(0, bytes(raw.free) - m.speculative)
        m.purgeable = bytes(raw.purgeable)
        m.app = max(0, bytes(raw.internal_pages) - m.purgeable)
        m.cached = bytes(raw.external_pages) + m.purgeable
        m.compressed = bytes(raw.compressor)
        m.compressedLogical = bytes(raw.compressed_logical)
        m.swapUsed = Double(raw.swap_used)
        m.swapTotal = Double(raw.swap_total)
        m.pressure = .init(rawValue: Int(raw.pressure_level)) ?? .unknown
        m.pressurePercent = raw.free_percent >= 0 ? Double(100 - raw.free_percent) : nil
        if let previous, previous.seconds > 0 {
            func rate(_ field: KeyPath<rs_memory, UInt64>) -> Double {
                let (a, b) = (previous.raw[keyPath: field], raw[keyPath: field])
                return b >= a ? bytes(b - a) / previous.seconds : 0
            }
            m.swapInRate = rate(\.swapins)
            m.swapOutRate = rate(\.swapouts)
            m.compressionRate = rate(\.compressions)
            m.decompressionRate = rate(\.decompressions)
        }
        return m
    }
}
