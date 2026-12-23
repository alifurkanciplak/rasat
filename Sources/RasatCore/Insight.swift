import Foundation

public enum Severity: Int, Codable, Sendable, Comparable, CaseIterable {
    case note = 0, attention = 1, critical = 2
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var title: String { ["Bilgi", "Dikkat", "Kritik"][rawValue] }
}

public enum RuleID: String, Codable, Sendable, CaseIterable, Identifiable {
    case thermalPressure, throttling, processCPU, cpuSaturation, memoryPressure, swapGrowth, memoryGrowth
    case diskSpace, batteryHealth, batteryDrain, batteryHeat, ssdHealth, unusual

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .thermalPressure: "Termal baskı"
        case .throttling: "Isı kaynaklı hız düşüşü"
        case .processCPU: "CPU'yu uzun süre meşgul eden süreç"
        case .cpuSaturation: "İşlemci doygunluğu"
        case .memoryPressure: "Bellek baskısı"
        case .swapGrowth: "Hızlı takas büyümesi"
        case .memoryGrowth: "Sürekli büyüyen süreç belleği"
        case .diskSpace: "Azalan disk alanı"
        case .batteryHealth: "Pil sağlığı"
        case .batteryDrain: "Yüksek pil tüketimi"
        case .batteryHeat: "Sıcak pil"
        case .ssdHealth: "SSD sağlığı"
        case .unusual: "Alışılmadık kullanım"
        }
    }

    /// What the threshold number means; nil when the rule has no adjustable threshold.
    public var thresholdLabel: (text: String, unit: String, range: ClosedRange<Double>, step: Double)? {
        switch self {
        case .processCPU: ("Tek çekirdeğe oranla kullanım", "%", 50...400, 10)
        case .cpuSaturation: ("Toplam CPU kullanımı", "%", 60...100, 5)
        case .swapGrowth: ("10 dakikadaki büyüme", "GB", 0.5...8, 0.5)
        case .memoryGrowth: ("İzleme süresindeki büyüme", "GB", 0.25...8, 0.25)
        case .diskSpace: ("Kalan alan", "GB", 5...200, 5)
        case .batteryDrain: ("Boşalma gücü", "W", 5...40, 1)
        case .batteryHeat: ("Pil sıcaklığı", "°C", 32...50, 1)
        case .batteryHealth: ("Tasarım kapasitesine oran", "%", 60...95, 1)
        default: nil
        }
    }
}

public struct RuleSetting: Codable, Sendable, Equatable {
    public var isEnabled = true
    public var notifies = true
    public var threshold: Double

    public init(isEnabled: Bool = true, notifies: Bool = true, threshold: Double) {
        (self.isEnabled, self.notifies, self.threshold) = (isEnabled, notifies, threshold)
    }

    public static let defaults: [RuleID: RuleSetting] = [
        .thermalPressure: .init(threshold: 1),
        .throttling: .init(threshold: 80),
        .processCPU: .init(notifies: false, threshold: 90),
        .cpuSaturation: .init(notifies: false, threshold: 85),
        .memoryPressure: .init(threshold: 2),
        .swapGrowth: .init(notifies: false, threshold: 2),
        .memoryGrowth: .init(notifies: false, threshold: 1),
        .diskSpace: .init(threshold: 15),
        .batteryHealth: .init(notifies: false, threshold: 80),
        .batteryDrain: .init(notifies: false, threshold: 15),
        .batteryHeat: .init(threshold: 40),
        .ssdHealth: .init(threshold: 0),
        .unusual: .init(notifies: false, threshold: 6),
    ]
}

/// One finding. `observation` states what was measured; `causes` are possibilities and are always worded that way.
public struct Finding: Sendable, Codable, Identifiable, Equatable {
    public enum Certainty: String, Sendable, Codable {
        case direct, inferred
        public var label: String { self == .direct ? "Doğrudan ölçüm" : "Ölçümlerden çıkarım" }
    }

    public var rule: RuleID
    public var subject: String
    public var severity: Severity
    public var certainty: Certainty
    public var title: String
    public var observation: String
    public var causes: [String]
    public var advice: String
    public var id: String { rule.rawValue + "|" + subject }
}

public struct RuleStatus: Sendable, Codable, Identifiable {
    public enum State: String, Sendable, Codable { case clear, active, waiting, unavailable, disabled }
    public var rule: RuleID
    public var state: State
    /// The value the rule looked at, for example "%34 / eşik %85".
    public var evidence: String
    public var id: RuleID { rule }
}

public struct InsightReport: Sendable, Codable {
    public var date: Date
    public var findings: [Finding]
    public var checks: [RuleStatus]
}

/// Sliding window of recent samples that the rules look at.
public struct TrendWindow: Sendable {
    public private(set) var samples: [Metric: [(time: Double, value: Double)]] = [:]
    public var span: Double

    public init(span: Double = 900) { self.span = span }

    public mutating func append(_ values: [Metric: Double], at time: Double) {
        for (metric, value) in values {
            samples[metric, default: []].append((time, value))
            if let first = samples[metric]?.first, first.time < time - span * 1.2 {
                samples[metric]?.removeAll { $0.time < time - span }
            }
        }
    }

    /// Mean over the last `seconds`, or nil if the window does not yet cover at least 90 % of that period.
    public func mean(_ metric: Metric, last seconds: Double, now: Double) -> Double? { covered(metric, seconds, now)?.mean }
    public func minimum(_ metric: Metric, last seconds: Double, now: Double) -> Double? { covered(metric, seconds, now)?.min() }

    public func change(_ metric: Metric, last seconds: Double, now: Double) -> Double? {
        guard let v = covered(metric, seconds, now), let a = v.first, let b = v.last else { return nil }
        return b - a
    }

    private func covered(_ metric: Metric, _ seconds: Double, _ now: Double) -> [Double]? {
        guard let all = samples[metric] else { return nil }
        let recent = all.filter { $0.time >= now - seconds }
        guard recent.count >= 3, let first = recent.first, let last = recent.last,
              last.time - first.time >= seconds * 0.9 - 5 else { return nil }
        return recent.map(\.value)
    }
}

/// Follows processes long enough to tell a short burst from a sustained load.
public struct ProcessTracker: Sendable {
    struct Track: Sendable {
        var name: String
        var cpu: [(time: Double, value: Double)] = []
        var memory: [(time: Double, value: Double)] = []
    }

    var tracks: [ProcessReading.Key: Track] = [:]
    let cpuWindow = 300.0
    let memoryWindow = 3600.0

    public init() {}

    public mutating func update(_ processes: [ProcessReading], at time: Double) {
        var next: [ProcessReading.Key: Track] = [:]
        for p in processes {
            var t = tracks[p.key] ?? Track(name: p.name)
            if let cpu = p.cpu {
                t.cpu.append((time, cpu))
                t.cpu.removeAll { $0.time < time - cpuWindow }
            }
            if let memory = p.memory, p.isDetailed, time - (t.memory.last?.time ?? 0) >= 60 {
                t.memory.append((time, memory))
                t.memory.removeAll { $0.time < time - memoryWindow }
            }
            next[p.key] = t
        }
        tracks = next
    }

    /// Processes whose mean CPU stayed above `threshold` for the whole window.
    public func sustainedCPU(above threshold: Double) -> [(name: String, pid: Int32, mean: Double, seconds: Double)] {
        tracks.compactMap { key, t in
            guard let first = t.cpu.first, let last = t.cpu.last, last.time - first.time >= cpuWindow * 0.9,
                  let mean = t.cpu.map(\.value).mean, mean >= threshold,
                  // At least 80 % of samples above half the threshold, so one spike cannot carry the mean.
                  Double(t.cpu.filter { $0.value > threshold / 2 }.count) >= Double(t.cpu.count) * 0.8 else { return nil }
            return (t.name, key.pid, mean, last.time - first.time)
        }.sorted { $0.mean > $1.mean }
    }

    /// Processes that grew by at least `bytes` and 30 % in 20 minutes or more, with few steps down.
    public func growing(by bytes: Double) -> [(name: String, pid: Int32, from: Double, to: Double, seconds: Double)] {
        tracks.compactMap { key, t in
            guard t.memory.count >= 15, let a = t.memory.first, let b = t.memory.last, b.time - a.time >= 1200,
                  b.value - a.value >= bytes, b.value >= a.value * 1.3 else { return nil }
            let steps = zip(t.memory, t.memory.dropFirst())
            let falling = steps.filter { $1.value < $0.value * 0.99 }.count
            guard Double(falling) <= Double(t.memory.count) * 0.15 else { return nil }
            return (t.name, key.pid, a.value, b.value, b.time - a.time)
        }.sorted { $0.to - $0.from > $1.to - $1.from }
    }
}

public struct InsightContext: Sendable {
    public var now: Double
    public var trend: TrendWindow
    public var tracker = ProcessTracker()
    public var pressure: ThermalPressure?
    public var memory: MemoryReading?
    public var battery: BatteryReading?
    public var batteryTemperature: Double?
    public var systemVolume: Volume?
    public var smart: SMART?
    public var topMemory: [ProcessReading] = []
    public var maximumFreqP: Double?
    public var activeP: Double?
    public var baselines: [Metric: Baseline] = [:]

    public init(now: Double, trend: TrendWindow) { (self.now, self.trend) = (now, trend) }
}

/// Pure rule evaluation: same input, same output, no I/O.
public enum InsightEngine {
    public static func evaluate(_ c: InsightContext, settings: [RuleID: RuleSetting]) -> InsightReport {
        var findings: [Finding] = []
        var checks: [RuleStatus] = []
        for rule in RuleID.allCases {
            let setting = settings[rule] ?? RuleSetting.defaults[rule]!
            guard setting.isEnabled else {
                checks.append(RuleStatus(rule: rule, state: .disabled, evidence: "Kapalı"))
                continue
            }
            let result = check(rule, c, setting.threshold)
            findings += result.findings
            checks.append(RuleStatus(rule: rule, state: result.findings.isEmpty ? result.state : .active, evidence: result.evidence))
        }
        findings.sort { ($0.severity.rawValue, $1.id) > ($1.severity.rawValue, $0.id) }
        return InsightReport(date: Date(timeIntervalSince1970: c.now), findings: findings, checks: checks)
    }

    private struct Outcome {
        var state: RuleStatus.State = .clear
        var evidence: String
        var findings: [Finding] = []
        static func missing(_ text: String) -> Outcome { Outcome(state: .unavailable, evidence: text) }
        static func waiting(_ text: String = "Yeterli süre veri birikmedi") -> Outcome { Outcome(state: .waiting, evidence: text) }
    }

    private static func check(_ rule: RuleID, _ c: InsightContext, _ limit: Double) -> Outcome {
        let gb = 1_073_741_824.0
        switch rule {
        case .thermalPressure:
            guard let pressure = c.pressure else { return .missing("Termal baskı okunamıyor") }
            var o = Outcome(evidence: "Şu an: \(pressure.title)")
            if pressure >= .moderate, let low = c.trend.minimum(.thermalPressure, last: 60, now: c.now), low >= 1 {
                o.findings = [Finding(
                    rule: rule, subject: "", severity: pressure >= .heavy ? .critical : .attention, certainty: .direct,
                    title: "Termal baskı: \(pressure.title.lowercased(with: Locale(identifier: "tr")))",
                    observation: "macOS en az bir dakikadır \"\(pressure.title)\" termal baskı bildiriyor. \(pressure.meaning)",
                    causes: ["Uzun süren yoğun CPU veya GPU işi", "Sıcak ortam ya da havalandırmayı kesen yumuşak zemin"],
                    advice: "İşlemci sayfasında en çok kaynak kullanan süreçlere bak. Cihazı sert ve serin bir yüzeye al.")]
            }
            return o

        case .throttling:
            guard let maximum = c.maximumFreqP else { return .missing("Frekans verisi yok") }
            guard let freq = c.trend.mean(.freqP, last: 60, now: c.now), let use = c.trend.mean(.cpuP, last: 60, now: c.now) else { return .waiting() }
            let share = freq / maximum * 100
            var o = Outcome(evidence: "P kümesi \(Format.percent(use)) dolu, hız tavanın \(Format.percent(share)) düzeyinde")
            if use >= 85, share < limit, (c.pressure ?? .nominal) >= .moderate {
                o.findings = [Finding(
                    rule: rule, subject: "", severity: .attention, certainty: .inferred,
                    title: "İşlemci hızı ısı nedeniyle düşmüş olabilir",
                    observation: "P çekirdekleri \(Format.percent(use)) dolu, ama ortalama hız \(Format.frequency(freq)). Tavan \(Format.frequency(maximum)). Aynı anda termal baskı \"\(c.pressure!.title)\".",
                    causes: ["Pasif soğutmanın uzun yükte sınırına ulaşması", "Tüm çekirdekler doluyken uygulanan normal güç sınırı"],
                    advice: "Uzun süren işi böl veya cihaz soğuyunca devam et.")]
            }
            return o

        case .processCPU:
            let hits = c.tracker.sustainedCPU(above: limit)
            guard c.tracker.tracks.values.contains(where: { ($0.cpu.last?.time ?? 0) - ($0.cpu.first?.time ?? 0) >= 270 }) else { return .waiting() }
            return Outcome(evidence: hits.isEmpty ? "5 dakika boyunca \(Format.percent(limit)) üstünde kalan süreç yok" : "\(hits.count) süreç eşik üstünde",
                           findings: hits.prefix(3).map { hit in
                Finding(rule: rule, subject: "\(hit.pid)", severity: .attention, certainty: .direct,
                        title: "\(hit.name) işlemciyi uzun süredir kullanıyor",
                        observation: "\(hit.name) (PID \(hit.pid)) son \(Format.duration(hit.seconds)) içinde ortalama \(Format.percent(hit.mean)) CPU kullandı. %100 bir çekirdeğin tamamı demektir.",
                        causes: ["Beklenen yoğun iş: derleme, dışa aktarma, dizin oluşturma", "Takılmış veya döngüye girmiş süreç"],
                        advice: "Bu işi sen başlattıysan sorun olmayabilir. Beklemiyorsan uygulamayı kapatıp yeniden açmayı dene.")
            })

        case .cpuSaturation:
            guard let mean = c.trend.mean(.cpu, last: 180, now: c.now) else { return .waiting() }
            var o = Outcome(evidence: "3 dakikalık ortalama \(Format.percent(mean)), eşik \(Format.percent(limit))")
            if mean >= limit {
                o.findings = [Finding(rule: rule, subject: "", severity: .attention, certainty: .direct, title: "İşlemci darboğaz oluşturuyor",
                    observation: "Tüm çekirdeklerin ortalaması 3 dakikadır \(Format.percent(mean)).",
                    causes: ["Birden çok yoğun işin aynı anda çalışması"], advice: "İşlemci sayfasındaki süreç sıralamasına bak.")]
            }
            return o

        case .memoryPressure:
            guard let m = c.memory, m.pressure != .unknown else { return .missing("Bellek baskısı okunamıyor") }
            var o = Outcome(evidence: "Düzey: \(m.pressure.title)" + (m.pressurePercent.map { ", gösterge \(Format.percent($0))" } ?? ""))
            if m.pressure == .warning || m.pressure == .critical {
                let top = c.topMemory.prefix(3).map { "\($0.name) \(Format.bytes($0.memory ?? 0))" }.joined(separator: ", ")
                o.findings = [Finding(rule: rule, subject: "", severity: m.pressure == .critical ? .critical : .attention, certainty: .direct,
                    title: "Bellek baskısı: \(m.pressure.title.lowercased(with: Locale(identifier: "tr")))",
                    observation: "macOS çekirdeği bellek baskısını \"\(m.pressure.title)\" düzeyinde bildiriyor. Takas \(Format.bytes(m.swapUsed)), sıkıştırılmış \(Format.bytes(m.compressed)).",
                    causes: ["Açık uygulamaların toplam ihtiyacının fiziksel belleği aşması"],
                    advice: top.isEmpty ? "Kullanmadığın uygulamaları kapat." : "En çok bellek kullananlar: \(top). Kullanmadıklarını kapat.")]
            }
            return o

        case .swapGrowth:
            guard let change = c.trend.change(.swap, last: 600, now: c.now) else { return .waiting() }
            var o = Outcome(evidence: "10 dakikada \(change >= 0 ? "+" : "")\(Format.bytes(change)), eşik \(Format.number(limit, digits: 1)) GB")
            if change >= limit * gb {
                o.findings = [Finding(rule: rule, subject: "", severity: .attention, certainty: .direct, title: "Takas alanı hızla büyüyor",
                    observation: "Takas son 10 dakikada \(Format.bytes(change)) arttı.",
                    causes: ["Yeni açılan büyük bir uygulama veya belge", "Belleği sürekli artan bir süreç"],
                    advice: "Bellek sayfasında en üstteki süreçleri kontrol et. Büyüme durursa işlem gerekmez.")]
            }
            return o

        case .memoryGrowth:
            guard c.tracker.tracks.values.contains(where: { ($0.memory.last?.time ?? 0) - ($0.memory.first?.time ?? 0) >= 1200 }) else {
                return .waiting("En az 20 dakikalık izleme gerekiyor")
            }
            let hits = c.tracker.growing(by: limit * gb)
            return Outcome(evidence: hits.isEmpty ? "Kesintisiz büyüyen süreç yok" : "\(hits.count) süreç büyüyor", findings: hits.prefix(3).map { hit in
                Finding(rule: rule, subject: "\(hit.pid)", severity: .attention, certainty: .inferred,
                        title: "\(hit.name) belleği sürekli artıyor",
                        observation: "\(hit.name) (PID \(hit.pid)) \(Format.duration(hit.seconds)) içinde \(Format.bytes(hit.from)) düzeyinden \(Format.bytes(hit.to)) düzeyine çıktı ve neredeyse hiç düşmedi.",
                        causes: ["Bellek sızıntısı olabilir", "Önbellek dolduran veya büyük veri işleyen normal kullanım"],
                        advice: "Artış saatlerce sürerse uygulamayı yeniden başlat.")
            })

        case .diskSpace:
            guard let v = c.systemVolume else { return .missing("Disk bilgisi yok") }
            let free = v.available / 1e9
            var o = Outcome(evidence: "Kullanılabilir \(Format.storage(v.available)), eşik \(Format.number(limit, digits: 0)) GB")
            if free < limit {
                o.findings = [Finding(rule: rule, subject: v.path, severity: free < limit / 3 ? .critical : .attention, certainty: .direct,
                    title: "Diskte az yer kaldı",
                    observation: "\(v.name) biriminde \(Format.storage(v.available)) kullanılabilir alan var. Toplam \(Format.storage(v.capacity)).",
                    causes: ["Büyük dosyalar, sanal diskler veya önbellekler", "Yerel Time Machine anlık görüntüleri"],
                    advice: "Depolama sayfasında tarama başlat. Takas ve güncellemeler de boş alana ihtiyaç duyar.")]
            }
            return o

        case .batteryHealth:
            guard let health = c.battery?.health else { return .missing("Pil bilgisi yok") }
            let cycles = c.battery?.cycles ?? 0, design = c.battery?.designCycles ?? 1000
            var o = Outcome(evidence: "Kapasite \(Format.percent(health)), \(cycles) / \(design) döngü")
            if health < limit || cycles >= design {
                o.findings = [Finding(rule: rule, subject: "", severity: .attention, certainty: .direct, title: "Pil kapasitesi azalmış",
                    observation: "Tam şarj kapasitesi tasarım değerinin \(Format.percent(health)) düzeyinde, \(cycles) döngü tamamlanmış.",
                    causes: ["Normal kimyasal yaşlanma"], advice: "Kullanım süresi yetmiyorsa Apple servisinden pil değerlendirmesi iste.")]
            }
            return o

        case .batteryDrain:
            guard let b = c.battery else { return .missing("Pil bilgisi yok") }
            guard !b.isExternal else { return Outcome(evidence: "Adaptör bağlı") }
            guard let watts = c.trend.mean(.powerSystem, last: 300, now: c.now) else { return .waiting() }
            var o = Outcome(evidence: "5 dakikalık ortalama \(Format.watts(watts)), eşik \(Format.number(limit, digits: 0)) W")
            if watts >= limit {
                let hours = b.remaining.flatMap { r in b.volts.map { r / 1000 * $0 / watts } }
                o.findings = [Finding(rule: rule, subject: "", severity: .attention, certainty: .direct, title: "Pil hızlı tükeniyor",
                    observation: "Sistem 5 dakikadır ortalama \(Format.watts(watts)) çekiyor." + (hours.map { " Bu hızla kalan süre yaklaşık \(Format.duration($0 * 3600)) olur (tahmin)." } ?? ""),
                    causes: ["Yoğun CPU veya GPU işi", "Yüksek ekran parlaklığı"], advice: "Enerji sayfasında en çok güç kullanan süreçlere bak.")]
            }
            return o

        case .batteryHeat:
            guard let t = c.batteryTemperature else { return .missing("Pil sıcaklığı okunamıyor") }
            var o = Outcome(evidence: "\(Format.celsius(t, digits: 1)), eşik \(Format.celsius(limit))")
            if t >= limit {
                o.findings = [Finding(rule: rule, subject: "", severity: t >= limit + 5 ? .critical : .attention, certainty: .direct, title: "Pil sıcak",
                    observation: "Pil sensörleri ortalama \(Format.celsius(t, digits: 1)) ölçüyor.",
                    causes: ["Yoğun yük sırasında şarj", "Sıcak ortam veya doğrudan güneş"],
                    advice: "Yüksek ısı pilin yaşlanmasını hızlandırır. Cihazı serin bir yere al, mümkünse şarjı ertele.")]
            }
            return o

        case .ssdHealth:
            guard let s = c.smart else { return .missing("SMART verisi okunamıyor") }
            var o = Outcome(evidence: "Kullanılan ömür \(Format.percent(Double(s.percentUsed))), yedek \(Format.percent(Double(s.spare)))")
            if s.criticalWarning != 0 || s.spare <= s.spareThreshold - 1 || s.percentUsed >= 90 || s.mediaErrors > 0 {
                o.findings = [Finding(rule: rule, subject: "", severity: s.criticalWarning != 0 ? .critical : .attention, certainty: .direct,
                    title: "SSD sağlık göstergeleri dikkat istiyor",
                    observation: "SMART: uyarı kodu \(s.criticalWarning), yedek alan \(Format.percent(Double(s.spare))), kullanılan ömür \(Format.percent(Double(s.percentUsed))), ortam hatası \(s.mediaErrors).",
                    causes: ["Yüksek toplam yazma miktarı", "Donanım sorunu"], advice: "Güncel yedeğin olduğundan emin ol.")]
            }
            return o

        case .unusual:
            guard !c.baselines.isEmpty else { return .waiting("Kendi ortalamanı öğrenmek için yaklaşık bir gün veri gerekiyor") }
            var o = Outcome(evidence: "Son 10 dakika kendi haftalık ortalamana yakın")
            // A floor on the spread keeps quiet machines from flagging trivial changes.
            for (metric, floor) in [(Metric.cpu, 5.0), (.powerSystem, 1.0), (.netOut, 100_000)] {
                guard let base = c.baselines[metric], let mean = c.trend.mean(metric, last: 600, now: c.now) else { continue }
                let score = (mean - base.median) / max(base.deviation * 1.4826, floor)
                guard score >= limit else { continue }
                o.evidence = "\(metric.title) olağan düzeyin üstünde"
                o.findings.append(Finding(rule: rule, subject: metric.key, severity: .note, certainty: .inferred,
                    title: "\(metric.title) senin olağan düzeyinin üstünde",
                    observation: "Son 10 dakikanın ortalaması \(metric.format(mean)). Son haftanın ortanca değeri \(metric.format(base.median)).",
                    causes: ["Bugün farklı bir iş yapıyor olman", "Arka planda başlayan yeni bir etkinlik"],
                    advice: "Bu yalnızca istatistiksel bir gözlem. Beklemediğin bir durumsa süreç listesine bak."))
            }
            return o
        }
    }
}
