import CProbe
import Foundation

final class ProcessProbe {
    private struct Previous { var cpu: UInt64; var energy: UInt64; var read: UInt64; var written: UInt64 }
    private var last: [ProcessReading.Key: Previous] = [:]
    private var lastTime = 0.0
    private var lastPS: [Int32: (cpu: Double, time: Double)] = [:]
    private var paths: [ProcessReading.Key: String] = [:]
    private var buffer = [rs_proc](repeating: rs_proc(), count: 4096)

    /// - Parameter includeProtected: also runs /bin/ps (setuid root, ships with macOS) to read CPU and resident size of
    ///   processes that belong to other users. Costs about 20 ms, so it is only used while a process list is on screen.
    func sample(includeProtected: Bool) -> [ProcessReading] {
        let count = Int(rs_proc_list(&buffer, Int32(buffer.count)))
        let now = awakeSeconds()
        let dt = now - lastTime
        let hasBaseline = lastTime > 0 && dt > 0.2
        var next: [ProcessReading.Key: Previous] = [:]
        next.reserveCapacity(count)
        var livePaths: [ProcessReading.Key: String] = [:]
        livePaths.reserveCapacity(count)
        let ps = includeProtected ? Self.readPS() : [:]

        var out: [ProcessReading] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let raw = buffer[i]
            let key = ProcessReading.Key(pid: raw.pid, start: raw.start_sec * 1_000_000 + raw.start_usec)
            let path = paths[key] ?? Self.path(raw.pid)
            livePaths[key] = path
            let comm = withUnsafePointer(to: &buffer[i]) { String(cString: rs_proc_comm($0)) }
            let state: ProcessReading.State = switch raw.status {
            case 5: .zombie
            case 4: .stopped
            default: raw.running_threads > 0 ? .running : .idle
            }
            var p = ProcessReading(key: key, parent: raw.ppid, uid: raw.uid, name: Self.displayName(comm: comm, path: path),
                                   path: path, state: state, isDetailed: raw.accessible)
            if raw.accessible {
                p.memory = Double(raw.footprint)
                p.threads = Int(raw.threads)
                next[key] = Previous(cpu: raw.cpu_ns, energy: raw.energy_nj, read: raw.disk_read, written: raw.disk_written)
                if hasBaseline, let old = last[key] {
                    func rate(_ a: UInt64, _ b: UInt64) -> Double { b >= a ? Double(b - a) / dt : 0 }
                    p.cpu = rate(old.cpu, raw.cpu_ns) / 1e7
                    p.watts = rate(old.energy, raw.energy_nj) / 1e9
                    p.diskRead = rate(old.read, raw.disk_read)
                    p.diskWrite = rate(old.written, raw.disk_written)
                }
            } else if let row = ps[raw.pid] {
                p.memory = row.resident
                if let old = lastPS[raw.pid], now - old.time > 0.5, row.cpuSeconds >= old.cpu {
                    p.cpu = (row.cpuSeconds - old.cpu) / (now - old.time) * 100
                }
            }
            out.append(p)
        }
        last = next
        lastTime = now
        paths = livePaths
        lastPS = ps.mapValues { ($0.cpuSeconds, now) }
        return out
    }

    private static func path(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        return rs_proc_path(pid, &buffer, 4096) > 0 ? String(cBuffer: buffer) : ""
    }

    /// Kernel names are cut at 32 characters; the executable name is complete. Some tools set a version number as
    /// their process name, so the path is used when the kernel name carries no letters.
    static func displayName(comm: String, path: String) -> String {
        let file = (path as NSString).lastPathComponent
        if comm.isEmpty { return file.isEmpty ? "?" : file }
        if !comm.contains(where: \.isLetter) {
            let parts = path.split(separator: "/").map(String.init).filter { $0.contains(where: \.isLetter) && $0 != "versions" && $0 != "bin" }
            return parts.last.map { "\($0) (\(comm))" } ?? comm
        }
        return file.hasPrefix(comm) ? file : comm
    }

    struct PSRow { var resident: Double; var cpuSeconds: Double }

    static func readPS() -> [Int32: PSRow] {
        runTool("/bin/ps", ["-axo", "pid=,rss=,time="]).map { parsePS(String(decoding: $0, as: UTF8.self)) } ?? [:]
    }

    static func parsePS(_ text: String) -> [Int32: PSRow] {
        var out: [Int32: PSRow] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count == 3, let pid = Int32(f[0]), let rss = Double(f[1]) else { continue }
            // ps prints the decimal separator of the user's locale.
            let seconds = f[2].replacingOccurrences(of: ",", with: ".").split(separator: ":")
                .reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            out[pid] = PSRow(resident: rss * 1024, cpuSeconds: seconds)
        }
        return out
    }
}
