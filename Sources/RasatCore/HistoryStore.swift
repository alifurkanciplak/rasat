import Foundation
import SQLite3

public struct HistoryPoint: Sendable, Codable {
    public var time: Double // seconds since 1970, start of the bucket
    public var average: Double
    public var minimum: Double
    public var maximum: Double

    public init(time: Double, average: Double, minimum: Double, maximum: Double) {
        (self.time, self.average, self.minimum, self.maximum) = (time, average, minimum, maximum)
    }
}

public struct HistoryStats: Sendable, Codable {
    public var minimum: Double
    public var average: Double
    public var maximum: Double

    public init?(_ points: [HistoryPoint]) {
        guard let low = points.map(\.minimum).min(), let high = points.map(\.maximum).max(),
              let mean = points.map(\.average).mean else { return nil }
        (minimum, average, maximum) = (low, mean, high)
    }
}

public struct HistoryEvent: Sendable, Codable, Identifiable {
    public var id: Int64
    public var date: Date
    public var rule: String
    public var severity: Severity
    public var title: String
    public var detail: String
}

public struct TopProcess: Sendable, Codable, Identifiable {
    public var name: String
    public var cpu: Double
    public var memory: Double
    public var id: String { name }
}

/// Local metric archive with three resolutions: 10 s for a day, 1 min for a week, 15 min for the user's retention period.
/// Writes are batched into one transaction per minute to keep the SSD and CPU quiet.
public actor HistoryStore {
    public enum Tier: Int, CaseIterable, Sendable {
        case fine = 0, minute = 1, quarter = 2
        public var seconds: Int { [10, 60, 900][rawValue] }

        public static func best(forSpan span: Double) -> Tier {
            span <= 2 * 3600 ? .fine : (span <= 36 * 3600 ? .minute : .quarter)
        }
    }

    private struct Bucket { var sum = 0.0, count = 0, low = Double.infinity, high = -Double.infinity }

    // SQLite is opened in serialized mode; the handle is only used from this actor and closed in deinit.
    nonisolated(unsafe) private var db: OpaquePointer?
    private var bucketStart = 0
    private var buckets: [Metric: Bucket] = [:]
    private var pending: [(Int, Metric, Bucket)] = []
    private var lastFlush = 0
    public private(set) var retentionDays: Int
    public let url: URL?

    public static var defaultURL: URL {
        if let override = ProcessInfo.processInfo.environment["RASAT_DATA_DIR"] {
            return URL(fileURLWithPath: override).appendingPathComponent("history.sqlite")
        }
        return URL.applicationSupportDirectory.appendingPathComponent("Rasat/history.sqlite")
    }

    /// Pass nil for an in-memory database.
    public init(url: URL?, retentionDays: Int = 90) {
        self.url = url
        self.retentionDays = retentionDays
        if let url { try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        db = Self.open(url)
        if db == nil, let url, FileManager.default.fileExists(atPath: url.path) {
            // The file is damaged. Keep it under another name and start a new archive, so that recording goes on.
            let stamp = Int(Date().timeIntervalSince1970)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.moveItem(atPath: url.path + suffix, toPath: url.path + ".bozuk-\(stamp)" + suffix)
            }
            db = Self.open(url)
        }
    }

    private static func open(_ url: URL?) -> OpaquePointer? {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url?.path ?? ":memory:", &handle, flags, nil) == SQLITE_OK,
              sqlite3_exec(handle, """
            PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-512; PRAGMA auto_vacuum=INCREMENTAL;
            CREATE TABLE IF NOT EXISTS sample(tier INTEGER, metric INTEGER, ts INTEGER, n INTEGER, avg REAL, lo REAL, hi REAL,
                PRIMARY KEY(tier, metric, ts)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS top(ts INTEGER, rank INTEGER, name TEXT, cpu REAL, mem REAL, PRIMARY KEY(ts, rank)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS event(id INTEGER PRIMARY KEY, ts INTEGER, rule TEXT, severity INTEGER, title TEXT, detail TEXT);
            CREATE INDEX IF NOT EXISTS event_ts ON event(ts);
            """, nil, nil, nil) == SQLITE_OK else {
            // SQLITE_BUSY only means that another process is writing; the file itself is fine.
            if [SQLITE_NOTADB, SQLITE_CORRUPT].contains(sqlite3_errcode(handle)) || handle == nil { sqlite3_close(handle); return nil }
            return handle
        }
        return handle
    }

    deinit { sqlite3_close(db) }

    public var isAvailable: Bool { db != nil }

    // MARK: Writing

    public func record(_ values: [Metric: Double], at date: Date) {
        let start = Int(date.timeIntervalSince1970) / Tier.fine.seconds * Tier.fine.seconds
        if start != bucketStart { closeBucket(); bucketStart = start }
        for (metric, value) in values where value.isFinite {
            var b = buckets[metric] ?? Bucket()
            b.sum += value
            b.count += 1
            b.low = min(b.low, value)
            b.high = max(b.high, value)
            buckets[metric] = b
        }
        if start - lastFlush >= 60 { flush() }
    }

    private func closeBucket() {
        for (metric, bucket) in buckets { pending.append((bucketStart, metric, bucket)) }
        buckets.removeAll(keepingCapacity: true)
    }

    /// Writes finished buckets and refreshes the coarser tiers that they belong to.
    public func flush() {
        lastFlush = bucketStart
        guard db != nil, let first = pending.map(\.0).min(), let last = pending.map(\.0).max() else { return }
        execute("BEGIN")
        for (ts, metric, b) in pending {
            execute("INSERT OR REPLACE INTO sample VALUES(0,?,?,?,?,?,?)",
                    [Double(metric.rawValue), Double(ts), Double(b.count), b.sum / Double(b.count), b.low, b.high])
        }
        pending.removeAll(keepingCapacity: true)
        for (from, to) in [(Tier.fine, Tier.minute), (.minute, .quarter)] {
            let size = to.seconds
            execute("""
                INSERT OR REPLACE INTO sample
                SELECT \(to.rawValue), metric, ts/\(size)*\(size) AS b, SUM(n), SUM(avg*n)/SUM(n), MIN(lo), MAX(hi) FROM sample
                WHERE tier=\(from.rawValue) AND ts>=? AND ts<? GROUP BY metric, b
                """, [Double(first / size * size), Double((last / size + 1) * size)])
        }
        execute("COMMIT")
    }

    public func recordTop(_ processes: [TopProcess], at date: Date) {
        let ts = Double(Int(date.timeIntervalSince1970) / 60 * 60)
        for (rank, p) in processes.enumerated() {
            execute("INSERT OR REPLACE INTO top VALUES(?,?,?,?,?)", [ts, Double(rank), p.name, p.cpu, p.memory])
        }
    }

    public func recordEvent(rule: String, severity: Severity, title: String, detail: String, at date: Date) {
        execute("INSERT INTO event(ts,rule,severity,title,detail) VALUES(?,?,?,?,?)",
                [date.timeIntervalSince1970, rule, Double(severity.rawValue), title, detail])
    }

    public func setRetention(days: Int) { retentionDays = max(1, days); prune() }

    public func prune(now: Date = Date()) {
        let t = now.timeIntervalSince1970, day = 86400.0
        let limits = [min(1, Double(retentionDays)), min(7, Double(retentionDays)), Double(retentionDays)]
        for tier in Tier.allCases {
            execute("DELETE FROM sample WHERE tier=? AND ts<?", [Double(tier.rawValue), t - limits[tier.rawValue] * day])
        }
        execute("DELETE FROM top WHERE ts<?", [t - limits[1] * day])
        execute("DELETE FROM event WHERE ts<?", [t - limits[2] * day])
        execute("PRAGMA incremental_vacuum")
    }

    /// Removes every recorded value. Called only after the user confirms.
    public func eraseAll() {
        pending.removeAll()
        buckets.removeAll()
        for table in ["sample", "top", "event"] { execute("DELETE FROM \(table)") }
        execute("VACUUM")
    }

    // MARK: Reading

    public func points(_ metric: Metric, from: Date, to: Date, tier: Tier? = nil, limit: Int = 600) -> [HistoryPoint] {
        let (a, b) = (from.timeIntervalSince1970, to.timeIntervalSince1970)
        let tier = tier ?? .best(forSpan: b - a)
        let step = max(tier.seconds, Int(((b - a) / Double(limit)).rounded(.up)))
        var out: [HistoryPoint] = []
        query("""
            SELECT ts/\(step)*\(step) AS b, SUM(avg*n)/SUM(n), MIN(lo), MAX(hi) FROM sample
            WHERE tier=? AND metric=? AND ts>=? AND ts<=? GROUP BY b ORDER BY b
            """, [Double(tier.rawValue), Double(metric.rawValue), a, b]) { row in
            out.append(HistoryPoint(time: sqlite3_column_double(row, 0), average: sqlite3_column_double(row, 1),
                                    minimum: sqlite3_column_double(row, 2), maximum: sqlite3_column_double(row, 3)))
        }
        return out
    }

    public func series(_ metrics: [Metric], from: Date, to: Date, limit: Int = 600) -> [Metric: [HistoryPoint]] {
        Dictionary(uniqueKeysWithValues: metrics.map { ($0, points($0, from: from, to: to, limit: limit)) })
    }

    public func events(from: Date, to: Date, limit: Int = 200) -> [HistoryEvent] {
        var out: [HistoryEvent] = []
        query("SELECT id,ts,rule,severity,title,detail FROM event WHERE ts>=? AND ts<=? ORDER BY ts DESC LIMIT \(limit)",
              [from.timeIntervalSince1970, to.timeIntervalSince1970]) { row in
            out.append(HistoryEvent(id: sqlite3_column_int64(row, 0), date: Date(timeIntervalSince1970: sqlite3_column_double(row, 1)),
                                    rule: Self.text(row, 2), severity: Severity(rawValue: Int(sqlite3_column_int(row, 3))) ?? .note,
                                    title: Self.text(row, 4), detail: Self.text(row, 5)))
        }
        return out
    }

    public func lastEvent(rule: String, title: String) -> Double? {
        var t = 0.0
        query("SELECT MAX(ts) FROM event WHERE rule=? AND title=?", [rule, title]) { t = sqlite3_column_double($0, 0) }
        return t > 0 ? t : nil
    }

    /// The busiest processes in the recorded minute closest to `date`, if there is one within `tolerance` seconds.
    public func top(near date: Date, tolerance: Double = 90) -> [TopProcess] {
        let t = date.timeIntervalSince1970
        var out: [TopProcess] = []
        query("""
            SELECT name,cpu,mem FROM top WHERE ts=(SELECT ts FROM top WHERE ts BETWEEN ? AND ? ORDER BY ABS(ts-?) LIMIT 1) ORDER BY rank
            """, [t - tolerance, t + tolerance, t]) { row in
            out.append(TopProcess(name: Self.text(row, 0), cpu: sqlite3_column_double(row, 1), memory: sqlite3_column_double(row, 2)))
        }
        return out
    }

    public func firstDate() -> Date? {
        var t = 0.0
        query("SELECT MIN(ts) FROM sample", []) { t = sqlite3_column_double($0, 0) }
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    public func sizeOnDisk() -> Double {
        guard let url else { return 0 }
        return ["", "-wal", "-shm"].reduce(0) { sum, suffix in
            sum + (((try? FileManager.default.attributesOfItem(atPath: url.path + suffix))?[.size] as? Double) ?? 0)
        }
    }

    /// Typical level of a metric over the last week. Needs a full day of data to be meaningful.
    public func baseline(_ metric: Metric, now: Date = Date()) -> Baseline? {
        let values = points(metric, from: now.addingTimeInterval(-7 * 86400), to: now, tier: .quarter, limit: 700).map(\.average)
        return Baseline(values)
    }

    // MARK: SQLite plumbing

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private func execute(_ sql: String, _ bindings: [Any] = []) { query(sql, bindings) { _ in } }

    private func query(_ sql: String, _ bindings: [Any], _ row: (OpaquePointer) -> Void) {
        var statement: OpaquePointer?
        guard db != nil, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in bindings.enumerated() {
            switch value {
            case let d as Double: sqlite3_bind_double(statement, Int32(i + 1), d)
            case let s as String: sqlite3_bind_text(statement, Int32(i + 1), s, -1, transient)
            default: sqlite3_bind_null(statement, Int32(i + 1))
            }
        }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }
}

public struct Baseline: Sendable, Codable {
    public var median: Double
    /// Median absolute deviation, a spread measure that ignores occasional spikes.
    public var deviation: Double

    public init?(_ values: [Double], minimumCount: Int = 96) {
        guard values.count >= minimumCount, let m = values.median, let d = values.map({ abs($0 - m) }).median else { return nil }
        (median, deviation) = (m, d)
    }
}
