import CProbe
import Foundation
import Testing
@testable import RasatCore

@Suite struct ParsingTests {
    @Test func frequencyTableHandlesKilohertzAndHertz() {
        func table(_ values: [UInt32]) -> Data {
            values.reduce(into: Data()) { d, v in withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }; d.append(contentsOf: [1, 0, 0, 0]) }
        }
        #expect(ProcessorProbe.parseFrequencyTable(table([912_000, 4_464_000])) == [912, 4464])
        #expect(ProcessorProbe.parseFrequencyTable(table([0, 338_000_000, 1_470_000_000])) == [338, 1470])
        #expect(ProcessorProbe.parseFrequencyTable(nil).isEmpty)
        #expect(ProcessorProbe.parseFrequencyTable(Data([1, 2, 3])).isEmpty)
    }

    @Test func residencyWeighsByTimeAndRejectsMismatchedTables() throws {
        let r = try #require(ProcessorProbe.residency([3, 1], table: [1000, 2000]))
        #expect(r.mhz == 1250)
        #expect(r.bands.map(\.share) == [0.75, 0.25])
        #expect(ProcessorProbe.residency([1, 2, 3], table: [1000, 2000]) == nil)
        #expect(ProcessorProbe.residency([0, 0], table: [1000, 2000]) == nil)
    }

    @Test func memoryFollowsActivityMonitorDefinitions() {
        var raw = rs_memory()
        raw.page_size = 16384
        raw.internal_pages = 1000; raw.purgeable = 100; raw.external_pages = 300
        raw.wired = 200; raw.compressor = 50; raw.compressed_logical = 150
        raw.free = 80; raw.speculative = 30
        raw.pressure_level = 2; raw.free_percent = 40
        var before = raw
        raw.swapouts = 10
        before.swapouts = 0
        let m = MemoryProbe.interpret(raw, physical: 1e9, previous: (before, 2))
        #expect(m.app == 900 * 16384)
        #expect(m.used == (900 + 200 + 50) * 16384)
        #expect(m.cached == 400 * 16384)
        #expect(m.free == 50 * 16384)
        #expect(m.compressionRatio == 3)
        #expect(m.pressure == .warning)
        #expect(m.pressurePercent == 60)
        #expect(m.swapOutRate == 5 * 16384)
    }

    @Test func batteryDecodesSignedCurrentAndMissingEstimates() throws {
        let b = try #require(BatteryProbe.parse(([
            "CurrentCapacity": 81, "MaxCapacity": 100, "Voltage": 12479, "InstantAmperage": NSNumber(value: UInt64(bitPattern: -259)),
            "AvgTimeToEmpty": 735, "AvgTimeToFull": 65535, "CycleCount": 51, "ExternalConnected": false,
            "BatteryData": ["DesignCapacity": 4629, "NominalChargeCapacity": 4556, "RemainingCapacity": 3406],
        ] as NSDictionary) as! [String: Any]))
        #expect(b.amps == -0.259)
        #expect(abs(try #require(b.watts) + 3.232) < 0.001)
        #expect(abs(try #require(b.health) - 98.42) < 0.01)
        #expect(b.minutesToEmpty == 735)
        #expect(b.minutesToFull == nil)
        #expect(BatteryProbe.parse([:]) == nil)
    }

    @Test func psTimesParseInBothLocales() {
        let rows = ProcessProbe.parsePS("    1  18640  58:52.47\n  327  22304 1:30:26,56\nbozuk satır\n")
        #expect(rows[1]?.resident == 18640.0 * 1024)
        #expect(abs((rows[1]?.cpuSeconds ?? 0) - 3532.47) < 0.001)
        #expect(abs((rows[327]?.cpuSeconds ?? 0) - 5426.56) < 0.001)
        #expect(rows.count == 2)
    }

    @Test func nettopTablesBecomeRates() throws {
        let parser = ProcessTraffic.Parser(interval: 2)
        #expect(parser.feed(Data(",bytes_in,bytes_out,\nGoogle Chrome H.12,100,50,\n".utf8)).isEmpty)
        let first = parser.feed(Data(",bytes_in,bytes_out,\nGoogle Chrome H.12,2100,50,\nmDNS.7,5,".utf8))
        #expect(first.count == 1)
        #expect(first[0][0].name == "Google Chrome H")
        #expect(first[0][0].inRate == 0)
        let second = try #require(parser.feed(Data("5,\n,bytes_in,bytes_out,\n".utf8)).first)
        #expect(second.first { $0.pid == 12 }?.inRate == 1000)
        #expect(second.first { $0.pid == 7 }?.totalOut == 5)
    }

    @Test func networkCountersSurviveWrapAndReset() {
        #expect(NetworkProbe.delta(100, 350) == 250)
        #expect(NetworkProbe.delta(UInt64(UInt32.max) - 9, 10) == 20)
        #expect(NetworkProbe.delta(5000, 10) == 0) // interface reset
        #expect(!NetworkProbe.countsTowardTotal("utun3"))
    }

    @Test func processNamesPreferReadableText() {
        #expect(ProcessProbe.displayName(comm: "com.apple.WebKit.WebContent.Dev", path: "/x/com.apple.WebKit.WebContent.Development") == "com.apple.WebKit.WebContent.Development")
        #expect(ProcessProbe.displayName(comm: "2.1.357", path: "/Users/a/.local/share/claude/versions/2.1.357") == "claude (2.1.357)")
        #expect(ProcessProbe.displayName(comm: "", path: "") == "?")
    }

    @Test func sensorRulesSeparateRawFromDerived() {
        #expect(ThermalProbe.rule(for: "Tp00", mapped: true)?.group == .cpuP)
        #expect(ThermalProbe.rule(for: "Tp01", mapped: true)?.group == .derived)
        #expect(ThermalProbe.rule(for: "Tp01", mapped: false)?.confidence == .unidentified)
        #expect(ThermalProbe.group(forHID: "PMU tcal") == nil)
        #expect(!ThermalProbe.isPlausible(-22.3))
        #expect(!ThermalProbe.isPlausible(5))
    }

    @Test func turkishFormatting() {
        #expect(Format.percent(12.6) == "%13")
        #expect(Format.bytes(1_610_612_736) == "1,50 GB")
        #expect(Format.storage(245_107_195_904) == "245 GB")
        #expect(Format.rate(0) == "0 B/sn")
        #expect(Format.duration(3700) == "1 sa 1 dk")
        #expect(Format.count(1_234_567) == "1.234.567")
        #expect(Format.number(.nan, digits: 1) == "–")
    }
}

/// These read the machine that runs the tests and check physical plausibility, not exact values.
@Suite(.serialized) struct LiveHardwareTests {
    @Test func samplerProducesPlausibleValues() async throws {
        let sampler = Sampler(history: nil)
        await sampler.setDemand([.visible, .processes, .protectedProcesses, .network])
        _ = await sampler.tick()
        try await Task.sleep(for: .milliseconds(700))
        let f = await sampler.tick()
        let cpu = try #require(f.cpu)
        #expect(cpu.cores.count == Sysctl.int("hw.logicalcpu"))
        #expect((0...100).contains(cpu.total))
        let m = try #require(f.memory)
        #expect(m.used > 0 && m.used < m.physical * 1.05)
        for sensor in f.thermal?.sensors ?? [] { #expect(ThermalProbe.isPlausible(sensor.value), "\(sensor.id)") }
        if let watts = f.power?.system { #expect((0...300).contains(watts)) }
        for value in f.values { #expect(value.value.isFinite, "\(value.key)") }
    }

    @Test func busyProcessesAreMeasuredAcrossSamples() async throws {
        let sampler = Sampler(history: HistoryStore(url: nil))
        let burner = Task.detached { var x = 1.0; while !Task.isCancelled { x = (x * 1.0000001).truncatingRemainder(dividingBy: 7) }; return x }
        defer { burner.cancel() }
        await sampler.setDemand([.processes])
        _ = await sampler.tick()
        try await Task.sleep(for: .milliseconds(800))
        await sampler.setDemand([])
        await sampler.setDemand([.processes]) // makes the process list due again
        let list = try #require(await sampler.tick().processes)
        let me = try #require(list.first { $0.pid == getpid() })
        // One busy thread is about 100 % of one core; the other tests may add to it.
        #expect((me.cpu ?? 0) > 50 && (me.cpu ?? 0) < 1100)
        #expect((me.watts ?? 0) > 0)
    }

    /// Foundation reports the sealed system volume, which is never encrypted, so compare with `fdesetup`.
    @Test func startupVolumeEncryptionMatchesFileVault() throws {
        let root = try #require(StorageProbe.volumes().first { $0.path == "/" })
        let status = runTool("/usr/bin/fdesetup", ["status"]).map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(root.isEncrypted == status.contains("FileVault is On"))
        #expect(!root.isDiskImage)
    }

/// CPU seconds used so far by the `nettop` that this process started.
    private func nettopSeconds() -> Double? {
        let output = runTool("/bin/ps", ["-xo", "ppid=,time=,comm="]) ?? Data()
        for line in String(decoding: output, as: UTF8.self).split(separator: "\n") {
            let fields: [Substring] = line.split(separator: " ")
            guard fields.count == 3, Int32(fields[0]) == getpid(), fields[2].hasSuffix("nettop") else { continue }
            let clock = fields[1].replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
            return clock.reduce(0) { $0 * 60 + $1 }
        }
        return nil
    }

    @Test func trafficStreamDeliversAndStops() async throws {
        var tables = 0
        for await table in ProcessTraffic.stream(interval: 1) {
            #expect(!table.isEmpty)
            tables += 1
            if tables == 3 {
                // nettop once spun on its input, so its own cost is part of the contract.
                let seconds = try #require(nettopSeconds())
                #expect(seconds < 0.5)
                break
            }
        }
        #expect(tables == 3)
        try await Task.sleep(for: .milliseconds(500))
        let mine = try #require(await Sampler(history: nil).tick().processes ?? []).filter { $0.name == "nettop" && $0.parent == getpid() }
        #expect(mine.isEmpty)
    }

    @Test func processListContainsThisProcess() async throws {
        let sampler = Sampler(history: nil)
        await sampler.setDemand([.processes])
        let list = try #require(await sampler.tick().processes)
        let me = try #require(list.first { $0.pid == getpid() })
        #expect(me.isDetailed)
        #expect((me.memory ?? 0) > 1_000_000)
        #expect(abs(me.startDate.timeIntervalSinceNow) < 600)
        #expect(list.contains { $0.pid == 1 })
    }
}
