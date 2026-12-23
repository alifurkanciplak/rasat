import Foundation
import Testing
@testable import RasatCore

@Suite struct InsightTests {
    func context(_ values: [Metric: Double], minutes: Double = 15) -> InsightContext {
        var trend = TrendWindow()
        let now = 1_000_000.0
        for t in stride(from: now - minutes * 60, through: now, by: 10) { trend.append(values, at: t) }
        return InsightContext(now: now, trend: trend)
    }

    func run(_ c: InsightContext, _ rule: RuleID) -> (finding: Finding?, status: RuleStatus) {
        let r = InsightEngine.evaluate(c, settings: RuleSetting.defaults)
        return (r.findings.first { $0.rule == rule }, r.checks.first { $0.rule == rule }!)
    }

    @Test func everyRuleReportsAStatusEvenWithoutData() {
        let r = InsightEngine.evaluate(InsightContext(now: 0, trend: TrendWindow()), settings: [:])
        #expect(r.checks.count == RuleID.allCases.count)
        #expect(r.findings.isEmpty)
        #expect(r.checks.allSatisfy { $0.state == .unavailable || $0.state == .waiting })
    }

    @Test func thermalPressureNeedsAFullMinute() {
        var c = context([.thermalPressure: 2])
        c.pressure = .heavy
        #expect(run(c, .thermalPressure).finding?.severity == .critical)
        c = context([.thermalPressure: 2], minutes: 0.5)
        c.pressure = .heavy
        #expect(run(c, .thermalPressure).finding == nil)
    }

    @Test func lowClockAloneIsNotThrottling() {
        var c = context([.cpuP: 95, .freqP: 2500])
        c.maximumFreqP = 4464
        c.pressure = .nominal
        #expect(run(c, .throttling).finding == nil)
        c.pressure = .moderate
        #expect(run(c, .throttling).finding?.certainty == .inferred)
        c = context([.cpuP: 10, .freqP: 1200])
        c.maximumFreqP = 4464
        c.pressure = .moderate
        #expect(run(c, .throttling).finding == nil)
    }

    func process(_ pid: Int32, cpu: Double?, memory: Double) -> ProcessReading {
        ProcessReading(key: .init(pid: pid, start: 1), parent: 1, uid: 501, name: "p\(pid)", path: "", state: .running,
                       cpu: cpu, memory: memory, isDetailed: true)
    }

    @Test func sustainedCPUIgnoresSpikes() {
        var tracker = ProcessTracker()
        for i in 0...30 { tracker.update([process(1, cpu: 120, memory: 1), process(2, cpu: i == 5 ? 9000 : 1, memory: 1)], at: Double(i) * 10) }
        #expect(tracker.sustainedCPU(above: 90).map(\.pid) == [1])
    }

    @Test func memoryGrowthNeedsTimeAndMonotonicity() {
        let gb = 1_073_741_824.0
        var tracker = ProcessTracker()
        for i in 0...30 {
            tracker.update([process(1, cpu: 0, memory: gb * (1 + Double(i) * 0.1)),
                            process(2, cpu: 0, memory: gb * (i % 2 == 0 ? 1 : 4))], at: Double(i) * 60)
        }
        #expect(tracker.growing(by: gb).map(\.pid) == [1])
        var short = ProcessTracker()
        for i in 0...10 { short.update([process(1, cpu: 0, memory: gb * Double(i + 1))], at: Double(i) * 60) }
        #expect(short.growing(by: gb).isEmpty)
    }

    @Test func diskAndPressureThresholds() {
        var c = context([:])
        c.systemVolume = Volume(path: "/", name: "Macintosh HD", format: "APFS", device: "", capacity: 245e9, free: 12e9,
                                available: 12e9, isInternal: true, isRemovable: false)
        #expect(run(c, .diskSpace).finding?.severity == .attention)
        c.systemVolume?.available = 4e9
        #expect(run(c, .diskSpace).finding?.severity == .critical)
        var m = MemoryReading()
        m.pressure = .critical
        c.memory = m
        #expect(run(c, .memoryPressure).finding?.severity == .critical)
    }

    @Test func disabledRulesStaySilent() {
        var c = context([.cpu: 100])
        #expect(run(c, .cpuSaturation).finding != nil)
        c.pressure = .nominal
        var settings = RuleSetting.defaults
        settings[.cpuSaturation]?.isEnabled = false
        let r = InsightEngine.evaluate(c, settings: settings)
        #expect(r.findings.isEmpty)
        #expect(r.checks.first { $0.rule == .cpuSaturation }?.state == .disabled)
    }

    @Test func unusualUseNeedsABaseline() {
        #expect(Baseline(Array(repeating: 1, count: 10)) == nil)
        var c = context([.cpu: 80])
        #expect(run(c, .unusual).status.state == .waiting)
        c.baselines[.cpu] = Baseline((0..<200).map { 10 + Double($0 % 5) })
        #expect(run(c, .unusual).finding?.severity == .note)
        c = context([.cpu: 14])
        c.baselines[.cpu] = Baseline((0..<200).map { 10 + Double($0 % 5) })
        #expect(run(c, .unusual).finding == nil)
    }
}
