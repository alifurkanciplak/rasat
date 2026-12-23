import CoreWLAN
import CProbe
import Foundation
import SystemConfiguration
import os

final class NetworkProbe {
    private struct Totals { var inBytes = 0.0, outBytes = 0.0 }
    private var last: [String: (UInt64, UInt64)] = [:]
    private var lastTime = 0.0
    private var session: [String: Totals] = [:]
    private var titles: [String: String] = [:]
    private var primary: String?
    private var router: String?
    private var dns: [String] = []
    private var addresses: [String: [String]] = [:]
    private var macs: [String: String] = [:]
    private var detailsAge = Double.infinity

    init() {
        for case let i as SCNetworkInterface in SCNetworkInterfaceCopyAll() as NSArray {
            if let id = SCNetworkInterfaceGetBSDName(i) as String? {
                titles[id] = SCNetworkInterfaceGetLocalizedDisplayName(i) as String?
                macs[id] = SCNetworkInterfaceGetHardwareAddressString(i) as String?
            }
        }
    }

    /// Only hardware links count toward the total. VPN, bridge and loopback traffic would be counted twice.
    static func countsTowardTotal(_ name: String) -> Bool { name.hasPrefix("en") || name.hasPrefix("pdp_ip") }

    /// Bytes since the previous reading. macOS may expose these counters as 32-bit values that wrap.
    static func delta(_ old: UInt64, _ new: UInt64) -> Double {
        if new >= old { return Double(new - old) }
        return old <= UInt64(UInt32.max) && old > 3 << 30 ? Double(UInt64(UInt32.max) - old + new + 1) : 0
    }

    func sample(details: Bool) -> NetworkReading {
        var buffer = [rs_netif](repeating: rs_netif(), count: 64)
        let count = Int(rs_net_list(&buffer, 64))
        let now = awakeSeconds()
        let dt = now - lastTime
        detailsAge += dt
        if detailsAge > (details ? 5 : 60) { refreshDetails(); detailsAge = 0 }

        var reading = NetworkReading()
        for i in 0..<count {
            let raw = buffer[i]
            let name = withUnsafePointer(to: &buffer[i]) { String(cString: rs_netif_name($0)) }
            var rate = (0.0, 0.0)
            if let old = last[name], lastTime > 0, dt > 0 {
                let d = (Self.delta(old.0, raw.in_bytes), Self.delta(old.1, raw.out_bytes))
                session[name, default: Totals()].inBytes += d.0
                session[name, default: Totals()].outBytes += d.1
                rate = (d.0 / dt, d.1 / dt)
            }
            last[name] = (raw.in_bytes, raw.out_bytes)
            let total = session[name] ?? Totals()
            if Self.countsTowardTotal(name) {
                reading.inRate += rate.0
                reading.outRate += rate.1
                reading.sessionIn += total.inBytes
                reading.sessionOut += total.outBytes
            }
            let ips = addresses[name] ?? []
            guard details, name == primary || !ips.isEmpty || Self.countsTowardTotal(name) else { continue }
            reading.interfaces.append(NetworkInterface(
                id: name, title: titles[name] ?? Self.fallbackTitle(name), isUp: raw.flags & UInt32(IFF_RUNNING) != 0 && !ips.isEmpty,
                isPrimary: name == primary, addresses: ips, mac: macs[name], mtu: Int(raw.mtu), inRate: rate.0, outRate: rate.1,
                sessionIn: total.inBytes, sessionOut: total.outBytes, errors: Double(raw.in_errors + raw.out_errors)))
        }
        lastTime = now
        reading.interfaces.sort { ($0.isPrimary ? 0 : 1, $0.isUp ? 0 : 1, $0.id) < ($1.isPrimary ? 0 : 1, $1.isUp ? 0 : 1, $1.id) }
        reading.router = router
        reading.dns = dns
        if details { reading.wifi = Self.wifi() }
        return reading
    }

    static func fallbackTitle(_ name: String) -> String {
        if name.hasPrefix("lo") { return "Geri döngü" }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") { return "VPN / tünel" }
        if name.hasPrefix("bridge") { return "Köprü" }
        if name.hasPrefix("awdl") || name.hasPrefix("llw") { return "AirDrop / AirPlay bağlantısı" }
        if name.hasPrefix("ap") { return "Erişim noktası" }
        return name
    }

    private func refreshDetails() {
        if let store = SCDynamicStoreCreate(nil, "Rasat" as CFString, nil, nil) {
            let v4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
            let v6 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
            primary = (v4 ?? v6)?["PrimaryInterface"] as? String
            router = (v4 ?? v6)?["Router"] as? String
            dns = (SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any])?["ServerAddresses"] as? [String] ?? []
        }
        addresses = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: head, next: { $0?.pointee.ifa_next }) {
            guard let entry = pointer?.pointee, let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cBuffer: host)
            if text.hasPrefix("fe80") { continue } // link-local
            addresses[String(cString: entry.ifa_name), default: []].append(text)
        }
    }

    private static func wifi() -> NetworkReading.WiFi? {
        guard let i = CWWiFiClient.shared().interface(), i.powerOn(), let channel = i.wlanChannel(), i.rssiValue() != 0 else { return nil }
        let band = switch channel.channelBand {
        case .band2GHz: "2,4 GHz"
        case .band5GHz: "5 GHz"
        case .band6GHz: "6 GHz"
        default: "–"
        }
        let width = switch channel.channelWidth {
        case .width20MHz: "20 MHz"
        case .width40MHz: "40 MHz"
        case .width80MHz: "80 MHz"
        case .width160MHz: "160 MHz"
        default: "–"
        }
        let standard = switch i.activePHYMode() {
        case .mode11n: "Wi‑Fi 4"
        case .mode11ac: "Wi‑Fi 5"
        case .mode11ax: "Wi‑Fi 6"
        default: i.activePHYMode().rawValue == 7 ? "Wi‑Fi 7" : "–"
        }
        return .init(rssi: i.rssiValue(), noise: i.noiseMeasurement(), linkRate: i.transmitRate(),
                     channel: channel.channelNumber, band: band, width: width, standard: standard)
    }
}

/// Per-process traffic from the system's own `nettop`, which runs only while someone iterates the stream.
///
/// Each run is limited to one minute and then replaced. If Rasat is killed, no `nettop` outlives it for longer than that.
public enum ProcessTraffic {
    private static let running = OSAllocatedUnfairLock<Process?>(uncheckedState: nil)

    /// Called when the app quits, because process exit does not cancel tasks.
    public static func stopAll() {
        running.withLockUnchecked { if let p = $0, p.isRunning { p.terminate() }; $0 = nil }
    }

    public static func stream(interval: Int = 2) -> AsyncStream<[ProcessNetwork]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let parser = Parser(interval: Double(interval))
            let task = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    let started = awakeSeconds()
                    await run(interval: interval, parser: parser) { continuation.yield($0) }
                    // Do not spin if nettop fails to start.
                    if awakeSeconds() - started < 5 { try? await Task.sleep(for: .seconds(10)) }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                stopAll()
            }
        }
    }

    private static func run(interval: Int, parser: Parser, _ yield: @escaping @Sendable ([ProcessNetwork]) -> Void) async {
        // nettop buffers whole blocks when it writes to a pipe. A pseudo terminal makes it flush every line.
        var (master, slave): (Int32, Int32) = (-1, -1)
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { return }
        let output = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-x", "-n", "-L", String(max(2, 60 / interval)), "-s", String(interval), "-J", "bytes_in,bytes_out"]
        process.standardOutput = terminal
        process.standardError = FileHandle.nullDevice
        // nettop polls its input for key presses. /dev/null is always readable, which makes it spin at over 100 % CPU.
        process.standardInput = terminal
        // The handler is called serially, so the parser is never used concurrently.
        output.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            for table in parser.feed(data) { yield(table) }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in done.resume() }
            do {
                try process.run()
                running.withLockUnchecked { $0 = process }
                if Task.isCancelled { process.terminate() }
            } catch {
                process.terminationHandler = nil
                done.resume()
            }
            try? terminal.close()
        }
        output.readabilityHandler = nil
    }

    final class Parser: @unchecked Sendable {
        private var pending = Data()
        private var current: [Int32: (name: String, in: Double, out: Double)] = [:]
        private var previous: [Int32: (name: String, in: Double, out: Double)]?
        private var started = false
        private let interval: Double

        init(interval: Double) { self.interval = interval }

        /// A table is complete when the next header line arrives.
        func feed(_ data: Data) -> [[ProcessNetwork]] {
            pending.append(data)
            var out: [[ProcessNetwork]] = []
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self).trimmingCharacters(in: ["\r"])
                pending.removeSubrange(pending.startIndex...newline)
                if line.hasPrefix(",") || line.hasPrefix("time,") {
                    if started { out.append(finish()) }
                    started = true
                    continue
                }
                let f = line.split(separator: ",", omittingEmptySubsequences: false)
                guard f.count >= 3, let dot = f[0].lastIndex(of: "."), let pid = Int32(f[0][f[0].index(after: dot)...]),
                      let bytesIn = Double(f[1]), let bytesOut = Double(f[2]) else { continue }
                current[pid] = (String(f[0][..<dot]), bytesIn, bytesOut)
            }
            return out
        }

        private func finish() -> [ProcessNetwork] {
            defer { previous = current; current = [:] }
            return current.map { pid, now in
                let old = previous?[pid]
                return ProcessNetwork(pid: pid, name: now.name,
                                      inRate: old.map { max(0, now.in - $0.in) / interval } ?? 0,
                                      outRate: old.map { max(0, now.out - $0.out) / interval } ?? 0,
                                      totalIn: now.in, totalOut: now.out)
            }
        }
    }
}
