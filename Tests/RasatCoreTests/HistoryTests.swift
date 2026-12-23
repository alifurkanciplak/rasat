import Foundation
import Testing
@testable import RasatCore

@Suite struct HistoryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000) // aligned to 10 s, 60 s and 900 s

    @Test func bucketsKeepMinimumAverageAndMaximum() async {
        let store = HistoryStore(url: nil)
        for (i, v) in [10.0, 20, 60].enumerated() { await store.record([.cpu: v], at: start.addingTimeInterval(Double(i) * 3)) }
        await store.record([.cpu: 5], at: start.addingTimeInterval(10))
        await store.flush()
        let p = await store.points(.cpu, from: start, to: start.addingTimeInterval(60), tier: .fine)
        #expect(p.count == 1)
        #expect(p.first?.average == 30 && p.first?.minimum == 10 && p.first?.maximum == 60)
    }

    @Test func damagedArchiveIsSetAsideAndReplaced() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rasat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("history.sqlite")
        let garbage = Data(repeating: 0x5A, count: 8192)
        try garbage.write(to: url)
        let store = HistoryStore(url: url)
        await store.record([.cpu: 40], at: start)
        await store.record([.cpu: 41], at: start.addingTimeInterval(10)) // closes the first bucket
        await store.flush()
        #expect(await store.points(.cpu, from: start, to: start.addingTimeInterval(60), tier: .fine).count == 1)
        let kept = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.contains("bozuk") })
        #expect(try Data(contentsOf: folder.appendingPathComponent(kept)) == garbage)
    }

    @Test func lastEventSurvivesInTheArchive() async {
        let store = HistoryStore(url: nil)
        #expect(await store.lastEvent(rule: "diskSpace", title: "A") == nil)
        await store.recordEvent(rule: "diskSpace", severity: .note, title: "A", detail: "", at: start)
        await store.recordEvent(rule: "diskSpace", severity: .note, title: "B", detail: "", at: start.addingTimeInterval(50))
        #expect(await store.lastEvent(rule: "diskSpace", title: "A") == start.timeIntervalSince1970)
    }

    @Test func rollupsWeighBySampleCount() async throws {
        let store = HistoryStore(url: nil)
        for i in 0..<3 { await store.record([.gpu: 0], at: start.addingTimeInterval(Double(i))) }
        await store.record([.gpu: 100], at: start.addingTimeInterval(10))
        await store.record([.gpu: 0], at: start.addingTimeInterval(20))
        await store.flush()
        let minute = try #require(await store.points(.gpu, from: start, to: start.addingTimeInterval(60), tier: .minute).first)
        #expect(minute.average == 25)
        #expect(minute.maximum == 100)
        let quarter = await store.points(.gpu, from: start, to: start.addingTimeInterval(900), tier: .quarter)
        #expect(quarter.first?.average == 25)
    }

    @Test func gapsStayGapsAndPruneHonoursRetention() async {
        let store = HistoryStore(url: nil, retentionDays: 2)
        await store.record([.cpu: 1], at: start)
        await store.record([.cpu: 1], at: start.addingTimeInterval(3600))
        await store.record([.cpu: 1], at: start.addingTimeInterval(3610))
        await store.flush()
        let before = await store.points(.cpu, from: start, to: start.addingTimeInterval(4000), tier: .fine)
        #expect(before.map(\.time) == [start.timeIntervalSince1970, start.timeIntervalSince1970 + 3600])
        await store.prune(now: start.addingTimeInterval(3 * 86400))
        #expect(await store.points(.cpu, from: start, to: start.addingTimeInterval(4000), tier: .quarter).isEmpty)
    }

    @Test func eventsAndTopProcessesAreFoundByTime() async {
        let store = HistoryStore(url: nil)
        await store.recordEvent(rule: "diskSpace", severity: .critical, title: "Disk", detail: "d", at: start)
        await store.recordTop([TopProcess(name: "clang", cpu: 380, memory: 5), TopProcess(name: "ld", cpu: 90, memory: 3)], at: start)
        #expect(await store.events(from: start.addingTimeInterval(-1), to: start.addingTimeInterval(1)).first?.severity == .critical)
        #expect(await store.top(near: start.addingTimeInterval(40)).map(\.name) == ["clang", "ld"])
        #expect(await store.top(near: start.addingTimeInterval(4000)).isEmpty)
    }

    @Test func survivesReopening() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rasat-\(UUID().uuidString)/h.sqlite")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let store = HistoryStore(url: url)
            await store.record([.swap: 7], at: start)
            await store.record([.swap: 7], at: start.addingTimeInterval(10))
            await store.flush()
        }
        #expect(await HistoryStore(url: url).points(.swap, from: start, to: start.addingTimeInterval(5), tier: .fine).count == 1)
    }

    @Test func csvAndJSONCarryUnitsAndGaps() throws {
        let history = [Metric.tempCPU: [HistoryPoint(time: 1_800_000_000, average: 41.5, minimum: 40, maximum: 43)]]
        let csv = String(decoding: Report.csv(history), as: UTF8.self)
        #expect(csv.contains("2027-01-15T08:00:00Z,tempCPU,C,41.5,40.0,43.0"))
        let report = Report(inventory: nil, current: [.cpu: 12], history: history, range: nil, findings: [], events: [], capabilities: nil)
        let object = try #require(try JSONSerialization.jsonObject(with: report.json()) as? [String: Any])
        #expect((object["metrics"] as? [[String: Any]])?.count == Metric.allCases.count)
    }
}
